@preconcurrency import AppKit
import Combine
import SwiftUI
import os
#if SWIFT_PACKAGE
import ScriberCore
#endif

struct DismissalCountdown: Equatable {
    let startedAt: Date?
    let remainingAtStart: TimeInterval
    let duration: TimeInterval

    var isPaused: Bool { startedAt == nil }

    func remaining(at date: Date) -> TimeInterval {
        guard let startedAt else { return remainingAtStart }
        return max(0, remainingAtStart - date.timeIntervalSince(startedAt))
    }

    func remainingFraction(at date: Date) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, remaining(at: date) / duration))
    }

    func paused(at date: Date) -> DismissalCountdown {
        DismissalCountdown(startedAt: nil, remainingAtStart: remaining(at: date), duration: duration)
    }

    func resumed(at date: Date, minimumRemaining: TimeInterval) -> DismissalCountdown {
        DismissalCountdown(
            startedAt: date,
            remainingAtStart: max(remaining(at: date), minimumRemaining),
            duration: duration
        )
    }
}

/// SwiftUI-only duration for Cancel/Confirm arrival; do not animate the capsule width alongside it.
/// Platform: `NSGlassEffectView` re-renders blur synchronously per frame (~5fps), and measured window resizes desynced (77% of 80pt in 1 frame, done in 67ms; text trailed 33ms and swung 15.5pt).
private let pillResizeDuration: TimeInterval = 0.15

enum UpdatePillAction: Equatable {
    case whatsNew(version: String)
    case download
    case relaunch
    case tryAgain
}

@MainActor
final class PillModel: ObservableObject {
    @Published var phase: AppPhase = .idle
    @Published var dismissalCountdown: DismissalCountdown?
    @Published var isHovering = false
    var onOpen: (() -> Void)?
    var onOpenAPIKeySettings: (() -> Void)?
    var onOpenUsageSettings: (() -> Void)?
    var onOpenPermissionSettings: (() -> Void)?
    var onOpenInputSettings: (() -> Void)?
    var onRetry: (() -> Void)?
    var onRecover: (() -> Void)?
    @Published var hasNetworkRoute = true
    /// Account state kept outside `AppPhase` so the credits pill can show the reset time.
    @Published var creditsResetAt: Date?
    /// Set when `startMeter` stops a recording at the limit; kept outside `AppPhase`. Read via `limitStop`.
    @Published var stoppedAtLimit: TimeInterval?
    var onCancelRecording: (() -> Void)?
    var onConfirmRecording: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onUpdateAction: ((UpdatePillAction) -> Void)?

    var limitStop: TimeInterval? {
        guard let stoppedAtLimit else { return nil }
        switch phase {
        case .dictationCopied, .transcriptionFailed, .noInternetConnection, .credentialsUnusable,
             .noSpeechDetected, .noAudioSignal:
            return stoppedAtLimit
        default:
            return nil
        }
    }
}

private func limitStopTitle(_ limit: TimeInterval) -> String {
    let seconds = Int(limit.rounded())
    guard seconds % 60 == 0 else { return "Stopped at \(seconds) seconds" }
    let minutes = seconds / 60
    return "Stopped at \(minutes) \(minutes == 1 ? "minute" : "minutes")"
}

/// Platform: AppKit re-evaluates tracking areas on geometry change and can emit false exits (measured: 28 resizes in 1.43s on a motionless pointer), so keep this frame fixed per phase.
/// Known: rectangular tracking areas over-report hover in the capsule corners (up to 26pt radius); clicks still pass through via rendered pixels.
@MainActor
private final class PillHoverRegion: NSView {
    var onHoverChanged: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        // `activeAlways` keeps hover working while another app is active.
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self
        ))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
}

/// Explicitly passes clicks outside the capsule through rather than relying solely on transparent-pixel routing.
@MainActor
private final class PillRootView: NSView {
    var capsuleFrame: () -> NSRect = { .zero }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard capsuleFrame().contains(local) else { return nil }
        return super.hitTest(point)
    }
}

@MainActor
final class PillController {
    let model = PillModel()
    private let panel: NSPanel
    private let glassView: NSGlassEffectView
    private var autoDismissTask: Task<Void, Never>?
    private var preferredScreen: NSScreen?
    private var currentPanelSize = PillController.capsulePanelSize
    private var dismissalCountdown: DismissalCountdown?
    private let minimumHoverExitDismissalDelay: TimeInterval = 1.25
    private let hoverRegion = PillHoverRegion()

    /// Shared panel for capsule phases so the window never resizes mid-recording (message boxes resize directly).
    /// Measured: 460pt max capsule width and 60pt max height, plus `glassMargin` on all sides.
    private static let capsulePanelSize = NSSize(width: 476, height: 76)

    /// Floor for one-liners so recording stays fixed width as controls appear; run `./scripts/smoke.sh` after changing.
    /// Measured (`PillFitAudit`): locked `.recording` needs 150pt + 54pt meter min (204pt); `.transcribing` needs 201pt.
    private static let oneLinerWidth: CGFloat = 204

    private static let messageChromeWidth: CGFloat = 110

    private static let log = Logger(subsystem: "com.gafiegarcia.scriber", category: "dictation")
    private let glassMargin: CGFloat = 8

    private(set) var isPresented = false {
        didSet { if isPresented != oldValue { onPresentationChanged?(isPresented) } }
    }
    var onPresentationChanged: ((Bool) -> Void)?

    init() {
        let initialPillSize = NSSize(width: 280, height: 52)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: PillController.capsulePanelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        glassView = NSGlassEffectView(frame: NSRect(
            x: (PillController.capsulePanelSize.width - initialPillSize.width) / 2,
            y: 8,
            width: initialPillSize.width,
            height: initialPillSize.height
        ))
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        // Platform: SwiftUI glass only samples this transparent panel; `NSGlassEffectView` samples windows underneath.
        let rootView = PillRootView(frame: NSRect(origin: .zero, size: PillController.capsulePanelSize))
        let hostingView = NSHostingView(rootView: PillView(model: model))
        hostingView.frame = glassView.bounds
        hostingView.autoresizingMask = [.width, .height]
        // No autoresizing mask on `glassView`: the shared panel is wider than the capsule.
        glassView.style = .regular
        glassView.cornerRadius = glassView.bounds.height / 2
        // Platform: `NSGlassEffectView.tintColor` never composites over SwiftUI `contentView` (even at 0.9 alpha); `PillView` tints instead.
        // macOS 26 renders without `effectIsInteractive`; SwiftUI `.interactive()` cannot substitute.
        if #available(macOS 27.0, *) {
            glassView.effectIsInteractive = true
        }
        glassView.contentView = hostingView
        rootView.addSubview(glassView)
        rootView.addSubview(hoverRegion)
        rootView.capsuleFrame = { [weak glassView] in glassView?.frame ?? .zero }
        panel.contentView = rootView
        hoverRegion.frame = glassView.frame
        hoverRegion.onHoverChanged = { [weak self] isHovering in self?.setHovering(isHovering) }
    }

    /// Pass `autoDismiss: false` when the caller owns dismissal to avoid racing timers.
    /// Limit-stopped pills (`stoppedAtLimit != nil`) never auto-dismiss.
    func update(_ phase: AppPhase, autoDismiss: Bool = true, stoppedAtLimit: TimeInterval? = nil) {
        clearAutoDismissal()
        model.stoppedAtLimit = stoppedAtLimit
        guard phase != .idle else {
            // Guard against a second `.idle` clearing the phase handed on after the first dismissal.
            guard isPresented else { return }
            resetHovering()
            hide(clearPhaseWhenFinished: true)
            return
        }

        // Set `model.phase` before `applyLayout`: its forced layout pass otherwise sizes against the outgoing taller phase (e.g. 296x68 settled at 296x80).
        // Animate only recording-to-recording (Confirm arriving); cross-fading other phases draws stale text at the outgoing layout.
        if Self.isRecordingToRecording(from: model.phase, to: phase) {
            withAnimation(controlArrivalAnimation) { model.phase = phase }
        } else {
            model.phase = phase
        }
        applyLayout(for: phase)
        show()
        if autoDismiss,
           model.limitStop == nil,
           !autoDismissalDisabledForUITesting,
           let delay = dismissalDelay(for: phase) {
            startAutoDismissal(after: delay)
        }
    }

    func setPreferredScreen(_ screen: NSScreen?) {
        preferredScreen = screen
    }

    func dismiss() {
        clearAutoDismissal()
        resetHovering()
        hide(clearPhaseWhenFinished: false)
    }

    private var controlArrivalAnimation: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil
            : .easeInOut(duration: pillResizeDuration)
    }

    private static func isRecordingToRecording(from: AppPhase, to: AppPhase) -> Bool {
        if case .recording = from, case .recording = to { return true }
        return false
    }

    private func setHovering(_ hovering: Bool) {
        guard hovering != model.isHovering else { return }
        // `hover=false` with `inside=true` signals a `PillHoverRegion` tracking-area loop.
        let pointer = NSEvent.mouseLocation
        let capsule = panel.convertToScreen(glassView.frame)
        Self.log.notice("pill hover=\(hovering, privacy: .public) pointer=\(Int(pointer.x), privacy: .public),\(Int(pointer.y), privacy: .public) capsule=\(Int(capsule.minX), privacy: .public)-\(Int(capsule.maxX), privacy: .public) inside=\(capsule.contains(pointer), privacy: .public)")
        // Do not wrap in `withAnimation`: rapid hover flips restart explicit transactions instead of retargeting.
        // `compactStatus`'s `.animation(_:value:)` owns the transition and retargets cleanly.
        model.isHovering = hovering
        guard dismissalCountdown != nil else { return }
        hovering ? pauseAutoDismissal() : resumeAutoDismissal()
    }

    private func resetHovering() {
        model.isHovering = false
    }

    private func startAutoDismissal(after delay: TimeInterval) {
        let countdown = DismissalCountdown(startedAt: .now, remainingAtStart: delay, duration: delay)
        dismissalCountdown = countdown
        model.dismissalCountdown = countdown
        guard !model.isHovering else {
            pauseAutoDismissal()
            return
        }
        scheduleAutoDismissal(after: delay)
    }

    private func pauseAutoDismissal() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        guard let dismissalCountdown else { return }
        let paused = dismissalCountdown.paused(at: .now)
        self.dismissalCountdown = paused
        model.dismissalCountdown = paused
    }

    private func resumeAutoDismissal() {
        guard let dismissalCountdown else { return }
        let resumed = dismissalCountdown.resumed(at: .now, minimumRemaining: minimumHoverExitDismissalDelay)
        self.dismissalCountdown = resumed
        model.dismissalCountdown = resumed
        scheduleAutoDismissal(after: resumed.remainingAtStart)
    }

    private func clearAutoDismissal() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        dismissalCountdown = nil
        model.dismissalCountdown = nil
    }

    private func scheduleAutoDismissal(after delay: TimeInterval) {
        autoDismissTask?.cancel()
        autoDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.finishAutoDismissal()
        }
    }

    private func finishAutoDismissal() {
        clearAutoDismissal()
        resetHovering()
        hide(clearPhaseWhenFinished: false)
    }

    private func dismissalDelay(for phase: AppPhase) -> TimeInterval? {
        switch phase {
        case .message:
            1.5
        case .permissionsRequired:
            8
        // 5s rather than 1.5s: unexpected clipboard fallback needs time to read.
        case .dictationCopied, .dictationBlockedBySecureField:
            5
        // Receipt for a user-initiated History retry, so shorter than fallback notices.
        case .transcriptCopied:
            1.5
        case .canceledTranscript, .noInternetConnection, .noSpeechDetected, .retryFoundNoWords:
            5
        case .credentialsUnusable, .transcriptionFailed, .noAudioSignal:
            6
        // Longer than `.noAudioSignal` (6s): arrives mid-speech while the shortcut is still held.
        case .inputVolumeZero:
            8
        // Longer than the 5s recovery panel: device drops mid-sentence while the user is still speaking.
        case .inputDisconnected:
            8
        // Longest dwell: up to 4 lines of system error text with no History row.
        case .dictationFailed:
            8
        case .update(.upToDate):
            8
        default:
            nil
        }
    }

    private func pillSize(for phase: AppPhase) -> NSSize {
        if model.limitStop != nil, let size = limitStopSize(for: phase) { return size }
        return switch phase {
        case .dictationCopied(let text, _), .dictationBlockedBySecureField(let text, _):
            copiedResultSize(for: text)
        case .dictationFailed(let message):
            dictationFailureSize(for: message)
        case .canceledTranscript, .noInternetConnection:
            NSSize(width: 430, height: 104)
        // Measured: longest body (545pt) wraps to 2 lines in the 394pt column; matches `.inputDisconnected` height.
        case .credentialsUnusable(.creditsExhausted):
            NSSize(width: 430, height: 120)
        // Measured: 486pt body wraps to 2 lines in the 394pt column (+16pt over one-line offers).
        case .inputDisconnected:
            NSSize(width: 430, height: 120)
        // Shared width keeps notices visually anchored. Measured: widest row is 421pt (188pt title); 430pt clears it including the 16pt countdown ring + 10pt gap.
        case .permissionsRequired, .credentialsUnusable:
            NSSize(width: 430, height: 52)
        // Measured: 460pt is the max capsule width inside the 476pt shared panel (`glassMargin` = 8pt); 440pt truncates "ElevenLabs rate limit exceeded" (448pt).
        case .transcriptionFailed:
            NSSize(width: 460, height: 60)
        case .noAudioSignal:
            NSSize(width: 460, height: 60)
        // Measured: 120pt title + 110pt chrome truncates at 204pt and 210pt; 230pt fits.
        case .retryFoundNoWords:
            NSSize(width: 230, height: 52)
        // Measured independently of `.retryFoundNoWords` (adds Check Input + dismiss).
        case .noSpeechDetected:
            NSSize(width: 364, height: 52)
        // Measured: 127pt title vs `.noSpeechDetected`'s 120pt (+7pt).
        case .inputVolumeZero:
            NSSize(width: 371, height: 52)
        case .message(let text):
            NSSize(width: messageWidth(for: text), height: 52)
        case .update(let step):
            NSSize(width: Self.updateWidth(for: step), height: 52)
        default:
            NSSize(width: Self.oneLinerWidth, height: 52)
        }
    }

    /// Overrides for limit-stopped endings measured by `PillFitAudit.limitSamples`.
    private func limitStopSize(for phase: AppPhase) -> NSSize? {
        switch phase {
        // Measured: leading limit title wraps the offline body to 2 lines.
        case .noInternetConnection:
            NSSize(width: 430, height: 120)
        // Measured: 449pt with See History beside Update Key.
        case .credentialsUnusable(let readiness) where readiness != .creditsExhausted:
            NSSize(width: 460, height: 60)
        // Measured: 345pt width; adds height for the subtitle.
        case .noSpeechDetected:
            NSSize(width: 364, height: 60)
        default:
            nil
        }
    }

    /// Fixed width per step so version strings never shift the pill.
    /// Measured (`PillFitAudit`, "v10.10.10"): checking 259, downloading 267, upToDate 263, ready 326, checkFailed 338, downloadFailed 378, available 415.
    private static func updateWidth(for step: UpdateFlowStep) -> CGFloat {
        switch step {
        case .checking, .downloading, .upToDate: 274
        case .ready: 332
        case .checkFailed: 344
        case .downloadFailed: 384
        case .available: 420
        }
    }

    private func messageWidth(for text: String) -> CGFloat {
        let measured = ceil((text as NSString).size(
            withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
        ).width)
        return min(max(Self.oneLinerWidth, Self.messageChromeWidth + measured), 460)
    }

    private func panelSize(for phase: AppPhase, pillSize: NSSize) -> NSSize {
        let fitted = NSSize(
            width: pillSize.width + glassMargin * 2,
            height: pillSize.height + glassMargin * 2
        )
        guard phase.pillShapeStyle == .capsule else { return fitted }
        return NSSize(
            width: max(Self.capsulePanelSize.width, fitted.width),
            height: max(Self.capsulePanelSize.height, fitted.height)
        )
    }

    /// Anchored `glassMargin` above the bottom edge so 52pt and 60pt pills share one baseline.
    private func glassFrame(pillSize: NSSize, panelSize: NSSize) -> NSRect {
        NSRect(
            x: ((panelSize.width - pillSize.width) / 2).rounded(),
            y: glassMargin,
            width: pillSize.width,
            height: pillSize.height
        )
    }

    private func applyLayout(for phase: AppPhase) {
        let desiredPillSize = pillSize(for: phase)
        let desiredPanelSize = panelSize(for: phase, pillSize: desiredPillSize)
        let desiredGlassFrame = glassFrame(pillSize: desiredPillSize, panelSize: desiredPanelSize)
        let desiredCornerRadius = CGFloat(phase.pillCornerRadius(height: Double(desiredPillSize.height)))

        let didResizePanel = desiredPanelSize != currentPanelSize
        let wasVisible = panel.isVisible

        // Recording republishes at 10 Hz for waveform/timer; skip redundant forced layout passes.
        if !didResizePanel,
           glassView.cornerRadius == desiredCornerRadius,
           glassView.frame == desiredGlassFrame {
            return
        }

        if didResizePanel {
            // Panel resizes only when crossing between capsule and message box (never animated).
            Self.log.notice("pill panel resize to=\(phase.logLabel, privacy: .public) panel=\(Int(self.currentPanelSize.width), privacy: .public)x\(Int(self.currentPanelSize.height), privacy: .public)->\(Int(desiredPanelSize.width), privacy: .public)x\(Int(desiredPanelSize.height), privacy: .public) glass=\(Int(self.glassView.frame.width), privacy: .public)x\(Int(self.glassView.frame.height), privacy: .public) radius=\(Int(self.glassView.cornerRadius), privacy: .public)->\(Int(desiredCornerRadius), privacy: .public)")
            let desiredPanelFrame = NSRect(
                x: panel.frame.midX - desiredPanelSize.width / 2,
                y: panel.frame.minY,
                width: desiredPanelSize.width,
                height: desiredPanelSize.height
            )
            applyingGeometryInstantly {
                if panel.isVisible {
                    panel.setFrame(desiredPanelFrame, display: true)
                } else {
                    panel.setContentSize(desiredPanelSize)
                }
                glassView.frame = desiredGlassFrame
            }
            currentPanelSize = desiredPanelSize
        } else {
            applyingGeometryInstantly { glassView.frame = desiredGlassFrame }
        }

        hoverRegion.frame = desiredGlassFrame

        // Platform: force layout and `cornerRadius` directly; layout alone can leave `NSGlassEffectView` with the message-box radius after shrinking to a capsule.
        applyingGeometryInstantly {
            panel.contentView?.layoutSubtreeIfNeeded()
            glassView.layoutSubtreeIfNeeded()
            glassView.cornerRadius = desiredCornerRadius
        }

        if didResizePanel {
            // `hosted` (SwiftUI content height) disagreeing with `glass` flags the layout-order bug.
            Self.log.notice(
                "pill settled to=\(phase.logLabel, privacy: .public) wasVisible=\(wasVisible, privacy: .public) asked=\(Int(desiredPanelSize.width), privacy: .public)x\(Int(desiredPanelSize.height), privacy: .public) final=\(Int(self.panel.frame.width), privacy: .public)x\(Int(self.panel.frame.height), privacy: .public) glass=\(Int(self.glassView.frame.width), privacy: .public)x\(Int(self.glassView.frame.height), privacy: .public) hosted=\(Int(self.glassView.contentView?.frame.height ?? -1), privacy: .public) radius=\(Int(self.glassView.cornerRadius), privacy: .public)"
            )
        }
    }

    /// Disables Core Animation layer actions so capsule/message-box crossings land instantaneously.
    private func applyingGeometryInstantly(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private func copiedResultSize(for text: String) -> NSSize {
        // Shared width with `dictationFailureSize` so switching boxes stays visually anchored.
        let width: CGFloat = 430
        let previewFont = NSFont.systemFont(ofSize: 14)
        let previewWidth = width - 36 // Matches copiedResult's horizontal padding.
        let lineHeight = ceil(previewFont.boundingRectForFont.height)
        let measuredPreviewHeight = ceil((text as NSString).boundingRect(
            with: NSSize(width: previewWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: previewFont],
            context: nil
        ).height)
        let previewHeight = min(max(lineHeight, measuredPreviewHeight), lineHeight * 4)

        // 4 rows, 3×10pt gaps, 14pt vertical insets, +4pt top padding on the transcript; kept independent of SwiftUI layout to avoid resize feedback.
        let chromeHeight: CGFloat = 120
        return NSSize(width: width, height: chromeHeight + previewHeight)
    }

    /// Measured: 394pt column fits worst real errors in 2 lines (~760pt); capped at 4 lines.
    private func dictationFailureSize(for message: String) -> NSSize {
        let width: CGFloat = 430
        let messageFont = NSFont.systemFont(ofSize: 11)
        let messageWidth = width - 36 // Matches dictationFailure's horizontal padding.
        let lineHeight = ceil(messageFont.boundingRectForFont.height)
        let measured = ceil((message as NSString).boundingRect(
            with: NSSize(width: messageWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: messageFont],
            context: nil
        ).height)

        // 2 rows, 1×10pt gap, 11pt vertical insets; no button row.
        let chromeHeight: CGFloat = 54
        return NSSize(width: width, height: chromeHeight + min(max(lineHeight, measured), lineHeight * 4))
    }

    private func show() {
        isPresented = true
        positionPanel()
        guard !panel.isVisible else {
            panel.alphaValue = 1
            return
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func hide(clearPhaseWhenFinished: Bool) {
        isPresented = false
        panel.orderOut(nil)
        panel.alphaValue = 1
        if clearPhaseWhenFinished { model.phase = .idle }
    }

    private var autoDismissalDisabledForUITesting: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-testing-persistent-pill")
#else
        false
#endif
    }

    /// Uses the pointer's display rather than the focused window's display.
    static func screenHoldingPointer() -> NSScreen? {
        let screens = NSScreen.screens
        return PillScreen.index(holding: NSEvent.mouseLocation, in: screens.map(\.frame)).map { screens[$0] }
    }

    private func positionPanel() {
        let screen = preferredScreen ?? Self.screenHoldingPointer() ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let x = frame.midX - panel.frame.width / 2
        let y = frame.minY + 18 - glassMargin
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

#if DEBUG
struct PillFit {
    let glass: NSSize
    let content: NSSize

    var overflows: Bool { content.width > glass.width || content.height > glass.height }
}

extension PillController {
    /// Measures the real `PillView` on the hovered model (capsules unclipped horizontally; boxes wrapping at glass width).
    /// Do not substitute a rebuilt row copy, which drifts from production layout.
    func measureFit(of phase: AppPhase, stoppedAtLimit: TimeInterval? = nil) -> PillFit {
        update(phase, stoppedAtLimit: stoppedAtLimit)
        model.isHovering = true
        let glass = glassView.frame.size
        let isCapsule = phase.pillShapeStyle == .capsule
        let twin = NSHostingController(
            rootView: PillView(model: model).fixedSize(horizontal: isCapsule, vertical: true)
        )
        return PillFit(glass: glass, content: twin.sizeThatFits(in: glass))
    }
}
#endif

private struct PillView: View {
    @ObservedObject var model: PillModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// Paints tint directly because `NSGlassEffectView.tintColor` fails over SwiftUI content.
    /// Light glass needs ~2× alpha vs dark (0.18 in toast stack over Scriber's own window); no API exposes backdrop luminance.
    private static let darkTintAlpha: CGFloat = 0.07
    private static let lightTintAlpha: CGFloat = 0.15
    /// Raising this for light backdrops overwhelms the rim on dark.
    private static let specularAlpha: CGFloat = 0.18

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { tintLayer.clipShape(pillShape(for: model.phase)) }
            .overlay { specularHighlight }
            // `frame(maxWidth:maxHeight:)` does not clip taller content during a shrink pass.
            .clipShape(pillShape(for: model.phase))
            // Keep shape for control/text hit-testing only; do not add a tap gesture on the pill surface.
            .contentShape(pillShape(for: model.phase))
    }

    private var tintAlpha: CGFloat {
        colorScheme == .dark ? Self.darkTintAlpha : Self.lightTintAlpha
    }

    @ViewBuilder private var tintLayer: some View {
        if let accent = model.phase.pillTone.accent {
            accent.opacity(tintAlpha)
        }
    }

    /// Neither `NSGlassEffectView` nor SwiftUI `Glass` exposes a top/bottom specular rim; 0.5pt inset keeps the stroke unclipped.
    private var specularHighlight: some View {
        pillShape(for: model.phase)
            .stroke(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(Self.specularAlpha), location: 0),
                        .init(color: .white.opacity(0), location: 0.35),
                        .init(color: .white.opacity(0), location: 0.65),
                        .init(color: .white.opacity(Self.specularAlpha), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            .padding(0.5)
            .allowsHitTesting(false)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .dictationCopied(let text, let message):
            copiedResult(text: text, message: message, symbol: "checkmark.circle.fill")
        case .dictationBlockedBySecureField(let text, let message):
            // Same heading as copied; title row has ~293pt vs caption's 394pt, so detail stays in the caption.
            copiedResult(text: text, message: message, symbol: "lock.fill")
        case .canceledTranscript:
            cancellationRecovery
        case .noInternetConnection:
            noInternetRecovery
        case .inputDisconnected:
            inputDisconnectionRecovery
        case .credentialsUnusable(.creditsExhausted):
            creditsRecovery
        case .dictationFailed(let message):
            dictationFailure(message: message)
        default:
            compactStatus
        }
    }

    /// No Retry/See History because nothing was saved; text is selectable for bug reports.
    private func dictationFailure(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(toneAccent)
                Text("Dictation failed")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 6)
                dismissControls
            }

            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    private var compactStatus: some View {
        HStack(spacing: 10) {
            // Busy states anchor from Cancel on the leading edge so status text stays fixed between recording and transcribing.
            if model.phase.isBusy {
                if model.phase.showsCancelControl(isHovering: model.isHovering) {
                    recordingControl(
                        systemImage: "xmark",
                        label: "Cancel dictation",
                        edge: .leading,
                        action: { model.onCancelRecording?() }
                    )
                }
                // Measured: "10:00" is 38.1pt (shorter times 29.8pt); fixed 40pt slot keeps the pill floor stable.
                statusText.frame(width: isRecording ? 40 : nil, alignment: .leading)
                if isRecording {
                    // No Spacer: the waveform absorbs leftover width so the pill stays fixed width.
                    symbol
                } else {
                    Spacer(minLength: 6)
                    symbol
                }
                if model.phase.showsConfirmRecordingControl {
                    recordingControl(
                        systemImage: "checkmark",
                        label: "Finish recording",
                        edge: .trailing,
                        action: { model.onConfirmRecording?() }
                    )
                }
            } else {
                symbol
                statusText
                Spacer(minLength: 6)
                actions
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        // Keyed on `isHovering` only (never `showsCancelControl` or `phase`) so phase changes never crossfade text/symbols.
        .animation(
            reduceMotion ? nil : .easeInOut(duration: pillResizeDuration),
            value: model.isHovering
        )
    }

    /// Negative 6pt outer padding aligns the 28pt button concentrically with the 26pt capsule radius (12pt edge inset vs row's 18pt).
    private func recordingControl(
        systemImage: String,
        label: String,
        edge: HorizontalEdge,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .padding(edge == .leading ? .leading : .trailing, -6)
        .transition(.scale(scale: 0.72).combined(with: .opacity))
    }

    private var statusText: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isCountingDown ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
                .background {
                    // Platform: `NSGlassEffectView` recolors orange by backdrop luminance (#FEFCA2 dark / #CF5D00 light; 1.0–2.0:1 contrast).
                    // Black on orange holds >=4.3:1 worst-case; negative padding keeps digits stationary.
                    if isCountingDown {
                        Capsule().fill(Color.orange).padding(.horizontal, -5).padding(.vertical, -2)
                    }
                }
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        // Prevent SwiftUI from crossfading timer ticks that land in a hover animation transaction (~1 in 3 hovers at 10 Hz).
        .contentTransition(.identity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilityDetail ?? "")
    }

    private var isRecording: Bool {
        if case .recording = model.phase { return true }
        return false
    }

    /// Recording shows only a timer visually, so VoiceOver gets an explicit title.
    private var accessibilityTitle: String {
        if case .recording = model.phase { return "Recording" }
        return title
    }

    /// Read on focus rather than announced on every tick.
    private var accessibilityDetail: String? {
        guard let timer = recordingTimer else { return subtitle }
        return timer.isCountdown ? "\(timer.formatted) left" : timer.formatted
    }

    private var recordingTimer: RecordingTimer? {
        guard case .recording(_, let elapsed, let untilLimit, _) = model.phase else { return nil }
        return RecordingLimit.timer(elapsed: elapsed, untilLimit: untilLimit)
    }

    /// Visual-only last-minute warning: audio cues would record into the open mic.
    private var isCountingDown: Bool {
        recordingTimer?.isCountdown == true
    }

    private var cancellationRecovery: some View {
        recoveryOffer(
            title: "Recover canceled dictation?",
            body: "Recover pastes it wherever your cursor is now.",
            actionTitle: "Recover",
            isActionEnabled: true,
            action: { model.onRecover?() }
        )
    }

    private var creditsRecovery: some View {
        recoveryOffer(
            title: CredentialReadiness.creditsExhausted.title,
            body: creditsRecoveryBody,
            actionTitle: "View Credits",
            isActionEnabled: true,
            symbol: "exclamationmark.triangle.fill",
            action: { model.onOpenUsageSettings?() }
        )
    }

    private var creditsRecoveryBody: String {
        let saved = "Your dictation is saved in History, ready to retry."
        guard let resets = CreditsReset.phrase(model.creditsResetAt) else {
            return "\(saved) Add credits or wait for your credits to reset."
        }
        return "\(saved) Add credits, or wait for your credits to reset \(resets)."
    }

    private var noInternetRecovery: some View {
        recoveryOffer(
            title: "No internet connection",
            body: "Your recording is saved. Retry once you are back online.",
            actionTitle: "Retry",
            isActionEnabled: model.hasNetworkRoute,
            action: { model.onRetry?() }
        )
    }

    private var inputDisconnectionRecovery: some View {
        recoveryOffer(
            title: "Microphone disconnected",
            body: "Everything recorded up to that point is saved. Recover pastes it wherever your cursor is now.",
            actionTitle: "Recover",
            isActionEnabled: true,
            symbol: "exclamationmark.triangle.fill",
            action: { model.onRecover?() }
        )
    }

    private func recoveryOffer(
        title: String,
        body: String,
        actionTitle: String,
        isActionEnabled: Bool,
        symbol: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        // Limit-stopped dictations lead with the limit; the offer title prefixes the body.
        let limitTitle = model.limitStop.map(limitStopTitle)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(toneAccent)
                }
                Text(limitTitle ?? title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                dismissControls
            }

            Text(limitTitle == nil ? body : "\(title). \(body)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Spacer()
                // Do not use `.borderedProminent`: macOS draws it identically to plain in a non-key panel.
                Button(actionTitle, action: action)
                    .disabled(!isActionEnabled)
                    .controlSize(.small)
                Button("See History") { model.onOpen?() }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    private func copiedResult(text: String, message: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(toneAccent)
                Text(model.limitStop.map(limitStopTitle) ?? "Copied to clipboard")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 6)
                dismissControls
            }

            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(.primary)
                // Extra gap separates transcript from title's caption; mirrored in `copiedResultSize`.
                .padding(.top, 4)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

            HStack {
                Spacer()
                Button("See History") { model.onOpen?() }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }

    @ViewBuilder private var countdown: some View {
        if let dismissalCountdown = model.dismissalCountdown {
            DismissalCountdownView(countdown: dismissalCountdown)
        }
    }

    @ViewBuilder private var symbol: some View {
        switch model.phase {
        case .recording(_, let elapsed, _, let level):
            AudioLevelWaveform(level: level, tick: elapsed, presentation: .pill)
        case .transcribing:
            ActivitySpinner().font(.system(size: 15))
        case .dictationCopied, .transcriptCopied:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(toneAccent)
        case .dictationBlockedBySecureField:
            Image(systemName: "lock.fill").foregroundStyle(toneAccent)
        case .noSpeechDetected, .retryFoundNoWords, .noAudioSignal, .inputVolumeZero:
            Image(systemName: "mic.slash.fill").foregroundStyle(toneAccent)
        case .permissionsRequired, .credentialsUnusable, .transcriptionFailed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(toneAccent)
        case .update(let step):
            updateSymbol(step)
        default:
            Image(systemName: "waveform")
        }
    }

    @ViewBuilder private func updateSymbol(_ step: UpdateFlowStep) -> some View {
        switch step {
        case .checking, .downloading:
            ActivitySpinner().font(.system(size: 15))
        case .available:
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(toneAccent)
        case .ready, .upToDate:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(toneAccent)
        case .checkFailed, .downloadFailed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(toneAccent)
        }
    }

    /// In-progress steps reveal Dismiss on hover while keeping layout space reserved.
    @ViewBuilder private func updateActions(_ step: UpdateFlowStep) -> some View {
        switch step {
        case .checking, .downloading:
            dismissButton
                .opacity(model.isHovering ? 1 : 0)
                .allowsHitTesting(model.isHovering)
        case .upToDate:
            dismissControls
        case .checkFailed, .downloadFailed:
            Button("Try Again") { model.onUpdateAction?(.tryAgain) }.controlSize(.small)
            dismissButton
        case .available(let version):
            Button("What's New") { model.onUpdateAction?(.whatsNew(version: version)) }.controlSize(.small)
            Button("Download") { model.onUpdateAction?(.download) }.controlSize(.small)
            dismissButton
        case .ready:
            Button("Relaunch Now") { model.onUpdateAction?(.relaunch) }.controlSize(.small)
            dismissButton
        }
    }

    private var toneAccent: Color { model.phase.pillTone.accent ?? .primary }

    private var title: String { model.limitStop.map(limitStopTitle) ?? phaseTitle }

    private var subtitle: String? {
        guard model.limitStop != nil else { return phaseSubtitle }
        // Measured: "Transcription failed: Connection timed out" needs 480pt vs the 460pt cap beside Retry/See History.
        if case .transcriptionFailed(let message) = model.phase { return "Failed: \(message)" }
        return phaseTitle
    }

    private var phaseTitle: String {
        switch model.phase {
        // Unreachable visually (`update` hides on `.idle`); kept for exhaustive switching.
        case .idle: "Ready"
        // Timer only ("Recording" adds 73pt); `accessibilityTitle` carries it for VoiceOver.
        case .recording(_, let elapsed, let untilLimit, _):
            RecordingLimit.timer(elapsed: elapsed, untilLimit: untilLimit).formatted
        case .transcribing(let attempt, let delay):
            if attempt == 1, delay == nil { "Transcribing…" }
            else { "Retrying \(min(attempt + (delay == nil ? 0 : 1), 3))/3…" }
        // Only `.transcriptCopied` (History retry receipt) hits this; `.dictationCopied` renders expanded.
        case .dictationCopied, .transcriptCopied: "Copied"
        case .dictationBlockedBySecureField: "Copied"
        case .canceledTranscript: "You can recover your canceled dictation"
        case .noInternetConnection: "No internet connection"
        // Unreachable visually (renders via recovery panel); kept for exhaustive switching.
        case .inputDisconnected: "Microphone disconnected"
        case .permissionsRequired: "Permissions required"
        case .credentialsUnusable(let readiness): readiness.title
        case .transcriptionFailed: "Transcription failed"
        // Unreachable visually (renders expanded); kept for exhaustive switching.
        case .dictationFailed: "Dictation failed"
        case .noSpeechDetected, .retryFoundNoWords: "No words detected"
        case .noAudioSignal: "No sound from the microphone"
        case .inputVolumeZero: InputVolumeCopy.zeroTitle
        case .message(let value): value
        case .update(let step): Self.updateTitle(step)
        }
    }

    private static func updateTitle(_ step: UpdateFlowStep) -> String {
        switch step {
        case .checking: "Checking for updates…"
        case .upToDate: "Scriber is up to date"
        case .checkFailed: "Could not reach GitHub"
        case .available(let version): "\(AppCoordinator.displayVersion(version)) is available"
        case .downloading(let version): "Downloading \(AppCoordinator.displayVersion(version))…"
        case .downloadFailed(let version): "Could not download \(AppCoordinator.displayVersion(version))"
        case .ready(let version): "\(AppCoordinator.displayVersion(version)) is ready"
        }
    }

    private var phaseSubtitle: String? {
        switch model.phase {
        case .canceledTranscript: "Recover pastes it wherever your cursor is now"
        case .dictationCopied(_, let message), .dictationBlockedBySecureField(_, let message),
             .transcriptionFailed(let message): message
        // Keep short: one line shared with countdown, Check Input, and dismiss.
        case .noAudioSignal: "Check the selected input and its volume"
        default: nil
        }
    }

    /// Order: offer action, countdown, then dismiss (grouped via `dismissControls`); no `.borderedProminent` in non-key panels.
    @ViewBuilder private var actions: some View {
        switch model.phase {
        case .permissionsRequired:
            Button("Review") { model.onOpenPermissionSettings?() }
                .controlSize(.small)
            dismissControls
        case .credentialsUnusable(let readiness):
            if readiness.resolvesInUsageSettings {
                Button("View Credits") { model.onOpenUsageSettings?() }
                    .controlSize(.small)
            } else {
                Button("Update Key") { model.onOpenAPIKeySettings?() }
                    .controlSize(.small)
            }
            // Other limit-stopped endings already offer See History or have no saved row.
            if model.limitStop != nil {
                Button("See History") { model.onOpen?() }.controlSize(.small)
            }
            dismissControls
        case .transcriptionFailed:
            Button("Retry") { model.onRetry?() }.controlSize(.small)
            Button("See History") { model.onOpen?() }.controlSize(.small)
            dismissControls
        // No dismiss button or recovery action: keeps width at 230pt instead of 270pt (26pt step from `.transcribing` vs 66pt); Escape/countdown exit.
        case .retryFoundNoWords:
            countdown
        case .noSpeechDetected, .noAudioSignal, .inputVolumeZero:
            Button("Check Input") { model.onOpenInputSettings?() }
                .controlSize(.small)
            dismissControls
        case .update(let step):
            updateActions(step)
        default:
            countdown
        }
    }

    private var dismissControls: some View {
        Group {
            countdown
            dismissButton
        }
    }

    private var dismissButton: some View {
        Button { model.onDismiss?() } label: { Image(systemName: "xmark") }
            .buttonStyle(.plain)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .accessibilityLabel("Dismiss")
    }
}

private func pillShape(for phase: AppPhase) -> AnyShape {
    switch phase.pillShapeStyle {
    case .capsule:
        AnyShape(Capsule())
    case .roundedRectangle:
        AnyShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

private struct DismissalCountdownView: View {
    let countdown: DismissalCountdown

    var body: some View {
        TimelineView(.animation) { context in
            let fraction = countdown.remainingFraction(at: context.date)
            ZStack {
                Circle()
                    .stroke(.secondary.opacity(0.25), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .opacity(countdown.isPaused ? 0.55 : 1)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

private extension RecordingTimer {
    // Known: renders 60 min as "60:00", unreachable while `RecordingLimit.maximumDuration` caps recordings.
    var formatted: String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

import AppKit
import SwiftUI

enum OnboardingLayout {
    /// Pinned width and initial height, sized between Settings (660×520) and main (900×640).
    static let windowWidth: CGFloat = 660
    static let windowHeight: CGFloat = 700
    /// Keeps the footer (the only step-advancing control) reachable on heavily scaled displays.
    static let minimumWindowHeight: CGFloat = 460
    static let pageMargin: CGFloat = 40
    static let contentWidth: CGFloat = windowWidth - pageMargin * 2
    static let footerHeight: CGFloat = 64
    static let cardCornerRadius: CGFloat = 12
}

enum OnboardingStep: Int, CaseIterable, Comparable {
    case welcome
    case apiKey
    case dataUse
    case permissions
    case shortcut
    case tryIt
    case done

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct OnboardingView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var runtime: AppRuntime

    @State private var step: OnboardingStep = .welcome
    @State private var isAdvancing = true

    // Lives here so step state survives navigating away and back.
    @State private var apiKey = ""
    @State private var keyFeedback: KeySaveFeedback?
    @State private var isCheckingAPIKey = false
    @State private var activeShortcutRecorderID: String?
    @State private var shortcutConfirmed = false
    @State private var microphoneSignalObserved = false
    @State private var microphoneTestSkipped = false
    @State private var showsDataUseGuide = false
    @State private var confirmSkipSetup = false
    @State private var guideHostHeight = OnboardingLayout.windowHeight
    @State private var tryItText = ""
    @State private var error: String?
    /// Deferred until setup ends (or toggled on Done); macOS is the source of truth afterward.
    @State private var launchAtLogin = true
    @State private var didApplyLaunchAtLogin = false
    @State private var didClampAfterValidation = false

    var body: some View {
        VStack(spacing: 0) {
            page
            Divider()
            footer
        }
        .frame(
            minWidth: OnboardingLayout.windowWidth,
            maxWidth: OnboardingLayout.windowWidth,
            minHeight: OnboardingLayout.minimumWindowHeight,
            idealHeight: OnboardingLayout.windowHeight,
            maxHeight: .infinity
        )
        .background(Color(nsColor: .windowBackgroundColor))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { guideHostHeight = $0 }
        .sheet(isPresented: $showsDataUseGuide) {
            DataUseGuideSheet(hostHeight: guideHostHeight) { showsDataUseGuide = false }
        }
        .confirmationDialog("Skip setup?", isPresented: $confirmSkipSetup) {
            Button("Skip Setup") {
                // Measured: calling `dismissWindow` synchronously while the dialog
                // dismisses is dropped (no `willClose`); yield one turn first.
                Task { @MainActor in
                    await Task.yield()
                    skipSetup()
                }
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Scriber cannot dictate until its key and permissions are set, and you can come back to setup any time from Settings ▸ General ▸ Redo Setup.")
        }
        .onAppear(perform: prepare)
        .onDisappear {
            runtime.coordinator.stopMicrophoneTest()
            // `stopMicrophoneTest()` does not remove Core Audio input-volume listeners.
            runtime.coordinator.endWatchingInputVolume()
            // Must clear on close or the global shortcut stays disabled in every app.
            runtime.coordinator.setSetupBeforeDictationStep(false)
            applyLaunchAtLoginOnce()
            endTryItDictation()
        }
        .onChange(of: runtime.coordinator.isCheckingStoredAPIKey) { _, checking in
            guard !checking, !didClampAfterValidation else { return }
            didClampAfterValidation = true
            clampToFirstUnmetStep()
        }
        .onChange(of: step) { _, _ in
            syncMicrophoneTest()
            syncSetupShortcutCapture()
        }
        .onChange(of: runtime.coordinator.microphoneGranted) { _, _ in syncMicrophoneTest() }
        .onChange(of: runtime.preferences.audioInputSelection) { _, _ in
            microphoneSignalObserved = false
            syncMicrophoneTest()
        }
        .onChange(of: apiKey) { _, newValue in
            if !newValue.isEmpty { keyFeedback = nil }
        }
    }

    // MARK: - Page

    private var page: some View {
        ZStack {
            currentStep
                .id(step)
                .transition(transition)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    @ViewBuilder private var currentStep: some View {
        switch step {
        case .welcome:
            WelcomeStep()
        case .apiKey:
            APIKeyStep(
                apiKey: $apiKey,
                keyFeedback: $keyFeedback,
                isChecking: $isCheckingAPIKey
            )
        case .dataUse:
            DataUseStep(showsGuide: $showsDataUseGuide)
        case .permissions:
            PermissionsStep(signalObserved: $microphoneSignalObserved) {
                // Only skips the mic test; Accessibility is still required by `canAdvance`.
                microphoneTestSkipped = true
                if canAdvance { goForward() }
            }
        case .shortcut:
            ShortcutStep(
                activeRecorderID: $activeShortcutRecorderID,
                isConfirmed: $shortcutConfirmed
            )
        case .tryIt:
            TryItStep(text: $tryItText)
        case .done:
            DoneStep(launchAtLogin: launchAtLoginChoice, error: error)
        }
    }

    private var transition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let entering: Edge = isAdvancing ? .trailing : .leading
        let leaving: Edge = isAdvancing ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: entering).combined(with: .opacity),
            removal: .move(edge: leaving).combined(with: .opacity)
        )
    }

    // MARK: - Footer

    private var footer: some View {
        ZStack {
            StepIndicator(step: step)
            HStack(spacing: 12) {
                if step == .welcome {
                    // Prevent initial focus ring from landing on this secondary link.
                    Button("Skip Setup") { confirmSkipSetup = true }
                        .buttonStyle(.link)
                        .focusEffectDisabled()
                        .accessibilityIdentifier("onboarding-skip")
                } else {
                    Button("Back", action: goBack)
                        .accessibilityIdentifier("onboarding-back")
                }
                Spacer(minLength: 0)
                Button(primaryTitle, action: goForward)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdvance)
                    .accessibilityIdentifier("onboarding-continue")
            }
        }
        .padding(.horizontal, 24)
        .frame(height: OnboardingLayout.footerHeight)
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get Started"
        case .tryIt: tryItText.isEmpty ? "Skip" : "Continue"
        case .done: "Done"
        default: "Continue"
        }
    }

    private var canAdvance: Bool {
        guard !AppLaunchConfiguration.unlocksOnboardingSteps else { return true }
        return switch step {
        case .apiKey:
            !isCheckingAPIKey
                && !runtime.coordinator.isCheckingStoredAPIKey
                && runtime.preferences.keyVerified(runtime.preferences.transcriptionProvider)
        case .permissions:
            runtime.coordinator.microphoneGranted
                && (microphoneSignalObserved || microphoneTestSkipped)
                && runtime.coordinator.accessibilityGranted
        case .shortcut:
            shortcutConfirmed
        default:
            true
        }
    }

    // MARK: - Navigation

    private func goForward() {
        guard let next = OnboardingStep(rawValue: step.rawValue + 1) else {
            finish()
            return
        }
        endTryItDictation()
        // Call `move` first: `servicesEnabled` derives from the stored step, so it
        // must update before `startDictationServices()`.
        move(to: next, advancing: true)
        if next == .tryIt { startDictationServices() }
    }

    private func goBack() {
        guard let previous = OnboardingStep(rawValue: step.rawValue - 1) else { return }
        endTryItDictation()
        move(to: previous, advancing: false)
    }

    /// Cancels an in-flight Try it dictation on every exit (Back, Continue, close);
    /// unlike other windows, leaving Try it leaves the target field and shortcut behind.
    private func endTryItDictation() {
        guard step == .tryIt else { return }
        runtime.coordinator.cancelDictationInProgress()
    }

    private func move(to next: OnboardingStep, advancing: Bool) {
        isAdvancing = advancing
        // Persisted on every move so a relaunch after granting mic resumes here.
        runtime.preferences.onboardingStep = next.rawValue
        guard !reduceMotion else {
            step = next
            return
        }
        withAnimation(.easeInOut(duration: 0.22)) { step = next }
    }

    // MARK: - Lifecycle

    /// Platform: SwiftUI retains a `Window` scene's `@State` across closes, so reset all flow state here.
    /// Never dismiss inside `onAppear`: self-dismissing causes SwiftUI to re-present in a main-thread loop.
    private func prepare() {
        apiKey = ""
        keyFeedback = nil
        isCheckingAPIKey = false
        activeShortcutRecorderID = nil
        shortcutConfirmed = false
        microphoneSignalObserved = false
        microphoneTestSkipped = false
        showsDataUseGuide = false
        tryItText = ""
        error = nil
        didApplyLaunchAtLogin = false
        didClampAfterValidation = false
        // Default on only for a first run; redos and already-dismissed setups reflect macOS state.
        let alreadyAnswered = runtime.coordinator.isRedoingSetup || runtime.preferences.onboardingDismissed
        launchAtLogin = LaunchAtLoginService.state.isOn || !alreadyAnswered
        runtime.coordinator.refreshPermissions(source: .onboarding)
        runtime.coordinator.validateStoredAPIKey()
        step = resumedStep
        syncMicrophoneTest()
        // Call explicitly: reopening on the same step does not fire `.onChange(of: step)`.
        syncSetupShortcutCapture()
    }

    /// Legacy: closes the async gap before `servicesEnabled` stops the tap (a live tap swallows
    /// chords from the shortcut step's local monitor) and cancels before `Escape` is suspended.
    private func syncSetupShortcutCapture() {
        let precedesDictationStep = step < .tryIt
        if precedesDictationStep { runtime.coordinator.cancelDictationInProgress() }
        runtime.coordinator.setSetupBeforeDictationStep(precedesDictationStep)
    }

    private var resumedStep: OnboardingStep {
        let stored = OnboardingStep(rawValue: runtime.preferences.onboardingStep) ?? .welcome
        return min(stored, firstUnmetStep ?? stored)
    }

    private var firstUnmetStep: OnboardingStep? {
        OnboardingStep.allCases.first { !isSatisfied($0) }
    }

    /// Re-clamps once after async Keychain validation finishes, in case a stored key
    /// was deleted after `prepare()` read cached preferences.
    private func clampToFirstUnmetStep() {
        guard let firstUnmet = firstUnmetStep, step > firstUnmet else { return }
        move(to: firstUnmet, advancing: false)
    }

    private func isSatisfied(_ candidate: OnboardingStep) -> Bool {
        switch candidate {
        case .apiKey:
            runtime.preferences.keyVerified(runtime.preferences.transcriptionProvider)
        case .permissions:
            runtime.coordinator.microphoneGranted && runtime.coordinator.accessibilityGranted
        default:
            true
        }
    }

    /// Keeps the mic open only on Permissions so the menu bar indicator stays off elsewhere.
    private func syncMicrophoneTest() {
        if step == .permissions, runtime.coordinator.microphoneGranted {
            runtime.coordinator.startMicrophoneTest()
        } else {
            runtime.coordinator.stopMicrophoneTest()
            // `stopMicrophoneTest()` does not remove Core Audio input-volume listeners.
            runtime.coordinator.endWatchingInputVolume()
        }
    }

    private func startDictationServices() {
        runtime.coordinator.startServices()
    }

    private var launchAtLoginChoice: Binding<Bool> {
        Binding(get: { launchAtLogin }, set: { applyLaunchAtLogin($0) })
    }

    /// Commits the default once on Done or window close if the user never toggled it.
    private func applyLaunchAtLoginOnce() {
        guard !didApplyLaunchAtLogin else { return }
        guard launchAtLogin != LaunchAtLoginService.state.isOn else {
            didApplyLaunchAtLogin = true
            return
        }
        applyLaunchAtLogin(launchAtLogin)
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        didApplyLaunchAtLogin = true
        launchAtLogin = enabled
        error = nil
        do {
            try runtime.coordinator.setLaunchAtLogin(enabled)
            // Platform: macOS refuses Background App Activity entries without throwing,
            // reporting the unchanged state back instead.
            if enabled, !runtime.coordinator.launchAtLoginState.isOn {
                // Snap back to match macOS state; the request itself remains registered.
                launchAtLogin = false
                error = runtime.coordinator.launchAtLoginState.recoveryAdvice
                    ?? "macOS would not add Scriber to your login items."
            }
        } catch {
            self.error = "Scriber could not be set to launch at login: \(error.localizedDescription)"
        }
    }

    private func skipSetup() {
        runtime.preferences.onboardingDismissed = true
        close()
    }

    private func finish() {
        // Only Done and Skip may dismiss onboarding; entering Try it must not.
        runtime.preferences.onboardingDismissed = true
        // Let a second Done press close past a launch-at-login refusal instead of trapping the user.
        let alreadyReported = didApplyLaunchAtLogin
        applyLaunchAtLoginOnce()
        guard error == nil || alreadyReported else { return }
        close()
    }

    private func close() {
        // Only finished/skipped exits reset progress; ⌘W stays resumable.
        runtime.preferences.onboardingStep = 0
        runtime.coordinator.stopMicrophoneTest()
        runtime.coordinator.endWatchingInputVolume()
        dismissWindow(id: "onboarding")
        Task { @MainActor in
            // Let the setup window finish closing before restoring the
            // already-created main window to its default Dictation destination.
            await Task.yield()
            runtime.coordinator.openMainWindow()
        }
    }
}

private struct StepIndicator: View {
    let step: OnboardingStep

    var body: some View {
        HStack(spacing: 7) {
            ForEach(OnboardingStep.allCases, id: \.rawValue) { candidate in
                Circle()
                    .fill(candidate == step ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.rawValue + 1) of \(OnboardingStep.allCases.count)")
    }
}

import AppKit
@preconcurrency import AVFoundation
import Combine
import Foundation
import SwiftData
import os
#if SWIFT_PACKAGE
import ScriberCore
#endif

extension Notification.Name {
    static let openScriberMainWindow = Notification.Name("openScriberMainWindow")
    static let openScriberOnboardingWindow = Notification.Name("openScriberOnboardingWindow")
    static let openScriberSettingsWindow = Notification.Name("openScriberSettingsWindow")
    static let showAppInDockDidChange = Notification.Name("showAppInDockDidChange")
}

enum MainWindowDestination: Hashable {
    case dictation
    case settings
    case apiKey
    case usage
    case microphone
    /// Settings, on the Permissions tab. Distinct from `.settings`, which names no
    /// tab and leaves the one already showing alone: a route that exists to fix
    /// something lands on the tab that owns it, an ordinary opening does not.
    case permissions
}

struct MainWindowRequest: Equatable {
    let id = UUID()
    let destination: MainWindowDestination
}

/// Whether a Settings shortcut recorder currently owns the keyboard. Shared
/// rather than held on the coordinator because the reader is `AppDelegate`, which
/// SwiftUI creates on its own and hands no runtime.
@MainActor
enum ShortcutConfigurationCapture {
    static var isActive = false
}

@MainActor
final class AppCoordinator: ObservableObject {
    /// Fallback cadence for permission state macOS does not announce. Runs for the
    /// whole life of a menu-bar app, so keep it slow: the Accessibility hint and
    /// the activation refresh cover the cases a user can actually notice.
    private static let permissionPollInterval: TimeInterval = 5

    /// Records only permission booleans, state names, and which refresh path
    /// observed them. No user content passes through here.
    /// Timing for the handoff between the pill going and the outcome being known.
    /// Same category as `PasteService`'s lines so one capture shows the whole
    /// delivery.
    private static let deliveryLog = Logger(
        subsystem: "com.gafiegarcia.scriber",
        category: "paste-target"
    )

    private static let dictationLog = Logger(
        subsystem: "com.gafiegarcia.scriber",
        category: "dictation"
    )

    private static let permissionLog = Logger(
        subsystem: "com.gafiegarcia.scriber",
        category: "permissions"
    )

    /// Which caller drove a permission refresh, so a logged change names the path
    /// that caught it — a grant the poll never observed and an ordinary grant look
    /// identical otherwise.
    enum PermissionRefreshSource: String {
        case launch
        case startServices
        case activation
        case trustNotification
        case poll
        case startRecording
        case settings
        case onboarding
    }

    @Published private(set) var phase: AppPhase = .idle
    /// The check or update the user started from a menu, handed over from
    /// `SoftwareUpdater.flow`. Held here because a press has to read it: a
    /// dictation cannot start while it is working.
    @Published private(set) var updateStep: UpdateFlowStep?
    /// Whether the pill is on screen. `phase` keeps a notice's value after the
    /// notice dismisses itself, so it cannot answer this alone.
    @Published private(set) var isPillPresented = false
    /// What the update pill's buttons ask for.
    var onUpdatePillAction: ((UpdatePillAction) -> Void)?
    /// The update pill went away while its step only waited on the user —
    /// dismissed, timed out, or replaced by a dictation — which ends the flow.
    var onUpdatePillRetired: (() -> Void)?
    @Published private(set) var accessibilityAccess: AccessibilityAccessState = AccessibilityTrust.current
    var accessibilityGranted: Bool { accessibilityAccess.isFull }
    @Published private(set) var microphoneGranted = AudioRecorder.microphoneAuthorized
    @Published private(set) var microphonePermissionState = AudioRecorder.microphonePermissionState
    @Published private(set) var launchAtLoginState = LaunchAtLoginService.state
    @Published private(set) var audioInputDevices = AudioRecorder.availableInputDevices()
    /// Not `@Published` on this object: it changes ten times a second, and
    /// publishing it here re-renders everything that observes the coordinator.
    let microphoneLevel = AudioLevelSource()
    /// Flips once when the input is first heard, so a step can gate on it without
    /// watching the level itself.
    @Published private(set) var microphoneSignalDetected = false
    @Published private(set) var microphoneTestError: String?
    @Published private(set) var isMicrophoneTestRunning = false
    @Published private(set) var shortcutMonitorAvailable = false
    @Published private(set) var retryingRecordID: UUID?
    @Published private(set) var subscriptionUsageUnavailable = false
    @Published private(set) var isRefreshingSubscriptionUsage = false
    @Published private(set) var subscriptionUsageError: String?
    @Published private(set) var mainWindowRequest: MainWindowRequest?
    private var settingsWindowOpener: (@MainActor () -> Void)?
    @Published private(set) var otherAudioMuteStatus: OtherAudioMuteStatus?
    private var pendingUnmute: Task<Void, Never>?
    /// A did-not-land cue that arrived while other audio was still muted, owed
    /// once the mute lifts.
    private var alertAwaitingUnmute = false

    let preferences: Preferences
    let modelContext: ModelContext

    private let servicesAllowed: Bool
    private let persistenceAvailable: Bool
    private let permissionReadinessOverride: PermissionReadiness?
    private func keychain(_ provider: TranscriptionProvider) -> KeychainStore {
        KeychainStore(provider: provider)
    }
    private let recorder = AudioRecorder()
    /// What the user has asked for, which a session still opening cannot answer
    /// yet. Every gesture that starts, stops or cancels a dictation goes through
    /// it, so none of them has to read a `phase` that has not caught up.
    private var gate = RecordingStartGate()
    private let scribe = ScribeClient()
    private let paste = PasteService()
    /// Measurement only; delete with the delivery roadmap item.
    private let stalls = MainThreadStallMonitor()
    private let login = LaunchAtLoginService()
    private let pill = PillController()
    private let reachability = NetworkReachability()
    private var reachabilityObserver: AnyCancellable?
    private let shortcuts: GlobalShortcutService
    private let feedbackSounds: DictationFeedbackSoundPlaying
    private let otherAudioMuting: OtherAudioMuting
    private let historyMaintenance: DictationHistoryMaintenance
    private var meterTask: Task<Void, Never>?
    private var microphoneTestTask: Task<Void, Never>?
    /// A zero volume read before the microphone finished opening, held until
    /// there is a recording to refuse. The read runs beside the session opening,
    /// so it can answer first.
    private var pendingInputVolumeReading: InputVolumeReading?
    /// Set only between asking the gate to cancel and `cancelRecording` running,
    /// so that one cancellation reports the volume rather than reading as the
    /// user's own.
    private var refusesForZeroInputVolume = false
    /// The limit the current dictation ran into, from the moment `startMeter`
    /// stops it until its ending reaches the pill. Its transcript is copied
    /// rather than pasted, and its ending sounds no cue of its own — the stop
    /// already did. Cleared by a cancellation, which ends it as any other.
    private var stoppedAtLimit: TimeInterval?

    /// The caption a limit-stopped dictation's transcript arrives with.
    static let copiedInsteadOfPastingMessage = "Copied to clipboard instead of pasting"

    /// Where `startMeter` stops a recording. A Debug build takes
    /// `--debug-recording-limit <seconds>` so a limit stop can be reached by hand;
    /// a `--ui-testing` launch cannot dictate, so this is its own flag.
    private static let recordingLimit: TimeInterval = {
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--debug-recording-limit"),
           index + 1 < arguments.endIndex,
           let seconds = TimeInterval(arguments[index + 1]), seconds > 0 {
            return seconds
        }
#endif
        return RecordingLimit.maximumDuration
    }()

    private var currentRecord: DictationRecord?
    private var currentRecording: CompletedRecording?

    /// A dictation canceled after its request had gone out. The request is left
    /// to finish because it is billed either way, but it must not speak: it
    /// writes its result here and touches nothing else, because by the time it
    /// lands the user may already be part-way through the next dictation and
    /// anything it said would land on that instead.
    ///
    /// In memory only. Nothing about this outlives the pill it belongs to, so a
    /// history row left behind by one retries like any other.
    private struct CanceledTranscription {
        /// The run this canceled, never the record. The same recording can be
        /// transcribed again from History, and an earlier cancellation of it must
        /// not silence that new attempt — which is what left a pill saying
        /// Transcribing… with nothing behind it.
        let run: Int
        let recordID: UUID
        /// What the pill was showing when Escape arrived, so Recover can put the
        /// run back where it was instead of inventing a first attempt for one that
        /// is on its third.
        let interruptedPhase: AppPhase
        var outcome: CanceledTranscriptionOutcome = .stillRunning
    }

    /// The offer on screen. Belongs to the pill and dies with it.
    private var canceledTranscription: CanceledTranscription?

    /// The runs that must stay quiet. Each belongs to a run and is dropped only
    /// when that run ends.
    ///
    /// Kept apart from the offer above on purpose: dismissing the pill — by
    /// Escape, by See History, or by its own timeout — retires the offer and must
    /// not revive a request still working through its retries. A set rather than
    /// one value for the same reason, since a canceled run outlives the pill by
    /// the length of its backoff and the user can start another dictation inside
    /// that window. Holding one value let the new run's start clear the old run's
    /// silence, which is how retries came to queue up behind each other.
    private var silencedRuns: Set<Int> = []

    private func silence(run: Int) {
        silencedRuns.insert(run)
    }

    /// Counts runs of `transcribeCurrentRecord`, so each has an identity a parked
    /// cancellation can name.
    private var transcriptionRun = 0

    /// The run actually in flight. `nil` means nothing is running, whatever the
    /// pill still says — a stale phase must not be mistaken for a live request.
    private var liveTranscriptionRun: Int?

    /// What the run in flight was going to do with its transcript. Canceling one
    /// bound for the clipboard has nothing to offer to recover, so it says nothing.
    private var liveTranscriptionDelivery: RetryDelivery?

    private func isSilenced(run: Int) -> Bool {
        silencedRuns.contains(run)
    }
    private var checkedStoredAPIKeyThisLaunch = false
    /// The providers whose stored key is being checked right now. Each provider's
    /// check, task and revision are its own, so saving one key cannot strand or
    /// drop the check of the other.
    @Published private(set) var checkingStoredAPIKeys: Set<TranscriptionProvider> = []
    private var storedAPIKeyValidationTasks: [TranscriptionProvider: Task<Void, Never>] = [:]
    private var credentialRevisions: [TranscriptionProvider: CredentialRevision] = [:]

    func isCheckingStoredAPIKey(for provider: TranscriptionProvider) -> Bool {
        checkingStoredAPIKeys.contains(provider)
    }

    private func credentialRevision(_ provider: TranscriptionProvider) -> UInt {
        credentialRevisions[provider, default: CredentialRevision()].current
    }

    private func credentialRevisionMatches(_ provider: TranscriptionProvider, _ revision: UInt) -> Bool {
        credentialRevisions[provider, default: CredentialRevision()].matches(revision)
    }

    private func advanceCredentialRevision(_ provider: TranscriptionProvider) {
        credentialRevisions[provider, default: CredentialRevision()].advance()
    }

    private func setCheckingStoredAPIKey(_ checking: Bool, for provider: TranscriptionProvider) {
        if checking { checkingStoredAPIKeys.insert(provider) } else { checkingStoredAPIKeys.remove(provider) }
    }
    /// Whether setup is being walked a second time. `onboardingDismissed` cannot
    /// answer it — Redo Setup clears that — and the two differ in what a step
    /// offers: a first run recommends, a redo shows what is already there.
    private(set) var isRedoingSetup = false
    private var permissionRecoveryPresentationPending = false
    private var permissionRecoveryLaunchGate = PermissionRecoveryLaunchGate()
    private var credentialRecoveryPresentationPending = false
    private var lastObservedCredentialReadiness: CredentialReadiness = .ready
    private var cancellables = Set<AnyCancellable>()

    init(
        preferences: Preferences,
        modelContext: ModelContext,
        persistenceAvailable: Bool = true,
        permissionReadinessOverride: PermissionReadiness? = nil,
        servicesAllowed: Bool = true,
        feedbackSounds: DictationFeedbackSoundPlaying = DictationFeedbackSoundPlayer(),
        otherAudioMuting: OtherAudioMuting = OtherAudioMuteService()
    ) {
        self.preferences = preferences
        self.modelContext = modelContext
        self.persistenceAvailable = persistenceAvailable
        self.permissionReadinessOverride = permissionReadinessOverride
        self.servicesAllowed = servicesAllowed
        self.feedbackSounds = feedbackSounds
        self.otherAudioMuting = otherAudioMuting
        historyMaintenance = DictationHistoryMaintenance(
            modelContext: modelContext,
            servicesAllowed: servicesAllowed
        )
        shortcuts = GlobalShortcutService(dictation: preferences.dictationShortcut)

        stalls.start()

        shortcuts.onAction = { [weak self] action in self?.handle(action) }
        // A query, not the dismissal: the tap asks this while the key is passing,
        // and the dismissal itself arrives as an ordinary `.cancel` action.
        shortcuts.pillConsumesEscape = { [weak self] in
            guard let self else { return false }
            return phase.pillDismissalAction(isPresented: pill.isPresented) != .passThrough
        }
        shortcuts.onNonModifierKeyDown = { [weak self] in self?.cancelHeldRecordingForTypingIfNeeded() }
        shortcuts.onAvailabilityChanged = { [weak self] value in
            guard let self else { return }
            // What the monitor actually reports, as opposed to the start and stop
            // requests logged in `refreshPermissions`. The service reports on every
            // tap re-arm, not only when the answer changes, so compare before logging.
            if shortcutMonitorAvailable != value {
                Self.permissionLog.notice("shortcutMonitor: available=\(value, privacy: .public)")
            }
            shortcutMonitorAvailable = value
        }
        pill.model.onOpen = { [weak self] in self?.openMainWindow() }
        pill.model.onOpenAPIKeySettings = { [weak self] in self?.openAPIKeySettings() }
        pill.model.onOpenUsageSettings = { [weak self] in self?.openUsageSettings() }
        pill.model.onOpenPermissionSettings = { [weak self] in self?.openPermissionSettings() }
        pill.model.onOpenInputSettings = { [weak self] in self?.openMicrophoneInputSettings() }
        pill.model.onRetry = { [weak self] in self?.retryCurrentFailure() }
        pill.model.onRecover = { [weak self] in self?.recoverCanceledDictation() }
        // Live, so the offline pill's Retry lights up the moment a route returns
        // rather than only when the pill is next drawn.
        pill.model.hasNetworkRoute = reachability.hasNetworkRoute
        reachabilityObserver = reachability.$hasNetworkRoute.sink { [weak self] hasRoute in
            self?.pill.model.hasNetworkRoute = hasRoute
        }
        pill.model.onCancelRecording = { [weak self] in self?.handleHandsFreePillAction(.cancel) }
        pill.model.onConfirmRecording = { [weak self] in self?.handleHandsFreePillAction(.confirm) }
        pill.model.onDismiss = { [weak self] in _ = self?.dismissVisiblePill() }
        pill.model.onUpdateAction = { [weak self] action in self?.onUpdatePillAction?(action) }
        pill.onPresentationChanged = { [weak self] presented in self?.pillPresentationChanged(presented) }
        recorder.onEndedByDevice { [weak self] completed, deviceName in
            self?.endDictationLosingItsInput(completed, deviceName: deviceName)
        }

        preferences.$dictationShortcut
            .sink { [weak self] chord in self?.shortcuts.update(dictation: chord) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            .compactMap { $0.object as? NSWindow }
            .filter { $0.title == AppWindowIdentity.onboardingTitle }
            .sink { [weak self] _ in self?.setSetupBeforeDictationStep(false) }
            .store(in: &cancellables)

        // What makes `servicesEnabled` take effect. It is derived from these two,
        // so the tap has to answer to both: arriving at setup's dictation step
        // starts it, walking back off that step stops it again, and a restart
        // returns the step to zero and does the same. Recomputed here rather than
        // read back, for the `willSet` reason `reconcileShortcutMonitor` gives.
        Publishers.CombineLatest(preferences.$onboardingDismissed, preferences.$onboardingStep)
            .map { dismissed, step in dismissed || step >= OnboardingStep.tryIt.rawValue }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] servicesEnabled in
                // Logged unconditionally, unlike the monitor's own start and stop
                // lines: those say nothing when the tap was already in the state
                // asked for, which is every run where it never started at all. This
                // is the only place the derived flag can be watched changing.
                Self.permissionLog.notice(
                    "servicesEnabled: \(servicesEnabled, privacy: .public)"
                )
                self?.reconcileShortcutMonitor(servicesEnabled: servicesEnabled, source: .onboarding)
            }
            .store(in: &cancellables)

        preferences.$muteOtherAudioWhileDictating
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled, case .recording = self.phase {
                    self.beginOtherAudioMuting()
                } else if !enabled {
                    // Turning it off is an instruction about right now, not the
                    // end of a dictation, so it does not wait out the delay.
                    self.restoreOtherAudio()
                }
            }
            .store(in: &cancellables)

        preferences.$playDictationFeedbackSounds
            .dropFirst()
            .sink { [weak self] enabled in
                if !enabled { self?.feedbackSounds.stop() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            // Never the delayed path: nothing schedules on an app that is going
            // away, and the tap outliving it leaves the Mac silent.
            .sink { [weak self] _ in self?.restoreOtherAudioBeforeTerminating() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.refreshPermissions(
                        presentRecoveryWhenMissing: false,
                        refreshAudioInputs: true,
                        source: .activation
                    )
                }
            }
            .store(in: &cancellables)

        if servicesAllowed {
            // Neither Accessibility trust nor microphone authorization publishes a
            // documented change notification, and revoked Accessibility cannot be
            // detected from a keypress because Scriber stops seeing the keypress.
            // The private `com.apple.accessibility.api` distributed notification is
            // used as a hint only: it is undocumented and its new value is not
            // readable at post time, so correctness rests on the fallback poll and
            // the activation refresh below.
            DistributedNotificationCenter.default()
                .publisher(for: Notification.Name("com.apple.accessibility.api"))
                .sink { [weak self] _ in
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        self?.refreshPermissions(
                            presentRecoveryWhenMissing: false,
                            refreshAudioInputs: false,
                            source: .trustNotification
                        )
                    }
                }
                .store(in: &cancellables)

            // Platform: `com.apple.screenIsLocked` and `com.apple.screenIsUnlocked`
            // are undocumented, and are the only signal that the lock screen is up;
            // `NSWorkspace`'s session notifications cover fast user switching only.
            DistributedNotificationCenter.default()
                .publisher(for: Notification.Name("com.apple.screenIsLocked"))
                .sink { [weak self] _ in
                    Task { @MainActor in self?.setScreenLocked(true) }
                }
                .store(in: &cancellables)
            DistributedNotificationCenter.default()
                .publisher(for: Notification.Name("com.apple.screenIsUnlocked"))
                .sink { [weak self] _ in
                    Task { @MainActor in self?.setScreenLocked(false) }
                }
                .store(in: &cancellables)

            Timer.publish(every: Self.permissionPollInterval, on: .main, in: .common)
                .autoconnect()
                .sink { [weak self] _ in
                    Task { @MainActor in
                        // Not the login item. `SMAppService` asks another daemon
                        // and cost 21-30 ms of main thread on every one of these,
                        // which was the whole of this poll and the only thing
                        // Scriber did to the main thread while idle — a stall of
                        // that size, every five seconds, for as long as the app
                        // is running. The three real permission readings are 0 ms
                        // together. Settings and activation both refresh the
                        // login item, so a change made in System Settings is
                        // still picked up on the way back to Scriber.
                        self?.refreshPermissions(
                            presentRecoveryWhenMissing: false,
                            refreshAudioInputs: false,
                            refreshLaunchAtLogin: false,
                            source: .poll
                        )
                    }
                }
                .store(in: &cancellables)
        }

        Publishers.Merge(
            NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification),
            NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)
        )
        .sink { [weak self] _ in
            Task { @MainActor in self?.refreshAudioInputDevices() }
        }
        .store(in: &cancellables)

        preferences.$retainedAudioRetention
            .dropFirst()
            .sink { [weak self] retention in
                // The publisher's value, never `preferences.retainedAudioRetention`:
                // `@Published` emits before the property is written, so reading it
                // here sweeps to the setting the user just moved away from.
                self?.discardExpiredDictations(keptFor: retention)
            }
            .store(in: &cancellables)

        if persistenceAvailable, servicesAllowed {
            // Launch is the whole retention policy for a held recording: an undo
            // stack does not survive one, so everything in the hold is already
            // beyond the ⌘Z that was its only reader.
            AudioRecorder.purgeDeletedAudio()
            historyMaintenance.recoverPersistedAndOrphanedRecords()
            discardExpiredDictations()
        }
        lastObservedCredentialReadiness = credentialReadiness
        refreshPermissions(source: .launch)
    }

    var statusText: String {
        if !preferences.onboardingDismissed { return "Setup required" }
        if !persistenceAvailable { return "Dictation history unavailable" }
        if !permissionReadiness.isReady { return "Permissions required" }
        return switch phase {
        case .idle: shortcutMonitorAvailable ? "Ready" : "Shortcut access needed"
        case .recording: "Recording"
        case .transcribing: "Transcribing"
        case .canceledTranscript: "Canceled"
        case .noInternetConnection: "No internet connection"
        case .inputDisconnected: "Microphone disconnected"
        case .dictationCopied, .transcriptCopied: "Copied"
        case .dictationBlockedBySecureField: "Copied"
        case .permissionsRequired: "Permissions required"
        case .credentialsUnusable(let readiness): readiness.title
        case .transcriptionFailed: "Transcription failed"
        case .dictationFailed: "Dictation failed"
        case .noSpeechDetected, .retryFoundNoWords: "No words detected"
        case .noAudioSignal: "No microphone signal"
        case .inputVolumeZero: InputVolumeCopy.zeroTitle
        case .message(let value): value
        case .update: shortcutMonitorAvailable ? "Ready" : "Shortcut access needed"
        }
    }

    var permissionReadiness: PermissionReadiness {
        PermissionReadiness(
            microphoneGranted: microphoneGranted,
            accessibilityAccess: accessibilityAccess
        )
    }

    /// About the provider dictation uses. A problem with the other provider's key
    /// stops nothing, so it is reported where that key is entered and nowhere
    /// else.
    var credentialReadiness: CredentialReadiness {
        let provider = preferences.transcriptionProvider
        return CredentialReadiness(
            provider: provider,
            apiKeyConfigured: preferences.keyConfigured(provider),
            apiKeyValidity: preferences.keyValidity(provider),
            apiCreditsExhausted: creditsWarningApplies
        )
    }

    /// The stored exhaustion, less any reset that has already happened, and only
    /// while dictation goes to ElevenLabs — the one provider with credits. Every
    /// reader of the credential state goes through this rather than the raw
    /// preference, so a warning cannot outlive the window it describes.
    private var creditsWarningApplies: Bool {
        preferences.transcriptionProvider.reportsCredits
            && CreditsReset.warns(
                exhausted: preferences.apiCreditsExhausted,
                resetAt: preferences.subscriptionUsage?.resetAt
            )
    }

    /// Whether the check for the key dictation uses is still running.
    var isCheckingStoredAPIKey: Bool {
        isCheckingStoredAPIKey(for: preferences.transcriptionProvider)
    }

    /// Switches the provider dictation uses, and settles what that changes: the
    /// credential warning now describes another key.
    func selectTranscriptionProvider(_ provider: TranscriptionProvider) {
        guard preferences.transcriptionProvider != provider else { return }
        preferences.transcriptionProvider = provider
        refreshCredentialRecovery(force: false)
    }

    /// When the account's credits next reset, for the surfaces that say so.
    var creditsResetAt: Date? { preferences.subscriptionUsage?.resetAt }

    func startServices() {
        // Every route here has left the steps a redo would present differently
        // behind it — the main window appearing, or setup reaching the step that
        // demonstrates the shortcut, which is past every step that asks anything.
        // So the redo marker has nothing left to distinguish.
        isRedoingSetup = false
        let presentInitialRecovery = permissionRecoveryLaunchGate.consume(
            onboardingDismissed: preferences.onboardingDismissed
        )
        refreshPermissions(
            presentRecoveryWhenMissing: presentInitialRecovery,
            refreshAudioInputs: true,
            source: .startServices
        )
        guard shortcutMonitoringAllowed else {
            shortcuts.stop()
            shortcutMonitorAvailable = false
            return
        }
        guard preferences.servicesEnabled, accessibilityGranted else {
            shortcuts.stop()
            shortcutMonitorAvailable = false
            return
        }
        if servicesAllowed { validateStoredAPIKeyOnce() }
        shortcuts.start()
    }

    func refreshPermissions(source: PermissionRefreshSource) {
        refreshPermissions(
            presentRecoveryWhenMissing: false,
            refreshAudioInputs: true,
            source: source
        )
    }

    private func refreshPermissions(
        presentRecoveryWhenMissing: Bool,
        refreshAudioInputs: Bool,
        refreshLaunchAtLogin: Bool = true,
        source: PermissionRefreshSource
    ) {
        let previousReadiness = permissionReadiness
        if let permissionReadinessOverride {
            if !permissionReadinessOverride.missingPermissions.contains(.accessibility) {
                accessibilityAccess = .full
            } else {
                accessibilityAccess = permissionReadinessOverride.accessibilityPartial ? .partial : .denied
            }
            microphoneGranted = !permissionReadinessOverride.missingPermissions.contains(.microphone)
            microphonePermissionState = microphoneGranted ? .allowed : .denied
        } else {
            // Assign only on change: the poll runs on `.common` during menu tracking, and a no-op
            // `@Published` write makes SwiftUI reinstall the main menu, dropping AppKit Window items.
            let access = AccessibilityTrust.current
            if accessibilityAccess != access {
                accessibilityAccess = access
                Self.permissionLog.notice(
                    "accessibility: state=\(access.rawValue, privacy: .public) source=\(source.rawValue, privacy: .public)"
                )
            }
            let authorized = AudioRecorder.microphoneAuthorized
            if microphoneGranted != authorized {
                microphoneGranted = authorized
                Self.permissionLog.notice(
                    "microphone: granted=\(authorized, privacy: .public) source=\(source.rawValue, privacy: .public)"
                )
            }
            let state = AudioRecorder.microphonePermissionState
            if microphonePermissionState != state {
                microphonePermissionState = state
                Self.permissionLog.notice(
                    "microphoneState: value=\(state.rawValue, privacy: .public) source=\(source.rawValue, privacy: .public)"
                )
            }
        }
        // Outside the override branch: this is not a permission, so a test run
        // that synthesizes missing permissions still reads the real login item.
        // Same assign-only-on-change rule as above.
        //
        // `SMAppService` asks another daemon and costs 21-48 ms every time, against
        // 0 ms for all three real permission readings above it. It was the whole of
        // what a dictation's press used to wait through, and later the whole of what
        // the five-second poll cost — twice now it has been the most expensive thing
        // on a path nobody thought was doing any work.
        //
        // Only ask where the answer is about to be shown or acted on: launch,
        // activation, Settings, onboarding. A caller on a hot path, or one that
        // just wants fresh permissions, passes `false`. Do not make this
        // unconditional again without measuring what calls it.
        if refreshLaunchAtLogin {
            let launchState = LaunchAtLoginService.state
            if launchAtLoginState != launchState {
                launchAtLoginState = launchState
                Self.permissionLog.notice(
                    "launchAtLogin: state=\(launchState.rawValue, privacy: .public) source=\(source.rawValue, privacy: .public)"
                )
            }
        }
        if refreshAudioInputs { refreshAudioInputDevices() }

        reconcileShortcutMonitor(servicesEnabled: preferences.servicesEnabled, source: source)

        let currentReadiness = permissionReadiness
        if currentReadiness.isReady {
            permissionRecoveryPresentationPending = false
            if case .permissionsRequired = phase { returnToIdle() }
        } else if PermissionRecoveryPolicy.shouldPresent(
            previous: previousReadiness,
            current: currentReadiness,
            onboardingDismissed: preferences.onboardingDismissed,
            force: presentRecoveryWhenMissing
        ) {
            permissionRecoveryPresentationPending = true
        }
        presentPendingPermissionRecoveryIfPossible()
    }

    private var shortcutMonitoringAllowed: Bool {
#if DEBUG
        servicesAllowed || ProcessInfo.processInfo.arguments.contains("--ui-testing-global-shortcuts")
#else
        servicesAllowed
#endif
    }

    /// Backs the Microphone row's single Allow button. macOS raises its own prompt only
    /// while the choice is undetermined, and that prompt is the one place the permission
    /// can be granted without a trip to System Settings. A refusal there is a decision:
    /// it does not chain into System Settings, it just leaves the button for next time.
    func allowMicrophone() async {
        guard microphonePermissionState == .notDetermined else {
            openMicrophoneSettings()
            return
        }
        microphoneGranted = await AudioRecorder.requestMicrophoneAccess()
        microphonePermissionState = AudioRecorder.microphonePermissionState
        refreshAudioInputDevices()
    }

    func allowAccessibility() {
        if accessibilityAccess == .partial {
            openAccessibilitySettings()
            return
        }
        let trusted = AccessibilityTrust.requestAccess()
        Self.dictationLog.notice("accessibility prompt requested trusted=\(trusted, privacy: .public)")
        // On macOS 27.3+, AXIsProcessTrustedWithOptions registers Scriber under
        // "+ → Recently Requested" silently without opening System Settings.
        if !trusted, ScriberPermission.usesProtectionOverrideFlow {
            openAccessibilitySettings()
        }
    }

    /// Opens System Settings and brings it to the front. `NSWorkspace.open(_:)`
    /// alone leaves it behind the Scriber window that sent the user there, so the
    /// Allow button reads as broken. `activates` is what orders it front; hiding
    /// Scriber is not enough, because an already-open pane never redraws forward.
    private static func openInSystemSettings(_ url: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(url, configuration: configuration)
    }

    func openMicrophoneSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        Self.openInSystemSettings(url)
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        Self.openInSystemSettings(url)
    }

    /// The Login Items list, the only place a switched-off entry can be turned
    /// back on.
    func openLoginItemsSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else { return }
        Self.openInSystemSettings(url)
    }

    /// The macOS Sound settings, where the input volume lives. Scriber's own
    /// input picker cannot show or change that volume, so a level meter reading
    /// flat has to point somewhere the user can act.
    func openSystemSoundSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") else { return }
        Self.openInSystemSettings(url)
    }

    /// The `Privacy_ScreenCapture` anchor is what lands on Screen & System Audio
    /// Recording; without it the pane opens at the top of Privacy & Security,
    /// several screens of scrolling from the row this is sent from.
    func openSystemAudioPrivacySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"
        ) else { return }
        Self.openInSystemSettings(url)
    }

    /// The input volume of the selected device, live, while a view that shows it
    /// is on screen. `.unknown` at every other time, which is honest: nothing is
    /// watching, so nothing is known.
    @Published private(set) var inputVolumeReading: InputVolumeReading = .unknown
    private let inputVolumeMonitor = InputVolumeMonitor()
    /// Whether a view wants the meter running. Separate from whether it *is*
    /// running, because a zero input volume holds it shut — and the moment the
    /// volume leaves zero, this is what says to open it without being asked again.
    private var microphoneTestRequested = false

    func beginWatchingInputVolume() {
        inputVolumeMonitor.onChange = { [weak self] reading in
            self?.inputVolumeChanged(reading)
        }
        inputVolumeMonitor.start(selection: preferences.audioInputSelection)
    }

    func endWatchingInputVolume() {
        inputVolumeMonitor.onChange = nil
        inputVolumeMonitor.stop()
        inputVolumeReading = .unknown
    }

    private func inputVolumeChanged(_ reading: InputVolumeReading) {
        inputVolumeReading = reading
        guard microphoneTestRequested else { return }
        if reading == .zero {
            closeMicrophoneTest()
        } else if !isMicrophoneTestRunning {
            openMicrophoneTest()
        }
    }

    /// Asks for the meter. Whether it actually opens is the volume's to decide:
    /// at zero the device would hand back real audio for as long as the built-in
    /// unit stays awake after any system sound, which is enough to draw tall bars
    /// under a message saying the volume is zero — and, in setup, to pass the
    /// test without the user having spoken.
    func startMicrophoneTest() {
        guard microphoneGranted, !phase.isBusy else { return }
        // Do not: set `microphoneTestRequested` before this. `start` reads the
        // volume and calls back synchronously, so with the flag already up
        // `inputVolumeChanged` opened the meter itself — and the open below then
        // tore that session down and built a second one, paying Core Audio's
        // 40-1900 ms open twice and blinking the microphone indicator. The read
        // still lands in `inputVolumeReading`, which is what the guard needs.
        beginWatchingInputVolume()
        microphoneTestRequested = true
        guard inputVolumeReading != .zero else {
            closeMicrophoneTest()
            return
        }
        openMicrophoneTest()
    }

    private func openMicrophoneTest() {
        guard microphoneGranted, !phase.isBusy else { return }
        closeMicrophoneTest()
        microphoneTestError = nil
        microphoneLevel.reset()
        microphoneSignalDetected = false
        isMicrophoneTestRunning = true
        microphoneTestTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await recorder.startMonitoring(selection: preferences.audioInputSelection)
            } catch {
                microphoneTestError = error.localizedDescription
                microphoneLevel.reset()
                isMicrophoneTestRunning = false
                return
            }
            while !Task.isCancelled {
                let level = recorder.updateMeter()
                microphoneLevel.update(level)
                if !microphoneSignalDetected, AudioSignal.isDetected(decibels: level) {
                    microphoneSignalDetected = true
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func stopMicrophoneTest() {
        microphoneTestRequested = false
        closeMicrophoneTest()
    }

    /// Shuts the meter without withdrawing the request for it, so a volume
    /// leaving zero can reopen it.
    private func closeMicrophoneTest() {
        microphoneTestTask?.cancel()
        microphoneTestTask = nil
        recorder.stopMonitoring()
        microphoneLevel.reset()
        isMicrophoneTestRunning = false
    }

    func refreshAudioInputDevices() {
        // Whether the meter is running, never whether a task reference survives.
        // A test whose device was unplugged has already failed and said so, and
        // its task is left holding a finished run — so asking the task reopened
        // the microphone the moment that device came back, which is not something
        // the user asked for twice. Restarting is for a meter that is genuinely
        // running: an Automatic selection following a device that just appeared.
        let shouldRestartTest = isMicrophoneTestRunning
        let devices = AudioRecorder.availableInputDevices()
        if audioInputDevices != devices { audioInputDevices = devices }
        if shouldRestartTest { startMicrophoneTest() }
    }

    func validateAndSaveAPIKey(_ value: String, for provider: TranscriptionProvider) async throws {
#if DEBUG
        if !servicesAllowed {
            preferences.setKeyConfigured(true, for: provider)
            preferences.setKeyValidity(.valid, for: provider)
            if provider.reportsCredits { clearSubscriptionUsage() }
            refreshCredentialRecovery(force: false)
            return
        }
#endif
        let result = try await scribe.validateAPIKey(value, for: provider)
        advanceCredentialRevision(provider)
        storedAPIKeyValidationTasks.removeValue(forKey: provider)?.cancel()
        setCheckingStoredAPIKey(false, for: provider)
        try await keychain(provider).saveAPIKey(value)
        preferences.setKeyConfigured(true, for: provider)
        preferences.setKeyValidity(.valid, for: provider)
        if provider.reportsCredits {
            isRefreshingSubscriptionUsage = false
            preferences.subscriptionUsage = result.subscriptionUsage
            preferences.apiCreditsExhausted = result.subscriptionUsage?.shouldBlockDictation ?? false
            subscriptionUsageUnavailable = result.subscriptionUsageUnavailable
            subscriptionUsageError = result.subscriptionUsageUnavailable
                ? subscriptionUsageUnavailableMessage(accessDenied: result.subscriptionUsageAccessDenied)
                : nil
        }
        refreshCredentialRecovery(force: false)
    }

    /// Removes a stored key, so the missing-credential path can be reached from
    /// inside the app. Cancels any in-flight validation of that key and advances
    /// its revision, so one already running cannot land afterwards and mark the
    /// key valid again.
    func removeAPIKey(for provider: TranscriptionProvider) async throws {
        advanceCredentialRevision(provider)
        storedAPIKeyValidationTasks.removeValue(forKey: provider)?.cancel()
        setCheckingStoredAPIKey(false, for: provider)
        let stopsDictation = provider == preferences.transcriptionProvider
#if DEBUG
        if !servicesAllowed {
            preferences.setKeyConfigured(false, for: provider)
            preferences.setKeyValidity(.unchecked, for: provider)
            if provider.reportsCredits { clearSubscriptionUsage() }
            refreshCredentialRecovery(force: stopsDictation)
            return
        }
#endif
        try await keychain(provider).deleteAPIKey()
        preferences.setKeyConfigured(false, for: provider)
        preferences.setKeyValidity(.unchecked, for: provider)
        if provider.reportsCredits { clearSubscriptionUsage() }
        refreshCredentialRecovery(force: stopsDictation)
    }

    private func clearSubscriptionUsage() {
        isRefreshingSubscriptionUsage = false
        preferences.subscriptionUsage = nil
        preferences.apiCreditsExhausted = false
        subscriptionUsageUnavailable = false
        subscriptionUsageError = nil
    }

    /// Whether setup can be walked again right now.
    ///
    /// Restarting returns the step to zero, which stops the shortcut tap through
    /// `servicesEnabled`, and that tap carries `Escape` as well as the dictation
    /// chord — so a hands-free recording running at this moment loses every
    /// keyboard way out and sits until the duration cap. Every control that offers
    /// a restart reads this, so the disabled state and the refusal below cannot
    /// drift apart.
    var canRestartOnboarding: Bool { !phase.isBusy }

    /// Whether anything a dictation started is still running: the recording, a
    /// transcription — one canceled and still finishing included, since it writes
    /// its row when it answers — a History retry, or the paste that follows. An
    /// update relaunches Scriber, so it waits for all of them.
    var hasDictationWorkInFlight: Bool {
        phase.isBusy || !gate.isIdle || liveTranscriptionRun != nil
            || retryingRecordID != nil || isDeliveringTranscript
    }

    /// Whether a check, a download or a relaunch must wait: while a dictation is
    /// in flight, and while its last notice is still on screen. A relaunch then
    /// would take a Retry or a Recover away mid-read, and a check would replace it.
    var blocksUpdate: Bool {
        hasDictationWorkInFlight || (isPillPresented && !phase.isUpdate)
    }

    /// Shows what a check or update the user started has reached. Mutual
    /// exclusion keeps a dictation from owning the pill here: none can start
    /// while an update is working, and none can begin one while it is unfinished.
    func presentUpdateStep(_ step: UpdateFlowStep?) {
        updateStep = step
        guard let step else {
            if case .update = phase { setPhase(.idle) }
            return
        }
        guard !blocksUpdate else { return }
        pill.setPreferredScreen(nil)
        setPhase(.update(step))
    }

    /// Sends the user back through onboarding. Only the flag is cleared — the key,
    /// grants, and history stay, and onboarding reads current state, so each step
    /// presents as already satisfied rather than asking again.
    func restartOnboarding() {
        guard canRestartOnboarding else { return }
        isRedoingSetup = true
        preferences.onboardingDismissed = false
        // A redo is a fresh run, not a resumption of the one that finished.
        preferences.onboardingStep = 0
        // And the flow has to be rebuilt to honor that. The window is re-ordered
        // rather than remade — `showWindow` reports `wasVisible=true` — so without
        // this the restart lands on the step the last run ended on, holding its
        // typed key and its answers.
        setupRunToken += 1
        // `openWindow(id:)` creates the scene but does not reliably bring it in
        // front of the window the action came from, which leaves onboarding behind
        // Settings. Route through `AppDelegate.showWindow(titled:)`, which already
        // implements ordering and activation, rather than building a second.
        NSApp.setActivationPolicy(.regular)
        NotificationCenter.default.post(name: .openScriberOnboardingWindow, object: nil)
    }

    private func validateStoredAPIKeyOnce() {
        guard !checkedStoredAPIKeyThisLaunch else { return }
        validateStoredAPIKey()
    }

    /// Re-reads the Keychain and re-checks every key it finds, so a surface
    /// reporting on a credential can be sure of it rather than repeating what it
    /// was told.
    ///
    /// A key's configured flag and validity are preferences, and neither deleting
    /// the Keychain item nor revoking the key at the provider touches them, so left
    /// alone the app reports a key it may no longer hold. `validateStoredAPIKeyOnce`
    /// reconciles that at launch but sits behind `startServices`' `servicesEnabled`
    /// guard, so setup has to ask again each time it returns to the step.
    ///
    /// Spends no transcription credit — validation reads the account, not audio.
    func validateStoredAPIKey() {
        guard servicesAllowed else { return }
        checkedStoredAPIKeyThisLaunch = true
        for provider in TranscriptionProvider.allCases { validateStoredAPIKey(for: provider) }
    }

    private func validateStoredAPIKey(for provider: TranscriptionProvider) {
        storedAPIKeyValidationTasks[provider]?.cancel()
        let validationRevision = credentialRevision(provider)
        setCheckingStoredAPIKey(true, for: provider)
        storedAPIKeyValidationTasks[provider] = Task { [weak self] in
            guard let self else { return }
            defer {
                // Cancellation here means another call replaced this task without
                // advancing the revision, because nothing about the credential
                // changed. Without both checks this clears the flag and drops the
                // handle belonging to the validation now in flight.
                if !Task.isCancelled, credentialRevisionMatches(provider, validationRevision) {
                    setCheckingStoredAPIKey(false, for: provider)
                    storedAPIKeyValidationTasks[provider] = nil
                    refreshCredentialRecovery(force: provider == preferences.transcriptionProvider)
                }
            }
            do {
                guard let apiKey = try await keychain(provider).readAPIKey(), !apiKey.isEmpty else {
                    guard !Task.isCancelled, credentialRevisionMatches(provider, validationRevision) else { return }
                    preferences.setKeyConfigured(false, for: provider)
                    preferences.setKeyValidity(.unchecked, for: provider)
                    return
                }
                guard !Task.isCancelled, credentialRevisionMatches(provider, validationRevision) else { return }
                preferences.setKeyConfigured(true, for: provider)
                let result = try await scribe.validateAPIKey(apiKey, for: provider)
                guard !Task.isCancelled, credentialRevisionMatches(provider, validationRevision) else { return }
                preferences.setKeyValidity(.valid, for: provider)
                guard provider.reportsCredits else { return }
                if let usage = result.subscriptionUsage {
                    preferences.subscriptionUsage = usage
                    preferences.apiCreditsExhausted = usage.shouldBlockDictation
                } else if result.subscriptionUsageAccessDenied {
                    // Without account access, cached exhaustion is no longer a
                    // trustworthy reason to block a verified Speech-to-Text key.
                    // A real transcription will report exhaustion authoritatively.
                    preferences.apiCreditsExhausted = false
                }
                subscriptionUsageUnavailable = result.subscriptionUsageUnavailable
                subscriptionUsageError = result.subscriptionUsageUnavailable
                    ? subscriptionUsageUnavailableMessage(accessDenied: result.subscriptionUsageAccessDenied)
                    : nil
            } catch let error as ScribeError where error.invalidatesAPIKey {
                guard !Task.isCancelled, credentialRevisionMatches(provider, validationRevision) else { return }
                preferences.setKeyValidity(.invalid, for: provider)
            } catch {
                // Keep the last definitive result when validation cannot reach the service.
            }
        }
    }

    static let runningVersion =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    /// Carries the `v` that tags and releases carry, so what Scriber says matches
    /// what GitHub shows on the release page What's New opens. Display only.
    static func displayVersion(_ version: String) -> String { "v\(version)" }

    /// Shown beside the version because two installs can share a version and
    /// differ, which is exactly the pair a bug report has to tell apart.
    static let runningBuild =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"

    /// ElevenLabs' credits, the one balance any provider reports.
    func refreshSubscriptionUsage() async {
        guard !isRefreshingSubscriptionUsage else { return }
        let provider = TranscriptionProvider.elevenLabs
        guard let apiKey = try? await keychain(provider).readAPIKey(), !apiKey.isEmpty else { return }
        let refreshRevision = credentialRevision(provider)
        isRefreshingSubscriptionUsage = true
        defer {
            if credentialRevisionMatches(provider, refreshRevision) {
                isRefreshingSubscriptionUsage = false
            }
        }
        do {
            let usage = try await scribe.fetchSubscriptionUsage(apiKey)
            guard !Task.isCancelled, credentialRevisionMatches(provider, refreshRevision) else { return }
            preferences.subscriptionUsage = usage
            preferences.apiCreditsExhausted = usage.shouldBlockDictation
            subscriptionUsageUnavailable = false
            subscriptionUsageError = nil
            refreshCredentialRecovery(force: false)
        } catch let error as ScribeError where error.invalidatesAPIKey {
            guard !Task.isCancelled, credentialRevisionMatches(provider, refreshRevision) else { return }
            // Subscription access has a separate optional scope. A rejection here
            // does not invalidate Speech-to-Text access that was already verified.
            preferences.apiCreditsExhausted = false
            subscriptionUsageUnavailable = true
            subscriptionUsageError = subscriptionUsageUnavailableMessage(accessDenied: true)
            refreshCredentialRecovery(force: false)
        } catch {
            guard !Task.isCancelled, credentialRevisionMatches(provider, refreshRevision) else { return }
            subscriptionUsageUnavailable = true
            subscriptionUsageError = "Credit usage is temporarily unavailable. Try refreshing again."
        }
    }

    private func subscriptionUsageUnavailableMessage(accessDenied: Bool) -> String {
        accessDenied
            ? "This key is scoped for Speech-to-Text but not account usage. Enable User → Read in ElevenLabs to show credits."
            : "Credit usage is temporarily unavailable. Try refreshing again."
    }

    /// Reconciles the credential block after anything that could change it. `force`
    /// presents the current problem even when unchanged, which the once-per-launch
    /// check needs: onboarding can be complete while the stored key has since been
    /// revoked, and the user has to learn that from Scriber rather than from a
    /// dictation that quietly does nothing.
    private func refreshCredentialRecovery(force: Bool) {
        let previous = lastObservedCredentialReadiness
        let current = credentialReadiness
        lastObservedCredentialReadiness = current

        let provider = preferences.transcriptionProvider
        let resolvedPhase = phase.resolvingCredentialBlock(
            provider: provider,
            apiKeyConfigured: preferences.keyConfigured(provider),
            apiKeyValidity: preferences.keyValidity(provider),
            apiCreditsExhausted: creditsWarningApplies
        )
        if resolvedPhase != phase {
            if resolvedPhase == .idle { returnToIdle() } else { setPhase(resolvedPhase) }
        }

        guard CredentialRecoveryPolicy.shouldPresent(
            previous: previous,
            current: current,
            onboardingDismissed: preferences.onboardingDismissed,
            force: force
        ) else { return }
        credentialRecoveryPresentationPending = true
        presentPendingCredentialRecoveryIfPossible()
    }

    /// Missing permissions outrank an unusable credential: without Microphone or
    /// Accessibility there is nothing for a working key to do. The Dictation window
    /// and menu bar surface both conditions at once, so nothing is lost by waiting.
    private func presentPendingCredentialRecoveryIfPossible() {
        let readiness = credentialReadiness
        guard credentialRecoveryPresentationPending,
              preferences.onboardingDismissed,
              !readiness.isReady,
              !phase.isBusy,
              permissionReadiness.isReady,
              !permissionRecoveryPresentationPending else { return }
        credentialRecoveryPresentationPending = false
        setPhase(.credentialsUnusable(readiness))
    }

    /// Reads the result back rather than assuming the request took: macOS keeps
    /// a switched-off entry that registering again does not revive. The `defer`
    /// covers the throwing path too, so a failure leaves the published state
    /// matching what macOS actually has.
    func setLaunchAtLogin(_ enabled: Bool) throws {
        defer { launchAtLoginState = LaunchAtLoginService.state }
        try login.setEnabled(enabled)
    }

    func handle(_ action: ShortcutAction) {
        guard preferences.servicesEnabled else { return }
        // Measured: stamped here rather than in `beginRecording`, because the wait
        // the user feels starts at the key, not at the first thing Scriber chooses
        // to do about it. Read by the start timing line and nothing else.
        if case .pressed = action { lastShortcutPressAt = ContinuousClock().now }
        // The pill's own dismissal, answered from what is on screen rather than
        // from what the recorder is doing.
        if case .cancel = action {
            _ = dismissVisiblePill()
            return
        }
        // Only a press with no dictation of its own to end can reach these. Once
        // the gate holds one, the gesture belongs to it, and asking `phase` would
        // be asking state that a start still in flight has not published yet.
        // A press arriving mid-transcription is ignored, not answered. Saying
        // "Still transcribing" replaced the pill's own account of what was
        // happening with a restatement of it, for a second and a half.
        // A dictation is not finished when its pill goes. Delivery still has to
        // find the target, put the transcript on the clipboard, send the paste and
        // hear back — a fifth of a second, sometimes twice that — and a dictation
        // starting inside that window races the one still tidying up after itself.
        // Ignored rather than answered, like a press during transcription: the
        // window is short enough that only a deliberate attempt lands in it, and a
        // notice about it would be more disruptive than the press being dropped.
        if case .pressed = action, isDeliveringTranscript { return }
        if case .pressed = action, gate.isIdle, let updateStep, updateStep.isWorking {
            setPhase(.update(updateStep))
            return
        }
        if gate.isIdle, case .pressed = action {
            guard phase.acceptsRecordingStart else { return }
        }
        apply(gate.apply(.shortcut(action)))
    }

    private func apply(_ decision: RecordingStartGate.Decision) {
        switch decision {
        case .ignore, .startDidNotOpen:
            break
        case .beginStart(let mode):
            beginRecording(mode: mode)
        case .beginMetering(let mode):
            beginMetering(mode: mode)
        // The recording the press started carries on, hands-free. Starting a
        // fresh one would throw away whatever was said during the tap itself.
        case .promote(let mode):
            shortcuts.setMode(.locked)
            if case .recording(_, let elapsed, let untilLimit, let level) = phase {
                setPhase(.recording(mode: mode, elapsed: elapsed, untilLimit: untilLimit, level: level))
            }
        case .stop:
            stopAndTranscribe()
        case .cancel:
            cancelRecording()
        case .abandonOpenedSession:
            abandonOpenedSession()
        // The recorder teardown waits for the session it has to tear down. The
        // pill does not: leaving it up until the microphone opens reads as the
        // keystroke having been ignored, which is what it used to look like.
        case .cancelPendingStart:
            meterTask?.cancel()
            meterTask = nil
            feedbackSounds.fadeOut()
            returnToIdle()
        }
    }

    /// Starts or stops the tap to match `servicesEnabled`.
    ///
    /// Takes the value rather than reading it from `preferences`. `@Published`
    /// delivers on `willSet`, so a subscriber that asked the preference object
    /// would be told the answer from before the change that woke it — and this is
    /// reached from a subscription on the two properties the flag is made of.
    private func reconcileShortcutMonitor(servicesEnabled: Bool, source: PermissionRefreshSource) {
        if shortcutMonitoringAllowed, accessibilityGranted, servicesEnabled {
            if !shortcutMonitorAvailable {
                shortcuts.start()
                Self.permissionLog.notice(
                    "shortcutMonitor: action=start source=\(source.rawValue, privacy: .public)"
                )
            }
        } else {
            shortcuts.stop()
            if shortcutMonitorAvailable {
                shortcutMonitorAvailable = false
                Self.permissionLog.notice(
                    "shortcutMonitor: action=stop source=\(source.rawValue, privacy: .public)"
                )
            }
        }
    }

    func setShortcutConfigurationCaptureActive(_ active: Bool) {
        ShortcutConfigurationCapture.isActive = active
        shortcuts.setMatchingSuspended(active, for: .settingsRecorder)
    }

    /// Whether setup is showing a step ahead of its dictation step, where the
    /// chord has to reach setup's own test of it instead of starting a dictation.
    ///
    /// Separate from `setShortcutConfigurationCaptureActive` because that one also
    /// claims Escape away from Settings, and setup can be open beside an open
    /// Settings window.
    func setSetupBeforeDictationStep(_ active: Bool) {
        shortcuts.setMatchingSuspended(active, for: .setupBeforeDictationStep)
    }

    /// Holds the shortcut off while the Mac is locked, and ends whatever a
    /// dictation was doing as Escape would, since Escape cannot reach Scriber
    /// past the lock screen.
    private func setScreenLocked(_ locked: Bool) {
        shortcuts.setMatchingSuspended(locked, for: .screenLocked)
        let dismissed = locked && dismissVisiblePill()
        Self.permissionLog.notice(
            "shortcutMonitor: screenLocked=\(locked, privacy: .public) dismissedPill=\(dismissed, privacy: .public)"
        )
    }

    /// Counts the runs of setup, so the flow can be rebuilt rather than resumed.
    /// SwiftUI keeps a `Window` scene's state alive after its window closes and
    /// fires no `onAppear` when it is shown again, so a restart lands on the step
    /// the last run ended on, holding the last run's answers.
    ///
    /// Bumped by a restart and not by a resume: the two are different asks, and
    /// only the first is meant to forget where setup had got to.
    @Published private(set) var setupRunToken = 0

    func startHandsFreeFromMenu() {
        guard preferences.servicesEnabled else { return }
        if gate.isIdle {
            guard phase.acceptsRecordingStart, updateStep?.isWorking != true else { return }
            apply(gate.apply(.startRequested(mode: .locked)))
        } else {
            apply(gate.apply(.stopRequested))
        }
    }

    /// Cancels a running dictation the way the pill's own Cancel does, for a
    /// caller that is taking the surface it belongs to off screen. Transcription
    /// already in flight is left alone: `HandsFreePillAction` permits canceling
    /// only while recording, and the audio is spent by then.
    func cancelDictationInProgress() {
        handleHandsFreePillAction(.cancel)
    }

    private func handleHandsFreePillAction(_ action: HandsFreePillAction) {
        guard let disposition = action.disposition(for: phase) else { return }
        switch disposition {
        case .cancelRecording:
            apply(gate.apply(.cancelRequested))
        case .cancelTranscription:
            cancelTranscriptionInFlight()
        case .finishRecording:
            apply(gate.apply(.stopRequested))
        }
    }

    func retry(_ record: DictationRecord) {
        guard preferences.servicesEnabled else { return }
        guard canUseHistoryStorage() else { return }
        guard canUseConfiguredAPIKey() else { return }
        guard !phase.isBusy else {
            showTransientMessage("Already transcribing")
            return
        }
        guard (record.transcriptionState == .failed || record.transcriptionState == .canceled),
              let relativePath = record.pendingAudioRelativePath else {
            showMessage("This dictation is no longer retryable")
            return
        }
        guard let url = try? AudioRecorder.url(for: relativePath),
              FileManager.default.fileExists(atPath: url.path) else {
            record.pendingAudioRelativePath = nil
            record.errorMessage = "The retained recording is no longer available."
            try? modelContext.save()
            showMessage("Recording unavailable")
            return
        }
        currentRecord = record
        currentRecording = CompletedRecording(
            id: record.id,
            url: url,
            relativePath: relativePath,
            duration: record.durationSeconds,
            maximumPeakLevel: 0
        )
        record.transcriptionState = .transcribing
        record.errorMessage = nil
        try? modelContext.save()
        retryingRecordID = record.id
        shortcuts.setMode(.busy)
        setPhase(.transcribing(attempt: 1, retryDelay: nil))
        Task { await transcribeCurrentRecord(delivery: .copy) }
    }

    /// Delivers a dictation by clipboard, and records that it was delivered so.
    func copy(_ record: DictationRecord) {
        copyToClipboard(record)
        record.deliveryState = .copied
        try? modelContext.save()
    }

    /// Puts a transcript on the clipboard and writes nothing to the store. Copying
    /// from history is not a delivery, so it leaves the record of how the
    /// dictation was delivered alone.
    func copyToClipboard(_ record: DictationRecord) {
        guard let text = record.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Recent Dictations in the status menu: copies, and says so with the short
    /// Copied pill a History retry ends on — but only while the pill is free, so
    /// a dictation, its notice or an update step is never covered by a receipt.
    func copyFromMenu(_ record: DictationRecord) {
        copyToClipboard(record)
        guard !hasDictationWorkInFlight, !isPillPresented else { return }
        pill.setPreferredScreen(nil)
        setPhase(.transcriptCopied)
    }

    /// Deletes a dictation now, and teaches `undoManager` how to put it back.
    ///
    /// Nothing is deferred and nothing is pending: this is the model Finder and
    /// Mail use, where a delete happens at once and undo is a recorded inverse
    /// rather than a countdown. Every field of a dictation but its recording can
    /// be rebuilt from the snapshot below, and the recording is held rather than
    /// removed, so undo restores the row and its Retry both.
    ///
    /// Pass the window's undo manager to make the deletion undoable; a `nil` one
    /// deletes just as thoroughly, minus the way back. Returns whether the
    /// dictation was deleted — one still being transcribed is not.
    @discardableResult
    func delete(_ record: DictationRecord, undoManager: UndoManager? = nil) -> Bool {
        // Do not: rely on the row's disabled Delete alone to keep a dictation
        // being transcribed out of here. `retry` sets `retryingRecordID`
        // synchronously, but SwiftUI redraws the row that reads it on a later
        // pass — so a click already in the event queue is delivered while the
        // control is still enabled and still hit-testable. A stalled main thread
        // is what makes that ordinary rather than exotic: events queue during the
        // stall and arrive in a burst, and the honest version is pressing Retry,
        // seeing nothing happen, and pressing Delete.
        //
        // What it costs is not a lost row. `transcribeCurrentRecord` holds its
        // own reference to the record and the recording, so a delete underneath
        // it moves the audio out from under a live upload and leaves the
        // transcription writing its result into a deleted model.
        //
        // The record's own state, not `currentRecord`, which is not cleared when
        // a dictation finishes — `returnToIdle` leaves it naming the most recent
        // one until the next replaces it, so guarding on it would make the newest
        // entry in the list permanently undeletable. `retry` writes
        // `.transcribing` before it starts, an outcome overwrites it, and a launch
        // rewrites any stranded one to `.failed`, so this is true exactly while a
        // transcription owns the row.
        //
        // `clearDictationHistory` cannot trip it: its fetch predicate already
        // excludes transcribing records.
        guard record.transcriptionState != .transcribing else { return false }
        let snapshot = DeletedDictation(record: record)
        // Held only when something can reach it again. Without an undo manager
        // there is no way back, so holding the recording would fill the hold with
        // files nothing will ever restore — which is the whole of Clear History.
        //
        // A move that fails leaves the file where the record expects it and no
        // record naming it, which orphan recovery would reimport as a fresh
        // failed dictation. Delete it instead: the row still comes back, without
        // the audio to retry.
        let audioHeld = undoManager != nil
            && snapshot.audioRelativePath.map { AudioRecorder.holdDeletedAudio(relativePath: $0) } ?? false
        if let path = snapshot.audioRelativePath, !audioHeld { AudioRecorder.delete(relativePath: path) }
        if currentRecord?.id == record.id { currentRecord = nil; currentRecording = nil }
        modelContext.delete(record)
        try? modelContext.save()

        undoManager?.setActionName(UndoActionName.deleteDictation)
        undoManager?.registerUndo(withTarget: self) { coordinator in
            MainActor.assumeIsolated {
                coordinator.restore(snapshot, audioHeld: audioHeld, undoManager: undoManager)
            }
        }
        return true
    }

    /// Reinserts a deleted dictation. Registering the delete again from in here is
    /// what gives redo, so ⇧⌘Z removes the row a second time.
    private func restore(_ snapshot: DeletedDictation, audioHeld: Bool, undoManager: UndoManager?) {
        // What the move back reported, never what the hold reported. A recording
        // held on the way out can still fail to come back — and a row carrying a
        // path to a file that is not there offers a Retry whose only outcome is
        // to report the recording gone, which is the case `keepingAudio` exists
        // to keep off the row.
        let audioRestored = audioHeld
            && snapshot.audioRelativePath.map { AudioRecorder.restoreDeletedAudio(relativePath: $0) } ?? false
        let record = snapshot.makeRecord(keepingAudio: audioRestored)
        modelContext.insert(record)
        try? modelContext.save()

        undoManager?.setActionName(UndoActionName.deleteDictation)
        undoManager?.registerUndo(withTarget: self) { coordinator in
            MainActor.assumeIsolated {
                coordinator.deleteRestoredDictation(id: snapshot.id, undoManager: undoManager)
            }
        }
    }

    /// Redo's way back to the row undo has just restored.
    ///
    /// It looks the record up rather than holding it. An undo action outlives
    /// what it describes, and between the restore and the redo either Clear
    /// History or the expiry sweep — which runs on every presentation of the main
    /// window — can delete that model; reading a deleted SwiftData model is a
    /// trap, and `delete` reads one on its first line. A row already gone needs
    /// no deleting, so redo does nothing rather than something dangerous.
    private func deleteRestoredDictation(id: UUID, undoManager: UndoManager?) {
        let descriptor = FetchDescriptor<DictationRecord>(predicate: #Predicate { $0.id == id })
        guard let record = try? modelContext.fetch(descriptor).first else { return }
        delete(record, undoManager: undoManager)
    }

    /// Removes every dictation except one still being transcribed, whose audio is
    /// in use and which history does not show.
    ///
    /// Fetches its own records rather than being handed them, so that offering the
    /// button costs nothing: Settings needs only the count, and holding the whole
    /// store to produce it cost about 5 MB for the rest of the launch.
    ///
    /// Known and unfixed: this saves once per record. Only worth batching if a
    /// large history makes it measurable.
    func clearDictationHistory() {
        let transcribing = TranscriptionState.transcribing.rawValue
        let descriptor = FetchDescriptor<DictationRecord>(
            predicate: #Predicate { $0.transcriptionStateRaw != transcribing }
        )
        guard let records = try? modelContext.fetch(descriptor) else { return }
        for record in records { delete(record) }
    }

    /// Sweeps for the main window, which is where the result is seen.
    ///
    /// Launch is the only other moment this runs, and an always-on dictation app
    /// launches at login and is relaunched by almost nobody — so on its own it
    /// leaves entries past their date sitting in a list somebody is reading. The
    /// retention period stays a floor either way: this can keep a dictation longer
    /// than the setting asks, never delete one sooner.
    func discardExpiredDictations() {
        discardExpiredDictations(keptFor: preferences.retainedAudioRetention)
    }

    /// The one place the sweep is reached from, so the guard cannot be forgotten
    /// at a call site. Without `persistenceAvailable` the store that failed to
    /// open has been replaced by an empty in-memory one, while the real history
    /// and every retained recording are still on disk — a sweep against it finds
    /// nothing referencing them and deletes the expired ones for real.
    private func discardExpiredDictations(keptFor retention: RetainedAudioRetention) {
        guard persistenceAvailable else { return }
        let discarded = historyMaintenance.discardExpiredDictations(keptFor: retention)
        // A discarded record must not be left in hand: reading a deleted SwiftData
        // model is a trap, and Retry on a resting pill reads this one.
        if let id = currentRecord?.id, discarded.contains(id) {
            currentRecord = nil
            currentRecording = nil
        }
    }

    func openMainWindow() {
        retireRestingNotice()
        openMainWindow(destination: .dictation)
    }

    func openAPIKeySettings() {
        retireRestingNotice()
        openSettingsWindow(destination: .apiKey)
    }

    func openUsageSettings() {
        retireRestingNotice()
        openSettingsWindow(destination: .usage)
    }

    func openPermissionSettings() {
        retireRestingNotice()
        openSettingsWindow(destination: .permissions)
    }

    func selectMainWindowDestination(_ destination: MainWindowDestination) {
        mainWindowRequest = MainWindowRequest(destination: destination)
    }

    /// Discards a request once the window has acted on it. One that outlives its
    /// delivery is re-applied every time the window appears, so a single trip to
    /// the key field would keep selecting that tab and taking focus.
    func consumeMainWindowRequest() {
        mainWindowRequest = nil
    }

    /// Only a SwiftUI scene can create the Settings window, so the main window
    /// hands its `openWindow` action over once it exists.
    ///
    /// Legacy: this used to be the only opener, which meant a session that never
    /// showed the main window — a launch straight into setup, or into the menu bar
    /// — had none, and every route into Settings did nothing and said nothing. The
    /// menu bar extra registers one in `SceneOpeners` that does not wait for a
    /// window, so that state is no longer reachable while the extra is shown.
    func registerSettingsWindowOpener(_ opener: @escaping @MainActor () -> Void) {
        settingsWindowOpener = opener
    }

    func openSettingsWindow(destination: MainWindowDestination) {
        selectMainWindowDestination(destination)
        NSApp.setActivationPolicy(.regular)
        // The opener creates the scene if it does not exist yet; the
        // notification is what orders an existing window front and carries the
        // activation retries every other managed window already relies on.
        // Either opener will do; the second is there for the sessions the first
        // never reaches. Both create the same scene, and creating one that exists
        // is a no-op.
        settingsWindowOpener?()
        SceneOpeners.shared.openSettingsWindow?()
        NotificationCenter.default.post(name: .openScriberSettingsWindow, object: nil)
    }

    private func openMainWindow(destination: MainWindowDestination) {
        selectMainWindowDestination(destination)
        NSApp.setActivationPolicy(.regular)
        NotificationCenter.default.post(name: .openScriberMainWindow, object: nil)
        // Every pill action arrives from a nonactivating panel, so Scriber has no
        // activation for the cooperative `activate(from:)` inside `showWindow` to
        // build on: that call reports success and macOS declines to honor it,
        // leaving the window at the front of Scriber's own layer and no further.
        // Ask outright, as the menu bar item and Command-comma both do.
        NSApp.activate(ignoringOtherApps: true)
    }

    func presentInvalidAPIKeyPillForUITesting() {
        guard !servicesAllowed else { return }
        setPhase(.credentialsUnusable(.invalidAPIKey(preferences.transcriptionProvider)))
    }

#if DEBUG
    func auditPillFitForUITesting() {
        guard !servicesAllowed else { return }
        PillFitAudit.run(on: pill)
    }

    /// Raises one limit-stopped ending, named as in `PillFitAudit.limitSamples`,
    /// since reaching one by dictating takes the whole limit.
    func presentLimitStoppedPillForUITesting(_ name: String) {
        guard !servicesAllowed else { return }
        guard let sample = PillFitAudit.limitSamples.first(where: { $0.name == name }) else {
            Self.dictationLog.error("ui-testing limit pill unknown=\(name, privacy: .public)")
            return
        }
        stoppedAtLimit = RecordingLimit.maximumDuration
        setPhase(sample.phase)
    }
#endif

    func presentPermissionRecoveryPillForUITesting() {
        guard !servicesAllowed else { return }
        permissionRecoveryPresentationPending = true
        presentPendingPermissionRecoveryIfPossible()
    }

    private func beginRecording(mode: RecordingMode) {
        // The gate is already holding this start. Every path that refuses below
        // has to hand it back: left holding one that never happened, it ignores
        // every later dictation silently, with no pill and no log, until relaunch.
        var handedOff = false
        defer { if !handedOff { _ = gate.apply(.startFailed) } }

        guard preferences.servicesEnabled else { return }
        guard canUseHistoryStorage() else { return }
        refreshPermissions(
            presentRecoveryWhenMissing: false,
            refreshAudioInputs: false,
            refreshLaunchAtLogin: false,
            source: .startRecording
        )
        guard permissionReadiness.isReady else {
            permissionRecoveryPresentationPending = true
            presentPendingPermissionRecoveryIfPossible()
            return
        }
        guard canUseConfiguredAPIKey() else { return }
        let afterPermissions = ContinuousClock().now
        stopMicrophoneTest()
        let afterMicrophoneTest = ContinuousClock().now
        pill.setPreferredScreen(PillController.screenHoldingPointer())
        let afterPillScreen = ContinuousClock().now
        // Acknowledged on the press, never on the microphone, so the answer does
        // not depend on what is plugged in. `-160` is the no-signal floor: the
        // waveform draws flat until there is really something to draw, rather
        // than claiming a level it cannot have yet.
        recordingStartedAt = Date.now
        stoppedAtLimit = nil
        setPhase(.recording(mode: mode, elapsed: 0, untilLimit: Self.recordingLimit, level: -160))
        let afterPill = ContinuousClock().now
        // After the pill, not before it. `NSSound.play` blocks for 8 ms with the
        // speaker awake and 45-49 ms with it asleep — the amplifier powering up,
        // which the note in `DictationFeedbackSoundPlayer` describes — and none of
        // that is time the pill should be waiting behind. Still on the press and
        // still ahead of the capture session, which is what the cue promises.
        playFeedback(.dictationStarted)
        let afterFeedback = ContinuousClock().now
        // Everything the press waits through before the pill can be asked for,
        // split by step. `pressToPill` is the number the user feels; the rest say
        // which step owns it. `soundAfterPill` sits outside that number by
        // design — it is work the press no longer waits through. Nothing here is
        // on the recorder either: the capture session opens in the task below,
        // after the pill is already up.
        //
        // Kept rather than retired with the fix it was written for. `pressToPill`
        // is 8-19 ms in steady state and 37 on the first press of a cold process,
        // down from 54-111, and every step in front of the pill is one somebody
        // can put back without noticing — this is what says so.
        if let pressedAt = lastShortcutPressAt {
            Self.dictationLog.notice(
                "dictation start pressToPillMs=\(pressedAt.duration(to: afterPill).pillMilliseconds, privacy: .public) permissionsMs=\(pressedAt.duration(to: afterPermissions).pillMilliseconds, privacy: .public) micTestMs=\(afterPermissions.duration(to: afterMicrophoneTest).pillMilliseconds, privacy: .public) pillScreenMs=\(afterMicrophoneTest.duration(to: afterPillScreen).pillMilliseconds, privacy: .public) soundAfterPillMs=\(afterPill.duration(to: afterFeedback).pillMilliseconds, privacy: .public)"
            )
            lastShortcutPressAt = nil
        }
        // Do not: await this, or move it ahead of the pill. It is a network
        // round trip, and nothing the press waits through may be one.
        if reachability.hasNetworkRoute {
            let provider = preferences.transcriptionProvider
            Task { [scribe] in await scribe.prepareConnection(to: provider) }
        }
        // Told at the press, not at the open. The tap machine reports another key
        // being typed only while it is in held mode, so a mode arriving with the
        // microphone left the whole start window deaf to `fn`+delete — the key
        // this cancel exists for.
        shortcuts.setMode(mode == .held ? .held : .locked)
        handedOff = true
        startInputVolumeCheck()
        // Never canceled, and never more than one: the gate only begins a start
        // from idle, and it leaves idle here until this task answers. Canceling
        // would not interrupt the session opening anyway — it would only risk
        // skipping the answer, which is the one thing that wedges the gate.
        Task { [weak self] in
            guard let self else { return }
            do {
                try await recorder.start(selection: preferences.audioInputSelection)
                apply(gate.apply(.sessionOpened))
            // Not this dictation's mute, which was never begun — a previous
            // one's pending unmute, which the failure would otherwise strand.
            } catch AudioRecorderError.inputUnavailable(let name) {
                _ = gate.apply(.startFailed)
                endOtherAudioMuting()
                shortcuts.setMode(.idle)
                playFeedback(.dictationDidNotLand)
                showMessage("Microphone “\(name)” is unavailable")
            } catch {
                _ = gate.apply(.startFailed)
                showFailure(failureText(for: error))
            }
        }
    }

    /// The microphone is open, so the recording can start describing itself: the
    /// timer counts from here rather than from the press, and the meter has
    /// something real to report.
    private func beginMetering(mode: RecordingMode) {
        if preferences.muteOtherAudioWhileDictating { beginOtherAudioMuting() }
        shortcuts.setMode(mode == .held ? .held : .locked)
        setPhase(.recording(mode: mode, elapsed: 0, untilLimit: Self.recordingLimit, level: -80))
        if let pending = pendingInputVolumeReading {
            pendingInputVolumeReading = nil
            if InputVolumePolicy.refusesDictation(pending) {
                refuseForZeroInputVolume()
                return
            }
        }
        startMeter()
    }

    /// Reads the input volume beside the dictation rather than in front of it.
    ///
    /// No deadline. The read is 0.006 ms plus a property read in the ordinary
    /// case, but `coreaudiod` can take seconds when its registry has gone cold,
    /// and a refusal even that late still beats the failure this exists to
    /// prevent: a long dictation spoken into an input that records nothing. What
    /// it must never do is act on a dictation that has already ended, which is
    /// what `refuseForZeroInputVolume` checks.
    private func startInputVolumeCheck() {
        pendingInputVolumeReading = nil
        let selection = preferences.audioInputSelection
        Task { [weak self] in
            let reading = await Task.detached { InputVolume.reading(for: selection) }.value
            guard let self else { return }
            guard InputVolumePolicy.refusesDictation(reading) else { return }
            guard case .recording = phase else {
                pendingInputVolumeReading = reading
                return
            }
            refuseForZeroInputVolume()
        }
    }

    /// Cancels through the gate rather than around it, so the start machinery is
    /// left in the state every other cancellation leaves it in.
    private func refuseForZeroInputVolume() {
        guard case .recording = phase else { return }
        refusesForZeroInputVolume = true
        apply(gate.apply(.cancelRequested))
        // Do not: leave the report to whichever branch the gate took. A refusal
        // this early usually lands while the capture session is still opening,
        // which the gate answers by abandoning it — a path that returns to idle
        // in silence and never reaches `cancelRecording`. The pill flashed and
        // vanished with nothing said.
        guard refusesForZeroInputVolume else { return }
        refusesForZeroInputVolume = false
        presentZeroInputVolume()
    }

    private func presentZeroInputVolume() {
        pill.setPreferredScreen(nil)
        shortcuts.setMode(.idle)
        playFeedback(.dictationDidNotLand)
        setPhase(.inputVolumeZero)
    }

    /// The gesture ending this dictation arrived before the microphone opened, so
    /// the file holds nothing. Closed without ever being shown, which is what a
    /// recording too short to have captured anything already gets.
    private func abandonOpenedSession() {
        recorder.cancel()
        // Do not: return to idle over a notice that is already up. A dictation
        // refused for a zero input volume is cancelled while its session is still
        // opening, so this runs tens of milliseconds later, when that session
        // finally opens — and it was wiping the pill the refusal had just put up,
        // leaving a flash the user caught about one time in fifteen.
        if case .inputVolumeZero = phase { return }
        feedbackSounds.fadeOut()
        returnToIdle()
    }

    /// Whether two phases are the same recording differing only in the numbers
    /// the meter refreshes. Anything else — starting, locking, stopping — is a
    /// change this object's observers can see, and publishes.
    private static func differsOnlyByMeter(_ lhs: AppPhase, _ rhs: AppPhase) -> Bool {
        guard case .recording(let lhsMode, _, _, _) = lhs,
              case .recording(let rhsMode, _, _, _) = rhs
        else { return false }
        return lhsMode == rhsMode
    }

    private func startMeter() {
        meterTask?.cancel()
        let openedAt = ContinuousClock().now
        meterTask = Task { [weak self] in
            var reportedFirstAudio = false
            while !Task.isCancelled {
                guard let self else { return }
                let now = ContinuousClock().now
                // Counted from the first sample buffer, not from the capture
                // session reporting itself running. Measured: those can be 1.9 s
                // apart while coreaudiod rebuilds its component registry behind a
                // process tap being created, and the microphone's output is
                // dropped for the whole gap — so counting from the open would
                // show seconds of recording that are not in the file.
                let firstAudioAt = recorder.firstAudioArrival()
                let elapsed = firstAudioAt.map { $0.duration(to: now).timeInterval } ?? 0
                // The gap the user feels as a dead pill, said once per dictation.
                // Normally 10-60 ms; the pathology it names is a whole second.
                if let firstAudioAt, !reportedFirstAudio {
                    reportedFirstAudio = true
                    Self.dictationLog.notice(
                        "dictation capture firstAudioAfterOpenMs=\(openedAt.duration(to: firstAudioAt).pillMilliseconds, privacy: .public)"
                    )
                }
                // Do not: move the limit onto the audio's clock. A recording whose
                // microphone never delivers anything would sit open forever at
                // 0:00. The pill counts down on this clock too, so its 0:00 is
                // the stop rather than up to a couple of seconds after it.
                let untilLimit = Self.recordingLimit - openedAt.duration(to: now).timeInterval
                let level = recorder.updateMeter()
                let currentMode: RecordingMode
                if case .recording(let value, _, _, _) = phase { currentMode = value } else { return }
                setPhase(.recording(mode: currentMode, elapsed: elapsed, untilLimit: untilLimit, level: level))
                if untilLimit <= 0 {
                    stoppedAtLimit = Self.recordingLimit
                    apply(gate.apply(.stopRequested))
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func stopAndTranscribe() {
        meterTask?.cancel()
        meterTask = nil
        endOtherAudioMuting()
        shortcuts.setMode(.busy)
        let elapsed = elapsedSincePress
        Task { [weak self] in
            guard let self else { return }
            do {
                let completed = try await recorder.stop()
                playLimitStopCue()
                finishRecording(completed)
            } catch {
                playLimitStopCue()
                shortcuts.setMode(.idle)
                // A recording too short to have captured anything can fail inside
                // AVFoundation rather than coming back empty, and it reaches here.
                // The press was still a misclick, so it still says nothing.
                guard !RecordingCancellationPolicy.isMisclick(elapsed: elapsed) else {
                    feedbackSounds.fadeOut()
                    returnToIdle()
                    return
                }
                showFailure(failureText(for: error))
            }
        }
    }

    /// A limit stop sounds at the stop rather than at the ending, since the user
    /// may be anywhere by then, and after the microphone has closed so the cue
    /// cannot land in the recording.
    private func playLimitStopCue() {
        guard stoppedAtLimit != nil, preferences.playDictationFeedbackSounds else { return }
        feedbackSounds.play(.dictationDidNotLand)
    }

    private func finishRecording(_ completed: CompletedRecording) {
        do {
            // A press this brief was never a dictation attempt, so it gets no
            // correction. The start cue fades rather than stopping dead — cutting
            // it makes a slipped finger crack the speaker.
            guard !RecordingCancellationPolicy.isMisclick(elapsed: completed.duration) else {
                AudioRecorder.delete(relativePath: completed.relativePath)
                feedbackSounds.fadeOut()
                returnToIdle()
                return
            }
            // Nothing crossed the signal threshold, so there is nothing to
            // transcribe and no credit to spend — but say so rather than
            // discarding in silence, which makes a muted or wrong input look
            // exactly like not having spoken.
            guard completed.detectedSignal else {
                AudioRecorder.delete(relativePath: completed.relativePath)
                guard RecordingCancellationPolicy.reportsMissingAudio(
                    elapsed: completed.duration,
                    detectedSignal: completed.detectedSignal
                ) else {
                    feedbackSounds.fadeOut()
                    returnToIdle()
                    return
                }
                pill.setPreferredScreen(nil)
                shortcuts.setMode(.idle)
                playFeedback(.dictationDidNotLand)
                setPhase(.noAudioSignal)
                return
            }
            let record = DictationRecord(
                id: completed.id,
                durationSeconds: completed.duration,
                pendingAudioRelativePath: completed.relativePath
            )
            modelContext.insert(record)
            try modelContext.save()
            currentRecord = record
            currentRecording = completed
            shortcuts.setMode(.busy)
            Task { await transcribeCurrentRecord(delivery: .automaticPaste) }
        } catch {
            shortcuts.setMode(.idle)
            showFailure(failureText(for: error))
        }
    }

    private enum RetryDelivery {
        case automaticPaste
        case copy
    }

    private func transcribeCurrentRecord(delivery: RetryDelivery) async {
        guard let record = currentRecord, let recording = currentRecording else { returnToIdle(); return }
        transcriptionRun += 1
        let run = transcriptionRun
        liveTranscriptionRun = run
        liveTranscriptionDelivery = delivery
        // A fresh run retires the previous offer. Without this a cancellation
        // whose pill has already timed out silences the next transcription of the
        // same recording, which then finishes without ever taking its pill down.
        canceledTranscription = nil
        defer {
            silencedRuns.remove(run)
            // Only the run still in charge may put the app back to rest. A
            // canceled run finishes after the user has moved on — often into
            // another dictation — and `shortcuts.setMode(.idle)` from one of those
            // takes the live recording's shortcut monitor out from under it, so a
            // held key stops meaning stop when released.
            if liveTranscriptionRun == run {
                liveTranscriptionRun = nil
                liveTranscriptionDelivery = nil
                retryingRecordID = nil
                // Being the newest transcription is not enough: a dictation that
                // is still recording has not reached this stage at all, so it
                // leaves `liveTranscriptionRun` naming the abandoned run while
                // owning the monitor. Ask the gate, which knows about both.
                if gate.isIdle { shortcuts.setMode(.idle) }
            }
        }
        // Knowable before a request is built, so nothing is sent and nothing is
        // spent. Three attempts and eight seconds of backoff cannot reach a
        // network that is not there; they only delay saying so.
        guard reachability.hasNetworkRoute else {
            Self.dictationLog.notice("dictation refused run=\(run, privacy: .public) reason=noRoute")
            record.transcriptionState = .failed
            record.errorMessage = "No internet connection"
            try? modelContext.save()
            pill.setPreferredScreen(nil)
            if gate.isIdle { shortcuts.setMode(.idle) }
            playFeedback(.dictationDidNotLand)
            setPhase(.noInternetConnection)
            return
        }
        do {
            let model = preferences.transcriptionModel
            guard let apiKey = try await keychain(model.provider).readAPIKey(), !apiKey.isEmpty else {
                throw ScribeError.authentication(model.provider)
            }
            let request = ScribeRequest(
                audioURL: recording.url,
                apiKey: apiKey,
                model: model,
                languageCode: preferences.languageCode,
                noVerbatim: preferences.noVerbatim,
                keyterms: preferences.keyterms,
                audioDuration: recording.duration
            )
            let result = try await scribe.transcribe(request, run: run) { [weak self] attempt, delay in
                await MainActor.run {
                    guard let self, !self.isSilenced(run: run) else { return }
                    self.setPhase(.transcribing(attempt: attempt, retryDelay: delay))
                }
            } permitsRetry: { [weak self] in
                // A route lost mid-transcription ends the attempts too. The one
                // already sent may still answer; a fresh one cannot.
                await MainActor.run {
                    guard let self else { return false }
                    return !self.isSilenced(run: run) && self.reachability.hasNetworkRoute
                }
            }

            // Nothing may `await` between reading the cancellation and writing
            // down what it decides. Both run on the main actor, so a Recover
            // arriving in such a gap would act on an outcome not yet stored.
            let normalized = TranscriptContent.normalized(result.text)
            if isSilenced(run: run) {
                if let normalized {
                    record.text = normalized
                    record.detectedLanguageCode = result.languageCode
                    record.transcriptionState = .succeeded
                    record.errorMessage = nil
                    AudioRecorder.delete(relativePath: recording.relativePath)
                    record.pendingAudioRelativePath = nil
                    canceledTranscription?.outcome = .transcript(normalized)
                    Self.dictationLog.notice("dictation parked run=\(run, privacy: .public) outcome=transcript")
                } else {
                    // Kept as a canceled row holding its audio rather than
                    // discarded the way an uncanceled empty result is: See
                    // History has to find something, and Retry there transcribes
                    // like any other row instead of replaying a lost verdict.
                    record.transcriptionState = .canceled
                    canceledTranscription?.outcome = .noWords
                    Self.dictationLog.notice("dictation parked run=\(run, privacy: .public) outcome=noWords")
                }
                try? modelContext.save()
                return
            }
            guard let transcript = normalized else {
                discardNoContent(record: record, recording: recording, wasRetry: delivery == .copy)
                return
            }

            // The pill goes first, before anything is written down. Two saves and
            // a synchronous file delete used to run in front of it, and with a
            // history of any size each save re-runs the window's unbounded
            // queries on this thread — which both delayed the dismissal and ate
            // its fade, since an animation whose main thread is blocked draws no
            // intermediate frames. Nothing here has to reach disk before the pill
            // leaves; the record is held in memory either way.
            let transcriptReady = ContinuousClock().now
            // A limit-stopped dictation is never pasted: it is the one ending
            // where the user may not be at the cursor, or at the Mac at all.
            let pastes = delivery == .automaticPaste && stoppedAtLimit == nil
            if pastes { setPhase(.idle) }
            Self.dictationLog.notice(
                "dictation pill released run=\(run, privacy: .public) transcriptToPillMs=\(transcriptReady.elapsedMilliseconds, privacy: .public)"
            )

            let writeStarted = ContinuousClock().now
            record.text = transcript
            record.detectedLanguageCode = result.languageCode
            record.transcriptionState = .succeeded
            record.errorMessage = nil
            record.pendingAudioRelativePath = nil
            try modelContext.save()
            let saveMs = writeStarted.elapsedMilliseconds

            // Off this thread. Removing a file is not something a dictation waits
            // on and not something the pill's fade should be blocked behind.
            let retiredAudio = recording.relativePath
            Task.detached(priority: .utility) { AudioRecorder.deleteOffMainThread(relativePath: retiredAudio) }
            Self.dictationLog.notice(
                "dictation persisted run=\(run, privacy: .public) saveMs=\(saveMs, privacy: .public)"
            )

            if pastes {
                await deliverTranscript(transcript, record: record)
            } else if delivery == .automaticPaste {
                copy(record)
                setPhase(.dictationCopied(text: transcript, message: Self.copiedInsteadOfPastingMessage))
            } else {
                copy(record)
                try modelContext.save()
                setPhase(.transcriptCopied)
            }
            if model.provider.reportsCredits {
                preferences.apiCreditsExhausted = false
                Task { [weak self] in await self?.refreshSubscriptionUsage() }
            }
        } catch {
            // Canceled and then failed. Same rule as a canceled success: write
            // it down, say nothing. The row keeps its audio, so Recover — or
            // Retry in History later — can transcribe it afresh.
            if isSilenced(run: run) {
                record.transcriptionState = .canceled
                record.errorMessage = error.localizedDescription
                try? modelContext.save()
                canceledTranscription?.outcome = .failed(error.localizedDescription)
                Self.dictationLog.notice("dictation parked run=\(run, privacy: .public) outcome=failed")
                return
            }
            playFeedback(.dictationDidNotLand)
            record.transcriptionState = .failed
            record.errorMessage = error.localizedDescription
            try? modelContext.save()
            if let scribeError = error as? ScribeError, scribeError.invalidatesAPIKey {
                // One refused request is not a dead key, and marking it invalid
                // here blocks every later dictation before it can find out
                // otherwise. `validateStoredAPIKey` costs no credit and is the
                // only thing that writes `.invalid`; its own refresh raises the
                // credentials pill if the key really is gone.
                setPhase(.transcriptionFailed(error.localizedDescription))
                validateStoredAPIKey()
            } else if case ScribeError.insufficientCredits = error {
                preferences.apiCreditsExhausted = true
                // Do not: read this back out of `credentialReadiness`. That goes
                // through `creditsWarningApplies`, which drops the exhaustion once
                // the cached `resetAt` is behind now — so the readiness set on the
                // line above came back `.ready`, and the pill answered a failed
                // dictation with "Ready" and "Scriber is ready to dictate." The
                // request that just came back refused is the evidence here, not
                // a date fetched at some earlier point.
                lastObservedCredentialReadiness = .creditsExhausted
                setPhase(.credentialsUnusable(.creditsExhausted))
            } else {
                setPhase(.transcriptionFailed(error.localizedDescription))
            }
        }
    }

    /// The provider returned a transcript with no words in it. The dictation is
    /// discarded, since an empty history row would be noise, but not silently: a
    /// dead or wrongly selected input is the likeliest cause and the user needs to
    /// be able to tell "no words" from "nothing happened".
    /// Hands a finished transcript to whatever holds the cursor. Reached both by
    /// a dictation that ran to completion and by Recover on one that was
    /// canceled after its transcript had already arrived — the target is
    /// resolved here rather than when the recording started, so Recover lands
    /// the text wherever the user is standing when they press it.
    /// Callers take the pill down *before* awaiting this. Transcription is over
    /// the moment the text comes back, and putting `setPhase(.idle)` inside here
    /// left it behind an `await`: the pill could not begin leaving until the
    /// executor came back round, which is a delay between the text landing and
    /// the pill going that was not there before.
    private func deliverTranscript(_ transcript: String, record: DictationRecord) async {
        // The caller set the phase to idle before awaiting this, so the pill is
        // already gone and nothing else left says a dictation is still finishing.
        // Without this flag `phase.acceptsRecordingStart` lets a press through
        // for the whole delivery — a fifth of a second when it lands, and the
        // full confirmation second when it does not, which is the window before
        // the recovery panel appears. A dictation must not begin inside it.
        isDeliveringTranscript = true
        defer { isDeliveringTranscript = false }
        let deliveryStarted = ContinuousClock().now
        let delivery = await paste.insert(transcript)
        // The whole delivery as the user experiences it: from the pill
        // leaving to the outcome being known. `PasteService`'s `elapsedMs`
        // covers only the keystroke onwards, so a delivery made slow by
        // target discovery rather than by the destination shows up here and
        // nowhere else — which is what this measured when it was added.
        Self.deliveryLog.notice(
            "delivery handoff idleToOutcomeMs=\(deliveryStarted.duration(to: ContinuousClock().now).pillMilliseconds, privacy: .public)"
        )
        switch delivery {
        case .inserted:
            record.deliveryState = .pasted
            returnToIdle()
            // After the pill rather than before. Measured at 1 ms against a
            // history of 1,255 dictations, so this is ordering for its own
            // sake — UI first, disk second — not a fix for anything.
            try? modelContext.save()
        case .refusedSecureField:
            copy(record)
            try? modelContext.save()
            // This one does sound. Every other delivery outcome is either
            // what the user asked for or a reminder they forgot a cursor;
            // this is Scriber declining to do what was asked, next to a
            // password box, and it deserves the same alert the other
            // warnings use.
            playFeedback(.dictationDidNotLand)
            setPhase(.dictationBlockedBySecureField(
                text: transcript,
                message: "Secure field detected, not pasted. Paste with ⌘V if you wish."
            ))
        case .noEditableTarget(let message), .failed(let message):
            // Nothing took the transcript, so it is still on the clipboard
            // where `PasteService` left it. `copy` records that in history
            // and makes the clipboard state explicit rather than implied.
            //
            // No sound. This is a reminder that the user forgot a cursor,
            // not a warning that something went wrong, and the pill is a
            // large tinted panel that sits for five seconds. Sound is kept
            // for the outcomes the user could not have caused.
            copy(record)
            record.errorMessage = message
            try? modelContext.save()
            setPhase(.dictationCopied(text: transcript, message: message))
        }
    }

    private func discardNoContent(
        record: DictationRecord,
        recording: CompletedRecording,
        wasRetry: Bool = false
    ) {
        let duration = recording.duration
        AudioRecorder.delete(relativePath: recording.relativePath)
        modelContext.delete(record)
        try? modelContext.save()
        currentRecord = nil
        currentRecording = nil
        endOtherAudioMuting()
        pill.setPreferredScreen(nil)
        shortcuts.setMode(.idle)
        // A deliberate retry is always answered. Its duration says nothing about
        // intent — the recording was made at some earlier time, and pressing
        // Retry is the question being asked now.
        guard !wasRetry else {
            playFeedback(.dictationDidNotLand)
            setPhase(.retryFoundNoWords)
            return
        }
        // Short enough to have been a change of mind: the natural end of a held
        // dictation is letting go, and being told there were no words in one is
        // an answer to a question the user withdrew.
        guard RecordingCancellationPolicy.reportsMissingSpeech(elapsed: duration) else {
            Self.dictationLog.notice("dictation noWords closed quietly")
            feedbackSounds.fadeOut()
            returnToIdle()
            return
        }
        playFeedback(.dictationDidNotLand)
        setPhase(.noSpeechDetected)
    }

    func openMicrophoneInputSettings() {
        retireRestingNotice()
        openSettingsWindow(destination: .microphone)
    }

    private func cancelRecording() {
        guard case .recording = phase else { return }
        // Do not: keep this recording. An input whose volume is zero has nothing
        // in it worth retrying, whatever its first seconds happened to capture
        // while the audio unit was still awake.
        if refusesForZeroInputVolume {
            refusesForZeroInputVolume = false
            meterTask?.cancel()
            meterTask = nil
            endOtherAudioMuting()
            recorder.cancel()
            presentZeroInputVolume()
            return
        }
        let elapsed = elapsedSincePress
        meterTask?.cancel()
        meterTask = nil
        endOtherAudioMuting()
        if elapsed < RecordingCancellationPolicy.recoveryThreshold {
            recorder.cancel()
            // `fn` doubles as the modifier half of other shortcuts, so this fires on
            // presses aimed at something else entirely. Those close in silence.
            guard !RecordingCancellationPolicy.isMisclick(elapsed: elapsed) else {
                feedbackSounds.fadeOut()
                returnToIdle()
                return
            }
            shortcuts.setMode(.idle)
            playFeedback(.dictationCanceled)
            showMessage("Canceled")
            return
        }
        shortcuts.setMode(.busy)
        Task { [weak self] in
            guard let self else { return }
            do {
                let completed = try await recorder.stop()
                retainCanceledRecording(completed)
            } catch {
                shortcuts.setMode(.idle)
                showFailure(failureText(for: error))
            }
        }
    }

    private func cancelHeldRecordingForTypingIfNeeded() {
        guard gate.cancelsForTyping(elapsed: elapsedSincePress) else { return }
        apply(gate.apply(.cancelRequested))
    }

    /// The input device went away while the microphone was open. AVFoundation
    /// closes the file itself when that happens and reports it finished, so the
    /// dictation ends here rather than running on against an input that is gone
    /// — and what was captured is kept and offered, because the words already
    /// spoken are the whole of what the user wanted from it.
    private func endDictationLosingItsInput(_ completed: CompletedRecording?, deviceName: String) {
        guard case .recording = phase else {
            // A stop or a cancel got here first and owns this dictation's ending.
            // Only a recording still on screen has anything left to end.
            if let completed { AudioRecorder.deleteOffMainThread(relativePath: completed.relativePath) }
            return
        }
        _ = gate.apply(.endedByDevice)
        meterTask?.cancel()
        meterTask = nil
        endOtherAudioMuting()
        shortcuts.setMode(.idle)
        pill.setPreferredScreen(nil)
        // Known and unfixed: this cue makes macOS wash the whole screen white for
        // about a second — a 32% white layer over everything, menu bar included,
        // rising in 66 ms and fading over 600. It is macOS's own doing and is left
        // alone rather than suppressed. Measured on a screen recording, and
        // isolated by elimination: it needs Scriber dictating (an input device
        // dying under the Settings meter draws nothing), it is not the mute tap
        // (off throughout), and turning **Play sounds while dictating** off stops
        // it every time. An alert on a healthy route does not do it, so what draws
        // it is this cue reaching an audio route that is collapsing — which is
        // every disconnect, because the output goes with the input on one headset.
        //
        // Every ending but a cancellation reaches the same alert, so this is not
        // the only way to see it: no words or no signal on a headset that is
        // disconnecting gets there too. Accepted deliberately — playing a sound
        // the user chose away from is the worse of the two.
        playFeedback(.dictationDidNotLand)
        Self.dictationLog.notice(
            "dictation ended by device kept=\(completed != nil, privacy: .public)"
        )

        // Judged by the same thresholds as every other recording: a partial too
        // brief or too quiet to transcribe is not made offerable by the reason it
        // ended. It is still said out loud, where a slipped finger is not — a
        // device that vanished is not something the user did, and silence leaves
        // them pressing the shortcut again into the same dead input.
        guard let completed,
              !RecordingCancellationPolicy.isMisclick(elapsed: completed.duration),
              completed.detectedSignal
        else {
            if let completed { AudioRecorder.deleteOffMainThread(relativePath: completed.relativePath) }
            showMessage("Microphone “\(deviceName)” disconnected")
            return
        }

        let record = DictationRecord(
            id: completed.id,
            durationSeconds: completed.duration,
            transcriptionState: .failed,
            errorMessage: "The microphone disconnected before this dictation finished.",
            pendingAudioRelativePath: completed.relativePath
        )
        modelContext.insert(record)
        do {
            try modelContext.save()
            currentRecord = record
            currentRecording = completed
            setPhase(.inputDisconnected)
        } catch {
            showFailure(failureText(for: error), playTerminalFeedback: false)
        }
    }

    private func retainCanceledRecording(_ completed: CompletedRecording) {
        guard RecordingCancellationPolicy.retainsAudio(
            elapsed: completed.duration,
            detectedSignal: completed.detectedSignal
        ) else {
            AudioRecorder.delete(relativePath: completed.relativePath)
            shortcuts.setMode(.idle)
            playFeedback(.dictationCanceled)
            showMessage("Canceled")
            return
        }
        let record = DictationRecord(
            id: completed.id,
            durationSeconds: completed.duration,
            transcriptionState: .canceled,
            errorMessage: "Canceled before transcription.",
            pendingAudioRelativePath: completed.relativePath
        )
        modelContext.insert(record)
        do {
            try modelContext.save()
            currentRecord = record
            currentRecording = completed
            shortcuts.setMode(.idle)
            playFeedback(.dictationCanceled)
            setPhase(.canceledTranscript)
        } catch {
            shortcuts.setMode(.idle)
            showFailure(failureText(for: error))
        }
    }

    /// Escape during transcription. The request already sent is left alone —
    /// the provider bills it whether or not the answer is read — but no further
    /// attempt is made, and whatever comes back is parked rather than delivered.
    private func cancelTranscriptionInFlight() {
        // A live run is required, not merely a pill that says there is one.
        // Offering Recover against a request that already finished leaves the
        // button waiting on something that will never call back.
        guard case .transcribing = phase, let record = currentRecord,
              let run = liveTranscriptionRun else {
            returnToIdle()
            return
        }
        let interrupted = phase
        silence(run: run)
        stoppedAtLimit = nil
        Self.dictationLog.notice(
            "dictation canceled run=\(run, privacy: .public) delivery=\(self.liveTranscriptionDelivery == .copy ? "copy" : "paste", privacy: .public)"
        )
        // Recorded now rather than when the request lands, so a quit in between
        // leaves a canceled row holding its audio instead of a transcribing one.
        record.transcriptionState = .canceled
        record.errorMessage = "Canceled before the transcript arrived."
        try? modelContext.save()

        // A History retry was only ever going to reach the clipboard, and the user
        // canceling one is looking at the window that holds the row. There is no
        // paste to prevent and nothing to offer, so it stops in silence and the
        // row's own Retry stays where it is. The request still finishes and still
        // writes what it got.
        guard liveTranscriptionDelivery != .copy else {
            returnToIdle()
            canceledTranscription = CanceledTranscription(
                run: run, recordID: record.id, interruptedPhase: interrupted
            )
            return
        }

        canceledTranscription = CanceledTranscription(
            run: run, recordID: record.id, interruptedPhase: interrupted
        )
        pill.setPreferredScreen(nil)
        if gate.isIdle { shortcuts.setMode(.idle) }
        playFeedback(.dictationCanceled)
        setPhase(.canceledTranscript)
    }

    /// The Recover button, for both kinds of cancellation. A dictation canceled
    /// before its request went out has only one thing it can do; one canceled
    /// after has four, decided by `CanceledTranscriptionOutcome`.
    private func recoverCanceledDictation() {
        guard let record = currentRecord, let recording = currentRecording else {
            showMessage("Recording unavailable")
            return
        }
        guard let canceled = canceledTranscription, canceled.recordID == record.id else {
            retranscribeCanceledDictation(record)
            return
        }
        Self.dictationLog.notice(
            "dictation recover run=\(canceled.run, privacy: .public) outcome=\(canceled.outcome.label, privacy: .public)"
        )
        switch canceled.outcome.recovery {
        // Clearing this un-silences the request still in flight: the next thing
        // it does reaches the pill normally, and it delivers as it always would.
        case .waitForTranscript:
            // Only worth waiting for while the run is still going. If it ended
            // without recording its outcome, transcribe afresh rather than sit on
            // a Transcribing… pill nothing will ever take down.
            guard liveTranscriptionRun == canceled.run else {
                canceledTranscription = nil
                retranscribeCanceledDictation(record)
                return
            }
            canceledTranscription = nil
            silencedRuns.remove(canceled.run)
            record.transcriptionState = .transcribing
            record.errorMessage = nil
            try? modelContext.save()
            retryingRecordID = record.id
            shortcuts.setMode(.busy)
            // The phase Escape interrupted, not a fabricated first attempt. A run
            // on its third attempt drew the compact pill for one moment and the
            // real one the next, which read as the pill breaking.
            setPhase(canceled.interruptedPhase)
        case .deliver(let transcript):
            canceledTranscription = nil
            setPhase(.idle)
            Task { await deliverTranscript(transcript, record: record) }
        case .reportNoWords:
            canceledTranscription = nil
            discardNoContent(record: record, recording: recording)
        case .transcribeAgain:
            canceledTranscription = nil
            retranscribeCanceledDictation(record)
        }
    }

    private func retranscribeCanceledDictation(_ record: DictationRecord) {
        guard record.transcriptionState == .canceled || record.transcriptionState == .failed,
              currentRecording != nil else {
            showMessage("Recording unavailable")
            return
        }
        guard canUseConfiguredAPIKey() else { return }
        record.transcriptionState = .transcribing
        record.errorMessage = nil
        try? modelContext.save()
        // Marks the record as a deliberate re-transcription rather than a fresh
        // one, so history keeps showing the row it already had instead of hiding
        // it for the duration. Cleared by `transcribeCurrentRecord`.
        retryingRecordID = record.id
        shortcuts.setMode(.busy)
        setPhase(.transcribing(attempt: 1, retryDelay: nil))
        Task { await transcribeCurrentRecord(delivery: .automaticPaste) }
    }

    @discardableResult
    private func dismissVisiblePill() -> Bool {
        switch phase.pillDismissalAction(isPresented: pill.isPresented) {
        case .passThrough:
            return false
        case .cancelRecording:
            apply(gate.apply(.cancelRequested))
        case .cancelTranscription:
            cancelTranscriptionInFlight()
        case .dismiss:
            returnToIdle()
        }
        return true
    }

    private func retryCurrentFailure() {
        guard let currentRecord else { return }
        if case .noInternetConnection = phase {
            retranscribeCanceledDictation(currentRecord)
            return
        }
        retry(currentRecord)
    }

    private func canUseConfiguredAPIKey() -> Bool {
        guard !isCheckingStoredAPIKey else {
            showMessage("Checking API key…")
            return false
        }
        let readiness = credentialReadiness
        // Exhausted credits do not refuse a dictation, for the same reason being
        // offline does not: the recording is worth taking whether or not it can
        // be transcribed now, and it is kept in History to be retried when it
        // can. Refusing here also meant a cached reading could lock the user out
        // of an account whose credits had already reset, since nothing recomputes
        // it on a clock.
        guard readiness.isReady || readiness == .creditsExhausted else {
            // An attempted dictation always reports its own blocker, even while a
            // permission problem is outranking the credential pill elsewhere.
            credentialRecoveryPresentationPending = false
            lastObservedCredentialReadiness = readiness
            setPhase(.credentialsUnusable(readiness))
            return false
        }
        return true
    }

    private func canUseHistoryStorage() -> Bool {
        guard persistenceAvailable else {
            showFailure(
                "Dictation history could not be opened. Quit and reopen Scriber.",
                playTerminalFeedback: false
            )
            return false
        }
        return true
    }

    private func presentPendingPermissionRecoveryIfPossible() {
        guard permissionRecoveryPresentationPending,
              preferences.onboardingDismissed,
              !permissionReadiness.isReady,
              !phase.isBusy else { return }
        permissionRecoveryPresentationPending = false
        setPhase(.permissionsRequired(permissionReadiness.missingPermissions))
    }

    /// A dictation that ended with no history row behind it. Every caller is a
    /// failure before `finishRecording` inserts one, so there is nothing to
    /// retry and nothing for See History to open — which is why this is a
    /// `.dictationFailed` and not the transcription failure it used to be.
    private func showFailure(_ message: String, playTerminalFeedback: Bool = true) {
        endOtherAudioMuting()
        if playTerminalFeedback { playFeedback(.dictationDidNotLand) }
        shortcuts.setMode(.idle)
        setPhase(.dictationFailed(message))
    }

    /// The whole of what an error has to say, because this pill is the only place
    /// it will ever be said.
    ///
    /// Platform: `localizedDescription` is a *title* on the system's own errors.
    /// AVFoundation answers a recording that could not start with "Cannot
    /// Record" and puts the sentence explaining it in
    /// `localizedRecoverySuggestion`, so passing the description alone shows
    /// nine characters of nothing.
    ///
    /// Measured: `localizedFailureReason` is deliberately not used. Cocoa builds
    /// its description out of the reason already — error 513 reads "The file
    /// couldn't be saved because you don't have permission" against a reason of
    /// "You don't have permission" — so appending it says the same thing twice.
    /// Only the recovery suggestion adds anything, on both families.
    private func failureText(for error: Error) -> String {
        let error = error as NSError
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let suggestion = error.localizedRecoverySuggestion?
            .trimmingCharacters(in: .whitespacesAndNewlines), !suggestion.isEmpty,
            suggestion != description else { return description }
        let separator = description.last.map { ".!?…".contains($0) } == true ? " " : ". "
        return description + separator + suggestion
    }

    private func playFeedback(_ cue: DictationFeedbackCue) {
        guard preferences.playDictationFeedbackSounds else { return }
        // A limit-stopped dictation already sounded this at the stop.
        guard !(cue == .dictationDidNotLand && stoppedAtLimit != nil) else { return }
        // Do not: play the system alert while the mute is still up. macOS renders
        // it in another process, so the tap silences it — and after a Bluetooth
        // dictation the mute holds two seconds, long enough for an offline or
        // no-words failure to land inside it. Played early, it would come out
        // through the headset's trip out of call mode anyway.
        if cue == .dictationDidNotLand, pendingUnmute != nil {
            alertAwaitingUnmute = true
            return
        }
        feedbackSounds.play(cue)
    }

    /// Asks for System Audio Recording at the moment the user opts in, rather
    /// than during their next dictation — where the prompt arrives with the
    /// shortcut still held down and the answer is owed before anything moves.
    func requestOtherAudioAccess() {
        Task.detached {
            let status = OtherAudioMuteService.requestAccess()
            await MainActor.run { [weak self] in
                Self.permissionLog.notice("mute: access request status=\(status, privacy: .public)")
                _ = self
            }
        }
    }

    private func beginOtherAudioMuting() {
        // A dictation starting inside the settle delay keeps the tap it already
        // has, rather than tearing one down and building another.
        pendingUnmute?.cancel()
        pendingUnmute = nil
        alertAwaitingUnmute = false
        // Behind the recording rather than in front of it: building the tap is a
        // chain of blocking Core Audio calls, and a mute that is slow or fails
        // has no claim on how soon the pill appears.
        //
        // Known and unfixed: behind the recording is not clear of it. Building
        // the tap takes 40-180 ms with coreaudiod warm and about 1.9 s when its
        // component registry has gone cold, and for most of that longer window
        // the capture session drops the microphone's output — the file comes
        // back short by the same amount, so the user loses whatever they said.
        // Measured twice in three days of logs. `firstAudioAfterOpenMs` in the
        // dictation log is what names the next occurrence; nothing is known yet
        // about how to make the cold build cheap.
        Task { [weak self] in
            guard let self else { return }
            let outcome = await otherAudioMuting.beginMuting()
            // The Core Audio status, so a mute that quietly does nothing can be told
            // from one that works. Nothing here reads or reports any audio.
            switch outcome {
            case .muted, .alreadyMuted:
                Self.permissionLog.notice(
                    "mute: started outcome=\(String(describing: outcome), privacy: .public)"
                )
                otherAudioMuteStatus = nil
            case .unavailable(let status):
                // Nothing on screen: the audio that failed to stop is audible, and a
                // warning about it tells the user what they are already hearing.
                Self.permissionLog.error("mute: refused status=\(status, privacy: .public)")
            }
        }
    }

    /// The mute outlasts the recording by a moment, so other apps do not come
    /// back in the same instant the input stream closes.
    private func endOtherAudioMuting() {
        pendingUnmute?.cancel()
        // Do not: hold a pending unmute with the setting off. There is no tap to
        // outlast, and it would hold back the did-not-land cue for nothing.
        guard preferences.muteOtherAudioWhileDictating else {
            restoreOtherAudio()
            return
        }
        let bluetooth = recorder.lastRecordingInputWasBluetooth
        let delay = OtherAudioMutePolicy.restoreDelay(afterBluetoothInput: bluetooth)
        Self.permissionLog.notice(
            "mute: restoring in \(delay, privacy: .public)s bluetoothInput=\(bluetooth, privacy: .public)"
        )
        pendingUnmute = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.restoreOtherAudio()
        }
    }

    private func restoreOtherAudio() {
        pendingUnmute?.cancel()
        pendingUnmute = nil
        Task { [weak self] in
            guard let self else { return }
            report(unmuting: await otherAudioMuting.endMuting())
            if alertAwaitingUnmute {
                alertAwaitingUnmute = false
                feedbackSounds.play(.dictationDidNotLand)
            }
        }
    }

    /// Termination has no later turn to finish in, so this one blocks. A tap that
    /// outlives the process leaves the Mac silent with nothing left to fix it.
    private func restoreOtherAudioBeforeTerminating() {
        pendingUnmute?.cancel()
        pendingUnmute = nil
        report(unmuting: otherAudioMuting.endMutingImmediately())
    }

    private func report(unmuting outcome: OtherAudioUnmutingOutcome) {
        switch outcome {
        case .restored:
            if otherAudioMuteStatus == .unableToRestore {
                otherAudioMuteStatus = nil
            }
        case .alreadyRestored:
            break
        case .unavailable:
            otherAudioMuteStatus = .unableToRestore
        }
    }

    private func showMessage(_ message: String) {
        setPhase(.message(message))
    }

    private func showTransientMessage(_ message: String) {
        let retainedPhase = phase
        let retainedLimit = pill.model.stoppedAtLimit
        pill.update(.message(message), autoDismiss: false)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, self.phase == retainedPhase else { return }
            self.pill.update(retainedPhase, stoppedAtLimit: retainedLimit)
        }
    }

    /// Takes down a notice about a dictation that already ended, because the
    /// action it offered has just been taken and the window answers it from here.
    ///
    /// Only the pill's own actions reach this. Command-comma, the menu bar item,
    /// and the toolbar's warning open the same windows and leave the pill alone:
    /// opening a window says nothing about the dictation a notice reports, and a
    /// canceled-dictation pill would otherwise have its Undo thrown away by a
    /// trip to Settings.
    ///
    /// A dictation still in flight is never ended here, so do not drop the guard.
    /// `returnToIdle` takes the pill down and leaves the recorder running, and the
    /// next press then stops and transcribes the orphan.
    private func retireRestingNotice() {
        guard gate.isIdle else { return }
        returnToIdle()
    }

    /// When the press that began this dictation arrived.
    ///
    /// The cancellation thresholds count from the press, not from the microphone
    /// opening, and they cannot read `phase` — the meter no longer publishes into
    /// it, so its elapsed time is frozen at the last material change. The pill
    /// keeps its own clock, which is what the user sees.
    private var recordingStartedAt: Date?

    /// When the press that is about to open a dictation arrived. Diagnostic only,
    /// and read once — see the start timing line in `beginRecording`.
    private var lastShortcutPressAt: ContinuousClock.Instant?

    /// Whether a finished dictation is still being handed to another app. True
    /// only between the pill leaving and the delivery outcome being known.
    private var isDeliveringTranscript = false

    private var elapsedSincePress: TimeInterval {
        guard let recordingStartedAt else { return 0 }
        return Date.now.timeIntervalSince(recordingStartedAt)
    }

    private func returnToIdle() {
        recordingStartedAt = nil
        stoppedAtLimit = nil
        endOtherAudioMuting()
        // The parked outcome belongs to the pill that offered Recover. Once that
        // pill is gone the row in history is the only route back, which is the
        // point: nothing about a cancellation is remembered beyond the offer.
        canceledTranscription = nil
        pill.setPreferredScreen(nil)
        shortcuts.setMode(.idle)
        setPhase(.idle)
    }

    /// A notice that times out leaves `phase` as it was, so an update step that
    /// only waited on the user is retired here as well as in `setPhase`.
    private func pillPresentationChanged(_ presented: Bool) {
        isPillPresented = presented
        if !presented, case .update(let step) = phase, !step.isWorking {
            onUpdatePillRetired?()
        }
    }

    private func setPhase(_ phase: AppPhase) {
        // Do not: retire before this phase is set. Retiring ends the flow, and an
        // ended flow asks for `.idle` while `.update` is still the phase, which
        // would land on top of the phase being set here.
        let retiresUpdate: Bool = {
            guard case .update(let step) = self.phase, !step.isWorking else { return false }
            return !phase.isUpdate
        }()
        defer { if retiresUpdate { onUpdatePillRetired?() } }
        // The meter re-enters here ten times a second with a fresh level and
        // elapsed time. `ObservableObject` publishes per object, and `AppRuntime`
        // forwards this one's `objectWillChange` to every view holding it, so a
        // tick that changes only the pill's numbers re-lays out the menu bar and
        // every open window — about 42% of a core on an M4 through a dictation,
        // against 2% for the capture itself.
        //
        // So this property's level and elapsed time are stale for the length of a
        // recording, and the pill draws them from its own model instead. Anything
        // needing either live takes it as a parameter — do not read them here.
        if !Self.differsOnlyByMeter(phase, self.phase) { self.phase = phase }
        // Before the phase, so the credits pill has its reset date by the time it
        // draws rather than a frame later.
        if case .credentialsUnusable(.creditsExhausted) = phase {
            pill.model.creditsResetAt = creditsResetAt
        }
        // A limit stop belongs to the ending it produced and to nothing after,
        // so the first phase past transcription takes it.
        var limit: TimeInterval?
        switch phase {
        case .idle, .recording, .transcribing: break
        default:
            limit = stoppedAtLimit
            stoppedAtLimit = nil
        }
        pill.update(phase, stoppedAtLimit: limit)
    }

}


private extension Duration {
    var pillMilliseconds: Int {
        Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
    }

    var timeInterval: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

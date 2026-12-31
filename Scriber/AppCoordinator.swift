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
    /// Opens Settings on Permissions (unlike `.settings`, which preserves the current tab).
    case permissions
}

struct MainWindowRequest: Equatable {
    let id = UUID()
    let destination: MainWindowDestination
}

/// Shared because SwiftUI creates `AppDelegate` without passing the coordinator.
@MainActor
enum ShortcutConfigurationCapture {
    static var isActive = false
}

@MainActor
final class AppCoordinator: ObservableObject {
    /// Slow fallback for permission changes macOS does not announce.
    private static let permissionPollInterval: TimeInterval = 5

    /// Shares `PasteService`'s category so one capture shows the whole delivery.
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
    @Published private(set) var updateStep: UpdateFlowStep?
    /// Separate from `phase`, which retains a notice value after auto-dismiss.
    @Published private(set) var isPillPresented = false
    var onUpdatePillAction: ((UpdatePillAction) -> Void)?
    /// Fires when a non-working update pill is dismissed, times out, or is replaced.
    var onUpdatePillRetired: (() -> Void)?
    @Published private(set) var accessibilityAccess: AccessibilityAccessState = AccessibilityTrust.current
    var accessibilityGranted: Bool { accessibilityAccess.isFull }
    @Published private(set) var microphoneGranted = AudioRecorder.microphoneAuthorized
    @Published private(set) var microphonePermissionState = AudioRecorder.microphonePermissionState
    @Published private(set) var launchAtLoginState = LaunchAtLoginService.state
    @Published private(set) var audioInputDevices = AudioRecorder.availableInputDevices()
    /// Deliberately not `@Published`: updates at 10 Hz and would re-render all coordinator observers.
    let microphoneLevel = AudioLevelSource()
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
    /// Tracks requested recording state while a session is still opening and `phase` lags behind.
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
    /// Holds a zero-volume result that arrives before the session finishes opening.
    private var pendingInputVolumeReading: InputVolumeReading?
    private var refusesForZeroInputVolume = false
    /// Non-nil when stopped at duration limit: transcript copies instead of pasting and skips the ending cue.
    private var stoppedAtLimit: TimeInterval?

    static let copiedInsteadOfPastingMessage = "Copied to clipboard instead of pasting"

    /// Debug builds accept `--debug-recording-limit <seconds>` because `--ui-testing` cannot dictate.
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

    /// In-memory parking slot for a billed request canceled after sending; lives only with its pill.
    private struct CanceledTranscription {
        /// Keyed by run, not record ID, so a later retry of the same record is never silenced.
        let run: Int
        let recordID: UUID
        let interruptedPhase: AppPhase
        var outcome: CanceledTranscriptionOutcome = .stillRunning
    }

    private var canceledTranscription: CanceledTranscription?

    /// Kept separate from `canceledTranscription` and as a set: dismissing the pill or starting
    /// a new run must not un-silence an older run still backing off.
    private var silencedRuns: Set<Int> = []

    private func silence(run: Int) {
        silencedRuns.insert(run)
    }

    private var transcriptionRun = 0

    /// Authoritative in-flight run; `nil` even if `phase` is stale.
    private var liveTranscriptionRun: Int?

    private var liveTranscriptionDelivery: RetryDelivery?

    private func isSilenced(run: Int) -> Bool {
        silencedRuns.contains(run)
    }
    private var checkedStoredAPIKeyThisLaunch = false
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
    /// Distinct from `onboardingDismissed`, which Redo Setup clears.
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
        shortcuts.pillConsumesEscape = { [weak self] in
            guard let self else { return false }
            return phase.pillDismissalAction(isPresented: pill.isPresented) != .passThrough
        }
        shortcuts.onNonModifierKeyDown = { [weak self] in self?.cancelHeldRecordingForTypingIfNeeded() }
        shortcuts.onAvailabilityChanged = { [weak self] value in
            guard let self else { return }
            // Compare first: the service fires on every tap re-arm, not only on changes.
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

        // Derived inline because `@Published` emits on `willSet`, before the properties update.
        Publishers.CombineLatest(preferences.$onboardingDismissed, preferences.$onboardingStep)
            .map { dismissed, step in dismissed || step >= OnboardingStep.tryIt.rawValue }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] servicesEnabled in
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
            // Platform: `com.apple.accessibility.api` is undocumented and unreadable at post time,
            // so it is a hint only; the sleep, poll, and activation refresh provide correctness.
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

            // Platform: undocumented lock notifications; `NSWorkspace` session notifications
            // cover fast user switching only.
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
                        // Measured: skip `SMAppService` here (21-30 ms IPC stall every 5 s while idle);
                        // activation and Settings still refresh it.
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
                // Use emitted value: `@Published` fires on `willSet`, before the property updates.
                self?.discardExpiredDictations(keptFor: retention)
            }
            .store(in: &cancellables)

        if persistenceAvailable, servicesAllowed {
            // Undo does not survive relaunch, so held audio is unreachable now.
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

    var credentialReadiness: CredentialReadiness {
        let provider = preferences.transcriptionProvider
        return CredentialReadiness(
            provider: provider,
            apiKeyConfigured: preferences.keyConfigured(provider),
            apiKeyValidity: preferences.keyValidity(provider),
            apiCreditsExhausted: creditsWarningApplies
        )
    }

    private var creditsWarningApplies: Bool {
        preferences.transcriptionProvider.reportsCredits
            && CreditsReset.warns(
                exhausted: preferences.apiCreditsExhausted,
                resetAt: preferences.subscriptionUsage?.resetAt
            )
    }

    var isCheckingStoredAPIKey: Bool {
        isCheckingStoredAPIKey(for: preferences.transcriptionProvider)
    }

    func selectTranscriptionProvider(_ provider: TranscriptionProvider) {
        guard preferences.transcriptionProvider != provider else { return }
        preferences.transcriptionProvider = provider
        refreshCredentialRecovery(force: false)
    }

    var creditsResetAt: Date? { preferences.subscriptionUsage?.resetAt }

    func startServices() {
        // Every caller is past the setup steps that differ on a redo.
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
        // Measured: `SMAppService` IPC costs 21-48 ms (vs. 0 ms for the checks above);
        // hot paths must pass `refreshLaunchAtLogin: false`. Same assign-only-on-change rule.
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
        // Platform: macOS 27.3+ silently registers under "+ → Recently Requested" without opening Settings.
        if !trusted, ScriberPermission.usesProtectionOverrideFlow {
            openAccessibilitySettings()
        }
    }

    /// `activates` is required to order an already-open System Settings pane in front of Scriber.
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

    func openLoginItemsSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else { return }
        Self.openInSystemSettings(url)
    }

    func openSystemSoundSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") else { return }
        Self.openInSystemSettings(url)
    }

    /// Anchor is required; without it Privacy & Security opens at the top of the pane.
    func openSystemAudioPrivacySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"
        ) else { return }
        Self.openInSystemSettings(url)
    }

    @Published private(set) var inputVolumeReading: InputVolumeReading = .unknown
    private let inputVolumeMonitor = InputVolumeMonitor()
    /// Tracks caller intent separately from `isMicrophoneTestRunning` so leaving zero volume reopens it.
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

    /// Keeps the meter closed at zero volume: the built-in unit still emits audio while awake
    /// after system sounds, which would show false bars and pass setup unprompted.
    func startMicrophoneTest() {
        guard microphoneGranted, !phase.isBusy else { return }
        // Set `microphoneTestRequested` after `beginWatchingInputVolume()`: it invokes
        // `inputVolumeChanged` synchronously, which would otherwise open the meter twice (40-1900 ms).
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

    private func closeMicrophoneTest() {
        microphoneTestTask?.cancel()
        microphoneTestTask = nil
        recorder.stopMonitoring()
        microphoneLevel.reset()
        isMicrophoneTestRunning = false
    }

    func refreshAudioInputDevices() {
        // Check `isMicrophoneTestRunning`, not `microphoneTestTask != nil`: a failed run retains its task.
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

    /// Blocked while busy: resetting `onboardingStep` stops the shortcut tap that handles Escape.
    var canRestartOnboarding: Bool { !phase.isBusy }

    var hasDictationWorkInFlight: Bool {
        phase.isBusy || !gate.isIdle || liveTranscriptionRun != nil
            || retryingRecordID != nil || isDeliveringTranscript
    }

    var blocksUpdate: Bool {
        hasDictationWorkInFlight || (isPillPresented && !phase.isUpdate)
    }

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

    func restartOnboarding() {
        guard canRestartOnboarding else { return }
        isRedoingSetup = true
        preferences.onboardingDismissed = false
        preferences.onboardingStep = 0
        // Force SwiftUI to rebuild the reused window scene instead of resuming its last step.
        setupRunToken += 1
        // Route through `AppDelegate.showWindow` so onboarding activates in front of Settings.
        NSApp.setActivationPolicy(.regular)
        NotificationCenter.default.post(name: .openScriberOnboardingWindow, object: nil)
    }

    private func validateStoredAPIKeyOnce() {
        guard !checkedStoredAPIKeyThisLaunch else { return }
        validateStoredAPIKey()
    }

    /// Re-checks Keychain items without spending transcription credit.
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
                // Guard both so a superseded task cannot clear the replacement's state.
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
                    // Do not let stale cached exhaustion block a valid Speech-to-Text-only key.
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

    static func displayVersion(_ version: String) -> String { "v\(version)" }

    static let runningBuild =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"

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
            // Account usage uses a separate optional scope; rejection does not invalidate STT access.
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

    /// Always re-reads OS state: re-registering cannot revive an entry switched off in System Settings.
    func setLaunchAtLogin(_ enabled: Bool) throws {
        defer { launchAtLoginState = LaunchAtLoginService.state }
        try login.setEnabled(enabled)
    }

    func handle(_ action: ShortcutAction) {
        guard preferences.servicesEnabled else { return }
        // Measured: stamped at keypress for the start-timing log in `beginRecording`.
        if case .pressed = action { lastShortcutPressAt = ContinuousClock().now }
        if case .cancel = action {
            _ = dismissVisiblePill()
            return
        }
        // Ignore presses during delivery (200-400 ms) so a new dictation cannot race the previous paste.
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
        case .cancelPendingStart:
            meterTask?.cancel()
            meterTask = nil
            feedbackSounds.fadeOut()
            returnToIdle()
        }
    }

    /// Takes `servicesEnabled` explicitly because `@Published` subscribers fire on `willSet`.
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

    /// Separate from `setShortcutConfigurationCaptureActive`, which also claims Escape from Settings.
    func setSetupBeforeDictationStep(_ active: Bool) {
        shortcuts.setMatchingSuspended(active, for: .setupBeforeDictationStep)
    }

    private func setScreenLocked(_ locked: Bool) {
        shortcuts.setMatchingSuspended(locked, for: .screenLocked)
        let dismissed = locked && dismissVisiblePill()
        Self.permissionLog.notice(
            "shortcutMonitor: screenLocked=\(locked, privacy: .public) dismissedPill=\(dismissed, privacy: .public)"
        )
    }

    /// Bumped only on restart (not resume) so SwiftUI rebuilds the reused `Window` scene.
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

    func copy(_ record: DictationRecord) {
        copyToClipboard(record)
        record.deliveryState = .copied
        try? modelContext.save()
    }

    func copyToClipboard(_ record: DictationRecord) {
        guard let text = record.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func copyFromMenu(_ record: DictationRecord) {
        copyToClipboard(record)
        guard !hasDictationWorkInFlight, !isPillPresented else { return }
        pill.setPreferredScreen(nil)
        setPhase(.transcriptCopied)
    }

    /// Deletes immediately with inverse undo; returns `false` if still transcribing.
    @discardableResult
    func delete(_ record: DictationRecord, undoManager: UndoManager? = nil) -> Bool {
        // Guard on the record's own state (not `currentRecord`, which stays set after finish,
        // and not UI disabling, which lags queued clicks during main-thread stalls).
        guard record.transcriptionState != .transcribing else { return false }
        let snapshot = DeletedDictation(record: record)
        // Delete instead of leaving unheld audio in place, which orphan recovery would reimport.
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

    private func restore(_ snapshot: DeletedDictation, audioHeld: Bool, undoManager: UndoManager?) {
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

    /// Refetches by ID: Clear History or expiry may have deleted the model, which traps if read.
    private func deleteRestoredDictation(id: UUID, undoManager: UndoManager?) {
        let descriptor = FetchDescriptor<DictationRecord>(predicate: #Predicate { $0.id == id })
        guard let record = try? modelContext.fetch(descriptor).first else { return }
        delete(record, undoManager: undoManager)
    }

    /// Fetches directly so Settings avoids retaining the store (~5 MB). Saves once per record.
    func clearDictationHistory() {
        let transcribing = TranscriptionState.transcribing.rawValue
        let descriptor = FetchDescriptor<DictationRecord>(
            predicate: #Predicate { $0.transcriptionStateRaw != transcribing }
        )
        guard let records = try? modelContext.fetch(descriptor) else { return }
        for record in records { delete(record) }
    }

    func discardExpiredDictations() {
        discardExpiredDictations(keptFor: preferences.retainedAudioRetention)
    }

    /// Must check `persistenceAvailable`: the fallback in-memory store would treat all on-disk audio as orphaned.
    private func discardExpiredDictations(keptFor retention: RetainedAudioRetention) {
        guard persistenceAvailable else { return }
        let discarded = historyMaintenance.discardExpiredDictations(keptFor: retention)
        // Clear before any resting-pill Retry reads a deleted SwiftData model.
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

    /// Cleared after handling so re-showing the window does not re-select the tab.
    func consumeMainWindowRequest() {
        mainWindowRequest = nil
    }

    /// Legacy: menu bar's `SceneOpeners` now handles windowless launches; kept as fallback.
    func registerSettingsWindowOpener(_ opener: @escaping @MainActor () -> Void) {
        settingsWindowOpener = opener
    }

    func openSettingsWindow(destination: MainWindowDestination) {
        selectMainWindowDestination(destination)
        NSApp.setActivationPolicy(.regular)
        // Openers create the scene; the notification orders an existing window front and retries activation.
        settingsWindowOpener?()
        SceneOpeners.shared.openSettingsWindow?()
        NotificationCenter.default.post(name: .openScriberSettingsWindow, object: nil)
    }

    private func openMainWindow(destination: MainWindowDestination) {
        selectMainWindowDestination(destination)
        NSApp.setActivationPolicy(.regular)
        NotificationCenter.default.post(name: .openScriberMainWindow, object: nil)
        // Pill actions come from a nonactivating panel, so cooperative `activate(from:)` is ignored.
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
        // Always release the gate on early return, or later dictations are silently ignored until relaunch.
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
        // `-160` is the no-signal floor so the waveform renders flat before capture opens.
        recordingStartedAt = Date.now
        stoppedAtLimit = nil
        setPhase(.recording(mode: mode, elapsed: 0, untilLimit: Self.recordingLimit, level: -160))
        let afterPill = ContinuousClock().now
        // Measured: after the pill because `NSSound.play` blocks 8 ms awake, 45-49 ms waking the speaker.
        playFeedback(.dictationStarted)
        let afterFeedback = ContinuousClock().now
        // Measured: `pressToPillMs` is 8-19 ms warm (37 ms cold); keep this log to catch regressions.
        if let pressedAt = lastShortcutPressAt {
            Self.dictationLog.notice(
                "dictation start pressToPillMs=\(pressedAt.duration(to: afterPill).pillMilliseconds, privacy: .public) permissionsMs=\(pressedAt.duration(to: afterPermissions).pillMilliseconds, privacy: .public) micTestMs=\(afterPermissions.duration(to: afterMicrophoneTest).pillMilliseconds, privacy: .public) pillScreenMs=\(afterMicrophoneTest.duration(to: afterPillScreen).pillMilliseconds, privacy: .public) soundAfterPillMs=\(afterPill.duration(to: afterFeedback).pillMilliseconds, privacy: .public)"
            )
            lastShortcutPressAt = nil
        }
        // Fire-and-forget; never block the pill on network setup.
        if reachability.hasNetworkRoute {
            let provider = preferences.transcriptionProvider
            Task { [scribe] in await scribe.prepareConnection(to: provider) }
        }
        // Set mode at press, not open, so typing cancellation (e.g. fn+Delete) works while opening.
        shortcuts.setMode(mode == .held ? .held : .locked)
        handedOff = true
        startInputVolumeCheck()
        // Never cancel: canceling would not stop session open and could skip `.sessionOpened`/`.startFailed`, wedging the gate.
        Task { [weak self] in
            guard let self else { return }
            do {
                try await recorder.start(selection: preferences.audioInputSelection)
                apply(gate.apply(.sessionOpened))
            // Clears any pending unmute carried over from the previous dictation.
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

    /// Runs concurrently: usually 0.006 ms, but cold `coreaudiod` can stall for seconds.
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

    private func refuseForZeroInputVolume() {
        guard case .recording = phase else { return }
        refusesForZeroInputVolume = true
        apply(gate.apply(.cancelRequested))
        // Needed when the session is still opening: the gate abandons silently without calling `cancelRecording`.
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

    private func abandonOpenedSession() {
        recorder.cancel()
        // Do not wipe `.inputVolumeZero` when a refused session finishes opening.
        if case .inputVolumeZero = phase { return }
        feedbackSounds.fadeOut()
        returnToIdle()
    }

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
                // Measured: count from first sample buffer, not session open (cold coreaudiod can drop audio for up to 1.9 s).
                let firstAudioAt = recorder.firstAudioArrival()
                let elapsed = firstAudioAt.map { $0.duration(to: now).timeInterval } ?? 0
                // Normally 10-60 ms; large values point to the cold coreaudiod drop.
                if let firstAudioAt, !reportedFirstAudio {
                    reportedFirstAudio = true
                    Self.dictationLog.notice(
                        "dictation capture firstAudioAfterOpenMs=\(openedAt.duration(to: firstAudioAt).pillMilliseconds, privacy: .public)"
                    )
                }
                // Keep the limit on the open clock so a silent/dead mic cannot stay open forever.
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
                // Very short misclicks can throw in AVFoundation instead of returning empty.
                guard !RecordingCancellationPolicy.isMisclick(elapsed: elapsed) else {
                    feedbackSounds.fadeOut()
                    returnToIdle()
                    return
                }
                showFailure(failureText(for: error))
            }
        }
    }

    /// Plays after closing the mic so the cue does not record into the file.
    private func playLimitStopCue() {
        guard stoppedAtLimit != nil, preferences.playDictationFeedbackSounds else { return }
        feedbackSounds.play(.dictationDidNotLand)
    }

    private func finishRecording(_ completed: CompletedRecording) {
        do {
            // Fade out rather than cutting to avoid a speaker pop.
            guard !RecordingCancellationPolicy.isMisclick(elapsed: completed.duration) else {
                AudioRecorder.delete(relativePath: completed.relativePath)
                feedbackSounds.fadeOut()
                returnToIdle()
                return
            }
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
        // Clear prior offer so a timed-out cancel cannot silence a new run of the same recording.
        canceledTranscription = nil
        defer {
            silencedRuns.remove(run)
            // Only the live run restores idle shortcut mode, and only when the gate is idle
            // (a newer recording may already own the monitor while `liveTranscriptionRun` lags).
            if liveTranscriptionRun == run {
                liveTranscriptionRun = nil
                liveTranscriptionDelivery = nil
                retryingRecordID = nil
                if gate.isIdle { shortcuts.setMode(.idle) }
            }
        }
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
                await MainActor.run {
                    guard let self else { return false }
                    return !self.isSilenced(run: run) && self.reachability.hasNetworkRoute
                }
            }

            // Do not `await` between checking `isSilenced` and recording the parked outcome.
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
                    // Keep as canceled with audio so See History finds a retryable row.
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

            // Dismiss the pill before SwiftData saves and file deletion so heavy queries cannot delay the fade.
            let transcriptReady = ContinuousClock().now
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
                // Do not mark `.invalid` directly from one failed request; `validateStoredAPIKey` confirms without spending credit.
                setPhase(.transcriptionFailed(error.localizedDescription))
                validateStoredAPIKey()
            } else if case ScribeError.insufficientCredits = error {
                preferences.apiCreditsExhausted = true
                // Assign `.creditsExhausted` directly: `credentialReadiness` ignores exhaustion past cached `resetAt`.
                lastObservedCredentialReadiness = .creditsExhausted
                setPhase(.credentialsUnusable(.creditsExhausted))
            } else {
                setPhase(.transcriptionFailed(error.localizedDescription))
            }
        }
    }

    /// Callers must dismiss the pill (`setPhase(.idle)`) before awaiting so fade starts immediately.
    private func deliverTranscript(_ transcript: String, record: DictationRecord) async {
        // Keeps shortcut presses blocked while `phase` is already `.idle` during paste delivery.
        isDeliveringTranscript = true
        defer { isDeliveringTranscript = false }
        let deliveryStarted = ContinuousClock().now
        let delivery = await paste.insert(transcript)
        // Covers target discovery + paste; `PasteService`'s `elapsedMs` starts at the keystroke.
        Self.deliveryLog.notice(
            "delivery handoff idleToOutcomeMs=\(deliveryStarted.duration(to: ContinuousClock().now).pillMilliseconds, privacy: .public)"
        )
        switch delivery {
        case .inserted:
            record.deliveryState = .pasted
            returnToIdle()
            // After `returnToIdle()` for UI-first ordering (measured ~1 ms at 1,255 rows).
            try? modelContext.save()
        case .refusedSecureField:
            copy(record)
            try? modelContext.save()
            // Secure-field refusal warrants an alert cue, unlike missing-cursor reminders.
            playFeedback(.dictationDidNotLand)
            setPhase(.dictationBlockedBySecureField(
                text: transcript,
                message: "Secure field detected, not pasted. Paste with ⌘V if you wish."
            ))
        case .noEditableTarget(let message), .failed(let message):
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
        guard !wasRetry else {
            playFeedback(.dictationDidNotLand)
            setPhase(.retryFoundNoWords)
            return
        }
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
            // `fn` doubles as a modifier, so misclicks close silently.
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

    private func endDictationLosingItsInput(_ completed: CompletedRecording?, deviceName: String) {
        guard case .recording = phase else {
            if let completed { AudioRecorder.deleteOffMainThread(relativePath: completed.relativePath) }
            return
        }
        _ = gate.apply(.endedByDevice)
        meterTask?.cancel()
        meterTask = nil
        endOtherAudioMuting()
        shortcuts.setMode(.idle)
        pill.setPreferredScreen(nil)
        // Measured: playing this alert as a Bluetooth route collapses flashes the screen 32% white
        // (~1 s, macOS bug). Accepted so audio feedback still respects user preferences.
        playFeedback(.dictationDidNotLand)
        Self.dictationLog.notice(
            "dictation ended by device kept=\(completed != nil, privacy: .public)"
        )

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

    private func cancelTranscriptionInFlight() {
        // Require a live run, not just `.transcribing`, or Recover would wait forever.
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
        // Persist before returning so quitting mid-request leaves `.canceled`, not `.transcribing`.
        record.transcriptionState = .canceled
        record.errorMessage = "Canceled before the transcript arrived."
        try? modelContext.save()

        // History retries target the clipboard with the row already visible; no Recover pill needed.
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
        case .waitForTranscript:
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
            // Restore the interrupted phase instead of resetting the pill to attempt 1.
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
        // Keeps the existing row visible in History during re-transcription; cleared in `transcribeCurrentRecord`.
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
        // Allow dictating when credits are exhausted so audio is saved for retry (and stale `resetAt` never locks out).
        guard readiness.isReady || readiness == .creditsExhausted else {
            // Explicit attempt surfaces credential issues even while permission recovery outranks them passively.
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

    private func showFailure(_ message: String, playTerminalFeedback: Bool = true) {
        endOtherAudioMuting()
        if playTerminalFeedback { playFeedback(.dictationDidNotLand) }
        shortcuts.setMode(.idle)
        setPhase(.dictationFailed(message))
    }

    /// Platform: system errors put only a title in `localizedDescription` and details in `localizedRecoverySuggestion`.
    /// Measured: skip `localizedFailureReason` — Cocoa already embeds it in `localizedDescription`.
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
        guard !(cue == .dictationDidNotLand && stoppedAtLimit != nil) else { return }
        // Defer alert while muted: macOS renders it out-of-process so the tap silences it
        // (up to 2 s restore delay after Bluetooth input).
        if cue == .dictationDidNotLand, pendingUnmute != nil {
            alertAwaitingUnmute = true
            return
        }
        feedbackSounds.play(cue)
    }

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
        pendingUnmute?.cancel()
        pendingUnmute = nil
        alertAwaitingUnmute = false
        // Measured: building the tap takes 40-180 ms warm (~1.9 s cold `coreaudiod`), during which
        // capture can drop audio. Runs async so it never delays the pill; see `firstAudioAfterOpenMs`.
        Task { [weak self] in
            guard let self else { return }
            let outcome = await otherAudioMuting.beginMuting()
            switch outcome {
            case .muted, .alreadyMuted:
                Self.permissionLog.notice(
                    "mute: started outcome=\(String(describing: outcome), privacy: .public)"
                )
                otherAudioMuteStatus = nil
            case .unavailable(let status):
                Self.permissionLog.error("mute: refused status=\(status, privacy: .public)")
            }
        }
    }

    private func endOtherAudioMuting() {
        pendingUnmute?.cancel()
        // Do not hold a pending unmute when disabled or it delays did-not-land alerts.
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

    /// Synchronous because termination has no next turn; a leaked tap leaves the Mac silent.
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

    /// Guarded on `gate.isIdle` so `returnToIdle()` never drops the pill under an active recording.
    private func retireRestingNotice() {
        guard gate.isIdle else { return }
        returnToIdle()
    }

    /// Stamped at press: cancellation thresholds cannot read `phase`, whose elapsed freezes during metering.
    private var recordingStartedAt: Date?

    private var lastShortcutPressAt: ContinuousClock.Instant?

    private var isDeliveringTranscript = false

    private var elapsedSincePress: TimeInterval {
        guard let recordingStartedAt else { return 0 }
        return Date.now.timeIntervalSince(recordingStartedAt)
    }

    private func returnToIdle() {
        recordingStartedAt = nil
        stoppedAtLimit = nil
        endOtherAudioMuting()
        canceledTranscription = nil
        pill.setPreferredScreen(nil)
        shortcuts.setMode(.idle)
        setPhase(.idle)
    }

    /// Auto-dismiss leaves `phase` unchanged, so retire non-working update steps here too.
    private func pillPresentationChanged(_ presented: Bool) {
        isPillPresented = presented
        if !presented, case .update(let step) = phase, !step.isWorking {
            onUpdatePillRetired?()
        }
    }

    private func setPhase(_ phase: AppPhase) {
        // Defer retirement until after setting `phase`, or ending the flow writes `.idle` over the new phase.
        let retiresUpdate: Bool = {
            guard case .update(let step) = self.phase, !step.isWorking else { return false }
            return !phase.isUpdate
        }()
        defer { if retiresUpdate { onUpdatePillRetired?() } }
        // Measured: skipping meter-only writes avoids ~42% core SwiftUI re-layout on M4 (vs. 2% capture).
        // `phase`'s level/elapsed stay stale while recording; observers must read the pill model instead.
        if !Self.differsOnlyByMeter(phase, self.phase) { self.phase = phase }
        // Set before `pill.update` so the credits pill has its reset date on the first frame.
        if case .credentialsUnusable(.creditsExhausted) = phase {
            pill.model.creditsResetAt = creditsResetAt
        }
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

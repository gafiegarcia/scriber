import AppKit
import Combine
import Observation
import os
import Sparkle

/// Sparkle user driver and delegate; suppresses Sparkle's UI and decides when
/// verified updates may install.
@MainActor @Observable
final class SoftwareUpdater: NSObject {
    private(set) var offer: UpdateOffer = .none
    private(set) var isChecking = false
    private(set) var checkError: String?
    /// Active user-initiated menu update flow shown by the pill.
    private(set) var flow: UpdateFlowStep? {
        didSet { onFlowChanged?(flow) }
    }
    /// Mirrors `SPUUpdater.canCheckForUpdates` (false during background downloads).
    private(set) var canCheck = false

    @ObservationIgnored var onFlowChanged: ((UpdateFlowStep?) -> Void)?

    private static let log = Logger(subsystem: "com.gafiegarcia.scriber", category: "updates")
    private static let checkInterval: TimeInterval = 60 * 60 * 24
    private static let busyRetryInterval: TimeInterval = 2

    private let preferences: Preferences
    private let dictationWorkInFlight: () -> Bool
    @ObservationIgnored private var updater: SPUUpdater?
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()

    /// Cached because `showReady(toInstallAndRelaunch:)` does not pass the appcast item.
    @ObservationIgnored private var sessionUpdate: StagedUpdate?
    @ObservationIgnored private var installRequested = false
    @ObservationIgnored private var installsAtLaunch = false
    @ObservationIgnored private var immediateInstall: (() -> Void)?
    @ObservationIgnored private var waitingInstall: (lockBound: Bool, action: () -> Void)?
    @ObservationIgnored private var waitTimer: Timer?
    @ObservationIgnored private var screenLocked = false
    @ObservationIgnored private var informationOnlyURL: URL?
    /// Downloads then stops at Ready regardless of `automaticallyUpdate`.
    @ObservationIgnored private var flowStagesDownload = false

    init(preferences: Preferences, dictationWorkInFlight: @escaping () -> Bool) {
        self.preferences = preferences
        self.dictationWorkInFlight = dictationWorkInFlight
        super.init()
    }

    func start() {
        guard updater == nil else { return }
        noteLaunch()

        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        self.updater = updater
        apply(automaticallyUpdate: preferences.automaticallyUpdate)
        do {
            try updater.start()
        } catch {
            Self.log.error("updater did not start: \(error.localizedDescription, privacy: .public)")
            self.updater = nil
            return
        }

        updater.publisher(for: \.canCheckForUpdates, options: [.initial, .new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.canCheck = value }
            .store(in: &cancellables)

        preferences.onAutomaticallyUpdateChanged = { [weak self] isOn in
            self?.automaticallyUpdateChanged(isOn)
        }

        // Platform: undocumented notifications; the only lock-screen signal on macOS.
        DistributedNotificationCenter.default()
            .publisher(for: Notification.Name("com.apple.screenIsLocked"))
            .sink { [weak self] _ in Task { @MainActor in self?.screenLockChanged(true) } }
            .store(in: &cancellables)
        DistributedNotificationCenter.default()
            .publisher(for: Notification.Name("com.apple.screenIsUnlocked"))
            .sink { [weak self] _ in Task { @MainActor in self?.screenLockChanged(false) } }
            .store(in: &cancellables)

        if installsAtLaunch {
            Self.log.notice("an update staged by an earlier launch never installed; installing it now")
            updater.checkForUpdatesInBackground()
        }
    }

    func checkNow() {
        guard let updater, updater.canCheckForUpdates else { return }
        checkError = nil
        updater.checkForUpdates()
    }

    /// Stops at Available regardless of `automaticallyUpdate`.
    func beginCheckFlow() {
        guard let updater, updater.canCheckForUpdates, flow?.isWorking != true else { return }
        checkError = nil
        flowStagesDownload = false
        flow = .checking
        updater.checkForUpdates()
    }

    /// Downloads then stops at Ready regardless of `automaticallyUpdate`.
    func beginDownloadFlow() {
        guard let updater, flow?.isWorking != true,
              let version = offer.version ?? flow?.version else { return }
        if let informationOnlyURL {
            NSWorkspace.shared.open(informationOnlyURL)
            flow = nil
            return
        }
        guard updater.canCheckForUpdates else { return }
        checkError = nil
        flowStagesDownload = true
        flow = .downloading(version: version)
        offer = .downloading(version: version)
        updater.checkForUpdates()
    }

    /// Clears non-working steps only; in-flight work resumes reporting on its next step.
    func endFlow() {
        guard let flow, !flow.isWorking else { return }
        self.flow = nil
    }

    func install() {
        if let informationOnlyURL, case .available = offer {
            NSWorkspace.shared.open(informationOnlyURL)
            return
        }
        installWhenIdle(lockBound: false) { [weak self] in self?.installNow() }
    }

    private func installNow() {
        installRequested = true
        if let immediateInstall {
            immediateInstall()
            return
        }
        guard let updater else { return }
        // Active session reads `installRequested` in `showUpdateFound`/`showReady`.
        guard !updater.sessionInProgress else { return }
        if case .available(let version) = offer { offer = .downloading(version: version) }
        updater.checkForUpdates()
    }

    private func noteLaunch() {
        // Evaluate lazy launch flags before clearing `preferences.updateRelaunch` below.
        _ = AppLaunchConfiguration.relaunchesIntoStagedUpdate
        _ = AppLaunchConfiguration.updateRelaunch
        preferences.updateRelaunch = nil
        let running = AppCoordinator.runningBuild
        if let previous = preferences.lastLaunchedBuild, BuildNumber.isNewer(running, than: previous) {
            preferences.recentUpdate = RecentUpdate(version: AppCoordinator.runningVersion, date: Date())
        }
        preferences.lastLaunchedBuild = running

        guard let staged = preferences.stagedUpdate else { return }
        if staged.isPending(runningBuild: running), preferences.automaticallyUpdate {
            installsAtLaunch = true
        } else {
            preferences.stagedUpdate = nil
        }
    }

    private func apply(automaticallyUpdate isOn: Bool) {
        guard let updater else { return }
        // Still checks when auto-update is off so updates stay visible.
        updater.automaticallyChecksForUpdates = true
        updater.updateCheckInterval = Self.checkInterval
        updater.automaticallyDownloadsUpdates = isOn
    }

    private func automaticallyUpdateChanged(_ isOn: Bool) {
        apply(automaticallyUpdate: isOn)
        if isOn, case .available = offer, let updater, !updater.sessionInProgress {
            updater.checkForUpdatesInBackground()
        }
    }

    private func screenLockChanged(_ locked: Bool) {
        screenLocked = locked
        if locked {
            scheduleLockInstallIfReady()
        } else if waitingInstall?.lockBound == true {
            waitingInstall = nil
            waitTimer?.invalidate()
            waitTimer = nil
        }
    }

    private func scheduleLockInstallIfReady() {
        guard screenLocked, preferences.automaticallyUpdate, case .ready = offer else { return }
        installWhenIdle(lockBound: true) { [weak self] in self?.installNow() }
    }

    private func markStaged(_ update: StagedUpdate) {
        offer = .ready(version: update.version)
        if preferences.stagedUpdate != update { preferences.stagedUpdate = update }
        Self.log.notice("update \(update.version, privacy: .public) (\(update.build, privacy: .public)) staged")
        scheduleLockInstallIfReady()
    }

    /// Replaces any pending install; `lockBound` cancels if the screen unlocks first.
    private func installWhenIdle(lockBound: Bool, _ action: @escaping () -> Void) {
        waitingInstall = (lockBound, action)
        attemptWaitingInstall()
    }

    private func attemptWaitingInstall() {
        waitTimer?.invalidate()
        waitTimer = nil
        guard let waiting = waitingInstall else { return }
        if waiting.lockBound && !screenLocked {
            waitingInstall = nil
            return
        }
        guard !dictationWorkInFlight() else {
            waitTimer = Timer.scheduledTimer(withTimeInterval: Self.busyRetryInterval, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.attemptWaitingInstall() }
            }
            return
        }
        waitingInstall = nil
        waiting.action()
    }

    private static func isNoUpdate(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        return error.domain == SUSparkleErrorDomain && error.code == Int(SUError.noUpdateError.rawValue)
    }
}

extension SoftwareUpdater: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Legacy: unused with `SUEnableAutomaticChecks`, but Sparkle stalls if left unanswered.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        isChecking = true
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        isChecking = false
        checkError = nil
        let update = StagedUpdate(version: appcastItem.displayVersionString, build: appcastItem.versionString)
        sessionUpdate = update

        if appcastItem.isInformationOnlyUpdate {
            informationOnlyURL = appcastItem.infoURL ?? UpdateLinks.releasePage(version: update.version)
            installRequested = false
            flowStagesDownload = false
            offer = .available(version: update.version)
            if flow != nil { flow = .available(version: update.version) }
            reply(.dismiss)
            return
        }
        informationOnlyURL = nil

        if installRequested || installsAtLaunch {
            if state.stage == .notDownloaded { offer = .downloading(version: update.version) }
            reply(.install)
            return
        }

        switch state.stage {
        case .notDownloaded where flowStagesDownload:
            offer = .downloading(version: update.version)
            flow = .downloading(version: update.version)
            reply(.install)
        case .notDownloaded where flow == .checking:
            offer = .available(version: update.version)
            flow = .available(version: update.version)
            reply(.dismiss)
        case .notDownloaded:
            if preferences.automaticallyUpdate {
                offer = .downloading(version: update.version)
                reply(.install)
            } else {
                offer = .available(version: update.version)
                // Dismiss, do not hold: an open session blocks subsequent scheduled update checks.
                reply(.dismiss)
            }
        case .downloaded, .installing:
            markStaged(update)
            flowStagesDownload = false
            if flow != nil { flow = .ready(version: update.version) }
            reply(.dismiss)
        @unknown default:
            reply(.dismiss)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        isChecking = false
        checkError = nil
        installRequested = false
        flowStagesDownload = false
        if case .available = offer { offer = .none }
        if case .downloading = offer { offer = .none }
        if flow != nil { flow = .upToDate }
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        isChecking = false
        installRequested = false
        flowStagesDownload = false
        Self.log.error("update failed: \(error.localizedDescription, privacy: .public)")
        if case .downloading(let version) = offer {
            offer = .available(version: version)
            checkError = "Could not download \(AppCoordinator.displayVersion(version))."
            if flow != nil { flow = .downloadFailed(version: version) }
        } else {
            checkError = "Could not reach GitHub to check for updates."
            if flow != nil { flow = .checkFailed }
        }
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {}

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}

    func showDownloadDidReceiveData(ofLength length: UInt64) {}

    func showDownloadDidStartExtractingUpdate() {}

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if installRequested || installsAtLaunch {
            installWhenIdle(lockBound: false) { reply(.install) }
            return
        }
        if let sessionUpdate {
            markStaged(sessionUpdate)
            if flow != nil { flow = .ready(version: sessionUpdate.version) }
        }
        flowStagesDownload = false
        // Platform: dismissing preserves the staged installer for quit, lock, or `installNow`.
        reply(.dismiss)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        Self.log.notice("installing update, applicationTerminated=\(applicationTerminated, privacy: .public)")
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() {}

    func dismissUpdateInstallation() {
        isChecking = false
    }
}

extension SoftwareUpdater: SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? {
        AppLaunchConfiguration.debugAppcastURL
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        immediateInstall = immediateInstallHandler
        let update = StagedUpdate(version: item.displayVersionString, build: item.versionString)
        sessionUpdate = update
        markStaged(update)
        if installRequested || installsAtLaunch {
            installWhenIdle(lockBound: false) { [weak self] in self?.installNow() }
        }
        // Defer install timing to Scriber; Sparkle still installs on quit.
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        isChecking = false
        // Safety net: an unanswered working flow keeps the dictation shortcut disabled until relaunch.
        switch flow {
        case .checking:
            Self.log.error("update check ended without an answer")
            flow = .checkFailed
        case .downloading(let version):
            Self.log.error("update download ended without an answer")
            if case .downloading = offer { offer = .available(version: version) }
            flow = .downloadFailed(version: version)
        default:
            break
        }
        flowStagesDownload = false
        if error == nil || Self.isNoUpdate(error) { preferences.lastUpdateCheck = Date() }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        // Background checks bypass the user driver; clear withdrawn offers here.
        if case .available = offer { offer = .none }
    }

    /// Persists open windows so the relaunched version restores them.
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        guard let build = sessionUpdate?.build ?? preferences.stagedUpdate?.build else { return }
        let open = NSApp.windows.filter(\.isVisible).compactMap { window -> UpdateRelaunch.Window? in
            if AppWindowIdentity.isMainWindow(window) { return .main }
            if AppWindowIdentity.isSettingsWindow(window) { return .settings }
            return nil
        }
        preferences.updateRelaunch = UpdateRelaunch(build: build, windows: open)
        Self.log.notice("relaunching into \(build, privacy: .public) with [\(open.map(\.rawValue).joined(separator: ","), privacy: .public)] open")
    }

    // Do not implement `updaterShouldRelaunchApplication` returning false — that cancels
    // the install. Use `launchArguments` (`ScriberApp.swift`) to keep relaunched tests in test mode.
}

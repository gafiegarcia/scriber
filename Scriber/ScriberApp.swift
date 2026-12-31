import AppKit
import Combine
import os
import SwiftData
import SwiftUI

enum AppLaunchConfiguration {
    static var isUITesting: Bool {
#if DEBUG
        launchArguments.contains("--ui-testing")
#else
        false
#endif
    }

    /// Appends Debug `ScriberTestLaunchArguments` from Info.plist because Sparkle
    /// relaunches updated apps with no CLI arguments.
    static let launchArguments: [String] = {
        var arguments = ProcessInfo.processInfo.arguments
#if DEBUG
        if let carried = Bundle.main.object(forInfoDictionaryKey: "ScriberTestLaunchArguments") as? [String] {
            arguments += carried
        }
#endif
        return arguments
    }()

    static var keepsRegularActivationPolicy: Bool {
        isUITesting
            && !launchArguments.contains("--ui-testing-accessory-lifecycle")
            && !launchesWithoutActivating
    }

    static var presentsInvalidKeyPill: Bool {
        isUITesting && launchArguments.contains("--ui-testing-invalid-key-pill")
    }

    static var auditsPillFit: Bool {
        isUITesting && launchArguments.contains("--ui-testing-pill-fit")
    }

    /// Limit-stopped pill name from `PillFitAudit.limitSamples` (e.g. `credits`).
    static var limitStoppedPill: String? {
        value(after: "--ui-testing-limit-pill")
    }

    static var simulatesMissingPermissions: Bool {
        isUITesting && launchArguments.contains("--ui-testing-missing-permissions")
    }

    static var simulatesPartialAccessibility: Bool {
        isUITesting && launchArguments.contains("--ui-testing-partial-accessibility")
    }

    static var seedsDictationHistory: Bool {
        isUITesting && launchArguments.contains("--ui-testing-seed-history")
    }

    /// Synthetic multi-day history for scroll profiling; use instead of `seedsDictationHistory`.
    static var seedsLargeDictationHistory: Bool {
        isUITesting && launchArguments.contains("--ui-testing-seed-history-large")
    }

    /// Forces onboarding open under `--ui-testing` (which otherwise skips setup).
    static var showsOnboarding: Bool {
        isUITesting && launchArguments.contains("--ui-testing-onboarding")
    }

    /// Lets Continue bypass setup gates so Debug runs avoid adding entries to macOS privacy lists.
    static var unlocksOnboardingSteps: Bool {
        isUITesting && launchArguments.contains("--ui-testing-onboarding-unlocked")
    }

    // Treat a following `--` token as the next flag, not this flag's value.
    private static func value(after flag: String) -> String? {
        guard isUITesting else { return nil }
        let arguments = launchArguments
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        let next = arguments.index(after: index)
        guard next < arguments.endIndex, !arguments[next].hasPrefix("--") else { return nil }
        return arguments[next]
    }

    /// Shows the menu bar icon during `--ui-testing`. Quit the installed app first,
    /// and do not drag the test item out (macOS stores visibility per bundle ID).
    static var showsMenuBarWhileUITesting: Bool {
        isUITesting && launchArguments.contains("--ui-testing-menu-bar")
    }

    /// Debug-only `--debug-appcast <url>` override (checked absent by `inspect-release.sh`).
    /// Keeps preferences across launches for update tests; Sparkle still enforces EdDSA.
    static var debugAppcastURL: String? {
#if DEBUG
        let arguments = launchArguments
        guard let index = arguments.firstIndex(of: "--debug-appcast") else { return nil }
        let next = arguments.index(after: index)
        guard next < arguments.endIndex, !arguments[next].hasPrefix("--") else { return nil }
        return arguments[next]
#else
        nil
#endif
    }

    /// Used by the smoke check to build the main window without stealing focus.
    static var launchesWithoutActivating: Bool {
        isUITesting && launchArguments.contains("--ui-testing-no-activate")
    }

    /// Debug-only; deliberately not gated on `isUITesting` so smoke checks exercise real launch behavior.
    static var simulatesLoginLaunch: Bool {
#if DEBUG
        launchArguments.contains("--simulate-login-launch")
#else
        false
#endif
    }

    /// True for background login launches and update relaunches; incomplete setup always wins.
    @MainActor
    static var startsInBackground: Bool {
        if simulatesLoginLaunch { return true }
        // Updates restore their own windows regardless of "Start in the background".
        if relaunchesAfterUpdate && !launchesIntoOnboarding { return true }
        guard !isUITesting, LoginItemLaunch.isLoginItemLaunch else { return false }
        return Preferences.optInFlag("startInBackground")
            && UserDefaults.standard.bool(forKey: "onboardingComplete")
    }

    /// True when Sparkle relaunches into an update; starts silently so
    /// `restoreWindowsAfterUpdate` puts back only previously open windows.
    @MainActor
    static var relaunchesAfterUpdate: Bool { updateRelaunch != nil || relaunchesIntoStagedUpdate }

    /// Cached once per launch: the window record left by the version being replaced.
    @MainActor
    static let updateRelaunch: UpdateRelaunch? = {
        guard let defaults = launchDefaults,
              let record = Preferences.storedUpdateRelaunch(in: defaults),
              record.applies(toRunningBuild: runningBuild)
        else { return nil }
        return record
    }()

    /// Cached once because `noteLaunch` clears the staged record early in startup.
    /// Also catches updates from 0.10.1 and earlier, which write no `updateRelaunch`.
    @MainActor
    static let relaunchesIntoStagedUpdate: Bool = {
        guard let defaults = launchDefaults,
              let staged = Preferences.storedStagedUpdate(in: defaults)
        else { return false }
        return staged.build == runningBuild
    }()

    private static var runningBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    private static var launchDefaults: UserDefaults? {
        guard isUITesting else { return .standard }
        // Only update tests persist defaults across launches under `--ui-testing`.
        return debugAppcastURL == nil ? nil : UserDefaults(suiteName: updateTestSuiteName)
    }

    static let updateTestSuiteName = "com.gafiegarcia.scriber.update-test"

    /// `--ui-testing` skips onboarding unless `--ui-testing-onboarding` is passed.
    @MainActor
    static var launchesIntoOnboarding: Bool {
        if showsOnboarding { return true }
        if isUITesting { return false }
        return !UserDefaults.standard.bool(forKey: "onboardingComplete")
    }

    @MainActor
    static var presentsMainWindowAtLaunch: Bool {
        (!startsInBackground || restoresAfterUpdate(.main)) && !launchesIntoOnboarding
    }

    @MainActor
    static func restoresAfterUpdate(_ window: UpdateRelaunch.Window) -> Bool {
        updateRelaunch?.windows.contains(window) ?? false
    }

    /// Checked before activation: promoting accessory→regular afterward breaks menu bar tracking.
    // Measured (build 349): promoting for `showAppInDock` before first activation keeps
    // the menu bar live, so do not fold `showAppInDock` into this check.
    @MainActor
    static var presentsAnyWindowAtLaunch: Bool {
        !startsInBackground || !(updateRelaunch?.windows.isEmpty ?? true)
    }

    static var permissionReadinessOverride: PermissionReadiness? {
        if simulatesPartialAccessibility {
            return PermissionReadiness(microphoneGranted: true, accessibilityAccess: .partial)
        }
        if simulatesMissingPermissions {
            return PermissionReadiness(missingPermissions: [.microphone, .accessibility])
        }
        return limitStoppedPill == nil ? nil : PermissionReadiness(missingPermissions: [])
    }
}

/// Bridges SwiftUI's `openWindow` to AppKit callers via `MenuBarLabel` (the only
/// view guaranteed to exist on a login launch).
@MainActor
final class SceneOpeners {
    static let shared = SceneOpeners()

    var openMainWindow: (() -> Void)?
    var openOnboardingWindow: (() -> Void)?
    /// Fallback before the main window appears (e.g. during onboarding).
    var openSettingsWindow: (() -> Void)?
}

private struct MenuBarLabel: View {
    let image: NSImage
    let accessibilityLabel: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: image)
            .accessibilityLabel(accessibilityLabel)
            .task {
                SceneOpeners.shared.openMainWindow = { openWindow(id: "main") }
                SceneOpeners.shared.openOnboardingWindow = { openWindow(id: "onboarding") }
                SceneOpeners.shared.openSettingsWindow = { openWindow(id: "settings") }
            }
    }
}

@MainActor
enum AppWindowIdentity {
    static let mainTitle = "Scriber"
    static let onboardingTitle = "Set Up Scriber"
    static let settingsTitle = "Settings"
    static let dataUseTitle = "Data Use"
    static let dataUseSceneID = "data-use"
    static let onboardingSceneID = "onboarding"
    private static let mainWindowTitles: Set<String> = [mainTitle]

    static func isMainWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), window.styleMask.contains(.titled) else { return false }
        return window.identifier?.rawValue == "main" || mainWindowTitles.contains(window.title)
    }

    /// Matches identifier first because titles can change with the selected tab.
    static func isSettingsWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), window.styleMask.contains(.titled) else { return false }
        return window.identifier?.rawValue == "settings" || window.title == settingsTitle
    }

    static func isManagedWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), window.styleMask.contains(.titled) else { return false }
        return isMainWindow(window) || isSettingsWindow(window) || isPageWindow(window)
    }

    /// Onboarding and Data Use; matches identifier first because titles can change.
    static func isPageWindow(_ window: NSWindow) -> Bool {
        if let identifier = window.identifier?.rawValue {
            if identifier == onboardingSceneID || identifier == dataUseSceneID { return true }
        }
        return window.title == onboardingTitle || window.title == dataUseTitle
    }
}

/// Uses an app-specific store URL because SwiftData's default `default.store`
/// collides across unsandboxed apps.
@MainActor
private enum DictationHistoryStore {
    private static let retryDelays: [TimeInterval] = [0, 0.2, 0.5, 1]

    /// Known and unfixed: sleeps on the main thread between failed store-open retries.
    static func makePersistentContainer() throws -> ModelContainer {
        var lastError: Error?

        for delay in retryDelays {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            do {
                let container = try ModelContainer(
                    for: DictationRecord.self,
                    configurations: try persistentConfiguration()
                )
                var readinessCheck = FetchDescriptor<DictationRecord>()
                readinessCheck.fetchLimit = 1
                _ = try container.mainContext.fetch(readinessCheck)
                return container
            } catch {
                lastError = error
            }
        }

        throw lastError!
    }

    private static func persistentConfiguration() throws -> ModelConfiguration {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = applicationSupport.appendingPathComponent("Scriber", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ModelConfiguration(url: directory.appendingPathComponent("History.store"))
    }
}

@MainActor
final class AppRuntime: ObservableObject {
    let container: ModelContainer
    var preferences: Preferences
    let coordinator: AppCoordinator
    let softwareUpdater: SoftwareUpdater
    private var cancellables = Set<AnyCancellable>()

    init() {
        let isUITesting = AppLaunchConfiguration.isUITesting
        let persistenceAvailable: Bool
        if isUITesting {
            let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
            container = try! ModelContainer(for: DictationRecord.self, configurations: configuration)
            persistenceAvailable = true
        } else {
            do {
                container = try DictationHistoryStore.makePersistentContainer()
                persistenceAvailable = true
            } catch {
                let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
                container = try! ModelContainer(for: DictationRecord.self, configurations: configuration)
                persistenceAvailable = false
            }
        }

        // Seed synchronously before first render; async inserts after `@Query` reads
        // trigger an AttributeGraph abort.
#if DEBUG
        if AppLaunchConfiguration.seedsDictationHistory {
            UITestingHistoryFixture.seed(into: container.mainContext)
        }
        if AppLaunchConfiguration.seedsLargeDictationHistory {
            UITestingLargeHistoryFixture.seed(into: container.mainContext)
        }
#endif

        if isUITesting {
            // Update tests keep a separate persistent suite so state survives relaunch.
            let keepsDefaults = AppLaunchConfiguration.debugAppcastURL != nil
            let suiteName = keepsDefaults
                ? AppLaunchConfiguration.updateTestSuiteName
                : "com.gafiegarcia.scriber.ui-testing"
            let defaults = UserDefaults(suiteName: suiteName)!
            if !keepsDefaults { defaults.removePersistentDomain(forName: suiteName) }
            preferences = Preferences(defaults: defaults, defaultAudioInputSelection: .automatic)
        } else {
            let inputDevices = AudioRecorder.availableInputDevices()
            preferences = Preferences(defaultAudioInputSelection: .initialSelection(from: inputDevices))
        }

        let coordinator = AppCoordinator(
            preferences: preferences,
            modelContext: container.mainContext,
            persistenceAvailable: persistenceAvailable,
            permissionReadinessOverride: AppLaunchConfiguration.permissionReadinessOverride,
            servicesAllowed: !isUITesting
        )
        self.coordinator = coordinator
        let softwareUpdater = SoftwareUpdater(
            preferences: preferences,
            dictationWorkInFlight: { [coordinator] in coordinator.blocksUpdate }
        )
        self.softwareUpdater = softwareUpdater
        // Platform: `$flow` emits the new value before the property updates; pass it directly.
        softwareUpdater.$flow
            .sink { [weak coordinator] step in coordinator?.presentUpdateStep(step) }
            .store(in: &cancellables)
        coordinator.onUpdatePillRetired = { [weak softwareUpdater] in softwareUpdater?.endFlow() }
        coordinator.onUpdatePillAction = { [weak softwareUpdater] action in
            guard let softwareUpdater else { return }
            switch action {
            case .whatsNew(let version):
                NSWorkspace.shared.open(UpdateLinks.releasePage(version: version))
            case .download:
                softwareUpdater.beginDownloadFlow()
            case .relaunch:
                softwareUpdater.install()
            case .tryAgain:
                if case .downloadFailed = softwareUpdater.flow {
                    softwareUpdater.beginDownloadFlow()
                } else {
                    softwareUpdater.beginCheckFlow()
                }
            }
        }
        if isUITesting {
            preferences.onboardingDismissed = !AppLaunchConfiguration.showsOnboarding
            if AppLaunchConfiguration.presentsInvalidKeyPill {
                Task { @MainActor [coordinator] in
                    try? await Task.sleep(for: .milliseconds(100))
                    coordinator.presentInvalidAPIKeyPillForUITesting()
                }
            }
            if AppLaunchConfiguration.simulatesMissingPermissions {
                Task { @MainActor [coordinator] in
                    // Delay past initial window setup so SwiftUI toolbar observers are attached.
                    try? await Task.sleep(for: .seconds(1))
                    coordinator.presentPermissionRecoveryPillForUITesting()
                }
            }
#if DEBUG
            if AppLaunchConfiguration.auditsPillFit {
                Task { @MainActor [coordinator] in
                    try? await Task.sleep(for: .milliseconds(100))
                    coordinator.auditPillFitForUITesting()
                }
            }
            if let name = AppLaunchConfiguration.limitStoppedPill {
                Task { @MainActor [coordinator] in
                    try? await Task.sleep(for: .milliseconds(100))
                    coordinator.presentLimitStoppedPillForUITesting(name)
                }
            }
#endif
        }
        // Nested ObservableObjects don't forward changes; known and unfixed: forwarding
        // invalidates the `App` body, reinstalling the main menu and pruning Window items.
        preferences.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        coordinator.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        softwareUpdater.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // Defer one turn: presenting the recovery pill inside `@StateObject` init
        // triggers a nested render and AttributeGraph abort when permissions are missing.
        if !isUITesting {
            Task { @MainActor [coordinator] in coordinator.startServices() }
        }
        // Only run the updater under `--ui-testing` when pointed at a local appcast.
        if !isUITesting || AppLaunchConfiguration.debugAppcastURL != nil {
            Task { @MainActor [softwareUpdater] in softwareUpdater.start() }
        }
    }

    /// App menu cannot disable this reliably while the main window is closed.
    func checkForUpdatesFromMenu() {
        guard !coordinator.blocksUpdate else { return }
        softwareUpdater.beginCheckFlow()
    }
}

struct CheckForUpdatesCommands: Commands {
    let runtime: AppRuntime

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { runtime.checkForUpdatesFromMenu() }
        }
    }
}

@main
struct ScriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var runtime = AppRuntime()

    var body: some Scene {
        Window("Scriber", id: "main") {
            MainWindowView()
                .environmentObject(runtime)
                .modelContainer(runtime.container)
                .task { await promoteApplicationForVisibleWindow(isStartupWindow: true) }
        }
        // Explicit because SwiftUI otherwise skips creating the window if it was closed last session.
        .defaultLaunchBehavior(AppLaunchConfiguration.presentsMainWindowAtLaunch ? .presented : .suppressed)
        // Keep within `MainWindowLayout.maxWidth` to avoid a first-layout snap.
        .defaultSize(width: MainWindowLayout.maxWidth, height: MainWindowLayout.defaultHeight)
        // SwiftUI enforces maxWidth (and `.fullScreenNone`) only with `.contentSize`;
        // height stays unconstrained because content sets no maxHeight.
        .windowResizability(.contentSize)
        // Hides title text while keeping `window.title` / `.titled` for `AppWindowIdentity`.
        // Leave `titlebarSeparatorStyle` unset: AppKit draws no separator over a SwiftUI `List`.
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            MainWindowCommands(runtime: runtime)
            CheckForUpdatesCommands(runtime: runtime)
            CommandGroup(replacing: .appTermination) {
                Button("Quit Scriber") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
            // Replaces only this scene's automatic Window-menu item (all 4 scenes need their own);
            // `isExcludedFromWindowsMenu` only hides already-open windows.
            CommandGroup(replacing: .singleWindowList) {}
            CommandGroup(after: .windowArrangement) {
                Button("Close All Windows") { closeAllNormalWindows() }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
            }
        }

        Window("Settings", id: "settings") {
            SettingsView(
                onShortcutConfigurationCaptureChanged: runtime.coordinator.setShortcutConfigurationCaptureActive
            )
            .environmentObject(runtime)
            .modelContainer(runtime.container)
            .task { await promoteApplicationForVisibleWindow() }
        }
        // Fixed size; previously persisted frames win until cleared in `fitSettingsWindow`.
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit Scriber") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
            // Drops this scene's Window-menu item (see main window).
            CommandGroup(replacing: .singleWindowList) {}
        }

        // Separate window rather than a sheet because this view presents its own sheet.
        Window(AppWindowIdentity.dataUseTitle, id: AppWindowIdentity.dataUseSceneID) {
            DataUseWindowView()
                .task { await promoteApplicationForVisibleWindow() }
        }
        .defaultPosition(.center)
        // Explicit so fresh launches don't fall back to the minimum height.
        .defaultSize(width: OnboardingLayout.windowWidth, height: OnboardingLayout.windowHeight)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit Scriber") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
            // Drops this scene's Window-menu item (see main window).
            CommandGroup(replacing: .singleWindowList) {}
        }

        Window("Set Up Scriber", id: AppWindowIdentity.onboardingSceneID) {
            OnboardingView()
                // Re-ordered scenes retain state and skip `onAppear`; bumping the token forces
                // a fresh flow on restart without affecting resume.
                .id(runtime.coordinator.setupRunToken)
                .environmentObject(runtime)
                .modelContainer(runtime.container)
                .task { await promoteApplicationForVisibleWindow() }
        }
        .defaultPosition(.center)
        // Explicit so fresh launches don't fall back to the minimum height.
        .defaultSize(width: OnboardingLayout.windowWidth, height: OnboardingLayout.windowHeight)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit Scriber") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
            // Drops this scene's Window-menu item (see main window).
            CommandGroup(replacing: .singleWindowList) {}
        }

        MenuBarExtra(
            isInserted: Binding(
                // Hidden under `--ui-testing` unless opted in so it doesn't duplicate the installed app's icon.
                get: {
                    runtime.preferences.showInMenuBar
                        && (!AppLaunchConfiguration.isUITesting
                            || AppLaunchConfiguration.showsMenuBarWhileUITesting)
                },
                set: { isInserted in
                    Task { @MainActor in
                        guard runtime.preferences.showInMenuBar != isInserted else { return }
                        runtime.preferences.showInMenuBar = isInserted
                    }
                }
            )
        ) {
            MenuBarContent()
                .environmentObject(runtime)
                .modelContainer(runtime.container)
        } label: {
            menuBarLabel
        }
    }

    private var menuBarLabel: some View {
        MenuBarLabel(
            image: needsAttention ? Self.warningImage : Self.markImage,
            accessibilityLabel: needsAttention ? "Scriber needs attention" : "Scriber"
        )
    }

    /// Tall narrow mark reads oversized at 17pt; 15pt balances it in the bar.
    private static let menuBarIconHeight: CGFloat = 15

    /// Menu bar items measure `NSImage.size` (asset is 414×602), not SwiftUI frames;
    /// preserve aspect ratio fractionally so the vector re-rasterizes crisply.
    private static func menuBarImage(_ image: NSImage) -> NSImage {
        let ratio = image.size.height > 0 ? image.size.width / image.size.height : 1
        image.size = NSSize(
            width: menuBarIconHeight * ratio,
            height: menuBarIconHeight
        )
        image.isTemplate = true
        return image
    }

    private static let markImage: NSImage = menuBarImage(NSImage(resource: .menuBarIcon))

    /// Matches mark height so the icon does not jump vertically when attention state flips.
    private static let warningImage: NSImage = menuBarImage(
        NSImage(
            systemSymbolName: "exclamationmark.circle",
            accessibilityDescription: "Scriber needs attention"
        ) ?? NSImage(resource: .menuBarIcon)
    )

    private var needsAttention: Bool {
        guard runtime.preferences.onboardingDismissed else { return false }
        return !runtime.coordinator.permissionReadiness.isReady
            || !runtime.coordinator.credentialReadiness.isReady
    }

    private func closeAllNormalWindows() {
        NSApp.windows.filter(AppWindowIdentity.isManagedWindow).forEach { $0.performClose(nil) }
    }

    @MainActor
    private func promoteApplicationForVisibleWindow(isStartupWindow: Bool = false) async {
        guard !AppLaunchConfiguration.launchesWithoutActivating else { return }
        // Skip promotion on background startup launches; user-initiated routes activate directly.
        guard !(isStartupWindow && AppLaunchConfiguration.startsInBackground) else { return }
        NSApp.setActivationPolicy(.regular)
        await Task.yield()
        guard !Task.isCancelled else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MainWindowCommands: Commands {
    let runtime: AppRuntime

    @FocusedValue(\.searchDictationHistoryAction) private var searchDictationHistory

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            // Platform: bound to the main window's menu, so `.disabled` conditions go stale
            // while that window is closed.
            Button("Settings…") { openSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .textEditing) {
            Button("Search Dictations") { searchDictationHistory?() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(searchDictationHistory == nil)
        }
    }

    /// Select destination first so a newly created Settings window opens at the right tab.
    @MainActor
    private func openSettings() {
        runtime.coordinator.openSettingsWindow(destination: .settings)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var observers: [NSObjectProtocol] = []
    private var activationRetryTask: Task<Void, Never>?
    private var accessoryDemotionTask: Task<Void, Never>?
    private var onboardingWindowTask: Task<Void, Never>?
    private var settingsWindowTask: Task<Void, Never>?
    private var mainWindowTask: Task<Void, Never>?
    private var showAppInDock = false
    /// Stops the startup poll from reopening a window the user closed.
    private var initialWindowDismissed = false
    private var escapeMonitor: Any?
    private var onboardingCenterMonitor: Any?
    /// Tracks already-fitted windows so subsequent `didBecomeKey` events don't re-center them.
    private var fittedPageWindows = Set<ObjectIdentifier>()
    private var fittedSettingsWindows = Set<ObjectIdentifier>()

    // Temporary: traces startup window ordering after early Command-W (titles, flags, policies only).
    private static let windowLog = Logger(subsystem: "com.gafiegarcia.scriber", category: "window-lifecycle")

    /// App-lifetime (`Window` scenes skip `onAppear`/`onExitCommand`); checks capture
    /// explicitly because local monitor order is undefined.
    /// Known and unfixed: synthesized Escape doesn't reach this monitor under automation.
    private func installSettingsEscapeMonitor() {
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53,
                  let window = event.window,
                  AppWindowIdentity.isSettingsWindow(window) else { return event }
            var consumed = false
            MainActor.assumeIsolated {
                guard !ShortcutConfigurationCapture.isActive else { return }
                // Use `performClose` so close observers reconcile activation policy.
                window.performClose(nil)
                consumed = true
            }
            return consumed ? nil : event
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Sample both phases: AppKit's docs don't specify when the launch Apple event is readable.
#if DEBUG
        if AppLaunchConfiguration.simulatesLoginLaunch { LoginItemLaunch.simulateLoginLaunch() }
#endif
        LoginItemLaunch.capture(phase: "willFinishLaunching")
        // Must be set before AppKit activates; later accessory→regular promotion breaks menu tracking.
        if AppLaunchConfiguration.presentsAnyWindowAtLaunch {
            NSApp.setActivationPolicy(.regular)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LoginItemLaunch.capture(phase: "didFinishLaunching")
        logLaunchContext(notification)
        showAppInDock = AppLaunchConfiguration.isUITesting
            ? false
            : UserDefaults.standard.bool(forKey: "showAppInDock")
        // Set only when not already set in `willFinishLaunching` to avoid a policy bounce.
        if !AppLaunchConfiguration.presentsAnyWindowAtLaunch {
            NSApp.setActivationPolicy(AppLaunchConfiguration.keepsRegularActivationPolicy ? .regular : .accessory)
        }
        installSettingsEscapeMonitor()
        installOnboardingCenterMonitor()
        let center = NotificationCenter.default
        NSApp.windows.filter(AppWindowIdentity.isManagedWindow).forEach {
            $0.isReleasedWhenClosed = false
            $0.isExcludedFromWindowsMenu = true
        }
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            Task { @MainActor in
                guard AppWindowIdentity.isManagedWindow(window) else { return }
                window.isReleasedWhenClosed = false
                // Hides open windows only; scene-opening items are removed via `.singleWindowList`.
                window.isExcludedFromWindowsMenu = true
                NSApp.setActivationPolicy(.regular)
                if AppWindowIdentity.isPageWindow(window) { self?.fitPageWindow(window) }
                if AppWindowIdentity.isSettingsWindow(window) { self?.fitSettingsWindow(window) }
            }
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            // Record synchronously before the startup poll can wake on the same tick and reopen it.
            MainActor.assumeIsolated {
                guard AppWindowIdentity.isManagedWindow(window) else { return }
                Self.windowLog.notice("willClose: title=\(window.title, privacy: .public)")
                self?.initialWindowDismissed = true
                self?.activationRetryTask?.cancel()
                self?.activationRetryTask = nil
                self?.fittedPageWindows.remove(ObjectIdentifier(window))
                self?.fittedSettingsWindows.remove(ObjectIdentifier(window))
            }
            Task { @MainActor [weak self] in
                guard AppWindowIdentity.isManagedWindow(window) else { return }
                await Task.yield()
                self?.reconcileActivationPolicy()
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            Task { @MainActor [weak self] in
                guard AppWindowIdentity.isManagedWindow(window) else { return }
                await Task.yield()
                self?.reconcileActivationPolicy()
            }
        })
        observers.append(center.addObserver(forName: .openScriberMainWindow, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.showMainWindow() }
        })
        observers.append(center.addObserver(forName: .openScriberOnboardingWindow, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.showOnboardingWindow() }
        })
        observers.append(center.addObserver(forName: .openScriberSettingsWindow, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.showSettingsWindow() }
        })
        observers.append(center.addObserver(forName: .showAppInDockDidChange, object: nil, queue: .main) { [weak self] note in
            guard let showAppInDock = note.object as? Bool else { return }
            Task { @MainActor [weak self] in
                self?.showAppInDock = showAppInDock
                self?.reconcileActivationPolicy()
            }
        })
        let startsInBackground = AppLaunchConfiguration.startsInBackground
        Self.windowLog.notice(
            """
            launch: loginItem=\(LoginItemLaunch.isLoginItemLaunch, privacy: .public) \
            afterUpdate=\(AppLaunchConfiguration.relaunchesAfterUpdate, privacy: .public) \
            startsInBackground=\(startsInBackground, privacy: .public)
            """
        )
        guard !startsInBackground else {
            // Nothing else reconciles `showAppInDock` on a background launch.
            reconcileActivationPolicy()
            if AppLaunchConfiguration.relaunchesAfterUpdate { restoreWindowsAfterUpdate() }
            return
        }
        Task { @MainActor [weak self] in
            await self?.showInitialWindowWhenAvailable(
                onboardingDismissed: !AppLaunchConfiguration.launchesIntoOnboarding
            )
        }
    }

    /// Logged unconditionally because launch decisions precede debugger attachment.
    private func logLaunchContext(_ notification: Notification) {
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool
        let userInfoKeys = (notification.userInfo?.keys.map { "\($0)" } ?? []).sorted().joined(separator: ",")
        let xpcServiceName = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] ?? "unset"
        Self.windowLog.notice(
            """
            launchContext: isDefaultLaunch=\(isDefaultLaunch.map(String.init) ?? "absent", privacy: .public) \
            userInfoKeys=[\(userInfoKeys, privacy: .public)] \
            parentPID=\(getppid(), privacy: .public) \
            xpcServiceName=\(xpcServiceName, privacy: .public) \
            active=\(NSApp.isActive, privacy: .public)
            """
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !hasVisibleManagedWindow else { return true }
        // Match launch gating so reopening during unfinished setup doesn't stack the main window.
        guard hasDismissedSetup else {
            // Scene must be created before `showOnboardingWindow` can order it.
            SceneOpeners.shared.openOnboardingWindow?()
            showOnboardingWindow()
            return true
        }
        showMainWindow()
        return true
    }

    /// Reads `UserDefaults.standard` directly because `AppDelegate` has no runtime.
    /// Always false under `--ui-testing` (throwaway suite; harmless without a Dock icon).
    private var hasDismissedSetup: Bool {
        UserDefaults.standard.bool(forKey: "onboardingComplete")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Creates the scene first (suppressed during onboarding launches) and polls until
    /// AppKit materializes the window.
    private func showMainWindow() {
        SceneOpeners.shared.openMainWindow?()
        mainWindowTask?.cancel()
        mainWindowTask = Task { @MainActor [weak self] in
            for _ in 0..<40 {
                guard let self, !Task.isCancelled else { return }
                if self.showWindow(titled: AppWindowIdentity.mainTitle) { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            Self.windowLog.notice("showMainWindow: never appeared")
        }
    }

    /// Restores previously open windows behind the active app and relinquishes focus.
    // Known and unfixed: Settings cannot restore when the menu bar icon is disabled (no opener).
    private func restoreWindowsAfterUpdate() {
        let windows = AppLaunchConfiguration.updateRelaunch?.windows ?? []
        Self.windowLog.notice(
            "restoreAfterUpdate: windows=[\(windows.map(\.rawValue).joined(separator: ","), privacy: .public)]"
        )
        Task { @MainActor [weak self] in
            for window in windows {
                await self?.orderBackAfterUpdate(window)
            }
            NSApp.deactivate()
            self?.reconcileActivationPolicy()
        }
    }

    private func orderBackAfterUpdate(_ kind: UpdateRelaunch.Window) async {
        for attempt in 0..<40 {
            if kind == .settings, attempt % 10 == 0 { SceneOpeners.shared.openSettingsWindow?() }
            let window = NSApp.windows.first {
                kind == .main ? AppWindowIdentity.isMainWindow($0) : AppWindowIdentity.isSettingsWindow($0)
            }
            if let window, window.isVisible {
                window.orderBack(nil)
                Self.windowLog.notice("restoreAfterUpdate: ordered back \(kind.rawValue, privacy: .public)")
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        Self.windowLog.notice("restoreAfterUpdate: \(kind.rawValue, privacy: .public) never appeared")
    }

    /// Polls because `openWindow(id:)` may just have created the scene.
    private func showSettingsWindow() {
        settingsWindowTask?.cancel()
        settingsWindowTask = Task { @MainActor [weak self] in
            for _ in 0..<20 {
                guard let self, !Task.isCancelled else { return }
                if self.showWindow(titled: AppWindowIdentity.settingsTitle) { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// Intercepts Control-C before AppKit maps it to `NSEnterCharacter` (0x03) and triggers
    /// the default button; forwards to the main menu so centering matches Window ▸ Center.
    private func installOnboardingCenterMonitor() {
        onboardingCenterMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.contains(.control),
                  !event.modifierFlags.contains(.command),
                  event.charactersIgnoringModifiers?.lowercased() == "c",
                  let window = event.window,
                  window.title == AppWindowIdentity.onboardingTitle
            else { return event }
            MainActor.assumeIsolated { NSApp.mainMenu?.performKeyEquivalent(with: event) }
            return nil
        }
    }

    /// Polls until AppKit materializes the scene opened by the caller.
    private func showOnboardingWindow() {
        // Use `performClose` so close observers reconcile activation policy.
        for window in NSApp.windows
        where AppWindowIdentity.isManagedWindow(window)
            && window.title != AppWindowIdentity.onboardingTitle {
            window.performClose(nil)
        }
        onboardingWindowTask?.cancel()
        onboardingWindowTask = Task { @MainActor [weak self] in
            for _ in 0..<40 {
                guard let self, !Task.isCancelled else { return }
                if self.showWindow(titled: AppWindowIdentity.onboardingTitle) { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            Self.windowLog.notice("showOnboardingWindow: never appeared")
        }
    }

    /// Overrides any persisted frame from older resizable builds while keeping saved position.
    /// Inserts `.resizable` so Window ▸ Center stays enabled (see `fitPageWindow`).
    private func fitSettingsWindow(_ window: NSWindow) {
        guard fittedSettingsWindows.insert(ObjectIdentifier(window)).inserted else { return }
        let size = NSSize(width: SettingsWindowLayout.width, height: SettingsWindowLayout.height)
        window.styleMask.insert(.resizable)
        window.contentMinSize = size
        window.contentMaxSize = size
        window.setContentSize(size)
        window.collectionBehavior.insert(.fullScreenNone)
    }

    /// Excludes window chrome beyond `visibleFrame` so the footer stays on screen.
    private func pageWindowMaximumHeight(for window: NSWindow) -> CGFloat {
        guard let visibleHeight = (window.screen ?? NSScreen.main)?.visibleFrame.height else {
            return OnboardingLayout.windowHeight
        }
        let chrome = window.frameRect(forContentRect: .zero).height
        return max(OnboardingLayout.minimumWindowHeight, visibleHeight - chrome)
    }

    private func fitPageWindow(_ window: NSWindow) {
        guard fittedPageWindows.insert(ObjectIdentifier(window)).inserted else { return }
        window.isRestorable = false
        // Keep `.resizable` (width pinned) so Window ▸ Center/Fill stay enabled and consume
        // ⌃🌐C instead of letting Control-C fire the default button as 0x03.
        window.styleMask.insert(.resizable)
        window.contentMinSize = NSSize(
            width: OnboardingLayout.windowWidth,
            height: OnboardingLayout.minimumWindowHeight
        )
        window.contentMaxSize = NSSize(
            width: OnboardingLayout.windowWidth,
            height: .greatestFiniteMagnitude
        )
        // Clear SwiftUI's persisted frame by live autosave name so a shorter dragged
        // size isn't restored and visibly corrected after display.
        let autosaveName = window.frameAutosaveName
        if !autosaveName.isEmpty { NSWindow.removeFrame(usingName: autosaveName) }
        window.setFrameAutosaveName("")
        let maximum = pageWindowMaximumHeight(for: window)
        if window.contentRect(forFrameRect: window.frame).height > maximum {
            window.setContentSize(NSSize(width: OnboardingLayout.windowWidth, height: maximum))
        }
        // Fixed-width column gains nothing from full screen; drag vertically for more room.
        window.collectionBehavior.insert(.fullScreenNone)
        window.center()
        // Ordered here because the main window can otherwise land in front on first run.
        window.makeKeyAndOrderFront(nil)
    }

    /// Known and unfixed: polls startup window by title; Dock lifecycle depends on it.
    private func showInitialWindowWhenAvailable(onboardingDismissed: Bool) async {
        let title = onboardingDismissed ? AppWindowIdentity.mainTitle : AppWindowIdentity.onboardingTitle
        for attempt in 0..<40 {
            guard !Task.isCancelled else { return }
            guard !initialWindowDismissed else {
                Self.windowLog.notice("initialWindowPoll: abandoned, user dismissed the window")
                return
            }
            // Login launches ignore `.defaultLaunchBehavior(.presented)`, so request explicitly;
            // retry at attempt 10 in case `MenuBarLabel` hadn't registered openers yet.
            if attempt == 0 || attempt == 10 {
                if title == AppWindowIdentity.mainTitle {
                    SceneOpeners.shared.openMainWindow?()
                } else {
                    SceneOpeners.shared.openOnboardingWindow?()
                }
            }
            if showWindow(titled: title) { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let present = NSApp.windows
            .map { window in
                let name = window.title.isEmpty ? "untitled" : window.title
                let identifier = window.identifier?.rawValue ?? "none"
                return "\(name)/id=\(identifier)/\(type(of: window))/titled=\(window.styleMask.contains(.titled))/\(window.isVisible ? "visible" : "hidden")"
            }
            .joined(separator: " ")
        Self.windowLog.notice(
            """
            initialWindowPoll: exhausted without finding \(title, privacy: .public) \
            opener=\(SceneOpeners.shared.openMainWindow != nil, privacy: .public) \
            windows=[\(present, privacy: .public)]
            """
        )
    }

    @discardableResult
    private func showWindow(titled title: String) -> Bool {
        guard let window = NSApp.windows.first(where: {
            guard AppWindowIdentity.isManagedWindow($0) else { return false }
            switch title {
            case AppWindowIdentity.mainTitle: return AppWindowIdentity.isMainWindow($0)
            case AppWindowIdentity.settingsTitle: return AppWindowIdentity.isSettingsWindow($0)
            default: return $0.title == title
            }
        }) else { return false }
        Self.windowLog.notice(
            "showWindow: ordering front title=\(title, privacy: .public) wasVisible=\(window.isVisible, privacy: .public)"
        )
        let previouslyActiveApplication = NSWorkspace.shared.frontmostApplication
        activationRetryTask?.cancel()
        NSApp.setActivationPolicy(.regular)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        activationRetryTask = Task { @MainActor [weak self, weak window, previouslyActiveApplication] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, let window, !Task.isCancelled, window.isVisible else { return }

            let currentApplication = NSRunningApplication.current
            let activationRequested: Bool
            if let previouslyActiveApplication,
               previouslyActiveApplication.processIdentifier != currentApplication.processIdentifier {
                activationRequested = currentApplication.activate(
                    from: previouslyActiveApplication,
                    options: [.activateAllWindows]
                )
            } else {
                activationRequested = currentApplication.activate(options: [.activateAllWindows])
            }
            if !activationRequested { NSApp.activate() }
            // `activate(from:)` returning true only means accepted; macOS still declines
            // activation if the caller has no activation token to transfer.
            Self.windowLog.notice(
                """
                showWindow: activation title=\(title, privacy: .public) \
                requested=\(activationRequested, privacy: .public) \
                active=\(currentApplication.isActive, privacy: .public)
                """
            )
            window.makeKeyAndOrderFront(nil)
            // Reconcile after visibility so AppKit's initial resign-key can't drop the Dock icon.
            self.reconcileActivationPolicy()

            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            // Guard `window.isVisible` so a window closed mid-retry isn't ordered back on screen.
            if window.isVisible, !currentApplication.isActive {
                Self.windowLog.notice("retry: reactivating a still-visible startup window")
                _ = currentApplication.activate(options: [.activateAllWindows])
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
            }
            self.reconcileActivationPolicy()
            activationRetryTask = nil
        }
        return true
    }

    private var hasVisibleManagedWindow: Bool {
        NSApp.windows.contains { $0.isVisible && AppWindowIdentity.isManagedWindow($0) }
    }

    private func reconcileActivationPolicy() {
        guard !wantsRegularActivationPolicy else {
            accessoryDemotionTask?.cancel()
            accessoryDemotionTask = nil
            applyActivationPolicy(.regular)
            return
        }
        // Wait 250 ms before demoting so closing one window to open the next (e.g. setup
        // into main) doesn't flicker a second Dock tile.
        guard accessoryDemotionTask == nil else { return }
        accessoryDemotionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            accessoryDemotionTask = nil
            guard !wantsRegularActivationPolicy else { return }
            applyActivationPolicy(.accessory)
        }
    }

    private var wantsRegularActivationPolicy: Bool {
        hasVisibleManagedWindow
            || showAppInDock
            || AppLaunchConfiguration.keepsRegularActivationPolicy
    }

    private func applyActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        guard NSApp.activationPolicy() != policy else { return }
        let applied = NSApp.setActivationPolicy(policy)
        Self.windowLog.notice(
            "reconcile: policy=\(policy == .regular ? "regular" : "accessory", privacy: .public) hasVisibleManaged=\(self.hasVisibleManagedWindow, privacy: .public) applied=\(applied, privacy: .public)"
        )
    }
}

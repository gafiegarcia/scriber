import AppKit
import Observation
import SwiftData
import SwiftUI
#if SWIFT_PACKAGE
import ScriberCore
#endif

@MainActor @Observable
private final class DictationCountBox {
    var count = 0
}

struct MainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(AppRuntime.self) private var runtime
    @State private var workspace: Workspace = .dictation
    @State private var searchQuery = ""
    @StateObject private var toasts = ToastPresenter()
    @State private var searchAction = SearchDictationHistoryAction()
    @State private var countBox = DictationCountBox()
    @FocusState private var searchFocused: Bool

    /// Armed on close, consumed on `didBecomeKey` (not `onAppear`, which runs before key)
    /// so app switches and unhides don't drop text selection.
    @State private var opensWithSearchFocused = true

    /// Armed on close so expired records sweep once per presentation, not on every app switch.
    @State private var sweepsOnPresentation = true

    @State private var isMainWindowPresented = false

    var body: some View {
        workspaceContent
            // SwiftUI enforces maxWidth only with `.windowResizability(.contentSize)`;
            // AppKit limits alone let drags exceed it until the next activation.
            .frame(
                minWidth: MainWindowLayout.minWidth,
                maxWidth: MainWindowLayout.maxWidth,
                minHeight: MainWindowLayout.minHeight
            )
            .environmentObject(toasts)
            .overlay(alignment: .bottomTrailing) { ToastStackView().environmentObject(toasts) }
            .onDisappear { toasts.cancelAll() }
            // Omit `placement: .toolbar`: `DefaultToolbarItem` places the field, and
            // specifying it here adds a duplicate search item and flexible space.
            .searchable(
                text: $searchQuery,
                prompt: workspace.searchPrompt
            )
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 10) {
                        Text(workspace.title)
                            .font(.headline)

                        DictationCountLabel(box: countBox)
                    }
                    // Prevent the toolbar from truncating the workspace title.
                    .fixedSize()
                }
                // Constant: varying this by state triggers window-chrome crashes.
                .sharedBackgroundVisibility(.hidden)

                // Explicit so `.searchable` doesn't add a duplicate search item and space.
                // Known and unfixed: `.searchable` always pins the field trailing; moving it needs AppKit.
                DefaultToolbarItem(kind: .search, placement: .primaryAction)

                ToolbarItem(placement: .primaryAction) {
                    RecoveryToolbarControl(openOnboarding: openOnboardingIfNeeded)
                }
            }
            .searchFocused($searchFocused)
            .focusedSceneValue(\.searchDictationHistoryAction, searchAction)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                guard let window = note.object as? NSWindow,
                      AppWindowIdentity.isMainWindow(window) else { return }
                isMainWindowPresented = true
                sweepForPresentation()
                focusSearchForPresentation()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                guard let window = note.object as? NSWindow,
                      AppWindowIdentity.isMainWindow(window) else { return }
                opensWithSearchFocused = true
                sweepsOnPresentation = true
                isMainWindowPresented = false
            }
            .onAppear {
                searchAction.perform = { searchFocused = true }
                runtime.coordinator.registerSettingsWindowOpener { openWindow(id: "settings") }
                openOnboardingIfNeeded()
                // Cover SwiftUI content rebuilds when the window is already key (no `didBecomeKey`).
                if let window = NSApp.keyWindow, AppWindowIdentity.isMainWindow(window) {
                    isMainWindowPresented = true
                    sweepForPresentation()
                    focusSearchForPresentation()
                }
            }
            .onChange(of: runtime.preferences.onboardingDismissed) { _, _ in openOnboardingIfNeeded() }
    }

    @ViewBuilder
    private var workspaceContent: some View {
        switch workspace {
        case .dictation:
            DictationWorkspaceContent(
                searchQuery: searchQuery,
                isMainWindowPresented: isMainWindowPresented,
                countBox: countBox
            )
        }
    }

    @MainActor
    private func sweepForPresentation() {
        guard sweepsOnPresentation else { return }
        sweepsOnPresentation = false
        runtime.coordinator.discardExpiredDictations()
    }

    // Defer one turn: `@FocusState` writes during `didBecomeKeyNotification` are dropped.
    // Known and accepted: non-activating front orders focus search on the next click.
    @MainActor
    private func focusSearchForPresentation() {
        guard opensWithSearchFocused else { return }
        opensWithSearchFocused = false
        Task { @MainActor in searchFocused = true }
    }

    // Resumes unfinished setup without clearing `onboardingDismissed`; restarting
    // via `restartOnboarding` is separate because it resets the shortcut monitor.
    private func openOnboardingIfNeeded() {
        guard !runtime.preferences.onboardingDismissed else { return }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "onboarding")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Owns `@Query` so SwiftData saves update only the list and count label, not `MainWindowView`'s toolbar.
private struct DictationWorkspaceContent: View {
    @Environment(AppRuntime.self) private var runtime
    @Query(sort: \DictationRecord.createdAt, order: .reverse) private var records: [DictationRecord]
    let searchQuery: String
    let isMainWindowPresented: Bool
    let countBox: DictationCountBox

    /// State drives reactivity on reopen; the live check covers SwiftUI content rebuilds
    /// that happen after the window is already key (with no further `didBecomeKey`).
    private var mainWindowIsOnScreen: Bool {
        if isMainWindowPresented { return true }
        return NSApp.windows.contains { AppWindowIdentity.isMainWindow($0) && $0.isVisible }
    }

    /// Hides in-flight jobs (inserted early for crash recovery) except explicit retries;
    /// owned here so the toolbar count and list stay in sync.
    private var visibleRecords: [DictationRecord] {
        // Closed Window scenes stay subscribed to SwiftData; skipping offscreen work
        // avoids rebuilding rows after each dictation (measured: ~370 ms stall).
        guard mainWindowIsOnScreen else { return [] }
        return records.filter {
            $0.transcriptionState != .transcribing
                || runtime.coordinator.retryingRecordID == $0.id
        }
    }

    var body: some View {
        // Compute once so the list and toolbar count don't scan `records` twice.
        let visible = visibleRecords
        // Do not count `visible` alone: it is empty while closed, so the toolbar
        // sizes for "0 dictations" and clips the real count 12pt into the traffic lights.
        let displayCount = mainWindowIsOnScreen ? visible.count : records.count
        return DictationHistoryView(records: visible, searchQuery: searchQuery)
            .onChange(of: displayCount, initial: true) { _, count in
                if countBox.count != count { countBox.count = count }
            }
    }
}

private struct DictationCountLabel: View {
    let box: DictationCountBox

    var body: some View {
        Text("\(box.count) \(box.count == 1 ? "dictation" : "dictations")")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("dictation-count")
    }
}

/// Isolated so credit/readiness refreshes don't re-evaluate `MainWindowView`'s toolbar.
private struct RecoveryToolbarControl: View {
    @Environment(AppRuntime.self) private var runtime
    let openOnboarding: () -> Void
    @State private var showingRecovery = false

    private var conditions: [RecoveryCondition] {
        RecoveryConditions.current(
            onboardingDismissed: runtime.preferences.onboardingDismissed,
            servicesEnabled: runtime.preferences.servicesEnabled,
            permission: runtime.coordinator.permissionReadiness,
            credential: runtime.coordinator.credentialReadiness,
            creditsResetAt: runtime.coordinator.creditsResetAt
        )
    }

    var body: some View {
        if !conditions.isEmpty {
            Button {
                showingRecovery = true
            } label: {
                // Keep default toolbar button styling; `.plain` drops metrics and hover highlight.
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
            }
            .help("Scriber needs attention")
            .accessibilityLabel("Scriber needs attention")
            .accessibilityIdentifier("recovery-conditions")
            .popover(isPresented: $showingRecovery, arrowEdge: .bottom) {
                RecoveryConditionsPopover(conditions: conditions) { condition in
                    showingRecovery = false
                    guard let destination = condition.kind.settingsDestination else {
                        return openOnboarding()
                    }
                    runtime.coordinator.openSettingsWindow(destination: destination)
                }
            }
        }
    }
}

extension RecoveryConditionKind {
    var settingsDestination: MainWindowDestination? {
        switch self {
        case .setupUnfinished: nil
        case .permissions: .permissions
        case .apiKey: .apiKey
        case .usage: .usage
        }
    }
}

private struct RecoveryConditionsPopover: View {
    let conditions: [RecoveryCondition]
    let onAction: (RecoveryCondition) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(conditions) { condition in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(condition.title)
                            .font(.headline)
                            .accessibilityIdentifier(condition.accessibilityIdentifier)
                        Text(condition.message)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(condition.actionTitle) { onAction(condition) }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                    }
                }
                if condition.id != conditions.last?.id { Divider() }
            }
        }
        // AppKit adds horizontal popover insets, so symmetric padding looks too wide.
        .padding(.vertical, 16)
        .padding(.horizontal, 12)
        // Fixed width keeps the popover anchored consistently across condition lengths.
        .frame(width: 300)
    }
}

struct MenuBarContent: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(AppRuntime.self) private var runtime

    @Query(MenuBarContent.recentDictationsFetch) private var recentDictations: [DictationRecord]

    private static var recentDictationsFetch: FetchDescriptor<DictationRecord> {
        var descriptor = FetchDescriptor<DictationRecord>(
            predicate: #Predicate { $0.transcriptionStateRaw == "succeeded" && $0.text != nil },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 5
        return descriptor
    }

    // Caps submenu width, which tracks its longest item title.
    private static let recentDictationLength = 60

    var body: some View {
        Group {
            // Main window is suppressed during setup, so this menu is the only way back in.
            if !runtime.preferences.onboardingDismissed {
                Button("Finish Setup…") { openOnboarding() }
                Divider()
            } else {
                header
                updateRows
                warnings
                Divider()
                dictationRows
                credits
                Divider()
                Button("Check for Updates…") { runtime.checkForUpdatesFromMenu() }
                    .disabled(!canStartUpdateFlow)
                Button("Settings…") { openMain(destination: .settings) }
                    .keyboardShortcut(",", modifiers: .command)
                Divider()
            }
            Button("Quit Scriber") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .onAppear {
            runtime.coordinator.startServices()
            if !runtime.preferences.onboardingDismissed { openOnboarding() }
        }
    }

    private var header: some View {
        // Do not split into a second `Text`: menu updates redraw the title without
        // its subtitle until hover, whereas one attributed string redraws whole.
        Button { openMain(destination: .dictation) } label: { Text(Self.headerTitle) }
            .badge(Text("Open"))
    }

    private static var headerTitle: AttributedString {
        var name = AttributedString("Scriber")
        name.font = .title3.weight(.semibold)
        var version = AttributedString(
            "\n\(AppCoordinator.displayVersion(AppCoordinator.runningVersion)) (\(AppCoordinator.runningBuild))"
        )
        version.font = .subheadline
        version.foregroundColor = .secondary
        return name + version
    }

    @ViewBuilder private var updateRows: some View {
        let updater = runtime.softwareUpdater
        switch MenuUpdateRows.resolve(
            offer: updater.offer,
            automaticallyUpdate: runtime.preferences.automaticallyUpdate,
            flowIsDownloading: { if case .downloading = updater.flow { true } else { false } }(),
            recentUpdate: runtime.preferences.recentUpdate,
            acknowledgedVersion: runtime.preferences.acknowledgedRecentUpdate,
            now: Date()
        ) {
        case .none:
            EmptyView()
        case .updated(let version):
            Button {
                runtime.preferences.acknowledgedRecentUpdate = version
                NSWorkspace.shared.open(UpdateLinks.releasePage(version: version))
            } label: {
                Text("Updated to \(AppCoordinator.displayVersion(version))")
            }
            .badge(Text("See What's New"))
        case .available(let version):
            Button("Update to \(AppCoordinator.displayVersion(version))") { updater.beginDownloadFlow() }
                .disabled(!canStartUpdateFlow)
            Button("What's New in \(AppCoordinator.displayVersion(version))") {
                NSWorkspace.shared.open(UpdateLinks.releasePage(version: version))
            }
        case .downloading(let version):
            Text("Downloading \(AppCoordinator.displayVersion(version))…")
        case .ready(let version):
            Button { updater.install() } label: {
                Text("\(AppCoordinator.displayVersion(version)) is ready")
            }
            .badge(Text("Relaunch Now"))
            .disabled(runtime.coordinator.blocksUpdate)
        }
    }

    @ViewBuilder private var warnings: some View {
        let permissionsNeedAttention = !runtime.coordinator.permissionReadiness.isReady
        let credentials = runtime.coordinator.credentialReadiness
        if permissionsNeedAttention || !credentials.isReady {
            Divider()
            if permissionsNeedAttention {
                Button("Permissions Required…") { openMain(destination: .permissions) }
            }
            if !credentials.isReady {
                Button("\(credentials.title)…") {
                    openMain(destination: credentials.resolvesInUsageSettings ? .usage : .apiKey)
                }
            }
        }
    }

    @ViewBuilder private var dictationRows: some View {
        let coordinator = runtime.coordinator
        let isRecording = { if case .recording = coordinator.phase { true } else { false } }()
        let isFinishing = !isRecording && coordinator.hasDictationWorkInFlight
        // Measured: 373 ms menu-close delay before the action runs, then 20 ms to the pill.
        // A menu-style `MenuBarExtra` cannot fire earlier; keep the shortcut as the fast path.
        Button(isRecording ? "Stop Dictation" : isFinishing ? "Transcribing…" : "Start Dictation") {
            coordinator.startHandsFreeFromMenu()
        }
        .badge(isRecording || isFinishing ? nil : Text(runtime.preferences.dictationShortcut.displayName))
        .disabled(isFinishing || coordinator.updateStep?.isWorking == true)
        Menu("Recent Dictations") {
            ForEach(recentDictations) { record in
                Button { coordinator.copyFromMenu(record) } label: {
                    Label(Self.recentDictationTitle(record.text ?? ""), systemImage: "doc.on.doc")
                }
                .labelStyle(.titleAndIcon)
            }
        }
        .disabled(recentDictations.isEmpty)
    }

    @ViewBuilder private var credits: some View {
        if runtime.preferences.transcriptionProvider.reportsCredits,
           let percentage = runtime.preferences.subscriptionUsage?.remainingPercentage {
            Divider()
            Button("ElevenLabs credits: \(percentage)% left") { openMain(destination: .usage) }
        }
    }

    private var canStartUpdateFlow: Bool {
        !runtime.coordinator.blocksUpdate
            && runtime.softwareUpdater.flow?.isWorking != true
            && runtime.softwareUpdater.canCheck
    }

    static func recentDictationTitle(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard line.count > recentDictationLength else { return line }
        let cut = line.prefix(recentDictationLength)
        let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return atWord.trimmingCharacters(in: .whitespaces) + "…"
    }

    private func openOnboarding() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "onboarding")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openMain(destination: MainWindowDestination) {
        runtime.coordinator.selectMainWindowDestination(destination)
        NSApp.setActivationPolicy(.regular)
        switch destination {
        case .dictation:
            openWindow(id: "main")
        case .settings, .apiKey, .usage, .microphone, .permissions:
            openWindow(id: "settings")
        }
        NSApp.activate(ignoringOtherApps: true)
    }

}


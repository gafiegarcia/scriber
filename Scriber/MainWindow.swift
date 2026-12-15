import AppKit
import SwiftData
import SwiftUI
#if SWIFT_PACKAGE
import ScriberCore
#endif

struct MainWindowView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var runtime: AppRuntime
    @Query(sort: \DictationRecord.createdAt, order: .reverse) private var records: [DictationRecord]
    @State private var workspace: Workspace = .dictation
    @State private var searchQuery = ""
    @State private var showingRecovery = false
    @StateObject private var toasts = ToastPresenter()
    @FocusState private var searchFocused: Bool

    /// Whether the next time this window becomes key counts as *opening* it.
    ///
    /// Becoming key is the one signal every route back on screen shares, and the
    /// first moment asking for focus can succeed. `onAppear` is neither: it runs
    /// before the window is key, and several routes order a retained window front
    /// without SwiftUI presenting anything.
    ///
    /// Consumed once per presentation, re-armed only by a close — becoming key also
    /// happens on an app switch, an unhide, and a de-miniaturize, and moving focus
    /// then drops a transcript selection the user was part-way through making.
    @State private var opensWithSearchFocused = true

    /// Whether the retention sweep still owes this presentation a run. Armed by a
    /// close, the same way `opensWithSearchFocused` is: becoming key also happens
    /// on every app switch and unhide, and the list does not need re-sweeping each
    /// time focus comes back to a window already showing it.
    @State private var sweepsOnPresentation = true

    /// Whether this window is presented. Read through `mainWindowIsOnScreen`,
    /// never directly — on its own it misses the case where SwiftUI rebuilt this
    /// content after the window was already key.
    @State private var isMainWindowPresented = false

    private var recoveryConditions: [RecoveryCondition] {
        RecoveryConditions.current(
            onboardingDismissed: runtime.preferences.onboardingDismissed,
            servicesEnabled: runtime.preferences.servicesEnabled,
            permission: runtime.coordinator.permissionReadiness,
            credential: runtime.coordinator.credentialReadiness,
            creditsResetAt: runtime.coordinator.creditsResetAt
        )
    }

    /// A record is inserted before its transcription starts, so an interrupted job
    /// keeps its audio and can be recovered at the next launch. Until the outcome is
    /// known the row would read "Transcription failed." purely because no text or
    /// error exists yet, so in-flight dictations stay out of the list. One the user
    /// explicitly retried is exempt, and keeps its "Retrying" label.
    ///
    /// The window owns this rather than the page: the toolbar count and the list
    /// have to agree, and two copies of the filter is how they stop agreeing.
    private var visibleRecords: [DictationRecord] {
        // Nothing to show for a window nobody can see. SwiftUI keeps a `Window`
        // scene alive after it closes, so this view stays subscribed to the store
        // and re-runs on every insert — which is to say on every dictation. A
        // profile of sixty seconds of real dictation put the top of the main
        // thread here and in what this feeds: filtering every record twice, then
        // grouping all of them by day, then building rows, for a window that was
        // not on screen. That was most of a ~370 ms stall after each dictation.
        //
        // The list and the count both read this, so one guard covers both, and
        // they cannot disagree about what is visible.
        guard mainWindowIsOnScreen else { return [] }
        return records.filter {
            $0.transcriptionState != .transcribing
                || runtime.coordinator.retryingRecordID == $0.id
        }
    }

    /// Whether the main window is actually on screen.
    ///
    /// Both halves are needed. The published flag is what makes this reactive —
    /// opening the window has to re-run a body that returned nothing — while the
    /// live check is what makes it correct on the orderings the flag misses, the
    /// same ones `onAppear` already guards against: SwiftUI rebuilding this
    /// content after the window is key, so no `didBecomeKey` is coming. Without
    /// it the window can come back showing an empty history.
    private var mainWindowIsOnScreen: Bool {
        if isMainWindowPresented { return true }
        return NSApp.windows.contains { AppWindowIdentity.isMainWindow($0) && $0.isVisible }
    }

    var body: some View {
        // Filtered once and handed to both readers. `visibleRecords` is a computed
        // property, so the list and the toolbar count each used to run it — two
        // passes over every record on every insert, which a profile put second
        // only to building the rows themselves.
        let visible = visibleRecords
        return workspaceContent(visible)
            // Where the width cap is enforced. SwiftUI derives a `Window` scene's
            // resize limits from its content, and only honors the maximum under
            // `.windowResizability(.contentSize)` — which the scene declares.
            // Setting it in AppKit alone let the window be dragged wider and only
            // snapped it back on the next activation.
            .frame(
                minWidth: MainWindowLayout.minWidth,
                maxWidth: MainWindowLayout.maxWidth,
                minHeight: MainWindowLayout.minHeight
            )
            .environmentObject(toasts)
            .overlay(alignment: .bottomTrailing) { ToastStackView().environmentObject(toasts) }
            .onDisappear { toasts.cancelAll() }
            // No `placement: .toolbar`: the toolbar's own `DefaultToolbarItem`
            // places the field, and asking for it here as well contributes a
            // second one with a second flexible space behind it.
            .searchable(
                text: $searchQuery,
                prompt: workspace.searchPrompt
            )
            .toolbar {
                // One item, because both parts describe the workspace: which one,
                // and how much it holds. Adjacency is what keeps the count reading
                // as its subtitle rather than as a separate fact.
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 10) {
                        // Plain text, because it is not a control. It earns a
                        // background back when Transcription lands and this
                        // becomes a Picker.
                        Text(workspace.title)
                            .font(.headline)

                        // Do not: count `visible` alone. It is empty while the
                        // window is closed, and the toolbar sizes this group from
                        // that "0 dictations" on reopen, then centers the real
                        // count in the narrower slot — 12pt into the traffic
                        // lights. `records.count` costs nothing; filtering is
                        // what the guard spares.
                        Text(Self.dictationCountLabel(mainWindowIsOnScreen ? visible.count : records.count))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("dictation-count")
                    }
                    // The toolbar compresses this group to a truncating width
                    // otherwise, which turns the workspace name into "Dictati…".
                    .fixedSize()
                }
                // Constant: varying it by state asks SwiftUI to reconcile window
                // chrome, which is what this window has already crashed on.
                .sharedBackgroundVisibility(.hidden)

                // Declared rather than left implicit: `.searchable` otherwise
                // contributes a second search item and a second flexible space,
                // leaving the button balanced between two springs mid-titlebar.
                //
                // Known and unfixed: this button cannot sit beside the search
                // field. `.searchable` anchors the field to the trailing edge
                // behind a flexible space of its own, and nothing declared here
                // gets past it — `.primaryAction` and `.confirmationAction`
                // measure identically, and declaration order does not move it.
                // Reaching the mockup's position means hand-building the field
                // in AppKit, which is machinery this window has already crashed on.
                DefaultToolbarItem(kind: .search, placement: .primaryAction)

                // The warning sits here rather than with the workspace because it
                // reports that the *app* cannot run, which is not a fact about
                // Dictation.
                ToolbarItem(placement: .primaryAction) {
                    if !recoveryConditions.isEmpty { recoveryControl }
                }
            }
            .searchFocused($searchFocused)
            .focusedSceneValue(\.searchDictationHistoryAction, { searchFocused = true })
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
                runtime.coordinator.registerSettingsWindowOpener { openWindow(id: "settings") }
                openOnboardingIfNeeded()
                // If SwiftUI rebuilt this content after the window was already key,
                // no further `didBecomeKey` is coming and the presentation would go
                // unserved. Reading the key window tells the two orderings apart
                // without guessing at a delay between them.
                if let window = NSApp.keyWindow, AppWindowIdentity.isMainWindow(window) {
                    isMainWindowPresented = true
                    sweepForPresentation()
                    focusSearchForPresentation()
                }
            }
            .onChange(of: runtime.preferences.onboardingDismissed) { _, _ in openOnboardingIfNeeded() }
    }

    /// Present only while something is wrong, and carrying every condition at
    /// once rather than the worst one.
    private var recoveryControl: some View {
        Button {
            showingRecovery = true
        } label: {
            // Nothing around the glyph, and no `.plain`. The toolbar's own button
            // treatment supplies both the control metrics and the hover highlight;
            // hand-padding a plain button opts out of both.
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
        }
        .help("Scriber needs attention")
        .accessibilityLabel("Scriber needs attention")
        .accessibilityIdentifier("recovery-conditions")
        .popover(isPresented: $showingRecovery, arrowEdge: .bottom) {
            RecoveryConditionsPopover(conditions: recoveryConditions) { condition in
                showingRecovery = false
                guard let destination = condition.kind.settingsDestination else {
                    return openOnboardingIfNeeded()
                }
                runtime.coordinator.openSettingsWindow(destination: destination)
            }
        }
    }

    @ViewBuilder
    private func workspaceContent(_ visible: [DictationRecord]) -> some View {
        switch workspace {
        case .dictation:
            DictationHistoryView(records: visible, searchQuery: searchQuery)
        }
    }

    /// Counts what the workspace holds, not what the current search matches: the
    /// number is a property of the history, not of the query.
    private static func dictationCountLabel(_ count: Int) -> String {
        return "\(count) \(count == 1 ? "dictation" : "dictations")"
    }

    /// Consumes a pending presentation by clearing out dictations past their
    /// retention period, so the list is current the moment it is looked at.
    @MainActor
    private func sweepForPresentation() {
        guard sweepsOnPresentation else { return }
        sweepsOnPresentation = false
        runtime.coordinator.discardExpiredDictations()
    }

    /// Consumes a pending presentation by focusing the toolbar's search field.
    ///
    /// Deferred by one main-actor turn. `didBecomeKeyNotification` is posted from
    /// inside AppKit's key-window transition, and a `@FocusState` write SwiftUI
    /// cannot satisfy yet is dropped silently rather than queued.
    ///
    /// Known and accepted: a route that orders the window front without winning
    /// activation leaves this armed, so search takes focus on the click that
    /// eventually makes the window key — even a click that landed on a row. Do not
    /// add a mouse-event filter for it.
    @MainActor
    private func focusSearchForPresentation() {
        guard opensWithSearchFocused else { return }
        opensWithSearchFocused = false
        Task { @MainActor in searchFocused = true }
    }

    /// Resumes an unfinished setup. The guard is this method's meaning, not a
    /// ritual to be hoisted into the opener: it runs on every appearance of the
    /// main window and on every change of the flag, so a version that cleared
    /// `onboardingDismissed` the way `restartOnboarding` does would restart setup
    /// each time the window came up. Resuming and restarting are different asks
    /// and only the second may touch the flag — a restart also returns the step to
    /// zero, which stops the shortcut monitor, and that shortcut carries `Escape`.
    private func openOnboardingIfNeeded() {
        guard !runtime.preferences.onboardingDismissed else { return }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "onboarding")
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension RecoveryConditionKind {
    /// `nil` for the one condition Settings cannot resolve: unfinished setup is
    /// answered by setup, not by a pane.
    var settingsDestination: MainWindowDestination? {
        switch self {
        case .setupUnfinished: nil
        case .permissions: .permissions
        case .apiKey: .apiKey
        case .usage: .usage
        }
    }
}

/// Every unresolved condition at once, each with its own way out. The window
/// showing all of them is what lets the floating pill show one at a time.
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
        // AppKit insets popover content horizontally on its own, so an equal
        // padding on all four sides reads as wider at the sides than the top.
        .padding(.vertical, 16)
        .padding(.horizontal, 12)
        // Fixed, not content-sized: a width that follows the message puts the
        // popover in a different place under the toolbar button for every
        // condition. One width for all of them stays put.
        .frame(width: 300)
    }
}

struct MenuBarContent: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var runtime: AppRuntime

    /// The newest transcripts and nothing older, so a store of thousands is
    /// never read whole to fill five rows.
    @Query(MenuBarContent.recentDictationsFetch) private var recentDictations: [DictationRecord]

    private static var recentDictationsFetch: FetchDescriptor<DictationRecord> {
        var descriptor = FetchDescriptor<DictationRecord>(
            predicate: #Predicate { $0.transcriptionStateRaw == "succeeded" && $0.text != nil },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 5
        return descriptor
    }

    /// How much of a transcript a Recent Dictations row shows. This is what sets
    /// the submenu's width, since a menu is as wide as its longest title.
    private static let recentDictationLength = 60

    var body: some View {
        Group {
            // The only surface left when setup is closed part-way: the main
            // window is suppressed for the whole of setup, so the toolbar's
            // warning control does not exist to carry this — and Open Scriber
            // would put on screen the window that suppression exists to keep away.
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

    /// The row Open Scriber became: the app's name as a heading, its version
    /// beneath, and the badge saying what a click does.
    private var header: some View {
        // Do not: split the version into a second `Text`, which the menu draws as
        // the item's subtitle. Any update to the open menu — a dictation starting
        // under it — redrew the title without the subtitle until the row was
        // hovered. One attributed title is redrawn whole.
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

    /// In the header's group, without a divider of their own: they are about the
    /// version the header names.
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

    /// One divider for the whole group, not one per item. A separator says a
    /// group of commands has ended; drawn above each warning it says the two are
    /// different kinds of thing, when they are the same kind and the user has two
    /// of them.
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
        // Measured: 373 ms from releasing the mouse on this item to its action
        // running, every one of them macOS closing the menu, then 20 ms to the
        // pill. A menu-style `MenuBarExtra` is told nothing sooner, so the
        // shortcut stays the fast way in, and a press inside that gap wins.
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

    /// Hidden for a key that cannot read its usage: a row that can only say
    /// "unknown" is not worth a line in a menu. Hidden too while dictation goes
    /// to Groq, which has no balance — ElevenLabs' credits would describe a
    /// provider nothing is spending.
    @ViewBuilder private var credits: some View {
        if runtime.preferences.transcriptionProvider.reportsCredits,
           let percentage = runtime.preferences.subscriptionUsage?.remainingPercentage {
            Divider()
            Button("ElevenLabs credits: \(percentage)% left") { openMain(destination: .usage) }
        }
    }

    /// Check for Updates… and Update to vX, which start the update pill. Not while
    /// a dictation owns the pill, not while a check or download already runs, and
    /// not while Sparkle is busy in the background.
    private var canStartUpdateFlow: Bool {
        !runtime.coordinator.blocksUpdate
            && runtime.softwareUpdater.flow?.isWorking != true
            && runtime.softwareUpdater.canCheck
    }

    /// One line of a transcript, cut at a word where one is near.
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


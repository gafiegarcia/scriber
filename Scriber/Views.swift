import AppKit
import SwiftData
import SwiftUI
#if SWIFT_PACKAGE
import ScriberCore
#endif

/// Shared by the scene and window layer so Settings stays fixed at this size.
enum SettingsWindowLayout {
    static let width: CGFloat = 660
    static let height: CGFloat = 520
}

/// Shared by the scene and window layer. `maxWidth` is the window, not the
/// transcript column (~70pt narrower after list and row insets).
enum MainWindowLayout {
    static let maxWidth: CGFloat = 800
    static let minWidth: CGFloat = 640
    static let minHeight: CGFloat = 480
    static let defaultHeight: CGFloat = 640
}

/// Reference-compared so `MainWindowView` body updates don't invalidate `MainWindowCommands`
/// and make SwiftUI reinstall the main menu while it is open.
@MainActor
final class SearchDictationHistoryAction: Equatable {
    var perform: (() -> Void)?

    nonisolated static func == (lhs: SearchDictationHistoryAction, rhs: SearchDictationHistoryAction) -> Bool {
        lhs === rhs
    }
}

struct SearchDictationHistoryActionKey: FocusedValueKey {
    typealias Value = SearchDictationHistoryAction
}

extension FocusedValues {
    var searchDictationHistoryAction: SearchDictationHistoryAction? {
        get { self[SearchDictationHistoryActionKey.self] }
        set { self[SearchDictationHistoryActionKey.self] = newValue }
    }
}

enum KeySaveFeedback {
    case saved(TranscriptionProvider)
    case failed(String)

    var message: String {
        switch self {
        case .saved(let provider): "API key verified with \(provider.displayName) and saved in your Mac login Keychain."
        case .failed(let message): message
        }
    }

    var systemImage: String {
        switch self {
        case .saved: "checkmark.shield.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .saved: .green
        case .failed: .red
        }
    }
}


enum SettingsTab: String, Hashable, CaseIterable, Identifiable {
    case general
    case dictation
    case sound
    case providers
    case permissions

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .dictation: "Dictation"
        case .sound: "Sound"
        case .providers: "Providers"
        case .permissions: "Permissions"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .dictation: "text.bubble"
        case .sound: "speaker.wave.2"
        case .providers: "key"
        case .permissions: "hand.raised"
        }
    }

    var accessibilityIdentifier: String { "settings-tab-\(rawValue.lowercased())" }
}

extension MainWindowDestination {
    /// `nil` leaves Settings on whatever tab the user last chose.
    var settingsTab: SettingsTab? {
        switch self {
        case .dictation, .settings: nil
        case .apiKey, .usage: .providers
        case .microphone: .sound
        case .permissions: .permissions
        }
    }
}

private enum SettingsPaneLayout {
    static let captionGap: CGFloat = 4
    static let nestedSettingGap: CGFloat = 14
    static let pageActionGap: CGFloat = 12
    static let paneMargin: CGFloat = 26
    static let paneEdgeGap: CGFloat = 16
    /// Measured: matches AppKit's unreported toggle-caption font (10.5pt ink; `.caption` is 9.5pt).
    static let cardCaption: Font = .subheadline
    static let pageCaption: Font = .callout
}

/// Single wrapper so callers cannot render the mute toggle without prompting on opt-in.
struct MuteOtherAudioToggle<Content: View>: View {
    @Binding var isOn: Bool
    /// Called on opt-in so the prompt does not appear mid-dictation.
    let requestAccess: () -> Void
    @ViewBuilder let content: (Binding<Bool>) -> Content

    var body: some View {
        content(asking)
    }

    /// Relies on `NSAudioCaptureUsageDescription` in the macOS prompt instead of a pre-prompt.
    private var asking: Binding<Bool> {
        Binding(
            get: { isOn },
            set: { turningOn in
                let wasOff = !isOn
                isOn = turningOn
                if turningOn, wasOff { requestAccess() }
            }
        )
    }
}

/// Two-`Text` label keeps the caption in the same grouped-`Form` row with AppKit's caption style.
private struct SettingsToggle: View {
    let title: String
    let caption: String?
    @Binding var isOn: Bool

    init(_ title: String, caption: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.caption = caption
        self._isOn = isOn
    }

    var body: some View {
        if let caption {
            Toggle(isOn: $isOn) {
                Text(title)
                Text(caption).padding(.top, SettingsPaneLayout.captionGap)
            }
        } else {
            Toggle(title, isOn: $isOn)
        }
    }
}

/// Platform: use `contentMargins`, not `padding` — padding stops the form scrolling
/// under the toolbar and makes AppKit fill the titlebar with an opaque band.
private struct SettingsPane<Content: View>: View {
    let accessibilityIdentifier: String
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .accessibilityIdentifier(accessibilityIdentifier)
            .contentMargins(.horizontal, SettingsPaneLayout.paneMargin, for: .scrollContent)
            .contentMargins(.vertical, SettingsPaneLayout.paneEdgeGap, for: .scrollContent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SettingsPageActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack {
            Spacer()
            content
        }
        .padding(.top, SettingsPaneLayout.pageActionGap)
    }
}

struct SettingsView: View {
    @Environment(AppRuntime.self) private var runtime
    let onShortcutConfigurationCaptureChanged: (Bool) -> Void
    @State private var selectedTab: SettingsTab = .general
    /// Owned here so leaving the General tab can revoke the recorder's local key monitor.
    @State private var activeShortcutRecorderID: String?
    @State private var apiKeys: [TranscriptionProvider: String] = [:]
    /// Deferred across tab switches; `@FocusState` writes before the pane mounts are dropped.
    @State private var pendingKeyFieldFocus: TranscriptionProvider?
    @State private var refusalResetToken = 0
    /// Platform: SwiftUI reuses `Window` scene scroll views across closes; bumping this
    /// resets scroll position on each visit.
    @State private var visitToken = 0

    init(onShortcutConfigurationCaptureChanged: @escaping (Bool) -> Void = { _ in }) {
        self.onShortcutConfigurationCaptureChanged = onShortcutConfigurationCaptureChanged
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab(value: SettingsTab.general) {
                GeneralSettingsPane(
                    activeShortcutRecorderID: $activeShortcutRecorderID,
                    refusalResetToken: refusalResetToken
                )
            } label: {
                tabLabel(.general)
            }
            Tab(value: SettingsTab.dictation) {
                DictationSettingsPane { selectedTab = .providers }
            } label: {
                tabLabel(.dictation)
            }
            Tab(value: SettingsTab.sound) {
                SoundSettingsPane()
            } label: {
                tabLabel(.sound)
            }
            Tab(value: SettingsTab.providers) {
                ProvidersSettingsPane(
                    apiKeys: $apiKeys,
                    pendingKeyFieldFocus: $pendingKeyFieldFocus
                )
            } label: {
                tabLabel(.providers)
            }
            Tab(value: SettingsTab.permissions) {
                PermissionsSettingsPane()
            } label: {
                tabLabel(.permissions)
            }
        }
        .id(visitToken)
        .accessibilityIdentifier("settings-view")
        .frame(width: SettingsWindowLayout.width, height: SettingsWindowLayout.height)
        .onChange(of: activeShortcutRecorderID) { _, activeRecorderID in
            onShortcutConfigurationCaptureChanged(activeRecorderID != nil)
        }
        .onChange(of: runtime.coordinator.phase.isBusy) { _, isBusy in
            if isBusy { activeShortcutRecorderID = nil }
        }
        .onChange(of: selectedTab) { _, tab in
            // Swallows all key events if left active when General unmounts.
            if tab != .general { activeShortcutRecorderID = nil }
            // Closing the tab does not tear down the meter; release the mic explicitly.
            if tab != .sound { runtime.coordinator.stopMicrophoneTest() }
            // Also refreshes audio input devices.
            if tab == .sound || tab == .permissions {
                runtime.coordinator.refreshPermissions(source: .settings)
            }
        }
        .onAppear {
            apiKeys = [:]
            runtime.coordinator.refreshPermissions(source: .settings)
            applyMainWindowRequest(runtime.coordinator.mainWindowRequest)
        }
        .onChange(of: runtime.coordinator.mainWindowRequest) { _, request in
            applyMainWindowRequest(request)
        }
        .onDisappear {
            activeShortcutRecorderID = nil
            runtime.coordinator.stopMicrophoneTest()
            onShortcutConfigurationCaptureChanged(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard let window = note.object as? NSWindow,
                  AppWindowIdentity.isSettingsWindow(window) else { return }
            activeShortcutRecorderID = nil
            runtime.coordinator.stopMicrophoneTest()
            onShortcutConfigurationCaptureChanged(false)
            refusalResetToken += 1
            visitToken += 1
        }
    }

    private func tabLabel(_ tab: SettingsTab) -> some View {
        Label(tab.title, systemImage: tab.systemImage)
            .accessibilityIdentifier(tab.accessibilityIdentifier)
    }

    private func applyMainWindowRequest(_ request: MainWindowRequest?) {
        guard let request else { return }
        if let tab = request.destination.settingsTab { selectedTab = tab }
        if request.destination == .apiKey { pendingKeyFieldFocus = runtime.preferences.transcriptionProvider }
        // Defer one turn so clearing observable state does not mutate during this view's update (AttributeGraph abort).
        Task { @MainActor in runtime.coordinator.consumeMainWindowRequest() }
    }
}

private struct GeneralSettingsPane: View {
    private static let issuesURL = URL(string: "https://github.com/gafiegarcia/scriber/issues/new")

    @Environment(AppRuntime.self) private var runtime
    @Environment(\.openWindow) private var openWindow
    @Binding var activeShortcutRecorderID: String?
    let refusalResetToken: Int
    @State private var confirmRestartSetup = false
    @State private var launchAtLoginError: String?
    /// True only after macOS rejects an enable request, not when Launch at Login is simply off.
    @State private var launchAtLoginRefused = false

    var body: some View {
        @Bindable var preferences = runtime.preferences
        SettingsPane(accessibilityIdentifier: "settings-general-pane") {
            Section {
                VStack(alignment: .leading, spacing: SettingsPaneLayout.nestedSettingGap) {
                    Toggle("Launch at login", isOn: Binding(
                        get: { runtime.coordinator.launchAtLoginState.isOn },
                        set: { enabled in
                            do {
                                try runtime.coordinator.setLaunchAtLogin(enabled)
                                launchAtLoginError = nil
                            } catch {
                                launchAtLoginError = error.localizedDescription
                            }
                            launchAtLoginRefused = enabled && !runtime.coordinator.launchAtLoginState.isOn
                        }
                    ))
                    .accessibilityIdentifier("launch-at-login-toggle")
                    if let launchAtLoginError {
                        Text(launchAtLoginError).font(SettingsPaneLayout.cardCaption).foregroundStyle(.red)
                    }
                    if launchAtLoginRefused, let advice = runtime.coordinator.launchAtLoginState.recoveryAdvice {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(advice).font(SettingsPaneLayout.cardCaption).foregroundStyle(.secondary)
                            Button("Open Login Items…") { runtime.coordinator.openLoginItemsSettings() }
                                .controlSize(.small)
                        }
                        .accessibilityIdentifier("launch-at-login-advice")
                    }
                    SettingsToggle(
                        "Start in the background",
                        caption: "Only applies when macOS starts Scriber at login. Opening Scriber yourself always shows the window.",
                        isOn: $preferences.startInBackground
                    )
                    .accessibilityIdentifier("start-in-background-toggle")
                    // `.disabled` keeps the accent color on an "on" switch; drain the tint explicitly.
                    .tint(
                        runtime.coordinator.launchAtLoginState.isOn
                            ? Color.accentColor
                            : Color(nsColor: .tertiaryLabelColor)
                    )
                    .disabled(!runtime.coordinator.launchAtLoginState.isOn)
                    .padding(.leading, 18)
                }
                .onChange(of: runtime.coordinator.launchAtLoginState) { _, state in
                    if state.isOn { launchAtLoginRefused = false }
                }
                Toggle("Show in menu bar", isOn: $preferences.showInMenuBar)
                Toggle("Show in Dock", isOn: $preferences.showAppInDock)
                    .accessibilityIdentifier("show-app-in-dock-toggle")
            }
            Section {
                ShortcutPicker(
                    chord: $preferences.dictationShortcut,
                    customChord: $preferences.customShortcut,
                    activeRecorderID: $activeShortcutRecorderID,
                    isEditable: !runtime.coordinator.phase.isBusy,
                    refusalResetToken: refusalResetToken
                )
            } header: {
                // Override the header's inherited font and weight for the instruction text.
                VStack(alignment: .leading, spacing: SettingsPaneLayout.captionGap) {
                    Text("Shortcut")
                    Text("Tap to dictate and tap again to stop. Hold and release for quick dictation. Cancel recording with Escape.")
                        .font(SettingsPaneLayout.pageCaption)
                        .fontWeight(.regular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: SettingsPaneLayout.captionGap) {
                    HStack(spacing: 10) {
                        Text("Scriber \(AppCoordinator.displayVersion(AppCoordinator.runningVersion)) (\(AppCoordinator.runningBuild))")
                            .monospacedDigit()
                            .accessibilityLabel(
                                "Scriber version \(AppCoordinator.runningVersion), build \(AppCoordinator.runningBuild)"
                            )
                        Spacer(minLength: 0)
                        Button(action: { runtime.softwareUpdater.checkNow() }) {
                            HStack(spacing: 6) {
                                // Leading spinner grows the button leftward so the label stays anchored.
                                if runtime.softwareUpdater.isChecking {
                                    ActivitySpinner()
                                }
                                Text("Check for Updates")
                            }
                        }
                        .disabled(runtime.softwareUpdater.isChecking || isDownloadingUpdate)
                        .accessibilityIdentifier("check-for-updates")
                    }
                    HStack(spacing: 10) {
                        updateStatus
                        Spacer(minLength: 0)
                        if let version = updateStatusLine.whatsNewVersion {
                            Link("What's New", destination: UpdateLinks.releasePage(version: version))
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("update-whats-new")
                        }
                        switch updateStatusLine {
                        case .available:
                            Button("Install") { runtime.softwareUpdater.install() }
                                .buttonStyle(.borderedProminent)
                                .disabled(runtime.coordinator.blocksUpdate)
                                .accessibilityIdentifier("install-update")
                        case .ready:
                            Button("Relaunch Now") { runtime.softwareUpdater.install() }
                                .buttonStyle(.borderedProminent)
                                .disabled(runtime.coordinator.blocksUpdate)
                                .accessibilityIdentifier("install-update")
                        default:
                            EmptyView()
                        }
                    }
                }
                SettingsToggle(
                    "Automatically update",
                    caption: "Scriber asks GitHub once a day for a newer version. When this is on, it downloads the update and installs it the next time your Mac locks or Scriber quits. When it is off, Scriber asks first.",
                    isOn: $preferences.automaticallyUpdate
                )
                .accessibilityIdentifier("automatically-update-toggle")
            } header: {
                Text("Updates")
            }
            Section {
                EmptyView()
            } footer: {
                SettingsPageActions {
                    if let issuesURL = Self.issuesURL {
                        Link("Report a Bug…", destination: issuesURL)
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("report-a-bug")
                    }
                    Button("Redo Setup…") { confirmRestartSetup = true }
                        .accessibilityIdentifier("restart-onboarding")
                        .disabled(!runtime.coordinator.canRestartOnboarding)
                }
            }
        }
        .confirmationDialog("Go through setup again?", isPresented: $confirmRestartSetup) {
            Button("Redo Setup") {
                // Guard against a dictation starting in the same frame before calling openWindow.
                guard runtime.coordinator.canRestartOnboarding else { return }
                // Create the scene first; the coordinator waits for it before ordering front.
                openWindow(id: AppWindowIdentity.onboardingSceneID)
                runtime.coordinator.restartOnboarding()
            }
        } message: {
            Text("Your key, permissions, and history are kept. Setup shows each step's current state.")
        }
        // Platform: macOS does not redraw a dialog button disabled after presentation, so dismiss it.
        .onChange(of: runtime.coordinator.canRestartOnboarding) { _, canRestart in
            if !canRestart { confirmRestartSetup = false }
        }
    }

    private var updateStatus: some View {
        Text(updateStatusText)
            .font(SettingsPaneLayout.cardCaption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("update-status")
    }

    private var updateStatusLine: UpdateStatusLine {
        UpdateStatusLine.resolve(
            offer: runtime.softwareUpdater.offer,
            checkError: runtime.softwareUpdater.checkError,
            recentUpdate: runtime.preferences.recentUpdate,
            lastCheck: runtime.preferences.lastUpdateCheck,
            now: Date()
        )
    }

    private var isDownloadingUpdate: Bool {
        if case .downloading = runtime.softwareUpdater.offer { true } else { false }
    }

    private var updateStatusText: String {
        switch updateStatusLine {
        case .ready(let version):
            "\(AppCoordinator.displayVersion(version)) is ready."
        case .available(let version):
            "\(AppCoordinator.displayVersion(version)) is available."
        case .downloading(let version):
            "Downloading \(AppCoordinator.displayVersion(version))…"
        case .updated(let version, let day):
            "Updated to \(AppCoordinator.displayVersion(version)) \(day)."
        case .failed(let message):
            message
        case .current(let lastCheck):
            "You're on the latest version. Last checked: \(Self.lastCheckedDescription(lastCheck))."
        case .neverChecked:
            "No check has run yet."
        }
    }

    /// `.relative` formats <60s as "in 0 seconds"; recomputed only per visit.
    private static func lastCheckedDescription(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60
            ? "just now"
            : date.formatted(.relative(presentation: .named))
    }
}

private struct DictationSettingsPane: View {
    @Environment(AppRuntime.self) private var runtime
    @Environment(\.modelContext) private var modelContext
    let onConfigureProviders: () -> Void
    @State private var newKeyterm = ""
    @State private var keytermError: String?
    @State private var confirmClearHistory = false
    @State private var showsKeytermHelp = false

    /// Measured: count in store, not `@Query` (~5 MB retained for 1,856 records).
    /// Platform: `Window` scenes stay alive after close, so that cost persists for the launch.
    @State private var clearableCount = 0

    /// Excludes in-flight transcriptions whose audio is still in use.
    private func refreshClearableCount() {
        let transcribing = TranscriptionState.transcribing.rawValue
        let descriptor = FetchDescriptor<DictationRecord>(
            predicate: #Predicate { $0.transcriptionStateRaw != transcribing }
        )
        clearableCount = (try? modelContext.fetchCount(descriptor)) ?? 0
    }

    var body: some View {
        @Bindable var preferences = runtime.preferences
        SettingsPane(accessibilityIdentifier: "settings-dictation-pane") {
            Section {
                providerSetting
            }
            Section {
                Picker("Language", selection: $preferences.languageCode) {
                    Text("Automatic").tag("auto")
                    Text("English").tag("en")
                    Text("Indonesian").tag("id")
                }
                if provider.removesFillerWords {
                    Toggle("Remove filler words and false starts", isOn: $preferences.noVerbatim)
                } else {
                    SettingsToggle(
                        "Remove filler words and false starts",
                        caption: "Only ElevenLabs offers this. Whisper leaves out some filler words on its own.",
                        isOn: .constant(false)
                    )
                    .disabled(true)
                }
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent {
                        HStack {
                            TextField(text: $newKeyterm, prompt: Text("Name or term")) {
                                Text("Keyterm")
                            }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            // Without `.leading`, an empty focused field can scroll long prompts right-aligned.
                            .multilineTextAlignment(.leading)
                            // Fixed width avoids reflow and the prompt quirk; `.fixedSize` with min/max lets it exceed bounds.
                            .frame(width: 200)
                            .onSubmit(submitKeyterm)
                            .accessibilityIdentifier("keyterm-field")
                            Button("Add", action: submitKeyterm)
                                .disabled(!canAddKeyterm)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Keyterms")
                            Button {
                                showsKeytermHelp = true
                            } label: {
                                Image(systemName: "questionmark.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("About keyterms")
                            .popover(isPresented: $showsKeytermHelp) {
                                // Without `.fixedSize`, wrapped popover text clips to single-line height.
                                Text("Names, brands, and jargon you want spelled correctly.")
                                    .font(.callout)
                                    .padding()
                                    .frame(maxWidth: 220)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if let keytermError {
                        Text(keytermError).font(SettingsPaneLayout.cardCaption).foregroundStyle(.red)
                    }
                    if !runtime.preferences.keyterms.isEmpty {
                        KeytermsCard(terms: runtime.preferences.keyterms, onRemove: removeKeyterm)
                    }
                    Text(
                        provider.acceptsKeyterms
                            ? "ElevenLabs applies an additional usage charge when keyterms are sent."
                            : "Only ElevenLabs uses keyterms, so dictation through Groq leaves them out."
                    )
                    .font(SettingsPaneLayout.cardCaption).foregroundStyle(.secondary)
                }
            }
            Section {
                Picker(selection: $preferences.retainedAudioRetention) {
                    ForEach(RetainedAudioRetention.allCases, id: \.self) { retention in
                        Text(retention.label).tag(retention)
                    }
                } label: {
                    Text("Delete failed and canceled dictations")
                    Text("A failed or canceled dictation keeps its recording so you can retry it. This sets how long it is kept before both the recording and the entry are deleted.")
                        .padding(.top, SettingsPaneLayout.captionGap)
                }
                .accessibilityIdentifier("retained-audio-retention")

                HStack {
                    Button("Clear Dictation History…", role: .destructive) {
                        confirmClearHistory = true
                    }
                    .disabled(clearableCount == 0)
                    .accessibilityIdentifier("clear-dictation-history")
                    Spacer()
                    Text("\(clearableCount) \(clearableCount == 1 ? "entry" : "entries")")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog("Delete all dictation history?", isPresented: $confirmClearHistory) {
            Button("Delete All", role: .destructive) {
                runtime.coordinator.clearDictationHistory()
                refreshClearableCount()
            }
        } message: {
            Text("This permanently removes transcripts and any retained failed recordings.")
        }
        .task { refreshClearableCount() }
    }

    private var provider: TranscriptionProvider { runtime.preferences.transcriptionProvider }

    /// Keeps the active provider listed even if unverified so the picker is never blank.
    private var providerChoices: [TranscriptionProvider] {
        TranscriptionProvider.allCases.filter { runtime.preferences.keyVerified($0) || $0 == provider }
    }

    private var providerSetting: some View {
        @Bindable var preferences = runtime.preferences
        return VStack(alignment: .leading, spacing: SettingsPaneLayout.nestedSettingGap) {
            Picker(selection: Binding(
                get: { provider },
                set: { runtime.coordinator.selectTranscriptionProvider($0) }
            )) {
                ForEach(providerChoices) { choice in
                    Text(choice.displayName).tag(choice)
                }
            } label: {
                Text("Provider")
                Text(provider.summary)
                    .padding(.top, SettingsPaneLayout.captionGap)
            }
            .accessibilityIdentifier("transcription-provider")
            if provider.models.count > 1 {
                Picker(selection: $preferences.groqModel) {
                    ForEach(provider.models) { model in
                        Text(model == provider.recommendedModel ? "\(model.displayName) (Recommended)" : model.displayName)
                            .tag(model)
                    }
                } label: {
                    Text("Model")
                    Text(runtime.preferences.groqModel.summary)
                        .padding(.top, SettingsPaneLayout.captionGap)
                }
                .accessibilityIdentifier("transcription-model")
                .padding(.leading, 18)
            }
            HStack {
                if providerChoices.count < TranscriptionProvider.allCases.count {
                    Text("Add a key under Providers to choose another provider.")
                        .font(SettingsPaneLayout.cardCaption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("Configure Providers…", action: onConfigureProviders)
                    .accessibilityIdentifier("configure-providers")
            }
        }
    }

    private var canAddKeyterm: Bool {
        !newKeyterm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitKeyterm() {
        guard canAddKeyterm else { return }
        addKeyterm()
    }

    private func addKeyterm() {
        do {
            runtime.preferences.keyterms = try ScribeClient.addingKeyterm(newKeyterm, to: runtime.preferences.keyterms)
            newKeyterm = ""
            keytermError = nil
        } catch { keytermError = error.localizedDescription }
    }

    private func removeKeyterm(_ term: String) {
        runtime.preferences.keyterms.removeAll { $0 == term }
    }
}

private struct KeytermsCard: View {
    let terms: [String]
    let onRemove: (String) -> Void

    // Shared with Divider horizontal inset so rules meet strokeBorder's inner edge without overdrawing.
    private let borderWidth: CGFloat = 1

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(terms, id: \.self) { term in
                HStack {
                    Text(term)
                    Spacer()
                    Button {
                        onRemove(term)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(term)")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                if term != terms.last {
                    Divider()
                        .padding(.horizontal, borderWidth)
                }
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.separator, lineWidth: borderWidth) }
    }
}

private struct SoundSettingsPane: View {
    @Environment(AppRuntime.self) private var runtime

    var body: some View {
        @Bindable var preferences = runtime.preferences
        SettingsPane(accessibilityIdentifier: "settings-sound-pane") {
            Section {
                MicrophonePicker()
                    .accessibilityIdentifier("microphone-input-picker")

                VStack(alignment: .leading, spacing: 10) {
                    if runtime.coordinator.isMicrophoneTestRunning {
                        AudioLevelMeter(
                            source: runtime.coordinator.microphoneLevel,
                            presentation: .inputTest
                        )
                        .accessibilityIdentifier("microphone-level-meter")

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Speak and watch the level. If it stays flat, check your input volume.")
                            // Shared copy with setup; hidden when input volume is zero (meter does not run).
                            Text(InputVolumeCopy.recommendation)
                        }
                        .font(SettingsPaneLayout.cardCaption)
                        .foregroundStyle(.secondary)
                    }

                    // Keep reachable before a test starts so users can always adjust input volume.
                    HStack {
                        if runtime.coordinator.isMicrophoneTestRunning {
                            Button("Stop") { runtime.coordinator.stopMicrophoneTest() }
                        } else {
                            Button("Check Input Level") { runtime.coordinator.startMicrophoneTest() }
                                .accessibilityIdentifier("microphone-level-test-button")
                                .disabled(!runtime.coordinator.microphoneGranted
                                    || runtime.coordinator.phase.isBusy)
                        }
                        Button("Open Sound Settings") { runtime.coordinator.openSystemSoundSettings() }
                    }
                    .font(SettingsPaneLayout.cardCaption)

                    // Mutually exclusive: an unopenable input has no volume to report.
                    if let microphoneTestError = runtime.coordinator.microphoneTestError {
                        Label(microphoneTestError, systemImage: "exclamationmark.triangle.fill")
                            .font(SettingsPaneLayout.cardCaption)
                            .foregroundStyle(.orange)
                    } else if runtime.coordinator.inputVolumeReading == .zero {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(InputVolumeCopy.zeroTitle, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityIdentifier("input-volume-zero-badge")
                            Text(InputVolumeCopy.recommendation)
                                .foregroundStyle(.secondary)
                        }
                        .font(SettingsPaneLayout.cardCaption)
                    }
                }
                .onAppear { runtime.coordinator.beginWatchingInputVolume() }
                .onDisappear { runtime.coordinator.endWatchingInputVolume() }
                .onChange(of: runtime.preferences.audioInputSelection) { _, _ in
                    runtime.coordinator.beginWatchingInputVolume()
                }
            }
            Section {
                SettingsToggle(
                    "Play sounds while dictating",
                    caption: "You hear one sound when a dictation starts, and another when one fails or is canceled.",
                    isOn: $preferences.playDictationFeedbackSounds
                )
                .accessibilityIdentifier("recording-feedback-sounds-toggle")

                MuteOtherAudioToggle(
                    isOn: $preferences.muteOtherAudioWhileDictating,
                    requestAccess: { runtime.coordinator.requestOtherAudioAccess() }
                ) { isOn in
                    VStack(alignment: .leading, spacing: 8) {
                        SettingsToggle(
                            "Mute other audio while dictating",
                            caption: "Silences other apps, calls, and notification sounds while you’re dictating. macOS asks for System Audio Recording access — muting works whether you click “Allow” or “Don’t Allow”, because Scriber never reads what other apps play.",
                            isOn: isOn
                        )
                        .accessibilityIdentifier("mute-other-audio-toggle")
                        if let status = runtime.coordinator.otherAudioMuteStatus {
                            Label(status.message, systemImage: "exclamationmark.triangle.fill")
                                .font(SettingsPaneLayout.cardCaption)
                                .foregroundStyle(.orange)
                                .accessibilityIdentifier("other-audio-mute-status")
                        }
                        // Stay reachable while enabled so users can recover after revoking the grant.
                        if runtime.preferences.muteOtherAudioWhileDictating
                            || runtime.coordinator.otherAudioMuteStatus != nil {
                            Button("Open Screen & System Audio Recording settings") {
                                runtime.coordinator.openSystemAudioPrivacySettings()
                            }
                            .buttonStyle(.link)
                            .font(SettingsPaneLayout.cardCaption)
                            .accessibilityIdentifier("open-system-audio-privacy")
                        }
                    }
                }
            }
        }
    }
}

private struct ProvidersSettingsPane: View {
    @Environment(AppRuntime.self) private var runtime
    @Environment(\.openWindow) private var openWindow
    @Binding var apiKeys: [TranscriptionProvider: String]
    @Binding var pendingKeyFieldFocus: TranscriptionProvider?
    @State private var showsDataUseHelp = false

    var body: some View {
        SettingsPane(accessibilityIdentifier: "settings-providers-pane") {
            Section {
                ProviderKeyRows(
                    provider: .elevenLabs,
                    apiKey: keyBinding(.elevenLabs),
                    pendingKeyFieldFocus: $pendingKeyFieldFocus
                )
            } header: {
                providerHeader(
                    .elevenLabs,
                    setup: "Scriber needs a key with Speech to Text access. [Create a free ElevenLabs account](https://elevenlabs.io/app/sign-up), then [add an API key](https://elevenlabs.io/app/developers/api-keys). Enable User → Read on that key as well to show your credits here."
                )
            }
            // Guard outside `Section` so an empty usage view does not draw a bare header.
            if showsUsageSection {
                Section {
                    subscriptionUsageView
                } header: {
                    Text("Remaining credits")
                }
            }
            Section {
                EmptyView()
            } footer: {
                elevenLabsActions
            }
            Section {
                ProviderKeyRows(
                    provider: .groq,
                    apiKey: keyBinding(.groq),
                    pendingKeyFieldFocus: $pendingKeyFieldFocus
                )
            } header: {
                providerHeader(
                    .groq,
                    setup: "[Create a free Groq account](https://console.groq.com), then [add an API key](https://console.groq.com/keys). The free plan covers 2 hours of audio and 100 requests a day."
                )
            }
            Section {
                EmptyView()
            } footer: {
                groqActions
            }
        }
        // Re-checks the stored key without spending transcription credits.
        .onAppear { runtime.coordinator.validateStoredAPIKey() }
    }

    private func keyBinding(_ provider: TranscriptionProvider) -> Binding<String> {
        Binding(
            get: { apiKeys[provider, default: ""] },
            set: { apiKeys[provider] = $0 }
        )
    }

    private func providerHeader(_ provider: TranscriptionProvider, setup: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: SettingsPaneLayout.captionGap) {
            HStack(spacing: 6) {
                Text(provider.displayName)
                if provider == runtime.preferences.transcriptionProvider {
                    Text("Used for dictation")
                        .font(SettingsPaneLayout.cardCaption)
                        .fontWeight(.regular)
                        .foregroundStyle(.secondary)
                }
            }
            Group {
                Text(provider.summary)
                Text(setup)
            }
            .font(SettingsPaneLayout.pageCaption)
            .fontWeight(.regular)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var groqActions: some View {
        SettingsPageActions {
            Link("Your Data at Groq", destination: GroqDataUse.yourDataURL)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("groq-your-data")
            Link("Open Data Controls", destination: GroqDataUse.dataControlsURL)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("groq-data-controls")
        }
    }

    private var elevenLabsActions: some View {
        SettingsPageActions {
            Link("Privacy Policy", destination: DataUseGuidance.privacyPolicyURL)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("elevenlabs-privacy-policy")
            // Use this pane's `openWindow`; the menu bar icon is absent when Show in menu bar is off.
            Button("Configure Data Use…") { openWindow(id: AppWindowIdentity.dataUseSceneID) }
                .accessibilityIdentifier("configure-data-use")
            Button {
                showsDataUseHelp = true
            } label: {
                // `.primary` adapts to both light and dark translucent button backgrounds.
                Image(systemName: "questionmark")
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.bordered)
            .clipShape(.circle)
            .accessibilityLabel("About what Scriber sends and keeps")
            .accessibilityIdentifier("about-data-use")
            .popover(isPresented: $showsDataUseHelp) {
                Text("Your recordings go only to the provider dictation uses, to be transcribed. The transcripts are saved locally on your Mac, in Dictation history.")
                    .font(.callout)
                    // Overrides the Form footer's inherited `.secondary` style inside the popover.
                    .foregroundStyle(.primary)
                    .padding()
                    .frame(maxWidth: 260)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var showsUsageSection: Bool {
        guard runtime.preferences.elevenLabsKeyValidity == .valid else { return false }
        return runtime.preferences.subscriptionUsage != nil
            || runtime.coordinator.subscriptionUsageUnavailable
    }

    @ViewBuilder private var subscriptionUsageView: some View {
        let presentation = SubscriptionUsagePresentation(
            hasCachedUsage: runtime.preferences.subscriptionUsage != nil,
            usageUnavailable: runtime.coordinator.subscriptionUsageUnavailable
        )
        if let usage = runtime.preferences.subscriptionUsage {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let planName = usage.planName {
                            Text(planName + " plan")
                        }
                        if let resetAt = usage.resetAt {
                            Text("Resets \(resetAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(SettingsPaneLayout.cardCaption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text("\(usage.remainingCredits.formatted()) of \(usage.totalCredits.formatted()) credits")
                        .monospacedDigit()
                }
                HStack(spacing: 8) {
                    ProgressView(value: Double(usage.remainingCredits), total: Double(max(usage.totalCredits, 1)))
                        .tint(
                            presentation.cachedUsageIsStale
                                ? Color.secondary
                                : usage.remainingCredits == 0 ? .orange : .accentColor
                        )
                    if let percentage = usage.remainingPercentage {
                        Text(percentage, format: .percent)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            // Prevents bar jitter up to 100%.
                            .frame(minWidth: 34, alignment: .trailing)
                            // Optical centering against the bar; `.offset` leaves layout unchanged (snaps to 0.5pt at 2x).
                            .offset(y: -1)
                            .accessibilityLabel("\(percentage) percent of credits remaining")
                    }
                }
                HStack {
                    Text("Last checked \(usage.fetchedAt.formatted(.relative(presentation: .named)))")
                        .font(SettingsPaneLayout.cardCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if presentation.showsCachedUsageRefresh {
                        Button {
                            Task { await runtime.coordinator.refreshSubscriptionUsage() }
                        } label: {
                            // `HStack` avoids `Label`'s wide icon alignment column.
                            HStack(spacing: 4) {
                                if runtime.coordinator.isRefreshingSubscriptionUsage {
                                    ActivitySpinner()
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .imageScale(.small)
                                }
                                Text("Refresh")
                            }
                        }
                        .disabled(runtime.coordinator.isRefreshingSubscriptionUsage)
                    }
                }
                if usage.remainingCredits == 0, usage.canExtendCredits {
                    Text("Included credits are depleted, but ElevenLabs reports that extended usage is available.")
                        .font(SettingsPaneLayout.cardCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .opacity(presentation.cachedUsageIsStale ? 0.58 : 1)
            .padding(.vertical, 4)
        }

        if presentation.showsUnavailableRetry {
            VStack(alignment: .leading, spacing: 4) {
                Label("Speech-to-Text access verified", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(runtime.coordinator.subscriptionUsageError ?? "Credit usage is unavailable for this API key.")
                    .font(SettingsPaneLayout.cardCaption)
                    .foregroundStyle(.secondary)
                Button {
                    Task { await runtime.coordinator.refreshSubscriptionUsage() }
                } label: {
                    if runtime.coordinator.isRefreshingSubscriptionUsage {
                        HStack(spacing: 6) {
                            ActivitySpinner()
                            Text("Checking…")
                        }
                    } else {
                        Text("Refresh")
                    }
                }
                .disabled(runtime.coordinator.isRefreshingSubscriptionUsage)
            }
        }
    }
}

private struct ProviderKeyRows: View {
    @Environment(AppRuntime.self) private var runtime
    let provider: TranscriptionProvider
    @Binding var apiKey: String
    @Binding var pendingKeyFieldFocus: TranscriptionProvider?
    @State private var keyFeedback: KeySaveFeedback?
    @State private var isCheckingAPIKey = false
    @State private var isRemovingAPIKey = false
    @State private var confirmRemoveKey = false
    @FocusState private var apiKeyFieldFocused: Bool

    private var identifierSuffix: String { provider == .elevenLabs ? "" : "-\(provider.rawValue)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SecureField(
                    text: $apiKey,
                    prompt: Text(
                        runtime.preferences.keyConfigured(provider)
                            ? "Enter a new API key to replace the stored key"
                            : "Paste your \(provider.displayName) API key"
                    )
                ) {
                    Text("\(provider.displayName) API key")
                }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .disabled(isCheckingAPIKey)
                    .focused($apiKeyFieldFocused)
                    .onSubmit(submitAPIKey)
                    .accessibilityIdentifier("api-key-field\(identifierSuffix)")
                Button(action: submitAPIKey) {
                    HStack(spacing: 6) {
                        if isCheckingAPIKey { ActivitySpinner() }
                        Text("Save API Key")
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmitAPIKey)
            }
            HStack {
                if let keyFeedback {
                    Label(keyFeedback.message, systemImage: keyFeedback.systemImage)
                        .font(SettingsPaneLayout.cardCaption)
                        .foregroundStyle(keyFeedback.color)
                        .lineLimit(2)
                        .accessibilityIdentifier("api-key-save-feedback\(identifierSuffix)")
                } else if apiKey.isEmpty {
                    apiKeyStatusLabel
                }
                Spacer(minLength: 0)
            }
        }
        .onChange(of: apiKey) { _, newValue in
            if !newValue.isEmpty { keyFeedback = nil }
        }
        // Clear stale "verified and saved" receipt if stored validity stops being `.valid`.
        .onChange(of: runtime.preferences.keyValidity(provider)) { _, validity in
            if validity != .valid { keyFeedback = nil }
        }
        // `initial: true` handles focus requested before this tab mounted.
        .onChange(of: pendingKeyFieldFocus, initial: true) { _, pending in
            guard pending == provider else { return }
            apiKeyFieldFocused = true
            pendingKeyFieldFocus = nil
        }
        if runtime.preferences.keyConfigured(provider) {
            HStack {
                Button("Remove API Key…", role: .destructive) {
                    confirmRemoveKey = true
                }
                .disabled(isCheckingAPIKey || isRemovingAPIKey)
                .accessibilityIdentifier("remove-api-key\(identifierSuffix)")
                Spacer(minLength: 0)
            }
            .confirmationDialog("Remove the stored \(provider.displayName) API key?", isPresented: $confirmRemoveKey) {
                Button("Remove API Key", role: .destructive) { removeAPIKey() }
            } message: {
                Text(removalConsequence)
            }
        }
    }

    private var removalConsequence: String {
        provider == runtime.preferences.transcriptionProvider
            ? "Dictation stops working until you enter a key again. Scriber cannot recover the removed key."
            : "Scriber cannot recover the removed key."
    }

    private var canSubmitAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isCheckingAPIKey
    }

    private func submitAPIKey() {
        guard canSubmitAPIKey else { return }
        Task { await saveKey() }
    }

    private func removeAPIKey() {
        guard !isRemovingAPIKey else { return }
        isRemovingAPIKey = true
        Task {
            defer { isRemovingAPIKey = false }
            do {
                try await runtime.coordinator.removeAPIKey(for: provider)
                apiKey = ""
                keyFeedback = nil
            } catch {
                keyFeedback = .failed(error.localizedDescription)
            }
        }
    }

    private func saveKey() async {
        guard !isCheckingAPIKey else { return }
        isCheckingAPIKey = true
        defer { isCheckingAPIKey = false }
        do {
            try await runtime.coordinator.validateAndSaveAPIKey(apiKey, for: provider)
            keyFeedback = .saved(provider)
            apiKey = ""
        } catch {
            keyFeedback = .failed(error.localizedDescription)
        }
    }

    @ViewBuilder private var apiKeyStatusLabel: some View {
        if runtime.preferences.keyConfigured(provider) {
            switch runtime.preferences.keyValidity(provider) {
            case .valid:
                Label("Verified", systemImage: "checkmark.shield.fill").foregroundStyle(.green)
            case .invalid:
                Label("Invalid", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            case .unchecked:
                Label("Stored in Login Keychain", systemImage: "shield")
            }
        }
    }
}

private struct PermissionsSettingsPane: View {
    @Environment(AppRuntime.self) private var runtime

    var body: some View {
        SettingsPane(accessibilityIdentifier: "settings-permissions-pane") {
            Section {
                VStack(alignment: .leading, spacing: SettingsPaneLayout.captionGap) {
                    PermissionStatusRow(
                        title: ScriberPermission.accessibility.displayName,
                        systemImage: "keyboard",
                        state: PermissionRowState(accessibilityAccess: runtime.coordinator.accessibilityAccess)
                    ) {
                        AccessibilityPermissionButton()
                    }
                    AccessibilityPermissionGuidance(
                        access: runtime.coordinator.accessibilityAccess,
                        font: SettingsPaneLayout.cardCaption
                    )
                }
                PermissionStatusRow(
                    title: "Microphone",
                    systemImage: "mic",
                    state: runtime.coordinator.microphoneGranted ? .allowed : .required
                ) {
                    MicrophonePermissionButton()
                }
                systemAudioSignpost
            }
        }
    }

    private var systemAudioSignpost: some View {
        VStack(alignment: .leading, spacing: SettingsPaneLayout.captionGap) {
            HStack {
                Label("Screen & System Audio Recording", systemImage: "speaker.wave.2")
                Spacer()
                Button("Open Settings") {
                    runtime.coordinator.openSystemAudioPrivacySettings()
                }
                .accessibilityLabel("Open Screen & System Audio Recording Settings")
                .accessibilityIdentifier("open-system-audio-privacy-signpost")
            }
            Text("Used only to mute other apps while you dictate. macOS does not report whether this one is granted, so Scriber cannot show it here — muting works either way.")
                .font(SettingsPaneLayout.cardCaption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MicrophonePermissionButton: View {
    @Environment(AppRuntime.self) private var runtime

    var body: some View {
        if runtime.coordinator.microphoneGranted {
            Button("Open Settings") { runtime.coordinator.openMicrophoneSettings() }
                .accessibilityLabel("Open Microphone Settings")
                .accessibilityIdentifier("open-microphone-settings")
        } else {
            Button("Allow") { Task { await runtime.coordinator.allowMicrophone() } }
                .accessibilityLabel("Allow Microphone")
        }
    }
}

struct AccessibilityPermissionButton: View {
    @Environment(AppRuntime.self) private var runtime

    var body: some View {
        switch runtime.coordinator.accessibilityAccess {
        case .full, .partial:
            Button("Open Settings") {
                runtime.coordinator.openAccessibilitySettings()
            }
            .accessibilityLabel("Open \(ScriberPermission.accessibility.displayName) Settings")
            .accessibilityIdentifier("open-accessibility-settings")
        case .denied:
            Button("Allow") { runtime.coordinator.allowAccessibility() }
                .accessibilityLabel("Allow \(ScriberPermission.accessibility.displayName)")
        }
    }
}

struct AccessibilityPermissionGuidance: View {
    let access: AccessibilityAccessState
    let font: Font

    @ViewBuilder var body: some View {
        switch access {
        case .partial:
            Text("Scriber currently only has access to specific apps. Turn on **Control Your Entire Mac and All Apps** so dictation works wherever your cursor is.")
                .font(font)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .denied where ScriberPermission.usesProtectionOverrideFlow:
            Text("In System Settings, click **+**, choose **Scriber** under **Recently Requested**, then select **Override System Protections**.")
                .font(font)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .denied, .full:
            EmptyView()
        }
    }
}

enum PermissionRowState {
    case allowed
    case partial
    case required

    init(accessibilityAccess: AccessibilityAccessState) {
        switch accessibilityAccess {
        case .full: self = .allowed
        case .partial: self = .partial
        case .denied: self = .required
        }
    }
}

struct PermissionLabel: View {
    let title: String
    let systemImage: String
    let state: PermissionRowState

    var body: some View {
        Label(labelText, systemImage: iconName)
            .foregroundStyle(foregroundColor)
    }

    private var labelText: String {
        switch state {
        case .allowed: "\(title) allowed"
        case .partial: "\(title) — partial access"
        case .required: "\(title) required"
        }
    }

    private var iconName: String {
        switch state {
        case .allowed: "checkmark.circle.fill"
        case .partial: "exclamationmark.triangle.fill"
        case .required: systemImage
        }
    }

    private var foregroundColor: Color {
        switch state {
        case .allowed: .green
        case .partial: .orange
        case .required: .primary
        }
    }
}

private struct PermissionStatusRow<Actions: View>: View {
    let title: String
    let systemImage: String
    let state: PermissionRowState
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack {
            PermissionLabel(title: title, systemImage: systemImage, state: state)
            Spacer()
            actions
        }
    }
}

struct MicrophonePicker: View {
    @Environment(AppRuntime.self) private var runtime

    var body: some View {
        @Bindable var preferences = runtime.preferences
        Picker("Input", selection: $preferences.audioInputSelection) {
            Text("Automatic (System Default)")
                .tag(AudioInputSelection.automatic)
            ForEach(runtime.coordinator.audioInputDevices) { device in
                Text(device.isBuiltIn ? "\(device.name) (Recommended)" : device.name)
                    .tag(AudioInputSelection.device(id: device.id, name: device.name))
            }
            if let unavailableSelection {
                Text("\(unavailableSelection.name) (Unavailable)")
                    .tag(AudioInputSelection.device(id: unavailableSelection.id, name: unavailableSelection.name))
            }
        }
    }

    private var unavailableSelection: (id: String, name: String)? {
        guard case .device(let id, let name) = runtime.preferences.audioInputSelection,
              !runtime.coordinator.audioInputDevices.contains(where: { $0.id == id }) else { return nil }
        return (id, name)
    }
}

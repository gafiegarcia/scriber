import AppKit
import SwiftUI

// MARK: - Shared page chrome

struct OnboardingPage<Content: View>: View {
    let title: String
    let subtitle: LocalizedStringKey?
    var subtitleDetail: LocalizedStringKey? = nil
    @ViewBuilder let content: Content

    var body: some View {
        // Platform: measure viewport height instead of using windowHeight; `.hiddenTitleBar`
        // shrinks the layout area by the title bar inset and would cause spurious scrolling.
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(title)
                            .font(.title.bold())
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle { prose(subtitle) }
                        if let subtitleDetail { prose(subtitleDetail) }
                    }
                    content
                }
                .lineSpacing(OnboardingType.lineSpacing)
                .frame(width: OnboardingLayout.contentWidth, alignment: .leading)
                .padding(.horizontal, OnboardingLayout.pageMargin)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func prose(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(OnboardingType.subtitle)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum OnboardingType {
    static let subtitle = Font.title3
    static let body = Font.body
    static let caption = Font.callout
    static let lineSpacing: CGFloat = 3
}

struct OnboardingNumberedStep: View {
    let number: Int
    let text: LocalizedStringKey

    init(_ number: Int, _ text: LocalizedStringKey) {
        self.number = number
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number).")
                .font(OnboardingType.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .trailing)
            Text(text)
                .font(OnboardingType.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct OnboardingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay { shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1) }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OnboardingLayout.cardCornerRadius, style: .continuous)
    }
}

// MARK: - 1 · Welcome

struct WelcomeStep: View {
    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 18) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 96, height: 96)
                        .accessibilityHidden(true)
                    Text("Welcome to Scriber")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Press a key, talk, and your words appear wherever your cursor is.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text("Your audio goes only to the transcription service you choose, and your history stays on this Mac.")
                        .font(OnboardingType.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                .lineSpacing(OnboardingType.lineSpacing)
                .frame(maxWidth: OnboardingLayout.contentWidth)
                .padding(.horizontal, 32)
                .padding(.vertical, 44)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

// MARK: - 2 · Provider and key

struct APIKeyStep: View {
    @Environment(AppRuntime.self) private var runtime
    @Binding var apiKey: String
    @Binding var keyFeedback: KeySaveFeedback?
    @Binding var isChecking: Bool

    private var provider: TranscriptionProvider { runtime.preferences.transcriptionProvider }

    var body: some View {
        OnboardingPage(
            title: "Choose how Scriber transcribes",
            subtitle: "Scriber sends each recording to the service you choose, and types what comes back. Both have a free tier, and you can add the other later in Settings."
        ) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(TranscriptionProvider.allCases) { choice in
                        ProviderChoiceCard(provider: choice, isSelected: choice == provider) {
                            choose(choice)
                        }
                    }
                    Text(TranscriptionProvider.languageCoverage)
                        .font(OnboardingType.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 10) {
                    switch provider {
                    case .elevenLabs:
                        OnboardingNumberedStep(1, "[Create a free ElevenLabs account](https://elevenlabs.io/app/sign-up) if you do not have one.")
                        // Bold labels match ElevenLabs' dashboard capitalization verbatim.
                        OnboardingNumberedStep(2, "[Create an API key](https://elevenlabs.io/app/developers/api-keys). If you turn **Restrict Key** on (recommended), enable **Speech to Text** under Endpoints, and **User** under Administration if you want Scriber to show your remaining credits.")
                    case .groq:
                        OnboardingNumberedStep(1, "[Create a free Groq account](https://console.groq.com) if you do not have one.")
                        OnboardingNumberedStep(2, "[Create an API key](https://console.groq.com/keys).")
                    }
                    OnboardingNumberedStep(3, "Paste the key below.")
                }
                OnboardingCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            SecureField(
                                "",
                                text: $apiKey,
                                // Dimmer than default prompt so it does not look pre-filled.
                                prompt: Text("Paste your key").foregroundStyle(.tertiary)
                            )
                            .textFieldStyle(.roundedBorder)
                            .disabled(isChecking)
                            .onSubmit(submit)
                            .accessibilityLabel("\(provider.displayName) API key")
                            .accessibilityIdentifier("onboarding-api-key-field")
                            Button(action: submit) {
                                HStack(spacing: 6) {
                                    // Keep the label fixed so the field does not resize mid-check.
                                    if isChecking { ActivitySpinner() }
                                    Text("Save API Key")
                                }
                            }
                            .disabled(!canSubmit)
                        }
                        // Reserve the status row so feedback appearing does not shift the page.
                        status.frame(minHeight: 15, alignment: .leading)
                    }
                }
                Text(keychainNote)
                    .font(OnboardingType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Re-check on every arrival: Keychain deletions and revocations push no notification.
        .onAppear { runtime.coordinator.validateStoredAPIKey() }
    }

    private var keychainNote: String {
        switch provider {
        case .elevenLabs:
            "Your key is kept in this Mac's login Keychain. ElevenLabs shows it once, so save a copy in your password manager before you leave the page."
        case .groq:
            "Your key is kept in this Mac's login Keychain. Save a copy in your password manager too."
        }
    }

    private func choose(_ choice: TranscriptionProvider) {
        guard choice != provider, !isChecking else { return }
        apiKey = ""
        keyFeedback = nil
        runtime.coordinator.selectTranscriptionProvider(choice)
    }

    @ViewBuilder private var status: some View {
        if runtime.coordinator.isCheckingStoredAPIKey(for: provider) {
            Label {
                Text("Checking your saved key…")
            } icon: {
                ActivitySpinner()
            }
            .font(OnboardingType.caption)
            .foregroundStyle(.secondary)
        } else if let keyFeedback {
            Label(keyFeedback.message, systemImage: keyFeedback.systemImage)
                .font(OnboardingType.caption)
                .foregroundStyle(keyFeedback.color)
                .lineLimit(2)
        } else if apiKey.isEmpty, runtime.preferences.keyConfigured(provider) {
            switch runtime.preferences.keyValidity(provider) {
            case .valid:
                Label("Verified", systemImage: "checkmark.shield.fill")
                    .font(OnboardingType.caption)
                    .foregroundStyle(.green)
            case .invalid:
                Label("Invalid", systemImage: "exclamationmark.triangle.fill")
                    .font(OnboardingType.caption)
                    .foregroundStyle(.red)
            case .unchecked:
                Label("Stored in Login Keychain", systemImage: "shield")
                    .font(OnboardingType.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var canSubmit: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isChecking
    }

    private func submit() {
        guard canSubmit else { return }
        let provider = provider
        Task {
            isChecking = true
            defer { isChecking = false }
            do {
                try await runtime.coordinator.validateAndSaveAPIKey(apiKey, for: provider)
                keyFeedback = .saved(provider)
                apiKey = ""
            } catch {
                keyFeedback = .failed(error.localizedDescription)
            }
        }
    }
}

private struct ProviderChoiceCard: View {
    @Environment(AppRuntime.self) private var runtime
    let provider: TranscriptionProvider
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(OnboardingType.body)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(provider.displayName)
                            .font(OnboardingType.body.weight(.semibold))
                        if runtime.preferences.keyVerified(provider) {
                            Label("Verified", systemImage: "checkmark.shield.fill")
                                .font(OnboardingType.caption)
                                .foregroundStyle(.green)
                        }
                    }
                    Text(provider.summary)
                        .font(OnboardingType.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .contentShape(shape)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay {
                shape.strokeBorder(
                    isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                    lineWidth: isSelected ? 2 : 1
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("onboarding-provider-\(provider.rawValue)")
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OnboardingLayout.cardCornerRadius, style: .continuous)
    }
}

// MARK: - 3 · Data use

/// Shared by the onboarding step and Settings' standalone Data Use window.
struct DataUseGuidance: View {
    static let title = "Your voice, not their training data"
    static let subtitle: LocalizedStringKey = "Every ElevenLabs workspace has **Improve the models for everyone** switched on by default, which lets your recordings train their models."
    static let privacyPolicyURL = URL(string: "https://elevenlabs.io/privacy-policy")!

    @Binding var showsGuide: Bool
    var guideIdentifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(.elevenLabsDataUseSetting)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: OnboardingLayout.contentWidth)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                }
                .accessibilityLabel("ElevenLabs' Improve the models for everyone setting, a switch above a link to their privacy policy")
            Button("Show me where to turn it off") { showsGuide = true }
                .buttonStyle(.link)
                .accessibilityIdentifier(guideIdentifier)
            VStack(alignment: .leading, spacing: 6) {
                Text("Switching it off changes what you send from then on. ElevenLabs keeps what it already generated about your voice for up to three years after your last use, or longer where the law requires.")
                    .font(OnboardingType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Read their privacy policy", destination: Self.privacyPolicyURL)
                    .font(OnboardingType.caption)
                    .accessibilityIdentifier("data-use-privacy-policy")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Claims mirror Groq's Services Agreement and Your Data docs; recheck both before editing copy.
struct GroqDataUse: View {
    static let title = "Tell Groq to forget everything"
    static let subtitle: LocalizedStringKey = "Groq never trains on your recordings, and by default keeps none. It may still keep one for up to 30 days to troubleshoot an error or investigate suspected abuse."
    static let yourDataURL = URL(string: "https://console.groq.com/docs/your-data")!
    static let dataControlsURL = URL(string: "https://console.groq.com/settings/data-controls")!

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            OnboardingCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Turn on **Zero Data Retention** and Groq keeps nothing at all.")
                        .font(OnboardingType.body)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 8) {
                        OnboardingNumberedStep(1, "Open [Data Controls](https://console.groq.com/settings/data-controls) in your Groq console, signed in to the organization your key came from.")
                        OnboardingNumberedStep(2, "Turn on **Zero Data Retention** for the whole organization.")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("It also turns off Groq's batch and fine-tuning features, which Scriber does not use.")
                    .font(OnboardingType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link("Read how Groq handles your data", destination: Self.yourDataURL)
                    .font(OnboardingType.caption)
                    .accessibilityIdentifier("groq-data-use-policy")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DataUseStep: View {
    @Environment(AppRuntime.self) private var runtime
    @Binding var showsGuide: Bool

    var body: some View {
        switch runtime.preferences.transcriptionProvider {
        case .elevenLabs:
            OnboardingPage(title: DataUseGuidance.title, subtitle: DataUseGuidance.subtitle) {
                DataUseGuidance(showsGuide: $showsGuide, guideIdentifier: "onboarding-data-use-guide")
            }
        case .groq:
            OnboardingPage(title: GroqDataUse.title, subtitle: GroqDataUse.subtitle) {
                GroqDataUse()
            }
        }
    }
}

struct DataUseWindowView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var showsGuide = false
    @State private var guideHostHeight = OnboardingLayout.windowHeight

    var body: some View {
        VStack(spacing: 0) {
            OnboardingPage(title: DataUseGuidance.title, subtitle: DataUseGuidance.subtitle) {
                DataUseGuidance(showsGuide: $showsGuide, guideIdentifier: "data-use-window-guide")
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismissWindow(id: AppWindowIdentity.dataUseSceneID) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("data-use-close")
            }
            .padding(.horizontal, OnboardingLayout.pageMargin)
            .frame(height: OnboardingLayout.footerHeight)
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
        .sheet(isPresented: $showsGuide) {
            DataUseGuideSheet(hostHeight: guideHostHeight) { showsGuide = false }
        }
    }
}

/// Sheets lack window toolbars, so `ScrollEdges` mimics scroll-edge glass; convert to a window if
/// this grows beyond one image. Step numbers match the marks on `.elevenLabsDataUseMenu`.
struct DataUseGuideSheet: View {
    let hostHeight: CGFloat
    let dismiss: () -> Void

    private struct ScrollEdges: Equatable {
        var underTop = false
        var underBottom = false
    }

    @State private var edges = ScrollEdges()

    private static let headerBarHeight: CGFloat = 40
    private static let footerBarHeight: CGFloat = 48
    private static let barClearance: CGFloat = 22

    /// Both axes are pinned to `.elevenLabsDataUseMenu`'s 862×1120 ratio so the border hugs the image.
    private static let menuImageHeight: CGFloat = 420
    private static let menuImageWidth: CGFloat = (menuImageHeight * 862 / 1120).rounded()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Open your ElevenLabs dashboard at [elevenlabs.io/app](https://elevenlabs.io/app), in the workspace your key came from. Then:")
                    .font(OnboardingType.body)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    OnboardingNumberedStep(1, "Click your profile icon, top right.")
                    OnboardingNumberedStep(2, "Hover over **Terms and privacy**.")
                    OnboardingNumberedStep(3, "Click **Data use**.")
                    OnboardingNumberedStep(4, "Switch **Improve the models for everyone** off, then click **Update your choice**.")
                }
                Image(.elevenLabsDataUseMenu)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.menuImageWidth, height: Self.menuImageHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    }
                    .accessibilityLabel("The ElevenLabs profile menu. One, the profile button at the top right. Two, Terms and privacy near the bottom of the menu. Three, Data use in the submenu that opens beside it.")
                    .frame(maxWidth: .infinity)
            }
            .lineSpacing(OnboardingType.lineSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, Self.headerBarHeight + Self.barClearance)
            .padding(.bottom, Self.footerBarHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
            ScrollEdges(
                underTop: geometry.contentOffset.y > 1,
                underBottom: geometry.contentOffset.y + geometry.containerSize.height
                    < geometry.contentSize.height - 1
            )
        } action: { _, updated in
            withAnimation(.easeInOut(duration: 0.15)) { edges = updated }
        }
        // Sized outside content padding so the scroll indicator hugs the sheet edge.
        .frame(width: 520)
        .frame(maxHeight: maximumScrollHeight)
        .overlay(alignment: .top) { headerBar }
        .overlay(alignment: .bottom) { footerBar }
    }

    private var headerBar: some View {
        Text("Where to find it")
            .font(.headline)
            .frame(maxWidth: .infinity)
            .frame(height: Self.headerBarHeight)
            .background { surface(visible: edges.underTop) }
    }

    private var footerBar: some View {
        HStack {
            Spacer()
            Button("Done", action: dismiss)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .frame(height: Self.footerBarHeight)
        .background { surface(visible: edges.underBottom) }
    }

    private func surface(visible: Bool) -> some View {
        Color.clear
            .glassEffect(.regular, in: .rect)
            .opacity(visible ? 1 : 0)
    }

    private static let hostClearance: CGFloat = 40

    /// Capped against the draggable host window (not the screen) so the sheet never exceeds it.
    private var maximumScrollHeight: CGFloat {
        max(220, min(520, hostHeight - Self.hostClearance))
    }
}

// MARK: - 4 · Permissions

struct PermissionsStep: View {
    @Environment(AppRuntime.self) private var runtime
    @Binding var signalObserved: Bool
    let skipTest: () -> Void

    var body: some View {
        OnboardingPage(
            title: "Let Scriber hear you and type for you",
            subtitle: "Scriber listens only while you are dictating, and types only where your cursor already is."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                OnboardingCard {
                    if runtime.coordinator.microphoneGranted {
                        granted
                    } else {
                        HStack {
                            PermissionLabel(title: "Microphone", systemImage: "mic", state: .required)
                            Spacer()
                            MicrophonePermissionButton()
                        }
                    }
                }
                OnboardingCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            PermissionLabel(
                                title: ScriberPermission.accessibility.displayName,
                                systemImage: "keyboard",
                                state: PermissionRowState(accessibilityAccess: runtime.coordinator.accessibilityAccess)
                            )
                            Spacer()
                            AccessibilityPermissionButton()
                        }
                        if runtime.coordinator.accessibilityAccess != .partial {
                            Text("Lets Scriber notice your shortcut in any app, and put your words where your cursor is.")
                                .font(OnboardingType.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        AccessibilityPermissionGuidance(
                            access: runtime.coordinator.accessibilityAccess,
                            font: OnboardingType.caption
                        )
                    }
                }
            }
        }
        // Platform: macOS bypasses zero input volume while a system alert wakes the audio unit;
        // guard here too so a speaker beep cannot latch `signalObserved`.
        .onChange(of: runtime.coordinator.microphoneSignalDetected) { _, detected in
            if detected, !zeroInputVolume { signalObserved = true }
        }
    }

    private var zeroInputVolume: Bool {
        runtime.coordinator.inputVolumeReading == .zero
    }

    private var granted: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                MicrophonePicker()
                Text("Your Mac's built-in microphone and wired microphones work best. Bluetooth microphones are less reliable.")
                    .font(OnboardingType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                AudioLevelMeter(
                    source: runtime.coordinator.microphoneLevel,
                    presentation: .onboarding
                )
                .accessibilityIdentifier("onboarding-level-meter")
                // Hidden at zero volume because `help` below already explains the issue.
                if runtime.coordinator.inputVolumeReading != .zero {
                    Label(
                        signalObserved ? "Scriber can hear you" : "Speak to test your microphone",
                        systemImage: signalObserved ? "checkmark.circle.fill" : "waveform"
                    )
                    .font(OnboardingType.body)
                    .foregroundStyle(signalObserved ? Color.green : Color.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Matches Sound tab styling (actionable condition, not fatal error).
            if let microphoneTestError = runtime.coordinator.microphoneTestError {
                Label(microphoneTestError, systemImage: "exclamationmark.triangle.fill")
                    .font(OnboardingType.caption)
                    .foregroundStyle(.orange)
            }
            Divider()
            help
        }
    }

    /// Shown immediately: macOS does not distinguish virtual/silent inputs from working ones.
    private var help: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(zeroInputVolume ? InputVolumeCopy.zeroTitle : "Bar staying flat?")
                .font(OnboardingType.body.weight(.medium))
                .foregroundStyle(zeroInputVolume ? Color.orange : Color.primary)
            Text(InputVolumeCopy.recommendation)
                .font(OnboardingType.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Open Sound Settings") { runtime.coordinator.openSystemSoundSettings() }
                Button("Continue without testing", action: skipTest)
                    .buttonStyle(.link)
                    .accessibilityIdentifier("onboarding-skip-microphone-test")
            }
        }
    }
}

// MARK: - 6 · Keyboard shortcut

struct ShortcutStep: View {
    @Environment(AppRuntime.self) private var runtime
    @Binding var activeRecorderID: String?
    @Binding var isConfirmed: Bool

    var body: some View {
        @Bindable var preferences = runtime.preferences
        OnboardingPage(
            title: "Your keyboard shortcut",
            subtitle: "Pick the key you will press to dictate, then press it once so Scriber knows it can see it."
        ) {
            // Kept visible (not a disclosure) for keyboards without `fn` and to avoid resizing.
            OnboardingCard {
                VStack(alignment: .leading, spacing: 14) {
                    ShortcutKeyCapTester(
                        target: runtime.preferences.dictationShortcut,
                        isPaused: activeRecorderID != nil,
                        isConfirmed: $isConfirmed
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    Divider()
                    ShortcutPicker(
                        chord: $preferences.dictationShortcut,
                        customChord: $preferences.customShortcut,
                        activeRecorderID: $activeRecorderID,
                        isEditable: !runtime.coordinator.phase.isBusy,
                        refusalResetToken: 0
                    )
                    .accessibilityIdentifier("onboarding-shortcut-alternatives")
                }
            }
        }
    }
}

// MARK: - 6 · Try it

struct TryItStep: View {
    @Environment(AppRuntime.self) private var runtime
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        OnboardingPage(
            title: "Try it!",
            subtitle: "**Tap it** to start dictating hands-free, and tap it again when you are done.",
            subtitleDetail: "**Or hold it**, talk, and let go to finish."
        ) {
            // `TextField` gives a native prompt (`TextEditor` has an unpublished inset); `reservesSpace` prevents resizing.
            TextField(
                "",
                text: $text,
                prompt: Text("Tap \(shortcut) to dictate. Tap \(shortcut) again to stop."),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(OnboardingType.body)
            .lineLimit(8, reservesSpace: true)
            .focused($isFocused)
            .accessibilityLabel("Dictate here")
            .accessibilityIdentifier("onboarding-try-it-field")
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor), in: shape)
            .overlay { shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1) }

            Text("Changed your mind? Press **Escape** to cancel at any point while you are talking or while Scriber is transcribing. Canceled dictations wait for you in your history, so nothing is lost.")
                .font(OnboardingType.caption)
                .lineSpacing(OnboardingType.lineSpacing)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { isFocused = true }
    }

    private var shortcut: String { runtime.preferences.dictationShortcut.displayName }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
    }
}

// MARK: - 7 · Done

struct DoneStep: View {
    @Environment(AppRuntime.self) private var runtime
    @Binding var launchAtLogin: Bool
    let error: String?

    var body: some View {
        @Bindable var preferences = runtime.preferences
        OnboardingPage(
            title: "You're set! ✓",
            subtitle: "Tap **\(runtime.preferences.dictationShortcut.displayName)** in any app to dictate. Scriber lives in your menu bar, and Settings has the rest — including a way to run this setup again."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                OnboardingCard {
                    VStack(alignment: .leading, spacing: 10) {
                        MuteOtherAudioToggle(
                            isOn: $preferences.muteOtherAudioWhileDictating,
                            requestAccess: { runtime.coordinator.requestOtherAudioAccess() }
                        ) { isOn in
                            Toggle("Mute other audio while dictating", isOn: isOn)
                                .accessibilityIdentifier("onboarding-mute-other-audio")
                        }
                        Text("Silences other apps, calls, and notification sounds for as long as you are talking. macOS asks for System Audio Recording access; muting works whether you allow it or not, because Scriber never reads what other apps play.")
                            .font(OnboardingType.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                OnboardingCard {
                    Toggle("Launch Scriber when I log in", isOn: $launchAtLogin)
                        .accessibilityIdentifier("onboarding-launch-at-login")
                }
                if let error {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(OnboardingType.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Login Items…") { runtime.coordinator.openLoginItemsSettings() }
                    }
                    .accessibilityIdentifier("onboarding-launch-at-login-advice")
                }
            }
        }
    }
}

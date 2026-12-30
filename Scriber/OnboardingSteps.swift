import AppKit
import SwiftUI

// MARK: - Shared page chrome

/// The shape every setup step takes: a title, a sentence, and the controls that
/// step owns — ranged left in a column that is centered in the page.
///
/// Keep the text ranged left: a centered sentence that wraps leaves a ragged last
/// line, fixable only by rewording each string until it happens to fit, which
/// holds for one window and one font. Centering the column is what keeps a short
/// step out of the top corner of a half-empty page.
struct OnboardingPage<Content: View>: View {
    let title: String
    let subtitle: LocalizedStringKey?
    /// A second sentence, set as its own line rather than left to wrap. Used
    /// where the two halves are alternatives and reading them as one paragraph
    /// is what makes them hard to tell apart.
    var subtitleDetail: LocalizedStringKey? = nil
    @ViewBuilder let content: Content

    var body: some View {
        // The page fills the height it is given, measured rather than computed
        // from the window's. `.hiddenTitleBar` lets content draw under the title
        // bar but still lays out inside it, so a height derived from the window
        // overstated the viewport by that inset and every step scrolled by it.
        // Measuring is also what keeps this right once the window can be resized.
        GeometryReader { viewport in
            ScrollView {
                // Title, sentence and controls travel as one block, centered in
                // the page. Pinning the title holds it still between steps but
                // strands every short step's content against the bottom of a
                // half-empty page. Only the column is centered; its contents stay
                // ranged left.
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(title)
                            .font(.title.bold())
                            // Announced as a heading rather than as another line
                            // of text, so VoiceOver can move between steps by
                            // heading instead of reading each page from the top.
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle { prose(subtitle) }
                        if let subtitleDetail { prose(subtitleDetail) }
                    }
                    content
                }
                // Set here rather than on each block of prose. It descends to
                // every `Text` below, so a step cannot forget it — which is how
                // the numbered lists ended up tighter than the sentence above
                // them while both claimed the same design.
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

/// One ladder for the whole flow, a step above what Settings uses, because setup
/// is read once and often on a display the reader is not sitting close to. Three
/// sizes and two colors: primary for anything acted on, secondary for support.
enum OnboardingType {
    /// The step's own sentence, under the title.
    static let subtitle = Font.title3
    /// Instructions and labels the reader acts on.
    static let body = Font.body
    /// Supporting notes beside or below what they describe.
    static let caption = Font.callout
    /// Every size here is set tighter than it reads well at by default.
    static let lineSpacing: CGFloat = 3
}

/// A numbered instruction. One recipe, so the two places that walk a reader
/// through ElevenLabs' own interface cannot number their steps differently.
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

/// The plate a step's controls sit on. One recipe, so no step invents its own.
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

/// The service and its key, as one decision: which provider turns recordings
/// into text is only settled once that provider has accepted a key. Choosing a
/// card selects the provider dictation uses, so the key typed below is always
/// for the provider that will be used.
struct APIKeyStep: View {
    @EnvironmentObject private var runtime: AppRuntime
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
                // Above the card rather than inside it. These are the things to
                // go and do before the field below can be filled in, and reading
                // them off the same plate the field sits on made them look like
                // part of it.
                VStack(alignment: .leading, spacing: 10) {
                    switch provider {
                    case .elevenLabs:
                        OnboardingNumberedStep(1, "[Create a free ElevenLabs account](https://elevenlabs.io/app/sign-up) if you do not have one.")
                        // ElevenLabs' own labels, capitalized as their dashboard
                        // capitalizes them, so the words on this step are the words
                        // to look for on the page it sends people to.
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
                                // Styled rather than passed as a plain string: the
                                // default placeholder sits at nearly label weight,
                                // which reads as a value already entered.
                                prompt: Text("Paste your key").foregroundStyle(.tertiary)
                            )
                            .textFieldStyle(.roundedBorder)
                            .disabled(isChecking)
                            .onSubmit(submit)
                            .accessibilityLabel("\(provider.displayName) API key")
                            .accessibilityIdentifier("onboarding-api-key-field")
                            // Trailing, where every other primary action in
                            // setup is, rather than under the field on the left.
                            Button(action: submit) {
                                HStack(spacing: 6) {
                                    // Beside the title, not instead of it: a
                                    // button that renames itself mid-check
                                    // resizes, and the field beside it takes
                                    // the change.
                                    if isChecking { ActivitySpinner() }
                                    Text("Save API Key")
                                }
                            }
                            .disabled(!canSubmit)
                        }
                        // Given its row up front. Letting it appear on the
                        // first save would move the card, and the page centered
                        // under the title moves with it.
                        status.frame(minHeight: 15, alignment: .leading)
                    }
                }
                Text(keychainNote)
                    .font(OnboardingType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Every arrival, forward or back, rather than once when setup opens.
        // Nothing tells Scriber that the key was deleted from the Keychain or
        // revoked on the provider's side, so the badge is only as true as its
        // last look — and this step is where it is claimed.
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

    /// What was typed was meant for the provider that was chosen when it was
    /// typed, so a switch clears it along with what became of the last save.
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

/// One provider offered for choosing: its name, what it is, and whether it is
/// the one chosen. A whole card is the button, so the description is part of
/// what is pressed rather than small print beside a control.
private struct ProviderChoiceCard: View {
    @EnvironmentObject private var runtime: AppRuntime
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

/// Everything Scriber has to say about ElevenLabs' training default, in one
/// place. Setup shows it as a step; Settings opens it in a window of its own,
/// for anyone who set Scriber up before that step existed or pressed past it.
///
/// One view rather than two that look alike. The wording is the whole point of
/// this screen, and two copies of it would drift the first time either is
/// edited, with nothing failing to compile to say so.
struct DataUseGuidance: View {
    static let title = "Your voice, not their training data"
    static let subtitle: LocalizedStringKey = "Every ElevenLabs workspace has **Improve the models for everyone** switched on by default, which lets your recordings train their models."
    /// Shared with Settings' Providers tab, which offers the same policy as a
    /// button. One address, so the two cannot come to point at different pages.
    static let privacyPolicyURL = URL(string: "https://elevenlabs.io/privacy-policy")!

    @Binding var showsGuide: Bool
    /// Setup's copy is reached from its own step, so it needs no name; the
    /// window's is reached from Settings and shares a screen with other help.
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

/// What Groq does with a recording, and the switch that stops even that.
///
/// Every claim here is Groq's own: its Services Agreement says it may not train
/// on inputs or outputs, and its Your Data page says it keeps nothing by
/// default, may log a request for up to 30 days only to troubleshoot errors or
/// investigate suspected abuse, and lets any customer turn on Zero Data
/// Retention under Data Controls. Recheck them against those pages before
/// changing any of it.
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

/// The data-use advice for the provider chosen on the step before. Each
/// provider's default is the opposite way round — ElevenLabs trains unless told
/// not to, Groq never trains — so each needs its own page rather than one
/// sentence that fits neither.
struct DataUseStep: View {
    @EnvironmentObject private var runtime: AppRuntime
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

/// The same guidance as setup's step, in a window Settings can open. Setup's
/// container is a step in a flow with a gate in front of it; this one is a page
/// with a way out. Both sit on `OnboardingPage`, so they cannot drift apart in
/// margins, column width, or type.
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
        // What the panel's height is capped against. Watched rather than read
        // once, because this window's height is draggable.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { guideHostHeight = $0 }
        .sheet(isPresented: $showsGuide) {
            DataUseGuideSheet(hostHeight: guideHostHeight) { showsGuide = false }
        }
    }
}

/// **The one hand-built control in Scriber.** Its two bars reimplement what a
/// window toolbar does for nothing: appear only while content passes under them.
/// A sheet has no toolbar to ask for that, and the alternative is a third window
/// carrying a real one. If this ever needs more than it has — a second image, a
/// title that changes — make it a window and delete `ScrollEdges` and `surface`;
/// do not grow the hand-built version. Everything it approximates, AppKit does
/// better, and it stays only because the thing it lives in cannot have the real
/// one.
///
/// The route through ElevenLabs' own interface, as a sheet rather than a
/// hand-drawn scrim: a sheet already dims what is behind it, keeps its buttons
/// in normal control colors against the window rather than against a dark
/// wash, answers Escape, and cannot cover the footer it is presented from.
///
/// The steps are numbered to match the marks drawn on the screenshot, so the
/// dashboard is a lead-in line rather than a step of its own — a reader looking
/// between the two must not find text step 2 against a picture marked 1.
struct DataUseGuideSheet: View {
    /// The content height of the window presenting this, watched by the host so
    /// it follows a drag. See `maximumScrollHeight`.
    let hostHeight: CGFloat
    let dismiss: () -> Void

    /// Which edges currently have content passing under them. Settings' toolbar
    /// shows its surface only while something is beneath it, and a bar that is
    /// always drawn reads as a panel bolted on rather than as the content's own
    /// edge — which is also what left a permanent wash on the screenshot at the
    /// end of the scroll, where there is nothing left to pass under anything.
    private struct ScrollEdges: Equatable {
        var underTop = false
        var underBottom = false
    }

    @State private var edges = ScrollEdges()

    /// The two glass strips. Content is inset by these so the first line and the
    /// last can each be scrolled clear of the bar they pass under, rather than
    /// coming to rest half-covered by it.
    private static let headerBarHeight: CGFloat = 40
    private static let footerBarHeight: CGFloat = 48
    /// Added to the header bar's height, so the first line clears the glass by
    /// enough to read as having room rather than as having just escaped. The
    /// footer takes no equivalent: its inset is the bar's height exactly.
    private static let barClearance: CGFloat = 22

    /// The screenshot is 862×1120 pixels. Both dimensions of its frame are stated
    /// because `.frame(maxHeight:)` alone leaves the frame as wide as the column,
    /// and the rounded border then draws around the empty space beside the
    /// picture rather than clipping the picture's own corners.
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
                    // The switch is only half of it. The modal keeps its own
                    // confirm button, so someone who flips it and closes the
                    // window has changed nothing.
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
                    // Centered against the column while the prose stays ranged
                    // left. Safe to place the picture with a frame now that it
                    // carries its own size: this is where it sits, not how big
                    // it is.
                    .frame(maxWidth: .infinity)
            }
            .lineSpacing(OnboardingType.lineSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, Self.headerBarHeight + Self.barClearance)
            // The footer bar's own height, and stated as that rather than as a
            // number beside it. The bars are overlays and take no layout space,
            // so this is not a gap between the picture and the footer — it is the
            // gap between the picture and the sheet's bottom edge, left on screen
            // once the scroll ends and the glass goes. Matching the bar means the
            // picture comes to rest exactly where the glass was.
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
        // The scroll view takes the sheet's whole width rather than sitting
        // inside its padding, so the scroll indicator rides the sheet's own edge
        // instead of floating in from it. The inset moved to the content above.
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

    /// The glass itself, faded rather than switched, so a bar arriving as the
    /// content reaches it does not blink into place.
    private func surface(visible: Bool) -> some View {
        Color.clear
            .glassEffect(.regular, in: .rect)
            .opacity(visible ? 1 : 0)
    }

    /// Left of the host window above and below the panel, so it still reads as a
    /// sheet on something rather than as the whole window.
    private static let hostClearance: CGFloat = 40

    /// The panel has to fit the window it is presented from, and that window can
    /// be dragged down to `OnboardingLayout.minimumWindowHeight`. Measured from
    /// the host rather than from the screen: the screen's height says nothing
    /// about how short the window under the panel currently is, and a panel
    /// taller than its host is exactly what the shortest window produces.
    private var maximumScrollHeight: CGFloat {
        max(220, min(520, hostHeight - Self.hostClearance))
    }
}

// MARK: - 4 · Permissions

/// Both grants on one step. They were separate while each needed a page of its
/// own to explain itself; the microphone's test is what makes this one tall, and
/// Accessibility beside it costs a row. Asking for two related things once beats
/// two pages that each look like the same page.
struct PermissionsStep: View {
    @EnvironmentObject private var runtime: AppRuntime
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
        // The coordinator decides this from the samples themselves and flips it
        // once, so the step never watches a value that changes ten times a second.
        //
        // Do not: let this latch while the input volume is zero. A system alert
        // sound through the built-in speaker wakes the audio unit, macOS stops
        // applying the zero volume for as long as it stays awake, and the
        // microphone hears the beep — which passed this test, showed "Scriber can
        // hear you" and enabled Continue for someone who had not spoken. The
        // coordinator holds the meter shut at zero, so no sample arrives to latch
        // it; this guard is the second lock on the same door.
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
                // Do not: show this at a zero volume. "Speak to test your
                // microphone" is advice that cannot work there, and the help block
                // below already names the problem — both at once reads as two
                // faults.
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
            // Orange, as the Sound tab draws this same error: an input Scriber
            // cannot open is a condition to act on rather than a failure, and the
            // two places were disagreeing about which it was.
            if let microphoneTestError = runtime.coordinator.microphoneTestError {
                Label(microphoneTestError, systemImage: "exclamationmark.triangle.fill")
                    .font(OnboardingType.caption)
                    .foregroundStyle(.orange)
            }
            Divider()
            help
        }
    }

    /// Present from the first second rather than appearing after a wait. Someone
    /// with no working input knows immediately, and nothing Scriber can read
    /// tells the two apart: a virtual device is listed exactly like a real one.
    /// Anyone whose microphone works speaks, sees green, and never reads this.
    private var help: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Do not: word this as a question about hearing. On a dictation step
            // it reads as asking about the speakers, and it is shown to everyone,
            // including people with nothing wrong. Name what is on screen.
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
    @EnvironmentObject private var runtime: AppRuntime
    @Binding var activeRecorderID: String?
    @Binding var isConfirmed: Bool

    var body: some View {
        OnboardingPage(
            title: "Your keyboard shortcut",
            subtitle: "Pick the key you will press to dictate, then press it once so Scriber knows it can see it."
        ) {
            // The choice is shown rather than hidden behind a disclosure. It was
            // folded away to save height the step no longer needs, and it cost
            // twice for that: opening it resized the step, and the people who
            // most need it are the ones on a keyboard with no `fn`, who have no
            // reason to expect a second control exists.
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
                        chord: $runtime.preferences.dictationShortcut,
                        customChord: $runtime.preferences.customShortcut,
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
    @EnvironmentObject private var runtime: AppRuntime
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        // The two ways to use the shortcut are taught here rather than on the
        // step that chose it: this is the first moment either one can be tried,
        // and a rule read one step before it can be used is a rule read twice.
        OnboardingPage(
            title: "Try it!",
            subtitle: "**Tap it** to start dictating hands-free, and tap it again when you are done.",
            subtitleDetail: "**Or hold it**, talk, and let go to finish."
        ) {
            // A field with a real prompt rather than a `TextEditor` under a label
            // positioned to look like one, which can only be aligned by matching an
            // inset the text view never publishes. `reservesSpace` keeps the box the
            // same height empty or full, so nothing moves as the transcript lands.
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

            // Taught here rather than on the step that chose the shortcut, for
            // the same reason the two ways of pressing it are: this is the first
            // moment it can be tried.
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

/// Also where the two standing preferences are offered. Muting had a step of
/// its own while it sat before Try it; moved behind it, a whole page for one
/// switch is a page asking someone who has just watched their words land to
/// stop and read again. Both settings belong to how Scriber behaves from here
/// on, which is what this step is about.
struct DoneStep: View {
    @EnvironmentObject private var runtime: AppRuntime
    @Binding var launchAtLogin: Bool
    let error: String?

    var body: some View {
        OnboardingPage(
            title: "You're set! ✓",
            subtitle: "Tap **\(runtime.preferences.dictationShortcut.displayName)** in any app to dictate. Scriber lives in your menu bar, and Settings has the rest — including a way to run this setup again."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                OnboardingCard {
                    VStack(alignment: .leading, spacing: 10) {
                        MuteOtherAudioToggle(
                            isOn: $runtime.preferences.muteOtherAudioWhileDictating,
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
                        // Naming the list is not enough on its own: it is several
                        // panes deep, and the refusal is only actionable there.
                        Button("Open Login Items…") { runtime.coordinator.openLoginItemsSettings() }
                    }
                    .accessibilityIdentifier("onboarding-launch-at-login-advice")
                }
            }
        }
    }
}

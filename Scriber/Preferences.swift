import Foundation
import Observation
#if SWIFT_PACKAGE
import ScriberCore
#endif

@MainActor @Observable
final class Preferences {
    private enum Keys {
        /// Legacy: keep unprefixed ElevenLabs keys for existing installs.
        static let apiKeyConfigured = "apiKeyConfigured"
        static let apiKeyValidity = "apiKeyValidity"
        static let groqAPIKeyConfigured = "groqAPIKeyConfigured"
        static let groqAPIKeyValidity = "groqAPIKeyValidity"
        static let transcriptionProvider = "transcriptionProvider"
        static let groqModel = "groqModel"
        static let subscriptionUsage = "subscriptionUsage"
        static let apiCreditsExhausted = "apiCreditsExhausted"
        static let dictationShortcut = "dictationShortcut"
        static let customShortcut = "customShortcut"
        /// Legacy: read-only fallback onto `dictationShortcut`.
        static let legacyHoldShortcut = "holdShortcut"
        static let languageCode = "languageCode"
        static let noVerbatim = "noVerbatim"
        static let keyterms = "keyterms"
        /// Legacy: stored under `"onboardingComplete"` for existing installs.
        static let onboardingDismissed = "onboardingComplete"
        static let onboardingStep = "onboardingStep"
        static let startInBackground = "startInBackground"
        static let showInMenuBar = "showInMenuBar"
        static let showAppInDock = "showAppInDock"
        static let audioInputSelection = "audioInputSelection"
        static let playDictationFeedbackSounds = "playDictationFeedbackSounds"
        static let muteOtherAudioWhileDictating = "muteOtherAudioWhileDictating"
        static let retainedAudioRetention = "retainedAudioRetention"
        /// Legacy: read-only migration onto `retainedAudioRetention`.
        static let legacyDeletesExpiredRetainedAudio = "deletesExpiredRetainedAudio"
        static let automaticallyUpdate = "automaticallyUpdate"
        /// Legacy: read-only migration onto `automaticallyUpdate`.
        static let legacyAutomaticUpdateChecks = "automaticUpdateChecks"
        static let lastUpdateCheck = "lastUpdateCheck"
        static let stagedUpdate = "stagedUpdate"
        static let recentUpdate = "recentUpdate"
        static let acknowledgedRecentUpdate = "acknowledgedRecentUpdate"
        static let updateRelaunch = "updateRelaunch"
        static let lastLaunchedBuild = "lastLaunchedBuild"
        /// Legacy: removed at launch (pre-Sparkle updater key); never read.
        static let legacyAvailableUpdate = "availableUpdate"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let encoder = JSONEncoder()
    @ObservationIgnored private let decoder = JSONDecoder()
    @ObservationIgnored private var lastServicesEnabled = false

    @ObservationIgnored var onDictationShortcutChanged: ((ShortcutChord) -> Void)?
    @ObservationIgnored var onServicesEnabledChanged: ((Bool) -> Void)?
    @ObservationIgnored var onMuteOtherAudioChanged: ((Bool) -> Void)?
    @ObservationIgnored var onPlayFeedbackSoundsChanged: ((Bool) -> Void)?
    @ObservationIgnored var onRetainedAudioRetentionChanged: ((RetainedAudioRetention) -> Void)?
    @ObservationIgnored var onAutomaticallyUpdateChanged: ((Bool) -> Void)?

    var elevenLabsKeyConfigured: Bool { didSet { defaults.set(elevenLabsKeyConfigured, forKey: Keys.apiKeyConfigured) } }
    var elevenLabsKeyValidity: APIKeyValidity { didSet { defaults.set(elevenLabsKeyValidity.rawValue, forKey: Keys.apiKeyValidity) } }
    var groqKeyConfigured: Bool { didSet { defaults.set(groqKeyConfigured, forKey: Keys.groqAPIKeyConfigured) } }
    var groqKeyValidity: APIKeyValidity { didSet { defaults.set(groqKeyValidity.rawValue, forKey: Keys.groqAPIKeyValidity) } }
    var transcriptionProvider: TranscriptionProvider {
        didSet { defaults.set(transcriptionProvider.rawValue, forKey: Keys.transcriptionProvider) }
    }
    var groqModel: TranscriptionModel { didSet { defaults.set(groqModel.rawValue, forKey: Keys.groqModel) } }
    var subscriptionUsage: ElevenLabsSubscriptionUsage? { didSet { save(subscriptionUsage, key: Keys.subscriptionUsage) } }
    var apiCreditsExhausted: Bool { didSet { defaults.set(apiCreditsExhausted, forKey: Keys.apiCreditsExhausted) } }
    var dictationShortcut: ShortcutChord {
        didSet {
            save(dictationShortcut, key: Keys.dictationShortcut)
            if dictationShortcut != oldValue { onDictationShortcutChanged?(dictationShortcut) }
        }
    }
    var customShortcut: ShortcutChord? { didSet { save(customShortcut, key: Keys.customShortcut) } }
    var languageCode: String { didSet { defaults.set(languageCode, forKey: Keys.languageCode) } }
    var noVerbatim: Bool { didSet { defaults.set(noVerbatim, forKey: Keys.noVerbatim) } }
    var keyterms: [String] { didSet { save(keyterms, key: Keys.keyterms) } }
    var onboardingDismissed: Bool {
        didSet {
            defaults.set(onboardingDismissed, forKey: Keys.onboardingDismissed)
            notifyServicesEnabledIfChanged()
        }
    }
    var onboardingStep: Int {
        didSet {
            defaults.set(onboardingStep, forKey: Keys.onboardingStep)
            notifyServicesEnabledIfChanged()
        }
    }

    /// Derived separately from `onboardingDismissed` so Try it enables dictation without marking setup finished.
    var servicesEnabled: Bool {
        onboardingDismissed || onboardingStep >= OnboardingStep.tryIt.rawValue
    }
    var startInBackground: Bool { didSet { defaults.set(startInBackground, forKey: Keys.startInBackground) } }
    var showInMenuBar: Bool { didSet { defaults.set(showInMenuBar, forKey: Keys.showInMenuBar) } }
    var showAppInDock: Bool {
        didSet {
            defaults.set(showAppInDock, forKey: Keys.showAppInDock)
            NotificationCenter.default.post(name: .showAppInDockDidChange, object: showAppInDock)
        }
    }
    var audioInputSelection: AudioInputSelection { didSet { save(audioInputSelection, key: Keys.audioInputSelection) } }
    var playDictationFeedbackSounds: Bool {
        didSet {
            defaults.set(playDictationFeedbackSounds, forKey: Keys.playDictationFeedbackSounds)
            if playDictationFeedbackSounds != oldValue {
                onPlayFeedbackSoundsChanged?(playDictationFeedbackSounds)
            }
        }
    }
    var muteOtherAudioWhileDictating: Bool {
        didSet {
            defaults.set(muteOtherAudioWhileDictating, forKey: Keys.muteOtherAudioWhileDictating)
            if muteOtherAudioWhileDictating != oldValue {
                onMuteOtherAudioChanged?(muteOtherAudioWhileDictating)
            }
        }
    }
    var retainedAudioRetention: RetainedAudioRetention {
        didSet {
            defaults.set(retainedAudioRetention.rawValue, forKey: Keys.retainedAudioRetention)
            if retainedAudioRetention != oldValue {
                onRetainedAudioRetentionChanged?(retainedAudioRetention)
            }
        }
    }
    var automaticallyUpdate: Bool {
        didSet {
            defaults.set(automaticallyUpdate, forKey: Keys.automaticallyUpdate)
            if automaticallyUpdate != oldValue { onAutomaticallyUpdateChanged?(automaticallyUpdate) }
        }
    }
    var lastUpdateCheck: Date? { didSet { defaults.set(lastUpdateCheck, forKey: Keys.lastUpdateCheck) } }
    var stagedUpdate: StagedUpdate? { didSet { save(stagedUpdate, key: Keys.stagedUpdate) } }
    var recentUpdate: RecentUpdate? { didSet { save(recentUpdate, key: Keys.recentUpdate) } }
    var acknowledgedRecentUpdate: String? {
        didSet { defaults.set(acknowledgedRecentUpdate, forKey: Keys.acknowledgedRecentUpdate) }
    }
    var updateRelaunch: UpdateRelaunch? {
        get { Self.storedUpdateRelaunch(in: defaults) }
        set { save(newValue, key: Keys.updateRelaunch) }
    }
    var lastLaunchedBuild: String? {
        get { defaults.string(forKey: Keys.lastLaunchedBuild) }
        set { defaults.set(newValue, forKey: Keys.lastLaunchedBuild) }
    }

    init(
        defaults: UserDefaults = .standard,
        defaultAudioInputSelection: AudioInputSelection = .automatic
    ) {
        self.defaults = defaults
        elevenLabsKeyConfigured = defaults.bool(forKey: Keys.apiKeyConfigured)
        elevenLabsKeyValidity = defaults.string(forKey: Keys.apiKeyValidity).flatMap(APIKeyValidity.init(rawValue:)) ?? .unchecked
        groqKeyConfigured = defaults.bool(forKey: Keys.groqAPIKeyConfigured)
        groqKeyValidity = defaults.string(forKey: Keys.groqAPIKeyValidity).flatMap(APIKeyValidity.init(rawValue:)) ?? .unchecked
        transcriptionProvider = defaults.string(forKey: Keys.transcriptionProvider)
            .flatMap(TranscriptionProvider.init(rawValue:)) ?? .elevenLabs
        groqModel = defaults.string(forKey: Keys.groqModel)
            .flatMap(TranscriptionModel.init(rawValue:))
            .flatMap { $0.provider == .groq ? $0 : nil } ?? TranscriptionProvider.groq.recommendedModel
        subscriptionUsage = Self.decode(ElevenLabsSubscriptionUsage.self, key: Keys.subscriptionUsage, defaults: defaults)
        apiCreditsExhausted = defaults.bool(forKey: Keys.apiCreditsExhausted)
        let storedDictation = Self.decode(ShortcutChord.self, key: Keys.dictationShortcut, defaults: defaults)
            ?? Self.decode(ShortcutChord.self, key: Keys.legacyHoldShortcut, defaults: defaults)
            ?? .defaultDictation
        let resolvedDictation = ShortcutPreferences.resolve(dictation: storedDictation)
        dictationShortcut = resolvedDictation
        customShortcut = ShortcutPreferences.resolve(
            custom: Self.decode(ShortcutChord.self, key: Keys.customShortcut, defaults: defaults)
                ?? (SuggestedShortcuts.offers.contains(resolvedDictation) ? nil : resolvedDictation)
        )
        languageCode = defaults.string(forKey: Keys.languageCode) ?? "auto"
        noVerbatim = defaults.object(forKey: Keys.noVerbatim) == nil ? true : defaults.bool(forKey: Keys.noVerbatim)
        keyterms = Self.decode([String].self, key: Keys.keyterms, defaults: defaults) ?? []
        onboardingDismissed = defaults.bool(forKey: Keys.onboardingDismissed)
        onboardingStep = defaults.integer(forKey: Keys.onboardingStep)
        startInBackground = Self.optInFlag(Keys.startInBackground, in: defaults)
        showInMenuBar = defaults.object(forKey: Keys.showInMenuBar) == nil ? true : defaults.bool(forKey: Keys.showInMenuBar)
        showAppInDock = defaults.bool(forKey: Keys.showAppInDock)
        audioInputSelection = Self.decode(AudioInputSelection.self, key: Keys.audioInputSelection, defaults: defaults) ?? defaultAudioInputSelection
        playDictationFeedbackSounds = defaults.object(forKey: Keys.playDictationFeedbackSounds) == nil
            ? true
            : defaults.bool(forKey: Keys.playDictationFeedbackSounds)
        // Off by default so first dictation does not trigger the System Audio Recording prompt.
        muteOtherAudioWhileDictating = defaults.bool(forKey: Keys.muteOtherAudioWhileDictating)
        retainedAudioRetention = defaults.string(forKey: Keys.retainedAudioRetention)
            .flatMap(RetainedAudioRetention.init(rawValue:))
            ?? RetainedAudioRetention.migrating(
                fromDeletesExpiredRetainedAudio: defaults.object(forKey: Keys.legacyDeletesExpiredRetainedAudio) == nil
                    ? true
                    : defaults.bool(forKey: Keys.legacyDeletesExpiredRetainedAudio)
            )
        automaticallyUpdate = AutomaticUpdatePreference.resolve(
            stored: defaults.object(forKey: Keys.automaticallyUpdate) as? Bool,
            legacyAutomaticChecks: defaults.object(forKey: Keys.legacyAutomaticUpdateChecks) as? Bool
        )
        lastUpdateCheck = defaults.object(forKey: Keys.lastUpdateCheck) as? Date
        stagedUpdate = Self.decode(StagedUpdate.self, key: Keys.stagedUpdate, defaults: defaults)
        recentUpdate = Self.decode(RecentUpdate.self, key: Keys.recentUpdate, defaults: defaults)
        acknowledgedRecentUpdate = defaults.string(forKey: Keys.acknowledgedRecentUpdate)
        defaults.removeObject(forKey: Keys.legacyAvailableUpdate)

        if defaults.object(forKey: Keys.playDictationFeedbackSounds) == nil {
            defaults.set(true, forKey: Keys.playDictationFeedbackSounds)
        }
        if defaults.string(forKey: Keys.retainedAudioRetention) == nil {
            defaults.set(retainedAudioRetention.rawValue, forKey: Keys.retainedAudioRetention)
        }
        if defaults.object(forKey: Keys.startInBackground) == nil {
            defaults.set(true, forKey: Keys.startInBackground)
        }
        if defaults.object(forKey: Keys.automaticallyUpdate) == nil {
            defaults.set(automaticallyUpdate, forKey: Keys.automaticallyUpdate)
        }
        // Persist normalized/migrated chord explicitly since `didSet` does not fire during `init`.
        if defaults.object(forKey: Keys.dictationShortcut) == nil || dictationShortcut != storedDictation {
            save(dictationShortcut, key: Keys.dictationShortcut)
        }
        lastServicesEnabled = onboardingDismissed || onboardingStep >= OnboardingStep.tryIt.rawValue
    }

    private func notifyServicesEnabledIfChanged() {
        let enabled = servicesEnabled
        guard enabled != lastServicesEnabled else { return }
        lastServicesEnabled = enabled
        onServicesEnabledChanged?(enabled)
    }

    // MARK: Credentials, one per provider

    func keyConfigured(_ provider: TranscriptionProvider) -> Bool {
        switch provider {
        case .elevenLabs: elevenLabsKeyConfigured
        case .groq: groqKeyConfigured
        }
    }

    func keyValidity(_ provider: TranscriptionProvider) -> APIKeyValidity {
        switch provider {
        case .elevenLabs: elevenLabsKeyValidity
        case .groq: groqKeyValidity
        }
    }

    func setKeyConfigured(_ configured: Bool, for provider: TranscriptionProvider) {
        switch provider {
        case .elevenLabs: elevenLabsKeyConfigured = configured
        case .groq: groqKeyConfigured = configured
        }
    }

    func setKeyValidity(_ validity: APIKeyValidity, for provider: TranscriptionProvider) {
        switch provider {
        case .elevenLabs: elevenLabsKeyValidity = validity
        case .groq: groqKeyValidity = validity
        }
    }

    func keyVerified(_ provider: TranscriptionProvider) -> Bool {
        keyConfigured(provider) && keyValidity(provider) == .valid
    }

    var transcriptionModel: TranscriptionModel {
        switch transcriptionProvider {
        case .elevenLabs: TranscriptionProvider.elevenLabs.recommendedModel
        case .groq: groqModel
        }
    }

    /// Defaults unset keys to `true`; shared with `AppLaunchConfiguration` before `Preferences` exists.
    static func optInFlag(_ key: String, in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }

    static func storedStagedUpdate(in defaults: UserDefaults) -> StagedUpdate? {
        decode(StagedUpdate.self, key: Keys.stagedUpdate, defaults: defaults)
    }

    static func storedUpdateRelaunch(in defaults: UserDefaults) -> UpdateRelaunch? {
        decode(UpdateRelaunch.self, key: Keys.updateRelaunch, defaults: defaults)
    }

    private func save<T: Encodable>(_ value: T?, key: String) {
        guard let value else {
            defaults.removeObject(forKey: key)
            return
        }
        if let data = try? encoder.encode(value) { defaults.set(data, forKey: key) }
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

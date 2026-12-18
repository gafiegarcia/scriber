import Foundation

/// The service a recording is sent to. Each holds its own key, and the user picks
/// which one dictation uses.
public enum TranscriptionProvider: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case elevenLabs
    case groq

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .elevenLabs: "ElevenLabs"
        case .groq: "Groq"
        }
    }

    /// The models this provider offers Scriber, the recommended one first.
    public var models: [TranscriptionModel] {
        TranscriptionModel.allCases.filter { $0.provider == self }
    }

    public var recommendedModel: TranscriptionModel { models[0] }

    /// What the provider is, set beside it wherever the user chooses between
    /// them — setup and Settings — so the two cannot describe it differently.
    public var summary: String {
        switch self {
        case .elevenLabs:
            "Scribe v3 is the more accurate of the two, removes filler words, and spells your keyterms. ElevenLabs trains on your recordings unless you switch that off, and may keep data about your voice for up to three years."
        case .groq:
            "Runs OpenAI's Whisper: slightly less accurate, and good for everyday dictation. Groq never trains on your recordings, and keeps none of them once Zero Data Retention is on."
        }
    }

    /// Whether the provider has an equivalent of ElevenLabs' `no_verbatim`.
    public var removesFillerWords: Bool { self == .elevenLabs }

    /// Whether the provider takes the user's keyterms.
    // Do not: send keyterms to Groq as Whisper's `prompt`. The prompt is read as
    // the text spoken just before the recording, so it carries its style along
    // with its spellings: a bare list once stripped a whole dictation of its
    // capitals and punctuation. Whisper on Groq has no keyterm mechanism.
    public var acceptsKeyterms: Bool { self == .elevenLabs }

    /// Whether the provider reports an account balance Scriber can read.
    public var reportsCredits: Bool { self == .elevenLabs }

    /// Where the user creates a key.
    public var keyCreationURL: URL {
        switch self {
        case .elevenLabs: URL(string: "https://elevenlabs.io/app/developers/api-keys")!
        case .groq: URL(string: "https://console.groq.com/keys")!
        }
    }

    public var signUpURL: URL {
        switch self {
        case .elevenLabs: URL(string: "https://elevenlabs.io/app/sign-up")!
        case .groq: URL(string: "https://console.groq.com")!
        }
    }

    /// One sentence true of both, said once beside the choice rather than in
    /// either description.
    public static let languageCoverage =
        "Both understand 90+ languages, including Indonesian, where many on-device models, such as Parakeet, cover English or a few dozen."
}

/// A model a provider offers. The raw value is the identifier the provider's API
/// takes.
public enum TranscriptionModel: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case scribeV3 = "scribe_v3"
    case whisperLargeV3 = "whisper-large-v3"
    case whisperLargeV3Turbo = "whisper-large-v3-turbo"

    public var id: Self { self }

    public var provider: TranscriptionProvider {
        switch self {
        case .scribeV3: .elevenLabs
        case .whisperLargeV3, .whisperLargeV3Turbo: .groq
        }
    }

    public var displayName: String {
        switch self {
        case .scribeV3: "Scribe v3"
        case .whisperLargeV3: "Whisper Large v3"
        case .whisperLargeV3Turbo: "Whisper Large v3 Turbo"
        }
    }

    /// Prices are Groq's, from its speech-to-text documentation; the free plan
    /// gives both models the same limits, so speed is the only difference there.
    public var summary: String {
        switch self {
        case .scribeV3:
            "ElevenLabs' most accurate model."
        case .whisperLargeV3:
            "The full model, and the more accurate of the two."
        case .whisperLargeV3Turbo:
            "A pruned Large v3: faster, slightly less accurate, and about a third of the price on a paid plan."
        }
    }
}

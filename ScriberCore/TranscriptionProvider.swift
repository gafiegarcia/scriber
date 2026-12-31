import Foundation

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

    public var models: [TranscriptionModel] {
        TranscriptionModel.allCases.filter { $0.provider == self }
    }

    public var recommendedModel: TranscriptionModel { models[0] }

    public var summary: String {
        switch self {
        case .elevenLabs:
            "Scribe v3 is the more accurate of the two, removes filler words, and spells your keyterms. ElevenLabs trains on your recordings unless you switch that off, and may keep data about your voice for up to three years."
        case .groq:
            "Runs OpenAI's Whisper: slightly less accurate, and good for everyday dictation. Groq never trains on your recordings, and keeps none of them once Zero Data Retention is on."
        }
    }

    public var removesFillerWords: Bool { self == .elevenLabs }

    // Do not pass keyterms via Groq's Whisper `prompt`: Whisper treats it as
    // prior speech and copies its style (a bare list stripped caps/punctuation).
    public var acceptsKeyterms: Bool { self == .elevenLabs }

    public var reportsCredits: Bool { self == .elevenLabs }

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

    public static let languageCoverage =
        "Both understand 90+ languages, including Indonesian, where many on-device models, such as Parakeet, cover English or a few dozen."
}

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

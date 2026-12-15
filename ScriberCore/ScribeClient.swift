import Foundation
import os

public struct ScribeResult: Decodable, Sendable {
    public let text: String
    public let languageCode: String?
    public let languageProbability: Double?

    enum CodingKeys: String, CodingKey {
        case text
        case languageCode = "language_code"
        case languageProbability = "language_probability"
    }

    public init(text: String, languageCode: String?, languageProbability: Double?) {
        self.text = text
        self.languageCode = languageCode
        self.languageProbability = languageProbability
    }
}

/// Groq's `verbose_json` transcription. `language` is the only reason to ask for
/// the verbose form, and it arrives as a name — "english" — where ElevenLabs
/// sends a code, so it is turned into one before it reaches history.
struct GroqTranscription: Decodable {
    let text: String
    let language: String?

    var result: ScribeResult {
        ScribeResult(text: text, languageCode: language.flatMap(Self.languageCode), languageProbability: nil)
    }

    /// An ISO 639-1 code for a language Whisper names in English, or the value
    /// itself when it already is one. Nil for a name nothing here recognises.
    static func languageCode(_ value: String) -> String? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { return nil }
        if name.count == 2, Locale.LanguageCode(name).isISOLanguage { return name }
        let english = Locale(identifier: "en")
        return Locale.LanguageCode.isoLanguageCodes.first { code in
            code.identifier.count == 2
                && english.localizedString(forLanguageCode: code.identifier)?.lowercased() == name
        }?.identifier
    }
}

public struct ScribeRequest: Sendable {
    public let audioURL: URL
    public let apiKey: String
    public let model: TranscriptionModel
    public let languageCode: String
    public let noVerbatim: Bool
    public let keyterms: [String]
    /// The recording's length in seconds, which sets how long transcribing it may take.
    public let audioDuration: TimeInterval

    public var provider: TranscriptionProvider { model.provider }

    public init(
        audioURL: URL,
        apiKey: String,
        model: TranscriptionModel,
        languageCode: String,
        noVerbatim: Bool,
        keyterms: [String],
        audioDuration: TimeInterval
    ) {
        self.audioURL = audioURL
        self.apiKey = apiKey
        self.model = model
        self.languageCode = languageCode
        self.noVerbatim = noVerbatim
        self.keyterms = keyterms
        self.audioDuration = audioDuration
    }
}

public struct ElevenLabsSubscriptionUsage: Codable, Equatable, Sendable {
    public let tier: String
    public let usedCredits: Int
    public let totalCredits: Int
    public let canExtendCredits: Bool
    public let resetAt: Date?
    public let fetchedAt: Date

    // Known and unfixed: on an account that has topped up, this clamp may read an
    // overage as nothing left — an empty bar and 0% sitting above a caption that
    // says extended usage is available. Whether ElevenLabs reports a top-up by
    // raising `character_limit` or by letting `character_count` climb past it is
    // undocumented, and nobody has seen the response from such an account. A free
    // account cannot produce one, so this stays until someone can look.
    public var remainingCredits: Int { max(0, totalCredits - usedCredits) }
    public var shouldBlockDictation: Bool {
        remainingCredits == 0 && !canExtendCredits
    }

    /// Remaining credits as a whole percentage, or nil when there is no total to
    /// measure against. 0 and 100 are reserved for genuinely empty and genuinely
    /// full, so a sliver either way rounds to 1 and 99 instead of reading as the
    /// endpoint it has not reached.
    public var remainingPercentage: Int? {
        guard totalCredits > 0 else { return nil }
        if remainingCredits == 0 { return 0 }
        if remainingCredits >= totalCredits { return 100 }
        let rounded = Int((Double(remainingCredits) / Double(totalCredits) * 100).rounded())
        return min(99, max(1, rounded))
    }

    /// The tier written as the plan's name, or nil when ElevenLabs sent no tier
    /// to name. ElevenLabs sends a snake_case identifier rather than a label —
    /// `growing_business` — and several of its tiers carry the date they were
    /// introduced, as in `scale_2024_08_10` and `grant_tier_1_2025_07_23`. That
    /// date names the plan's vintage rather than the plan, so a trailing
    /// year-month-day is dropped.
    public var planName: String? {
        var words = tier.split(separator: "_").map(String.init)
        if words.count > 3 {
            let stamp = words.suffix(3)
            let isDate = stamp.allSatisfy { $0.allSatisfy(\.isNumber) } && stamp.first?.count == 4
            if isDate { words.removeLast(3) }
        }
        guard !words.isEmpty else { return nil }
        return words.map(\.capitalized).joined(separator: " ")
    }

    public init(
        tier: String,
        usedCredits: Int,
        totalCredits: Int,
        canExtendCredits: Bool,
        resetAt: Date?,
        fetchedAt: Date = .now
    ) {
        self.tier = tier
        self.usedCredits = usedCredits
        self.totalCredits = totalCredits
        self.canExtendCredits = canExtendCredits
        self.resetAt = resetAt
        self.fetchedAt = fetchedAt
    }

    enum CodingKeys: String, CodingKey {
        case tier
        case usedCredits = "character_count"
        case totalCredits = "character_limit"
        case canExtendCharacterLimit = "can_extend_character_limit"
        case maxCreditLimitExtension = "max_credit_limit_extension"
        case resetAt = "next_character_count_reset_unix"
        case fetchedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tier = try container.decode(String.self, forKey: .tier)
        usedCredits = try container.decode(Int.self, forKey: .usedCredits)
        totalCredits = try container.decode(Int.self, forKey: .totalCredits)
        let legacyCanExtend = try container.decodeIfPresent(Bool.self, forKey: .canExtendCharacterLimit) ?? false
        let extensionAmount = try? container.decode(Int.self, forKey: .maxCreditLimitExtension)
        let extensionLabel = try? container.decode(String.self, forKey: .maxCreditLimitExtension)
        canExtendCredits = legacyCanExtend || (extensionAmount ?? 0) > 0 || extensionLabel == "unlimited"
        if let timestamp = try container.decodeIfPresent(TimeInterval.self, forKey: .resetAt) {
            resetAt = Date(timeIntervalSince1970: timestamp)
        } else {
            resetAt = nil
        }
        fetchedAt = try container.decodeIfPresent(Date.self, forKey: .fetchedAt) ?? .now
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tier, forKey: .tier)
        try container.encode(usedCredits, forKey: .usedCredits)
        try container.encode(totalCredits, forKey: .totalCredits)
        try container.encode(canExtendCredits, forKey: .canExtendCharacterLimit)
        try container.encodeIfPresent(resetAt?.timeIntervalSince1970, forKey: .resetAt)
        try container.encode(fetchedAt, forKey: .fetchedAt)
    }
}

public struct APIKeyValidationResult: Sendable {
    public let subscriptionUsage: ElevenLabsSubscriptionUsage?
    public let subscriptionUsageUnavailable: Bool
    public let subscriptionUsageAccessDenied: Bool
}

public enum ScribeError: LocalizedError, Sendable {
    case invalidKeyterm(String)
    case authentication(TranscriptionProvider)
    case authorization(String)
    /// ElevenLabs only. Groq bills a paid plan afterwards and holds no balance
    /// to run out of.
    case insufficientCredits
    case invalidRequest(String)
    case rateLimited(TranscriptionProvider)
    case serviceUnavailable(TranscriptionProvider)
    case http(Int, String)
    case network(String)
    case timedOut

    /// Also the caption of the Transcription failed pill, which gives it one
    /// truncated line.
    ///
    /// Measured: the pill is 460 points wide and a caption that carries the row
    /// past that loses the rest to an ellipsis. "ElevenLabs is temporarily
    /// unavailable." wanted 485; the longest that fits is "ElevenLabs rate limit
    /// exceeded" at 448. Length in characters does not predict this — measure a
    /// new caption by adding it to `PillFitAudit`'s samples for a run of
    /// `./scripts/smoke.sh`, which reports the width its row needs. "ElevenLabs"
    /// is the longer provider name, so a caption that fits with it fits with Groq.
    ///
    /// Only Scriber's own fixed text needs measuring. Anything carrying a
    /// provider's own words truncates by design, and the three cases the
    /// credentials pill takes — `authentication`, `authorization`,
    /// `insufficientCredits` — draw no caption at all.
    public var errorDescription: String? {
        switch self {
        case .invalidKeyterm(let term): "Invalid keyterm: \(term)"
        case .authentication(let provider): "\(provider.displayName) rejected this API key. Check that it is correct and enabled."
        case .authorization(let message): message
        // A history row says why the dictation failed and stops there. What to do
        // about it is the pill's and the window banner's job, and neither of them
        // is read from a row weeks later.
        case .insufficientCredits: "No ElevenLabs credits left"
        case .invalidRequest(let message): message
        case .rateLimited(let provider): "\(provider.displayName) rate limit exceeded"
        case .serviceUnavailable(let provider): "\(provider.displayName) is unavailable"
        case .http(_, let message): message
        case .network(let message): message
        case .timedOut: "Connection timed out"
        }
    }

    public var invalidatesAPIKey: Bool {
        switch self {
        case .authentication, .authorization: true
        default: false
        }
    }

    public var retryable: Bool {
        switch self {
        case .rateLimited, .serviceUnavailable, .network, .timedOut: true
        case .http(let status, _): status == 408 || status == 429 || status >= 500
        default: false
        }
    }
}

public struct ScribeClient: Sendable {
    /// How long one transcription may take in total, across every attempt and
    /// every backoff between them. A dictation that has not come back inside this
    /// has failed, and its row is retryable.
    ///
    /// 90 seconds for every ten minutes of audio, and never less than 90.
    /// Processing is not what this pays for: Scribe v2 has answered 20 minutes of
    /// 64 kbps mono AAC in 18 seconds end to end, and 1 minute in 3.
    /// The headroom is for a slow uplink and the retries, which resend the whole
    /// file each time.
    public static func transcriptionBudget(forAudioDuration duration: TimeInterval) -> TimeInterval {
        max(90, 90 * duration / 600)
    }

    /// How long a transcription request may go without receiving a byte. Scribe
    /// sends nothing while it processes the upload, so this has to outlast the
    /// processing, which grows with the audio: 30 seconds for every ten minutes,
    /// and never less than 30. The longest silence seen was 15 seconds, for 20
    /// minutes of audio.
    static func transcriptionIdleTimeout(forAudioDuration duration: TimeInterval) -> TimeInterval {
        max(30, 30 * duration / 600)
    }

    /// Bounded deliberately. `URLSession.shared` carries a resource timeout of
    /// seven days, so a Wi-Fi that accepts the connection and never answers — a
    /// captive portal, a hotel, a router with no route beyond it — left a
    /// dictation transcribing with no end in sight and its request alive behind.
    ///
    /// The session for the small requests: the key check and the credit
    /// reading. A recording is uploaded on a session of its own, which
    /// `takeTranscriptionSession` hands out. The resource timeout is only a
    /// backstop sized to the longest recording: a transcription's own budget is
    /// enforced by `withDeadline`, and each request carries its own idle
    /// timeout, which overrides the session's in either direction.
    private static let session = URLSession(configuration: boundedConfiguration(.default))

    private static func boundedConfiguration(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = transcriptionBudget(
            forAudioDuration: RecordingLimit.maximumDuration
        )
        configuration.waitsForConnectivity = false
        return configuration
    }

    // Platform: a URLSession moves to HTTP/3 once a response has told it the
    // server offers it, and has no setting that forbids that. An ephemeral
    // session starts without that knowledge, so its first connection is
    // HTTP/2, and it keeps using that connection for as long as it stays open.
    // The app's other sessions having learned HTTP/3 does not carry over.
    //
    // Measured: over HTTP/3 a 6.7 MB recording took 9 to 126 s to upload to
    // ElevenLabs and to another Google-fronted host, on two unrelated
    // carriers, against 2 s over HTTP/2 and 1 to 5 s over HTTP/3 to hosts
    // outside Google. The connection's own statistics put it on ECN marks:
    // 0 to 7 of them on the 2 s uploads, 160 to 2,400 on the slow ones, with
    // no loss. A warmed connection was still HTTP/2 after 100 s idle.
    //
    // Do not: move the upload back onto the shared session to save the
    // handshake. That is what sent recordings over HTTP/3.
    private static func makeTranscriptionSession() -> URLSession {
        URLSession(configuration: boundedConfiguration(.ephemeral))
    }

    /// How long after `prepareConnection` its connection is still used. Past
    /// this the upload opens its own, because a warmed session that had to
    /// reconnect would do so over HTTP/3.
    static let warmConnectionLifetime: TimeInterval = 90

    static func usesWarmConnection(openedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(openedAt) < warmConnectionLifetime
    }

    private static let warmSession = OSAllocatedUnfairLock<(session: URLSession, openedAt: Date)?>(
        initialState: nil
    )

    /// Opens the HTTP/2 connection the coming upload will use, so the handshake
    /// is over before the user stops talking. Sends no key and spends nothing:
    /// the request is refused, and the connection it opened is the point.
    public func prepareConnection(to provider: TranscriptionProvider) async {
        let session = Self.makeTranscriptionSession()
        let superseded = Self.warmSession.withLock { warm in
            let previous = warm?.session
            warm = (session, .now)
            return previous
        }
        superseded?.invalidateAndCancel()
        var request = URLRequest(url: Self.transcriptionEndpoint(for: provider), timeoutInterval: 10)
        request.httpMethod = "HEAD"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        _ = try? await session.data(for: request)
    }

    /// The session for one upload: the warmed one while it is fresh, otherwise
    /// a new one. Either way the caller owns it and invalidates it.
    private static func takeTranscriptionSession() -> (session: URLSession, warm: Bool) {
        let warm = warmSession.withLock { warm in
            defer { warm = nil }
            return warm
        }
        if let warm, usesWarmConnection(openedAt: warm.openedAt, now: .now) { return (warm.session, true) }
        warm?.session.invalidateAndCancel()
        return (makeTranscriptionSession(), false)
    }

    /// A recording longer than this is not sent again by itself after a
    /// timeout. A provider bills a request it finished whether or not the
    /// answer was waited for, so each repeat of a long one is a full charge.
    static let automaticRetryLimit: TimeInterval = 60

    static func timeoutEndsAttempts(forAudioDuration duration: TimeInterval) -> Bool {
        duration > automaticRetryLimit
    }

    /// Runs `operation`, and cancels it with `ScribeError.timedOut` if it is still
    /// running at `deadline`. A canceled dictation's request is left to finish,
    /// so this is also what bounds how long one can outlive its pill.
    static func withDeadline<T: Sendable>(
        _ deadline: Date,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                throw ScribeError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ScribeError.timedOut }
            return first
        }
    }

    static let log = Logger(subsystem: "com.gafiegarcia.scriber", category: "dictation")

    private static let elevenLabsEndpoint = URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!
    private let subscriptionEndpoint = URL(string: "https://api.elevenlabs.io/v1/user/subscription")!
    private let validationEndpoint = URL(
        string: "https://api.elevenlabs.io/v1/speech-to-text/transcripts/00000000-0000-0000-0000-000000000000"
    )!
    private static let groqEndpoint = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!
    /// Lists the models the key can use. Reading it authenticates the key and
    /// transcribes nothing.
    private let groqValidationEndpoint = URL(string: "https://api.groq.com/openai/v1/models")!

    private static func transcriptionEndpoint(for provider: TranscriptionProvider) -> URL {
        switch provider {
        case .elevenLabs: elevenLabsEndpoint
        case .groq: groqEndpoint
        }
    }

    public init() {}

    /// The most keyterms the user can add. Scribe accepts 1,000, but past 100 it
    /// bills every request as at least 20 seconds of audio, which a dictation of
    /// a few seconds pays several times over.
    public static let keytermLimit = 100

    /// The user's keyterms with `term` added, validated as Settings stores them.
    public static func addingKeyterm(_ term: String, to keyterms: [String]) throws -> [String] {
        let validated = try validateKeyterms(keyterms + [term])
        guard validated.count <= keytermLimit else {
            throw ScribeError.invalidRequest("Scriber accepts at most \(keytermLimit) keyterms.")
        }
        return validated
    }

    /// The longest prompt Groq accepts. Its docs give 224 tokens; what it
    /// enforces is this many characters, and a longer prompt fails the whole
    /// request with a 400 rather than being cut.
    public static let groqPromptLimit = 896

    /// Keyterms as Whisper's prompt, which takes spellings as plain text rather
    /// than instructions: a comma-separated list, in the user's order, of as
    /// many as fit `groqPromptLimit`, closed with a period. Measured in UTF-8
    /// bytes, which is never fewer than the characters Groq counts, whatever it
    /// counts them in. `included` is how many made it in; the prompt is nil when
    /// none did.
    ///
    /// Whisper continues the prompt's style as if it were the text spoken just
    /// before, so the prompt must read as finished, ordinary prose: a list with
    /// no period made it drop every capital and mark of punctuation, and a
    /// label such as "Glossary:" made it write in capitals.
    public static func groqPrompt(_ keyterms: [String]) -> (prompt: String?, included: Int) {
        var list = ""
        var included = 0
        for term in keyterms {
            let candidate = list.isEmpty ? term : list + ", " + term
            guard closed(candidate).utf8.count <= groqPromptLimit else { break }
            list = candidate
            included += 1
        }
        return (list.isEmpty ? nil : closed(list), included)
    }

    private static func closed(_ list: String) -> String {
        list.hasSuffix(".") ? list : list + "."
    }

    /// Validates keyterms against what Scribe itself accepts, which is looser
    /// than `keytermLimit`.
    public static func validateKeyterms(_ keyterms: [String]) throws -> [String] {
        guard keyterms.count <= 1_000 else {
            throw ScribeError.invalidRequest("Scribe accepts at most 1,000 keyterms.")
        }
        let unsupported = CharacterSet(charactersIn: "<>{}[]\\")
        return try keyterms.compactMap { value in
            let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if term.isEmpty { return nil }
            guard term.count <= 50,
                  term.split(whereSeparator: { $0.isWhitespace }).count <= 5,
                  term.rangeOfCharacter(from: unsupported) == nil else {
                throw ScribeError.invalidKeyterm(term)
            }
            return term
        }
    }

    public func validateAPIKey(_ apiKey: String, for provider: TranscriptionProvider) async throws -> APIKeyValidationResult {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ScribeError.authentication(provider) }
        switch provider {
        case .elevenLabs: return try await validateElevenLabsKey(trimmed)
        case .groq: return try await validateGroqKey(trimmed)
        }
    }

    private func validateGroqKey(_ key: String) async throws -> APIKeyValidationResult {
        var request = URLRequest(url: groqValidationEndpoint, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do { (data, response) = try await Self.session.data(for: request) }
        catch { throw Self.networkError(error, provider: .groq) }
        guard let http = response as? HTTPURLResponse else { throw ScribeError.serviceUnavailable(.groq) }
        if let error = Self.groqKeyValidationError(statusCode: http.statusCode, data: data) { throw error }
        return APIKeyValidationResult(
            subscriptionUsage: nil,
            subscriptionUsageUnavailable: false,
            subscriptionUsageAccessDenied: false
        )
    }

    static func groqKeyValidationError(statusCode: Int, data: Data) -> ScribeError? {
        switch statusCode {
        case 200..<300: nil
        case 401: .authentication(.groq)
        case 403: .authorization(
            "Groq denied this key’s access. Check that its organization can use the API."
        )
        case 429: .rateLimited(.groq)
        case 498, 500...599: .serviceUnavailable(.groq)
        default: .http(statusCode, errorMessage(data: data) ?? "API-key check failed (\(statusCode)).")
        }
    }

    private func validateElevenLabsKey(_ trimmed: String) async throws -> APIKeyValidationResult {
        let subscriptionUsage: ElevenLabsSubscriptionUsage?
        let subscriptionUsageAccessDenied: Bool
        do {
            subscriptionUsage = try await fetchSubscriptionUsage(trimmed)
            subscriptionUsageAccessDenied = false
        } catch let error as ScribeError {
            subscriptionUsage = nil
            subscriptionUsageAccessDenied = error.invalidatesAPIKey
        } catch {
            // User/subscription access has its own optional API-key scope. The STT
            // check below remains authoritative for whether Scriber can dictate.
            subscriptionUsage = nil
            subscriptionUsageAccessDenied = false
        }

        // Query a deliberately nonexistent transcript so validation exercises the
        // Speech-to-Text scope without uploading audio or consuming API credits.
        var request = URLRequest(url: validationEndpoint, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(trimmed, forHTTPHeaderField: "xi-api-key")

        let data: Data
        let response: URLResponse
        do { (data, response) = try await Self.session.data(for: request) }
        catch { throw Self.networkError(error, provider: .elevenLabs) }
        guard let http = response as? HTTPURLResponse else { throw ScribeError.serviceUnavailable(.elevenLabs) }
        if let error = Self.apiKeyValidationError(statusCode: http.statusCode, data: data) { throw error }
        return APIKeyValidationResult(
            subscriptionUsage: subscriptionUsage,
            subscriptionUsageUnavailable: subscriptionUsage == nil,
            subscriptionUsageAccessDenied: subscriptionUsageAccessDenied
        )
    }

    public func fetchSubscriptionUsage(_ apiKey: String) async throws -> ElevenLabsSubscriptionUsage {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ScribeError.authentication(.elevenLabs) }
        var request = URLRequest(url: subscriptionEndpoint, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(trimmed, forHTTPHeaderField: "xi-api-key")

        let data: Data
        let response: URLResponse
        do { (data, response) = try await Self.session.data(for: request) }
        catch { throw Self.networkError(error, provider: .elevenLabs) }
        guard let http = response as? HTTPURLResponse else { throw ScribeError.serviceUnavailable(.elevenLabs) }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.responseError(statusCode: http.statusCode, data: data, fallback: "Could not load credit usage")
        }
        return try Self.decodeSubscriptionUsage(data)
    }

    static func apiKeyValidationError(statusCode: Int, data: Data) -> ScribeError? {
        // The sentinel transcript must not exist. These responses mean the request
        // passed authentication and Speech-to-Text authorization before lookup.
        guard !(200..<300).contains(statusCode), ![400, 404, 422].contains(statusCode) else { return nil }
        // A key refused over quota is a key that authenticated, so it passes here
        // too. Whether there is credit to dictate with is the subscription
        // reading's to answer, and calling this one invalid is what latched
        // `.invalid` on a credential with nothing wrong with it.
        if Self.exhaustsCredits(statusCode: statusCode, data: data) { return nil }
        switch statusCode {
        case 401:
            return .authentication(.elevenLabs)
        case 403:
            return .authorization(
                "ElevenLabs denied this key’s access. Check its endpoint scope and IP allowlist."
            )
        case 429:
            return .rateLimited(.elevenLabs)
        case 500...599:
            return .serviceUnavailable(.elevenLabs)
        default:
            let message = Self.errorMessage(data: data) ?? "API-key check failed (\(statusCode))."
            return .http(statusCode, message)
        }
    }

    /// `permitsRetry` is asked before every attempt after the first. A dictation
    /// canceled mid-transcription answers false: the attempt already sent is
    /// left to finish because it is billed either way, but a fresh one would
    /// spend the user's credit on a recording they have just abandoned.
    public func transcribe(
        _ input: ScribeRequest,
        run: Int = 0,
        onAttempt: @escaping @Sendable (Int, TimeInterval?) async -> Void,
        permitsRetry: @escaping @Sendable () async -> Bool = { true }
    ) async throws -> ScribeResult {
        // Legacy: builds before `keytermLimit` let the user save up to 1,000
        // keyterms, so transcription holds a list only to Scribe's own limits.
        // Holding it to `keytermLimit` would fail every dictation of anyone who
        // saved more. The live code can no longer produce such a list.
        let keyterms = try Self.validateKeyterms(input.keyterms)
        let delays: [TimeInterval] = [3, 5]
        var lastError: Error?
        let started = ContinuousClock().now
        let deadline = Date.now.addingTimeInterval(Self.transcriptionBudget(forAudioDuration: input.audioDuration))

        for attempt in 1...3 {
            // Asked again on the way out of the wait, not only on the way in. A
            // cancellation arriving during the backoff has to stop the attempt
            // that wait was for, and the check below has already passed by then.
            if attempt > 1, await permitsRetry() == false { break }
            guard Date.now < deadline else {
                Self.log.notice("transcribe budget spent run=\(run, privacy: .public) attempts=\(attempt - 1, privacy: .public)")
                throw ScribeError.timedOut
            }
            await onAttempt(attempt, nil)
            Self.log.notice(
                "transcribe attempt run=\(run, privacy: .public) n=\(attempt, privacy: .public) model=\(input.model.rawValue, privacy: .public)"
            )
            do {
                let result = try await Self.withDeadline(deadline) {
                    try await perform(input, keyterms: keyterms, run: run, attempt: attempt)
                }
                Self.log.notice(
                    "transcribe returned run=\(run, privacy: .public) n=\(attempt, privacy: .public) elapsedMs=\(started.elapsedMilliseconds, privacy: .public) empty=\(result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, privacy: .public)"
                )
                return result
            } catch {
                lastError = error
                let retryable = (error as? ScribeError)?.retryable ?? isRetryableNetworkError(error)
                Self.log.notice(
                    "transcribe failed run=\(run, privacy: .public) n=\(attempt, privacy: .public) elapsedMs=\(started.elapsedMilliseconds, privacy: .public) retryable=\(retryable, privacy: .public) kind=\(Self.kind(of: error), privacy: .public)"
                )
                guard retryable, attempt < 3, await permitsRetry() else { throw error }
                if case ScribeError.timedOut = error, Self.timeoutEndsAttempts(forAudioDuration: input.audioDuration) {
                    throw error
                }
                let delay = delays[attempt - 1]
                // No point waiting out a backoff the budget cannot afford.
                guard Date.now.addingTimeInterval(delay) < deadline else { throw ScribeError.timedOut }
                await onAttempt(attempt, delay)
                // Nothing is in flight during a backoff, so a cancellation
                // arriving inside one has nothing to wait for. Ending the wait
                // then rather than serving it out stops an abandoned run
                // outliving the pill that abandoned it by several seconds.
                guard await waitBeforeRetry(delay, permitsRetry: permitsRetry) else { break }
            }
        }
        throw lastError ?? ScribeError.serviceUnavailable(input.provider)
    }

    /// Names the failure without quoting it. Messages can carry an endpoint or a
    /// server's own prose; a category cannot, and it is what a bug report needs.
    private static func kind(of error: Error) -> String {
        switch error {
        case ScribeError.timedOut: "timedOut"
        case ScribeError.network: "network"
        case ScribeError.rateLimited: "rateLimited"
        case ScribeError.serviceUnavailable: "serviceUnavailable"
        case ScribeError.authentication, ScribeError.authorization: "authentication"
        case ScribeError.insufficientCredits: "insufficientCredits"
        case ScribeError.invalidRequest: "invalidRequest"
        case ScribeError.http(let status, _): "http\(status)"
        default: "other"
        }
    }

    /// Waits in slices so the cancellation is noticed while the wait is running,
    /// not only once it is over. Returns false when the wait was abandoned.
    private func waitBeforeRetry(
        _ delay: TimeInterval,
        permitsRetry: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        let slice: TimeInterval = 0.1
        var waited: TimeInterval = 0
        while waited < delay {
            do { try await Task.sleep(for: .seconds(min(slice, delay - waited))) }
            catch { return false }
            waited += slice
            if await permitsRetry() == false { return false }
        }
        return true
    }

    private func perform(
        _ input: ScribeRequest,
        keyterms: [String],
        run: Int,
        attempt: Int
    ) async throws -> ScribeResult {
        let audio: Data
        do { audio = try Data(contentsOf: input.audioURL) }
        catch { throw ScribeError.invalidRequest("The recording could not be read.") }

        let boundary = "Scriber-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }

        let provider = input.provider
        switch provider {
        case .elevenLabs:
            field("model_id", input.model.rawValue)
            field("timestamps_granularity", "none")
            field("diarize", "false")
            field("tag_audio_events", "false")
            field("no_verbatim", input.noVerbatim ? "true" : "false")
            if input.languageCode != "auto" { field("language_code", input.languageCode) }
            for term in keyterms { field("keyterms", term) }
        case .groq:
            field("model", input.model.rawValue)
            field("response_format", "verbose_json")
            field("temperature", "0")
            if input.languageCode != "auto" { field("language", input.languageCode) }
            if let prompt = Self.groqPrompt(keyterms).prompt { field("prompt", prompt) }
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"dictation.m4a\"\r\n")
        append("Content-Type: audio/mp4\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")

        var request = URLRequest(
            url: Self.transcriptionEndpoint(for: provider),
            timeoutInterval: Self.transcriptionIdleTimeout(forAudioDuration: input.audioDuration)
        )
        request.httpMethod = "POST"
        switch provider {
        case .elevenLabs: request.setValue(input.apiKey, forHTTPHeaderField: "xi-api-key")
        case .groq: request.setValue("Bearer \(input.apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let data: Data
        let response: URLResponse
        let (session, warm) = Self.takeTranscriptionSession()
        defer { session.finishTasksAndInvalidate() }
        let timing = TranscriptionTimingLog(run: run, attempt: attempt, audioDuration: input.audioDuration, warm: warm)
        do { (data, response) = try await session.data(for: request, delegate: timing) }
        catch { throw Self.networkError(error, provider: provider) }
        guard let http = response as? HTTPURLResponse else { throw ScribeError.serviceUnavailable(provider) }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.errorMessage(data: data) ?? "Transcription failed (\(http.statusCode))."
            Self.log.notice(
                "transcribe refused status=\(http.statusCode, privacy: .public) marker=\(Self.errorMarker(data: data) ?? "none", privacy: .public)"
            )
            throw Self.transcriptionError(provider: provider, statusCode: http.statusCode, data: data, message: message)
        }
        switch provider {
        case .elevenLabs: return try Self.decodeResponse(data)
        case .groq: return try Self.decodeGroqResponse(data)
        }
    }

    /// Groq bills a paid plan after the fact and keeps no balance, so nothing it
    /// sends means out of credits: a paid plan's spend limit is refused as a 400
    /// carrying Groq's own sentence, which says so. Its 498 is the flex tier out
    /// of capacity — busy, not refused.
    static func transcriptionError(
        provider: TranscriptionProvider,
        statusCode: Int,
        data: Data,
        message: String
    ) -> ScribeError {
        switch provider {
        case .elevenLabs:
            if exhaustsCredits(statusCode: statusCode, data: data) { return .insufficientCredits }
            return switch statusCode {
            case 401, 403: .authentication(.elevenLabs)
            case 402: .insufficientCredits
            case 400, 413: .invalidRequest(message)
            case 429: .rateLimited(.elevenLabs)
            case 500...599: .serviceUnavailable(.elevenLabs)
            default: .http(statusCode, message)
            }
        case .groq:
            return switch statusCode {
            case 401: .authentication(.groq)
            case 403: .authorization(message)
            case 400, 413, 422: .invalidRequest(message)
            case 429: .rateLimited(.groq)
            case 498, 500...599: .serviceUnavailable(.groq)
            default: .http(statusCode, message)
            }
        }
    }

    static func decodeResponse(_ data: Data) throws -> ScribeResult {
        try JSONDecoder().decode(ScribeResult.self, from: data)
    }

    static func decodeGroqResponse(_ data: Data) throws -> ScribeResult {
        try JSONDecoder().decode(GroqTranscription.self, from: data).result
    }

    static func decodeSubscriptionUsage(_ data: Data) throws -> ElevenLabsSubscriptionUsage {
        try JSONDecoder().decode(ElevenLabsSubscriptionUsage.self, from: data)
    }

    /// Says what happened in Scriber's voice. The old text appended Apple's
    /// sentence to one that already said the same thing, and it claimed the user
    /// was offline for a Wi-Fi that routes but never answers.
    static func networkError(_ error: Error, provider: TranscriptionProvider) -> ScribeError {
        let unreachable = ScribeError.network("Could not reach \(provider.displayName)")
        guard let error = error as? URLError else { return unreachable }
        return switch error.code {
        // Do not: let this drift from the pre-flight refusal in
        // `transcribeCurrentRecord` (`AppCoordinator.swift`), which writes the
        // same sentence; the two disagreed until today. That guard takes every
        // dictation started with no route, leaving this the narrow case where the
        // path monitor is satisfied and the request still cannot connect.
        case .notConnectedToInternet: .network("No internet connection")
        case .networkConnectionLost: .network("The connection was lost")
        case .timedOut: .timedOut
        default: unreachable
        }
    }

    private func isRetryableNetworkError(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed].contains(error.code)
    }

    /// The machine-readable code in an error body, which ElevenLabs carries as
    /// `detail.code` and, on older responses, `detail.status`, and Groq as
    /// `error.code` or `error.type`. A short code word, never the server's prose,
    /// so it is safe to log.
    static func errorMarker(data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let detail = object["detail"] as? [String: Any] {
            return detail["code"] as? String ?? detail["status"] as? String
        }
        if let error = object["error"] as? [String: Any] {
            return error["code"] as? String ?? error["type"] as? String
        }
        return nil
    }

    /// Platform: an exhausted quota comes back as 401, not the 402 ElevenLabs'
    /// error reference documents, and says which it is only in the body. Read from
    /// the status code alone it is indistinguishable from a revoked key — which is
    /// what once marked a working key invalid the moment the credits ran out.
    static func exhaustsCredits(statusCode: Int, data: Data) -> Bool {
        if statusCode == 402 { return true }
        guard statusCode == 401 || statusCode == 403 else { return false }
        if let marker = errorMarker(data: data)?.lowercased(), marker.contains("quota") { return true }
        guard let message = errorMessage(data: data)?.lowercased() else { return false }
        return message.contains("quota") || message.contains("credits remaining")
    }

    /// The provider's own sentence: ElevenLabs' under `detail`, Groq's under
    /// `error.message`.
    static func errorMessage(data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let detail = object["detail"] as? String { return detail }
        if let detail = object["detail"] as? [String: Any], let message = detail["message"] as? String { return message }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
        return object["message"] as? String ?? object["error"] as? String
    }

    private static func responseError(statusCode: Int, data: Data, fallback: String) -> ScribeError {
        switch statusCode {
        case 401: .authentication(.elevenLabs)
        case 402: .insufficientCredits
        case 403: .authorization(
            Self.errorMessage(data: data) ?? "ElevenLabs denied access to this account information."
        )
        case 429: .rateLimited(.elevenLabs)
        case 500...599: .serviceUnavailable(.elevenLabs)
        default: .http(statusCode, Self.errorMessage(data: data) ?? "\(fallback) (\(statusCode)).")
        }
    }
}

/// Logs where one transcription request spent its time — connecting, uploading
/// the recording, and waiting for the provider to answer — so a slow dictation
/// says whether the network or the service was slow.
private final class TranscriptionTimingLog: NSObject, URLSessionTaskDelegate, Sendable {
    let run: Int
    let attempt: Int
    let audioDuration: TimeInterval
    let warm: Bool

    init(run: Int, attempt: Int, audioDuration: TimeInterval, warm: Bool) {
        self.run = run
        self.attempt = attempt
        self.audioDuration = audioDuration
        self.warm = warm
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let transaction = metrics.transactionMetrics.last else { return }
        func ms(_ start: Date?, _ end: Date?) -> Int {
            guard let start, let end else { return -1 }
            return Int(end.timeIntervalSince(start) * 1000)
        }
        ScribeClient.log.notice(
            "transcribe timing run=\(self.run, privacy: .public) n=\(self.attempt, privacy: .public) audioMs=\(Int(self.audioDuration * 1000), privacy: .public) bytes=\(transaction.countOfRequestBodyBytesSent, privacy: .public) reused=\(transaction.isReusedConnection, privacy: .public) warm=\(self.warm, privacy: .public) connectMs=\(ms(transaction.connectStartDate, transaction.connectEndDate), privacy: .public) uploadMs=\(ms(transaction.requestStartDate, transaction.requestEndDate), privacy: .public) waitMs=\(ms(transaction.requestEndDate, transaction.responseStartDate), privacy: .public) protocol=\(transaction.networkProtocolName ?? "none", privacy: .public)"
        )
    }
}

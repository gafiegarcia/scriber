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

struct GroqTranscription: Decodable {
    let text: String
    let language: String?

    var result: ScribeResult {
        ScribeResult(text: text, languageCode: language.flatMap(Self.languageCode), languageProbability: nil)
    }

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

    // Known and unfixed: undocumented whether top-ups raise `character_limit` or
    // let `character_count` exceed it, so overage may clamp to 0.
    public var remainingCredits: Int { max(0, totalCredits - usedCredits) }
    public var shouldBlockDictation: Bool {
        remainingCredits == 0 && !canExtendCredits
    }

    public var remainingPercentage: Int? {
        guard totalCredits > 0 else { return nil }
        if remainingCredits == 0 { return 0 }
        if remainingCredits >= totalCredits { return 100 }
        let rounded = Int((Double(remainingCredits) / Double(totalCredits) * 100).rounded())
        return min(99, max(1, rounded))
    }

    /// Drops trailing `_YYYY_MM_DD` vintage suffixes (e.g., `scale_2024_08_10`).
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
    case insufficientCredits
    case invalidRequest(String)
    case rateLimited(TranscriptionProvider)
    case serviceUnavailable(TranscriptionProvider)
    case http(Int, String)
    case network(String)
    case timedOut

    /// Measured: pill is 460 pt ("ElevenLabs rate limit exceeded" = 448 pt fits;
    /// "ElevenLabs is temporarily unavailable." = 485 pt). Check new strings via `PillFitAudit` in `./scripts/smoke.sh`.
    public var errorDescription: String? {
        switch self {
        case .invalidKeyterm(let term): "Invalid keyterm: \(term)"
        case .authentication(let provider): "\(provider.displayName) rejected this API key. Check that it is correct and enabled."
        case .authorization(let message): message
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
    /// Total deadline across retries/backoffs (90 s per 10 min, min 90 s).
    /// Measured: Scribe v2 answered 20 min of 64 kbps AAC in 18 s (1 min in 3 s); headroom covers slow uplinks and resends.
    public static func transcriptionBudget(forAudioDuration duration: TimeInterval) -> TimeInterval {
        max(90, 90 * duration / 600)
    }

    /// Per-request silence timeout (30 s per 10 min, min 30 s).
    /// Measured: longest processing silence was 15 s for 20 min of audio.
    static func transcriptionIdleTimeout(forAudioDuration duration: TimeInterval) -> TimeInterval {
        max(30, 30 * duration / 600)
    }

    /// Non-upload requests only. Bounded because `URLSession.shared` uses a 7-day
    /// resource timeout, which hangs indefinitely on blackhole Wi-Fi.
    private static let session = URLSession(configuration: boundedConfiguration(.default))

    private static func boundedConfiguration(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = transcriptionBudget(
            forAudioDuration: RecordingLimit.maximumDuration
        )
        configuration.waitsForConnectivity = false
        return configuration
    }

    // Platform: URLSession upgrades to HTTP/3 once advertised with no opt-out; ephemeral
    // sessions ignore prior alt-svc state and stay on the opened HTTP/2 connection.
    // Measured: 6.7 MB uploads via HTTP/3 took 9–126 s (160–2,400 ECN marks, no loss) to
    // ElevenLabs/Google-fronted hosts vs 2 s on HTTP/2 (0–7 marks; still HTTP/2 after 100 s idle)
    // and 1–5 s on HTTP/3 to non-Google hosts. Do not move uploads onto `session`.
    private static func makeTranscriptionSession() -> URLSession {
        URLSession(configuration: boundedConfiguration(.ephemeral))
    }

    /// Past this an upload opens a fresh session; a reconnected warm session would upgrade to HTTP/3.
    static let warmConnectionLifetime: TimeInterval = 90

    static func usesWarmConnection(openedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(openedAt) < warmConnectionLifetime
    }

    private static let warmSession = OSAllocatedUnfairLock<(session: URLSession, openedAt: Date)?>(
        initialState: nil
    )

    /// Warms the HTTP/2 connection before recording ends (unauthenticated HEAD; spends no credits).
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

    private static func takeTranscriptionSession() -> (session: URLSession, warm: Bool) {
        let warm = warmSession.withLock { warm in
            defer { warm = nil }
            return warm
        }
        if let warm, usesWarmConnection(openedAt: warm.openedAt, now: .now) { return (warm.session, true) }
        warm?.session.invalidateAndCancel()
        return (makeTranscriptionSession(), false)
    }

    /// Long recordings are not auto-retried after a timeout: providers still bill completed requests.
    static let automaticRetryLimit: TimeInterval = 60

    static func timeoutEndsAttempts(forAudioDuration duration: TimeInterval) -> Bool {
        duration > automaticRetryLimit
    }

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
    private let groqValidationEndpoint = URL(string: "https://api.groq.com/openai/v1/models")!

    private static func transcriptionEndpoint(for provider: TranscriptionProvider) -> URL {
        switch provider {
        case .elevenLabs: elevenLabsEndpoint
        case .groq: groqEndpoint
        }
    }

    public init() {}

    /// Scribe accepts 1,000 keyterms, but past 100 bills every request as at least 20 s of audio.
    public static let keytermLimit = 100

    public static func addingKeyterm(_ term: String, to keyterms: [String]) throws -> [String] {
        let validated = try validateKeyterms(keyterms + [term])
        guard validated.count <= keytermLimit else {
            throw ScribeError.invalidRequest("Scriber accepts at most \(keytermLimit) keyterms.")
        }
        return validated
    }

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
            // Subscription scope is optional; the STT check below is authoritative.
            subscriptionUsage = nil
            subscriptionUsageAccessDenied = false
        }

        // Nonexistent transcript exercises the STT scope without uploading audio or spending credits.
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
        // 2xx/400/404/422 mean auth and STT scope passed for the sentinel transcript ID.
        guard !(200..<300).contains(statusCode), ![400, 404, 422].contains(statusCode) else { return nil }
        // Quota refusal still proves the key authenticated; don't latch `.invalid`.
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

    /// `permitsRetry` skips new attempts after cancellation while letting the already-billed one finish.
    public func transcribe(
        _ input: ScribeRequest,
        run: Int = 0,
        onAttempt: @escaping @Sendable (Int, TimeInterval?) async -> Void,
        permitsRetry: @escaping @Sendable () async -> Bool = { true }
    ) async throws -> ScribeResult {
        // Legacy: pre-`keytermLimit` builds allowed up to 1,000 keyterms; keep accepting them here.
        let keyterms = input.provider.acceptsKeyterms ? try Self.validateKeyterms(input.keyterms) : []
        let delays: [TimeInterval] = [3, 5]
        var lastError: Error?
        let started = ContinuousClock().now
        let deadline = Date.now.addingTimeInterval(Self.transcriptionBudget(forAudioDuration: input.audioDuration))

        for attempt in 1...3 {
            // Re-check after backoff in case cancellation arrived while waiting.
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
                guard Date.now.addingTimeInterval(delay) < deadline else { throw ScribeError.timedOut }
                await onAttempt(attempt, delay)
                guard await waitBeforeRetry(delay, permitsRetry: permitsRetry) else { break }
            }
        }
        throw lastError ?? ScribeError.serviceUnavailable(input.provider)
    }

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

    /// Groq bills post-hoc (spend limits arrive as 400), and 498 means flex-tier capacity unavailable.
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

    static func networkError(_ error: Error, provider: TranscriptionProvider) -> ScribeError {
        let unreachable = ScribeError.network("Could not reach \(provider.displayName)")
        guard let error = error as? URLError else { return unreachable }
        return switch error.code {
        // Keep aligned with the offline pre-flight message in `transcribeCurrentRecord` (`AppCoordinator.swift`).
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

    /// Short machine-readable error code (safe to log, unlike server prose).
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

    /// Platform: ElevenLabs returns 401 (not the documented 402) when quota is
    /// exhausted, so inspect the body to avoid marking a working key invalid.
    static func exhaustsCredits(statusCode: Int, data: Data) -> Bool {
        if statusCode == 402 { return true }
        guard statusCode == 401 || statusCode == 403 else { return false }
        if let marker = errorMarker(data: data)?.lowercased(), marker.contains("quota") { return true }
        guard let message = errorMessage(data: data)?.lowercased() else { return false }
        return message.contains("quota") || message.contains("credits remaining")
    }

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

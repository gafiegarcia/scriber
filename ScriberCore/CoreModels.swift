import CoreGraphics
import Foundation

public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let control = KeyModifiers(rawValue: 1 << 2)
    public static let shift = KeyModifiers(rawValue: 1 << 3)
    public static let function = KeyModifiers(rawValue: 1 << 4)

    public static let all: KeyModifiers = [.command, .option, .control, .shift, .function]

    public var displayParts: [String] {
        var parts: [String] = []
        if contains(.function) { parts.append("fn") }
        if contains(.control) { parts.append("⌃") }
        if contains(.option) { parts.append("⌥") }
        if contains(.shift) { parts.append("⇧") }
        if contains(.command) { parts.append("⌘") }
        return parts
    }
}

public enum ModifierSide: String, Codable, Hashable, Sendable {
    case left
    case right
}

/// `NSEvent.modifierFlags` and `CGEventFlags` omit side; read it from `flagsChanged` key codes.
public enum ModifierKeyCodes {
    public static let sides: [UInt16: (modifier: KeyModifiers, side: ModifierSide)] = [
        55: (.command, .left), 54: (.command, .right),
        58: (.option, .left), 61: (.option, .right),
        59: (.control, .left), 62: (.control, .right),
        56: (.shift, .left), 60: (.shift, .right),
    ]

    public static func code(for modifier: KeyModifiers, side: ModifierSide) -> UInt16? {
        sides.first { $0.value.modifier == modifier && $0.value.side == side }?.key
    }

    /// Control often lacks a right key and right Shift types capitals.
    public static let sidedModifiers: KeyModifiers = [.command, .option]

    public static func name(for keyCode: UInt16) -> String? {
        guard let entry = sides[keyCode] else { return nil }
        let side = entry.side == .right ? "Right" : "Left"
        return "\(side) \(entry.modifier.displayParts.joined())"
    }
}

public struct HeldModifierKeys: Equatable, Sendable {
    public private(set) var keys: Set<UInt16> = []

    public init() {}

    /// Alternates down/up per key code so releasing a key while its twin stays down is still seen.
    public mutating func observe(keyCode: UInt16, modifiers: KeyModifiers) {
        if let entry = ModifierKeyCodes.sides[keyCode] {
            if !modifiers.contains(entry.modifier) || keys.contains(keyCode) {
                keys.remove(keyCode)
            } else {
                keys.insert(keyCode)
            }
        }
        // Drops keys pressed before the tap was armed once their flag clears.
        keys = keys.filter { held in
            ModifierKeyCodes.sides[held].map { modifiers.contains($0.modifier) } ?? false
        }
    }

    public mutating func reset() { keys.removeAll() }
}

public struct ShortcutChord: Codable, Hashable, Sendable {
    public var modifiers: KeyModifiers
    public var keyCode: UInt16?
    public var modifierKeyCodes: Set<UInt16>

    public init(modifiers: KeyModifiers, keyCode: UInt16?, modifierKeyCodes: Set<UInt16> = []) {
        self.modifiers = modifiers
        self.keyCode = keyCode
        let sideable = keyCode == nil && modifiers.isSubset(of: ModifierKeyCodes.sidedModifiers)
        self.modifierKeyCodes = sideable ? modifierKeyCodes : []
    }

    public init(modifiers: KeyModifiers, keyCode: UInt16?, modifierSide: ModifierSide) {
        let sided = ModifierKeyCodes.code(for: modifiers, side: modifierSide).map { Set([$0]) } ?? []
        self.init(modifiers: modifiers, keyCode: keyCode, modifierKeyCodes: sided)
    }

    public static let defaultDictation = ShortcutChord(modifiers: [.function], keyCode: nil)

    public var isValid: Bool { !modifiers.isEmpty }

    public var usesFunctionKey: Bool { modifiers.contains(.function) }

    public var isSided: Bool { !modifierKeyCodes.isEmpty }

    public var isEntirelyRightHanded: Bool {
        isSided && modifierKeyCodes.allSatisfy { ModifierKeyCodes.sides[$0]?.side == .right }
    }

    public var displayName: String {
        if isSided, keyCode == nil {
            return modifierKeyCodes
                .compactMap(ModifierKeyCodes.name(for:))
                .sorted()
                .joined(separator: "+")
        }
        let modifierText = modifiers.displayParts.joined(separator: modifiers == [.function] ? "" : "+")
        guard let keyCode else { return modifierText }
        let key = KeyCodeNames.name(for: keyCode)
        return modifierText.isEmpty ? key : "\(modifierText)+\(key)"
    }
}

extension ShortcutChord {
    private enum CodingKeys: String, CodingKey {
        case modifiers, keyCode, modifierKeyCodes, modifierSide
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(modifiers, forKey: .modifiers)
        try container.encodeIfPresent(keyCode, forKey: .keyCode)
        if isSided { try container.encode(modifierKeyCodes, forKey: .modifierKeyCodes) }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let modifiers = try container.decode(KeyModifiers.self, forKey: .modifiers)
        let keyCode = try container.decodeIfPresent(UInt16.self, forKey: .keyCode)
        if let codes = try container.decodeIfPresent(Set<UInt16>.self, forKey: .modifierKeyCodes) {
            self.init(modifiers: modifiers, keyCode: keyCode, modifierKeyCodes: codes)
        } else if let side = try container.decodeIfPresent(ModifierSide.self, forKey: .modifierSide) {
            // Legacy: earlier builds stored one `modifierSide` for the whole chord.
            self.init(modifiers: modifiers, keyCode: keyCode, modifierSide: side)
        } else {
            self.init(modifiers: modifiers, keyCode: keyCode)
        }
    }
}

public enum SuggestedShortcuts {
    public static let offers = ReservedShortcuts.bindableAlone

    public static let withoutFunctionKey = ShortcutChord(modifiers: [.control, .option], keyCode: nil)
}

public struct ModifierChordCaptureState: Equatable, Sendable {
    public private(set) var peakModifiers: KeyModifiers = []
    private var peakKeyCodes: Set<UInt16> = []

    public init() {}

    public var peakChord: ShortcutChord {
        ShortcutChord(modifiers: peakModifiers, keyCode: nil, modifierKeyCodes: peakKeyCodes)
    }

    /// Keeps the first snapshot at max modifier count; stores unsided if `heldKeys.count` differs (`fn` has no side).
    public mutating func observe(_ modifiers: KeyModifiers, heldKeys: Set<UInt16> = []) {
        guard !modifiers.isEmpty else { return }
        guard modifiers.rawValue.nonzeroBitCount > peakModifiers.rawValue.nonzeroBitCount else { return }
        peakModifiers = modifiers
        peakKeyCodes = heldKeys.count == modifiers.rawValue.nonzeroBitCount ? heldKeys : []
    }

    public mutating func commitOnFirstModifierRelease(
        currentModifiers: KeyModifiers
    ) -> ShortcutChord? {
        guard !peakModifiers.isEmpty else { return nil }
        guard currentModifiers.isStrictSubset(of: peakModifiers) else { return nil }
        defer { reset() }
        return peakChord
    }

    public mutating func reset() {
        peakModifiers = []
        peakKeyCodes = []
    }
}

public enum KeyCodeNames {
    /// Positional ANSI virtual key codes (`kVK_*`), independent of remapped layouts.
    private static let names: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 25: "9", 26: "7", 28: "8", 29: "0",
        24: "=", 27: "-", 30: "]", 33: "[", 39: "'", 41: ";", 42: "\\", 43: ",", 44: "/", 47: ".",
        50: "`",
        31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M",
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Escape",
        65: "Keypad .", 67: "Keypad *", 69: "Keypad +", 71: "Keypad Clear", 75: "Keypad /",
        76: "Keypad Enter", 78: "Keypad -", 81: "Keypad =",
        82: "Keypad 0", 83: "Keypad 1", 84: "Keypad 2", 85: "Keypad 3", 86: "Keypad 4",
        87: "Keypad 5", 88: "Keypad 6", 89: "Keypad 7", 91: "Keypad 8", 92: "Keypad 9",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
        114: "Help", 115: "Home", 116: "Page Up", 117: "Forward Delete",
        118: "F4", 119: "End", 120: "F2", 121: "Page Down", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    public static func name(for keyCode: UInt16) -> String {
        names[keyCode] ?? "Key \(keyCode)"
    }

    public static func code(for name: String) -> UInt16? { codes[name] }

    private static let codes: [String: UInt16] = Dictionary(
        names.map { ($0.value, $0.key) },
        uniquingKeysWith: { first, _ in first }
    )

    /// Keys macOS always tags with `.function` even when `fn` is not held.
    static let intrinsicallyFunctionKeyed: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,  // F1–F12
        105, 106, 107, 113,                                      // F13–F16
        123, 124, 125, 126,                                      // arrows
        114, 115, 116, 121, 117, 119,                            // Help, Home, Page Up/Down, Fwd Delete, End
    ]
}

public enum RecordingMode: Equatable, Sendable {
    case held
    case locked
}

public struct AudioInputDeviceDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let isBuiltIn: Bool

    public init(id: String, name: String, isBuiltIn: Bool) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
    }
}

public enum AudioInputSelection: Codable, Equatable, Hashable, Sendable {
    case automatic
    case device(id: String, name: String)

    public static func initialSelection(from devices: [AudioInputDeviceDescriptor]) -> AudioInputSelection {
        guard let builtIn = devices.first(where: \AudioInputDeviceDescriptor.isBuiltIn) else { return .automatic }
        return .device(id: builtIn.id, name: builtIn.name)
    }
}

public enum OtherAudioMutePolicy {
    /// Delays unmute past stream close so mode-switching devices settle; Bluetooth needs ~2 s to exit call mode.
    public static func restoreDelay(afterBluetoothInput: Bool) -> TimeInterval {
        afterBluetoothInput ? 2 : 0.2
    }
}

public enum AudioSignal {
    public static let detectionThreshold: Float = -60
    public static let visibleCeiling: Float = -6

    public static func isDetected(decibels: Float) -> Bool {
        decibels.isFinite && decibels > detectionThreshold
    }

    public static func normalized(decibels: Float) -> Double {
        guard decibels.isFinite, decibels > detectionThreshold else { return 0 }
        let range = visibleCeiling - detectionThreshold
        return Double(min(1, max(0, (decibels - detectionThreshold) / range)))
    }
}

public enum InputVolumeReading: Equatable, Sendable {
    case zero
    case audible
    case unknown
}

public enum InputVolumePolicy {
    public static func reading(scalar: Float?) -> InputVolumeReading {
        guard let scalar, scalar.isFinite else { return .unknown }
        return scalar <= 0 ? .zero : .audible
    }

    /// Measured: 1% clears -60 dBFS and transcribes on ElevenLabs; `.unknown` passes through.
    public static func refusesDictation(_ reading: InputVolumeReading) -> Bool {
        reading == .zero
    }
}

public enum APIKeyValidity: String, Codable, Sendable {
    case unchecked
    case valid
    case invalid
}

public struct SubscriptionUsagePresentation: Equatable, Sendable {
    public let hasCachedUsage: Bool
    public let usageUnavailable: Bool

    public init(hasCachedUsage: Bool, usageUnavailable: Bool) {
        self.hasCachedUsage = hasCachedUsage
        self.usageUnavailable = usageUnavailable
    }

    public var cachedUsageIsStale: Bool { hasCachedUsage && usageUnavailable }
    public var showsCachedUsageRefresh: Bool { hasCachedUsage && !usageUnavailable }
    public var showsUnavailableRetry: Bool { usageUnavailable }
}

public enum AccessibilityAccessState: String, Equatable, Hashable, Sendable {
    case denied
    case partial
    case full

    public var isFull: Bool { self == .full }
    public var isPartial: Bool { self == .partial }
}

public enum ScriberPermission: String, CaseIterable, Hashable, Sendable {
    case microphone
    case accessibility

    public var displayName: String {
        switch self {
        case .microphone: "Microphone"
        case .accessibility: Self.accessibilityPaneName
        }
    }

    // Read from SecurityPrivacyExtension's Localizable.loctable (key ACCESSIBILITY):
    // macOS 26: "Accessibility", 27.0–27.2: "Device Control and Data Access",
    // 27.3+: "System & App Protection Override".
    public static var accessibilityPaneName: String {
        accessibilityPaneName(for: ProcessInfo.processInfo.operatingSystemVersion)
    }

    public static func accessibilityPaneName(for version: OperatingSystemVersion) -> String {
        if version.majorVersion > 27 || (version.majorVersion == 27 && version.minorVersion >= 3) {
            "System & App Protection Override"
        } else if version.majorVersion == 27 {
            "Device Control and Data Access"
        } else {
            "Accessibility"
        }
    }

    public static var usesProtectionOverrideFlow: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        )
    }
}

public struct PermissionReadiness: Equatable, Sendable {
    public let missingPermissions: [ScriberPermission]
    public let accessibilityPartial: Bool

    public init(
        microphoneGranted: Bool,
        accessibilityAccess: AccessibilityAccessState
    ) {
        var missing: [ScriberPermission] = []
        if !microphoneGranted { missing.append(.microphone) }
        if !accessibilityAccess.isFull { missing.append(.accessibility) }
        missingPermissions = missing
        accessibilityPartial = accessibilityAccess == .partial
    }

    public init(microphoneGranted: Bool, accessibilityGranted: Bool) {
        self.init(
            microphoneGranted: microphoneGranted,
            accessibilityAccess: accessibilityGranted ? .full : .denied
        )
    }

    public init(
        missingPermissions: [ScriberPermission],
        accessibilityPartial: Bool = false
    ) {
        self.missingPermissions = ScriberPermission.allCases.filter(missingPermissions.contains)
        self.accessibilityPartial = accessibilityPartial && self.missingPermissions.contains(.accessibility)
    }

    public var isReady: Bool { missingPermissions.isEmpty }

    public var recoveryMessage: String {
        switch missingPermissions {
        case [.microphone]:
            "Enable Microphone so Scriber can record dictation."
        case [.accessibility] where accessibilityPartial:
            "Allow \(ScriberPermission.accessibilityPaneName) for all apps so Scriber can detect global shortcuts and insert text."
        case [.accessibility]:
            "Enable \(ScriberPermission.accessibilityPaneName) so Scriber can detect global shortcuts and insert text."
        // Avoid joining with "and": macOS 27 pane names already contain "and" / "&".
        case [.microphone, .accessibility] where accessibilityPartial:
            "Enable Microphone, then allow \(ScriberPermission.accessibilityPaneName) for all apps, before using dictation shortcuts."
        case [.microphone, .accessibility]:
            "Enable Microphone, then \(ScriberPermission.accessibilityPaneName), before using dictation shortcuts."
        default:
            "Review Scriber's permissions before using dictation."
        }
    }
}

public enum CreditsReset {
    public static func warns(exhausted: Bool, resetAt: Date?, now: Date = .now) -> Bool {
        guard exhausted else { return false }
        // Keep warning when reset date is unknown (keys without User Read only learn via refusal).
        guard let resetAt else { return true }
        return now < resetAt
    }

    public static func phrase(_ resetAt: Date?, now: Date = .now) -> String? {
        guard let resetAt, resetAt > now else { return nil }
        return resetAt.formatted(.relative(presentation: .named))
    }
}

public enum CredentialReadiness: Equatable, Sendable {
    case ready
    case missingAPIKey(TranscriptionProvider)
    case invalidAPIKey(TranscriptionProvider)
    case creditsExhausted

    public init(
        provider: TranscriptionProvider,
        apiKeyConfigured: Bool,
        apiKeyValidity: APIKeyValidity,
        apiCreditsExhausted: Bool
    ) {
        if !apiKeyConfigured {
            self = .missingAPIKey(provider)
        } else if apiKeyValidity == .invalid {
            self = .invalidAPIKey(provider)
        } else if apiCreditsExhausted, provider.reportsCredits {
            self = .creditsExhausted
        } else {
            // `.unchecked` means validation could not reach the provider, so do not block.
            self = .ready
        }
    }

    public var isReady: Bool { self == .ready }

    public var title: String {
        switch self {
        case .ready: "Ready"
        case .missingAPIKey(let provider): "\(provider.displayName) API key is missing"
        case .invalidAPIKey(let provider): "\(provider.displayName) API key is invalid"
        case .creditsExhausted: "No ElevenLabs credits left"
        }
    }

    public var recoveryMessage: String { recoveryMessage(creditsResetAt: nil) }

    public func recoveryMessage(creditsResetAt: Date?, now: Date = .now) -> String {
        switch self {
        case .ready: "Scriber is ready to dictate."
        case .missingAPIKey: "Add your key in Settings to start dictating."
        case .invalidAPIKey: "Add or update the key in Settings."
        case .creditsExhausted:
            if let phrase = CreditsReset.phrase(creditsResetAt, now: now) {
                "Add credits, or wait for your credits to reset \(phrase)."
            } else {
                "Add credits, or wait for your credits to reset."
            }
        }
    }

    public var resolvesInUsageSettings: Bool { self == .creditsExhausted }
}

public enum LaunchAtLoginState: String, Sendable {
    case enabled
    case disabled
    /// Registered but switched off under Background App Activity; re-registering cannot clear it.
    case requiresApproval

    public var isOn: Bool { self == .enabled }

    public var recoveryAdvice: String? {
        self == .requiresApproval
            ? "macOS has Scriber switched off under Background App Activity. Turn it back on there to launch Scriber at login."
            : nil
    }
}

public enum CredentialRecoveryPolicy {
    public static func shouldPresent(
        previous: CredentialReadiness,
        current: CredentialReadiness,
        onboardingDismissed: Bool,
        force: Bool
    ) -> Bool {
        // Credits exhaustion never blocks or auto-presents a pill (banner and menu bar mark carry it).
        guard current != .creditsExhausted else { return false }
        return onboardingDismissed && !current.isReady && (force || current != previous)
    }
}

public enum PermissionRecoveryPolicy {
    public static func shouldPresent(
        previous: PermissionReadiness,
        current: PermissionReadiness,
        onboardingDismissed: Bool,
        force: Bool
    ) -> Bool {
        onboardingDismissed && !current.isReady && (force || current != previous)
    }
}

struct PermissionRecoveryLaunchGate: Equatable, Sendable {
    private(set) var hasRequestedPresentation = false

    mutating func consume(onboardingDismissed: Bool) -> Bool {
        guard onboardingDismissed, !hasRequestedPresentation else { return false }
        hasRequestedPresentation = true
        return true
    }
}

struct CredentialRevision: Equatable, Sendable {
    private(set) var current: UInt = 0

    @discardableResult
    mutating func advance() -> UInt {
        current &+= 1
        return current
    }

    func matches(_ candidate: UInt) -> Bool {
        candidate == current
    }
}

public enum AppPhase: Equatable, Sendable {
    case idle
    /// `elapsed` starts at first audio; `untilLimit` counts down on the stop-limit clock.
    case recording(mode: RecordingMode, elapsed: TimeInterval, untilLimit: TimeInterval, level: Float)
    case transcribing(attempt: Int, retryDelay: TimeInterval?)
    case canceledTranscript
    case noInternetConnection
    case inputDisconnected
    case dictationCopied(text: String, message: String)
    case permissionsRequired([ScriberPermission])
    case credentialsUnusable(CredentialReadiness)
    case transcriptionFailed(String)
    /// Ended before a history row existed (no Retry/See History), so the pill prints the full message.
    case dictationFailed(String)
    case noSpeechDetected
    case retryFoundNoWords
    case inputVolumeZero
    case noAudioSignal
    case transcriptCopied
    case dictationBlockedBySecureField(text: String, message: String)
    case message(String)
    case update(UpdateFlowStep)

    public var isBusy: Bool {
        switch self {
        case .recording, .transcribing: true
        default: false
        }
    }

    public var isUpdate: Bool {
        if case .update = self { return true }
        return false
    }

    /// Derive from `isBusy`, never an allowlist — omitting a resting phase deadlocks both shortcuts.
    public var acceptsRecordingStart: Bool { !isBusy }

    var permitsCancelRecording: Bool {
        guard case .recording = self else { return false }
        return true
    }

    /// Kept visible while transcribing so the status text stays aligned with the recording layout.
    func showsCancelControl(isHovering: Bool) -> Bool {
        switch self {
        case .recording(.locked, _, _, _), .transcribing: true
        case .recording(.held, _, _, _): isHovering
        default: false
        }
    }

    var showsConfirmRecordingControl: Bool {
        guard case .recording(let mode, _, _, _) = self else { return false }
        return mode == .locked
    }

    func resolvingCredentialBlock(
        provider: TranscriptionProvider,
        apiKeyConfigured: Bool,
        apiKeyValidity: APIKeyValidity,
        apiCreditsExhausted: Bool
    ) -> AppPhase {
        guard case .credentialsUnusable = self else { return self }
        let readiness = CredentialReadiness(
            provider: provider,
            apiKeyConfigured: apiKeyConfigured,
            apiKeyValidity: apiKeyValidity,
            apiCreditsExhausted: apiCreditsExhausted
        )
        return readiness.isReady ? .idle : .credentialsUnusable(readiness)
    }
}

enum HandsFreePillDisposition: Equatable, Sendable {
    case cancelRecording
    case cancelTranscription
    case finishRecording
}

enum HandsFreePillAction: Equatable, Sendable {
    case cancel
    case confirm

    func disposition(for phase: AppPhase) -> HandsFreePillDisposition? {
        switch self {
        case .cancel:
            if phase.permitsCancelRecording {
                .cancelRecording
            } else if case .transcribing = phase {
                .cancelTranscription
            } else {
                nil
            }
        case .confirm: phase.showsConfirmRecordingControl ? .finishRecording : nil
        }
    }
}

public enum ShortcutAction: Equatable, Sendable {
    case pressed
    case releasedAfterHold
    case releasedAsTap
    case cancel

    public func stopsRecording(mode: RecordingMode) -> Bool {
        switch (self, mode) {
        case (.releasedAfterHold, .held), (.pressed, .locked): true
        default: false
        }
    }
}

public enum DictationShortcutTiming {
    public static let tapThreshold: TimeInterval = 0.25
}

public enum PillDismissalAction: Equatable, Sendable {
    case passThrough
    case cancelRecording
    case cancelTranscription
    case dismiss
}

/// Outcome of a canceled transcription whose already-billed request kept running.
public enum CanceledTranscriptionOutcome: Equatable, Sendable {
    case stillRunning
    case transcript(String)
    case noWords
    case failed(String)
}

public enum CanceledTranscriptionRecovery: Equatable, Sendable {
    case waitForTranscript
    case deliver(String)
    case reportNoWords
    case transcribeAgain
}

public extension CanceledTranscriptionOutcome {
    /// Log-safe label that omits the transcript text.
    var label: String {
        switch self {
        case .stillRunning: "stillRunning"
        case .transcript: "transcript"
        case .noWords: "noWords"
        case .failed: "failed"
        }
    }

    /// `stillRunning` waits rather than double-billing with a second request.
    var recovery: CanceledTranscriptionRecovery {
        switch self {
        case .stillRunning: .waitForTranscript
        case .transcript(let text): .deliver(text)
        case .noWords: .reportNoWords
        case .failed: .transcribeAgain
        }
    }
}

public enum RecordingLimit {
    public static let maximumDuration: TimeInterval = 20 * 60
    public static let countdownDuration: TimeInterval = 60

    public static func timer(elapsed: TimeInterval, untilLimit: TimeInterval) -> RecordingTimer {
        guard untilLimit < countdownDuration else {
            return RecordingTimer(seconds: Int(max(elapsed, 0)), isCountdown: false)
        }
        return RecordingTimer(seconds: Int(max(untilLimit, 0)), isCountdown: true)
    }
}

public struct RecordingTimer: Equatable, Sendable {
    public let seconds: Int
    public let isCountdown: Bool

    public init(seconds: Int, isCountdown: Bool) {
        self.seconds = seconds
        self.isCountdown = isCountdown
    }
}

public enum RecordingCancellationPolicy {
    public static let recoveryThreshold: TimeInterval = 1
    public static let misclickThreshold: TimeInterval = 0.25

    public static func isMisclick(elapsed: TimeInterval) -> Bool {
        elapsed < misclickThreshold
    }

    public static func retainsAudio(elapsed: TimeInterval, detectedSignal: Bool) -> Bool {
        elapsed >= recoveryThreshold && detectedSignal
    }

    public static func cancelsForNonModifierKey(mode: RecordingMode, elapsed: TimeInterval) -> Bool {
        mode == .held && elapsed < recoveryThreshold
    }

    public static func reportsMissingAudio(elapsed: TimeInterval, detectedSignal: Bool) -> Bool {
        !detectedSignal && elapsed >= recoveryThreshold
    }

    public static let speechReportThreshold: TimeInterval = 3

    /// Low peak without words looks like silence; duration separates misconfigured mics from brief aborts.
    public static func reportsMissingSpeech(elapsed: TimeInterval) -> Bool {
        elapsed >= speechReportThreshold
    }
}

public enum RetainedAudioRetention: String, CaseIterable, Codable, Sendable {
    case sevenDays
    case thirtyDays
    case never

    public static let standard: RetainedAudioRetention = .sevenDays

    public var period: TimeInterval? {
        switch self {
        case .sevenDays: 7 * 24 * 60 * 60
        case .thirtyDays: 30 * 24 * 60 * 60
        case .never: nil
        }
    }

    public var label: String {
        switch self {
        case .sevenDays: "After 7 days"
        case .thirtyDays: "After 30 days"
        case .never: "Never"
        }
    }

    /// Legacy: the old "delete after 30 days" toggle had no period choice, so enabled maps to `.standard`.
    public static func migrating(fromDeletesExpiredRetainedAudio wasEnabled: Bool) -> RetainedAudioRetention {
        wasEnabled ? standard : .never
    }
}

public enum RetainedAudioRetentionPolicy {
    public static func hasExpired(
        createdAt: Date,
        retention: RetainedAudioRetention,
        now: Date = .now
    ) -> Bool {
        guard let period = retention.period else { return false }
        return now.timeIntervalSince(createdAt) >= period
    }

    public enum Disposition: Equatable, Sendable {
        case keep
        case discardEntry
        case deleteAudioAndDiscardEntry
    }

    /// `retainedAudioExistsOnDisk` is `nil` when the directory could not be read (avoids wiping history as missing).
    public static func disposition(
        createdAt: Date,
        retention: RetainedAudioRetention,
        retainedAudioPath: String?,
        retainedAudioExistsOnDisk: Bool?,
        now: Date = .now
    ) -> Disposition {
        guard retention != .never else { return .keep }
        let expired = hasExpired(createdAt: createdAt, retention: retention, now: now)
        guard retainedAudioPath != nil else {
            return expired ? .discardEntry : .keep
        }
        if expired { return .deleteAudioAndDiscardEntry }
        return retainedAudioExistsOnDisk == false ? .discardEntry : .keep
    }
}

public enum OrphanedAudioImportPolicy {
    /// Retained files are keyed by dictation ID; importing a known ID would overwrite its transcript.
    public static func shouldImport(
        recordingID: UUID,
        relativePath: String,
        knownRecordIDs: Set<UUID>,
        referencedAudioPaths: Set<String>
    ) -> Bool {
        !referencedAudioPaths.contains(relativePath) && !knownRecordIDs.contains(recordingID)
    }
}

public enum PillScreen {
    public static func index(holding pointer: CGPoint, in frames: [CGRect]) -> Int? {
        // Measured: macOS 27 `NSMouseInRect` (unflipped) owns top/left edges, not bottom/right;
        // `CGRect.contains` owns bottom instead and disagrees on screen seams.
        frames.firstIndex { frame in
            pointer.x >= frame.minX && pointer.x < frame.maxX
                && pointer.y > frame.minY && pointer.y <= frame.maxY
        }
    }
}

public enum PillShapeStyle: Equatable, Sendable {
    case capsule
    case roundedRectangle
}

public extension AppPhase {
    var logLabel: String {
        switch self {
        case .idle: "idle"
        case .recording: "recording"
        case .transcribing: "transcribing"
        case .canceledTranscript: "canceled"
        case .inputDisconnected: "inputDisconnected"
        case .noInternetConnection: "noInternet"
        case .dictationCopied: "dictationCopied"
        case .transcriptCopied: "transcriptCopied"
        case .dictationBlockedBySecureField: "secureField"
        case .permissionsRequired: "permissions"
        case .credentialsUnusable: "credentials"
        case .transcriptionFailed: "failed"
        case .dictationFailed: "dictationFailed"
        case .noSpeechDetected: "noWords"
        case .retryFoundNoWords: "retryNoWords"
        case .noAudioSignal: "noSignal"
        case .inputVolumeZero: "inputVolumeZero"
        case .message: "message"
        case .update: "update"
        }
    }

    var pillShapeStyle: PillShapeStyle {
        if case .dictationCopied = self { return .roundedRectangle }
        if case .dictationBlockedBySecureField = self { return .roundedRectangle }
        if case .canceledTranscript = self { return .roundedRectangle }
        if case .noInternetConnection = self { return .roundedRectangle }
        if case .inputDisconnected = self { return .roundedRectangle }
        if case .dictationFailed = self { return .roundedRectangle }
        // Credits exhaustion carries body copy explaining the recording was kept, so it uses the taller shape.
        if case .credentialsUnusable(.creditsExhausted) = self { return .roundedRectangle }
        return .capsule
    }

    func pillCornerRadius(height: Double) -> Double {
        switch pillShapeStyle {
        case .capsule: height / 2
        case .roundedRectangle: 24
        }
    }

    func pillDismissalAction(isPresented: Bool) -> PillDismissalAction {
        guard isPresented else { return .passThrough }
        return switch self {
        case .idle: .passThrough
        case .recording: .cancelRecording
        case .transcribing: .cancelTranscription
        case .canceledTranscript, .noInternetConnection, .inputDisconnected, .dictationCopied, .permissionsRequired,
             .credentialsUnusable, .transcriptionFailed, .dictationFailed, .noSpeechDetected, .retryFoundNoWords,
             .noAudioSignal, .inputVolumeZero, .transcriptCopied, .dictationBlockedBySecureField,
             .message: .dismiss
        case .update: .dismiss
        }
    }

    /// Matches `ToastTone` across surfaces; `.inputDisconnected` warns because audio stopped mid-sentence, unlike `.noInternetConnection`.
    var pillTone: ToastTone {
        switch self {
        case .dictationCopied: .success
        case .transcriptCopied: .success
        case .permissionsRequired, .credentialsUnusable,
             .transcriptionFailed, .dictationFailed, .noSpeechDetected, .retryFoundNoWords, .noAudioSignal,
             .inputVolumeZero, .inputDisconnected, .dictationBlockedBySecureField: .warning
        case .idle, .recording, .transcribing, .canceledTranscript, .noInternetConnection, .message: .neutral
        case .update(.available), .update(.ready): .success
        case .update(.checkFailed), .update(.downloadFailed): .warning
        case .update: .neutral
        }
    }

}

public enum TranscriptContent {
    public static func normalized(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return nil }
        return trimmed
    }
}

public enum TextInputTargetPolicy {
    private static let recognizedRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
    ]

    public static func accepts(
        role: String?,
        subrole: String?,
        selectedTextSettable: Bool,
        exposesCharacterCount: Bool,
        explicitlyEditable: Bool = false,
        enabled: Bool?
    ) -> Bool {
        guard role != "AXSecureTextField",
              subrole != "AXSecureTextField",
              enabled != false else { return false }
        return selectedTextSettable
            || exposesCharacterCount
            || explicitlyEditable
            || role.map(recognizedRoles.contains) == true
    }

}

public enum KeyboardFocusRedirectPolicy {
    /// Follows focus into accessory (`LSUIElement`) panels like Raycast without ever targeting Scriber itself.
    public static func redirects(
        focusOwnerPID: Int32,
        frontmostPID: Int32,
        scriberPID: Int32,
        focusExposesTextInput: Bool
    ) -> Bool {
        focusOwnerPID != frontmostPID
            && focusOwnerPID != scriberPID
            && focusExposesTextInput
    }
}

public enum PasteConfirmationPolicy {
    /// Transcripts are lazily promised, so only a pasteboard data request proves insertion;
    /// post-paste AX diffs and pre-paste focus both produced false positives.
    public static func confirmsInsertion(pasteboardDataRequested: Bool) -> Bool {
        pasteboardDataRequested
    }
}

public struct ShortcutMatcher: Sendable {
    public var dictation: ShortcutChord

    public init(dictation: ShortcutChord) {
        self.dictation = dictation
    }

    public func matches(
        modifiers: KeyModifiers,
        keyCode: UInt16?,
        heldKeys: Set<UInt16> = []
    ) -> Bool {
        guard dictation.modifiers == modifiers, dictation.keyCode == keyCode else { return false }
        guard dictation.isSided else { return true }
        return heldKeys == dictation.modifierKeyCodes
    }

    public func stillHeld(modifiers: KeyModifiers, heldKeys: Set<UInt16>) -> Bool {
        guard dictation.isSided else { return dictation.modifiers.isSubset(of: modifiers) }
        return dictation.modifierKeyCodes.isSubset(of: heldKeys)
    }
}

public enum ShortcutMonitorMode: Equatable, Sendable {
    case idle
    case held
    case locked
    case busy
}

public struct ShortcutTapInput: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case keyDown
        case keyUp
        case flagsChanged
    }

    public let kind: Kind
    public let keyCode: UInt16
    public let modifiers: KeyModifiers
    public let isRepeat: Bool
    public let timestamp: TimeInterval

    public init(
        kind: Kind,
        keyCode: UInt16,
        modifiers: KeyModifiers,
        isRepeat: Bool = false,
        timestamp: TimeInterval = 0
    ) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.isRepeat = isRepeat
        self.timestamp = timestamp
    }
}

public enum ShortcutTapEffect: Equatable, Sendable {
    case action(ShortcutAction)
    case nonModifierKeyDown
}

public struct ShortcutTapOutcome: Equatable, Sendable {
    public let suppressesEvent: Bool
    public let effects: [ShortcutTapEffect]

    public init(suppressesEvent: Bool, effects: [ShortcutTapEffect] = []) {
        self.suppressesEvent = suppressesEvent
        self.effects = effects
    }

    public static let passedThrough = ShortcutTapOutcome(suppressesEvent: false)
    public static let suppressed = ShortcutTapOutcome(suppressesEvent: true)
}

public enum ShortcutMatchingSuspension: Hashable, Sendable {
    case settingsRecorder
    case setupBeforeDictationStep
    /// Lock screen secure input hides non-modifier keys, so a modifier-only chord could start an uncancellable dictation.
    case screenLocked
}

/// Runs pure logic outside the head-inserted HID tap callback, where bugs wedge input.
public struct ShortcutTapMachine: Sendable {
    public private(set) var mode: ShortcutMonitorMode = .idle
    public private(set) var holdLatched = false

    private var matcher: ShortcutMatcher
    private var suspensions: Set<ShortcutMatchingSuspension> = []
    private var pressedAt: TimeInterval?
    private var heldKeys = HeldModifierKeys()
    private var suppressedKeyCodes = Set<UInt16>()
    private var escapeConsumed = false

    public init(dictation: ShortcutChord) {
        matcher = ShortcutMatcher(dictation: dictation)
    }

    public mutating func reconfigure(dictation: ShortcutChord) {
        matcher = ShortcutMatcher(dictation: dictation)
        reset()
    }

    /// Does not clear `holdLatched`: a stale `.idle` from a finished dictation can arrive mid-press and orphan the release.
    public mutating func setMode(_ mode: ShortcutMonitorMode) {
        self.mode = mode
    }

    public var isMatchingSuspended: Bool { !suspensions.isEmpty }

    /// Tracks reasons independently so overlapping surfaces don't re-enable matching early; resets only on transitions.
    public mutating func setMatchingSuspended(_ suspended: Bool, for reason: ShortcutMatchingSuspension) {
        let wasSuspended = isMatchingSuspended
        if suspended {
            suspensions.insert(reason)
        } else {
            suspensions.remove(reason)
        }
        guard wasSuspended != isMatchingSuspended else { return }
        reset()
    }

    public mutating func reset() {
        resetLatches()
        suppressedKeyCodes.removeAll()
        heldKeys.reset()
        escapeConsumed = false
    }

    /// Clears hold latch while keeping `suppressedKeyCodes` so the pending key-up is still swallowed.
    private mutating func resetLatches() {
        holdLatched = false
        pressedAt = nil
    }

    private func release(at timestamp: TimeInterval) -> ShortcutAction {
        guard let pressedAt, timestamp - pressedAt >= DictationShortcutTiming.tapThreshold else {
            return .releasedAsTap
        }
        return .releasedAfterHold
    }

    public mutating func handle(
        _ input: ShortcutTapInput,
        pillConsumesEscape: @autoclosure () -> Bool
    ) -> ShortcutTapOutcome {
        guard !isMatchingSuspended else { return .passedThrough }

        if input.kind == .keyDown, input.keyCode == Self.escapeKeyCode {
            // Known and unfixed: consumes Escape key-down while letting key-up pass through (no observed impact).
            if input.isRepeat { return ShortcutTapOutcome(suppressesEvent: escapeConsumed) }
            escapeConsumed = pillConsumesEscape()
            return ShortcutTapOutcome(
                suppressesEvent: escapeConsumed,
                effects: escapeConsumed ? [.action(.cancel)] : []
            )
        }

        switch input.kind {
        case .keyUp: return handleKeyUp(input)
        case .keyDown: return handleKeyDown(input)
        case .flagsChanged: return handleFlagsChanged(input)
        }
    }

    private static let escapeKeyCode: UInt16 = 53

    private mutating func handleKeyUp(_ input: ShortcutTapInput) -> ShortcutTapOutcome {
        let wasSuppressed = suppressedKeyCodes.remove(input.keyCode) != nil
        if matcher.dictation.keyCode == input.keyCode, holdLatched {
            let action = release(at: input.timestamp)
            resetLatches()
            return ShortcutTapOutcome(suppressesEvent: true, effects: [.action(action)])
        }
        return ShortcutTapOutcome(suppressesEvent: wasSuppressed)
    }

    private mutating func handleKeyDown(_ input: ShortcutTapInput) -> ShortcutTapOutcome {
        if matcher.dictation.keyCode != nil,
           matcher.matches(modifiers: input.modifiers, keyCode: input.keyCode) {
            // Return early so key auto-repeat never triggers `nonModifierKeyDown` cancellation or leaks text.
            suppressedKeyCodes.insert(input.keyCode)
            guard !input.isRepeat, !holdLatched else { return .suppressed }
            holdLatched = true
            pressedAt = input.timestamp
            return ShortcutTapOutcome(suppressesEvent: true, effects: [.action(.pressed)])
        }

        if mode == .held {
            return ShortcutTapOutcome(suppressesEvent: false, effects: [.nonModifierKeyDown])
        }
        return .passedThrough
    }

    private mutating func handleFlagsChanged(_ input: ShortcutTapInput) -> ShortcutTapOutcome {
        heldKeys.observe(keyCode: input.keyCode, modifiers: input.modifiers)

        if !holdLatched, matcher.dictation.keyCode == nil,
           matcher.matches(modifiers: input.modifiers, keyCode: nil, heldKeys: heldKeys.keys) {
            holdLatched = true
            pressedAt = input.timestamp
            return ShortcutTapOutcome(suppressesEvent: false, effects: [.action(.pressed)])
        }

        // Latch-driven (not mode-driven) so releases landing before mode updates aren't dropped; also handles twin key-up.
        let released = !matcher.stillHeld(modifiers: input.modifiers, heldKeys: heldKeys.keys)
        if holdLatched, released {
            let action = release(at: input.timestamp)
            resetLatches()
            return ShortcutTapOutcome(suppressesEvent: false, effects: [.action(action)])
        }

        // Never swallow `flagsChanged`: leaving apps with stale modifier state breaks ordinary Space input.
        return .passedThrough
    }
}

/// Chords refused because the HID tap swallows matches system-wide.
public enum ReservedShortcuts {
    public static let bindableAlone: [ShortcutChord] = [
        .defaultDictation,
        ShortcutChord(modifiers: [.command], keyCode: nil, modifierSide: .right),
        ShortcutChord(modifiers: [.option], keyCode: nil, modifierSide: .right),
    ]

    private static func isBindableAlone(_ chord: ShortcutChord) -> Bool {
        bindableAlone.contains(chord)
    }

    public static func refusal(for chord: ShortcutChord) -> String? {
        if chord.keyCode == nil,
           chord.modifiers.rawValue.nonzeroBitCount == 1,
           !isBindableAlone(chord) {
            let rightTwin = ShortcutChord(modifiers: chord.modifiers, keyCode: nil, modifierSide: .right)
            if isBindableAlone(rightTwin) {
                return "\(chord.displayName) on its own starts most shortcuts on the Mac. Press the one on the right instead, or add a key."
            }
            return "\(chord.displayName) on its own is held as part of other shortcuts. Add a key, or another modifier."
        }
        if chord.keyCode != nil, chord.modifiers == [.command] {
            return "⌘ with a single key belongs to whatever app you are typing in. Add another modifier."
        }
        if chord.keyCode == nil,
           chord.modifiers.contains(.command),
           chord.modifiers.rawValue.nonzeroBitCount > 1,
           !chord.isEntirelyRightHanded {
            if chord.modifiers.isSubset(of: ModifierKeyCodes.sidedModifiers) {
                return "\(chord.displayName) starts most shortcuts on the Mac. Hold both on the right instead."
            }
            return "\(chord.displayName) starts most shortcuts on the Mac. Add a key, or use ⌘ and ⌥ on the right."
        }
        if systemChords.contains(normalized(chord)) {
            return "macOS reserves \(chord.displayName). Choose another shortcut."
        }
        return nil
    }

    public static func reserves(_ chord: ShortcutChord) -> Bool { refusal(for: chord) != nil }

    /// Strips macOS's implicit `.function` flag only on arrow/function/nav keys.
    private static func normalized(_ chord: ShortcutChord) -> ShortcutChord {
        guard let keyCode = chord.keyCode,
              KeyCodeNames.intrinsicallyFunctionKeyed.contains(keyCode) else { return chord }
        return ShortcutChord(modifiers: chord.modifiers.subtracting(.function), keyCode: keyCode)
    }

    private static func chord(_ modifiers: KeyModifiers, _ key: String) -> ShortcutChord {
        guard let keyCode = KeyCodeNames.code(for: key) else {
            preconditionFailure("No key code named \(key)")
        }
        return ShortcutChord(modifiers: modifiers, keyCode: keyCode)
    }

    /// Only OS-shipped shortcuts are listed (app-registered chords aren't visible); ⌘⇧D is intentionally free.
    private static let systemChords: Set<ShortcutChord> = [
        // Screenshots and screen recording
        chord([.command, .shift], "3"),
        chord([.command, .shift], "4"),
        chord([.command, .shift], "5"),
        chord([.command, .shift], "6"),
        chord([.control, .command, .shift], "3"),
        chord([.control, .command, .shift], "4"),

        // Spotlight, input sources, character viewer
        chord([.option, .command], "Space"),
        chord([.control, .command], "Space"),
        chord([.control], "Space"),
        chord([.control, .option], "Space"),

        // Mission Control
        chord([.control], "↑"),
        chord([.control], "↓"),
        chord([.control], "←"),
        chord([.control], "→"),

        // Switching spaces
        chord([.control], "1"),
        chord([.control], "2"),
        chord([.control], "3"),
        chord([.control], "4"),
        chord([.control], "5"),
        chord([.control], "6"),
        chord([.control], "7"),
        chord([.control], "8"),
        chord([.control], "9"),

        // The Dock
        chord([.option, .command], "D"),

        // Locking, logging out, force quitting
        chord([.control, .command], "Q"),
        chord([.command, .shift], "Q"),
        chord([.option, .command, .shift], "Q"),
        chord([.option, .command], "Escape"),

        // Windows
        chord([.command, .shift], "W"),
        chord([.control, .command], "F"),

        // Accessibility and zoom
        chord([.command], "F5"),
        chord([.option, .command], "F5"),
        chord([.option, .command], "8"),
        chord([.option, .command], "="),
        chord([.option, .command], "-"),
        chord([.control, .option, .command], "8"),

        // Keyboard navigation, and display mirroring
        chord([.control], "F1"),
        chord([.control], "F2"),
        chord([.control], "F3"),
        chord([.control], "F4"),
        chord([.control], "F5"),
        chord([.control], "F6"),
        chord([.control], "F7"),
        chord([.control], "F8"),
        chord([.command], "F1"),

        // Help
        chord([.command, .shift], "/"),

        // Text editing (AppKit field editor)
        chord([.control], "A"),
        chord([.control], "B"),
        chord([.control], "D"),
        chord([.control], "E"),
        chord([.control], "F"),
        chord([.control], "H"),
        chord([.control], "K"),
        chord([.control], "N"),
        chord([.control], "O"),
        chord([.control], "P"),
        chord([.control], "T"),
        chord([.control], "V"),
        chord([.control], "Y"),
    ]
}

public enum ShortcutPreferences {
    /// Replaces stored chords that violate current reservation rules with the default.
    public static func resolve(dictation: ShortcutChord) -> ShortcutChord {
        usable(dictation) ? dictation : .defaultDictation
    }

    public static func resolve(custom: ShortcutChord?) -> ShortcutChord? {
        custom.flatMap { usable($0) ? $0 : nil }
    }

    private static func usable(_ chord: ShortcutChord) -> Bool {
        chord.isValid && !ReservedShortcuts.reserves(chord)
    }
}

public extension ContinuousClock.Instant {
    var elapsedMilliseconds: Int {
        let elapsed = ContinuousClock().now - self
        return Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}

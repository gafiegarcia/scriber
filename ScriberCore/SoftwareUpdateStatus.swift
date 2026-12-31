import Foundation

public enum UpdateOffer: Equatable, Sendable {
    case none
    case available(version: String)
    case downloading(version: String)
    case ready(version: String)

    public var version: String? {
        switch self {
        case .none: nil
        case .available(let version), .downloading(let version), .ready(let version): version
        }
    }
}

public struct StagedUpdate: Codable, Equatable, Sendable {
    public let version: String
    /// `CFBundleVersion`, matching what Sparkle compares.
    public let build: String

    public init(version: String, build: String) {
        self.version = version
        self.build = build
    }

    public func isPending(runningBuild: String) -> Bool {
        BuildNumber.isNewer(build, than: runningBuild)
    }
}

public struct UpdateRelaunch: Codable, Equatable, Sendable {
    public enum Window: String, Codable, Sendable, CaseIterable {
        case main
        case settings
    }

    public let build: String
    public let windows: [Window]

    public init(build: String, windows: [Window]) {
        self.build = build
        self.windows = Window.allCases.filter(windows.contains)
    }

    public func applies(toRunningBuild runningBuild: String) -> Bool {
        !BuildNumber.isNewer(build, than: runningBuild) && !BuildNumber.isNewer(runningBuild, than: build)
    }
}

public struct RecentUpdate: Codable, Equatable, Sendable {
    public let version: String
    public let date: Date

    public init(version: String, date: Date) {
        self.version = version
        self.date = date
    }

    public func dayPhrase(now: Date, calendar: Calendar = .current) -> String? {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
              calendar.isDate(date, inSameDayAs: yesterday) else { return nil }
        return "yesterday"
    }
}

public enum BuildNumber {
    public static func isNewer(_ candidate: String, than reference: String) -> Bool {
        guard let left = components(candidate), let right = components(reference) else { return false }
        for index in 0..<max(left.count, right.count) {
            let lhs = index < left.count ? left[index] : 0
            let rhs = index < right.count ? right[index] : 0
            if lhs != rhs { return lhs > rhs }
        }
        return false
    }

    private static func components(_ text: String) -> [Int]? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var values: [Int] = []
        for part in parts {
            guard let value = Int(part), value >= 0 else { return nil }
            values.append(value)
        }
        return values
    }
}

public enum UpdateLinks {
    public static func releasePage(version: String) -> URL {
        URL(string: "https://github.com/gafiegarcia/scriber/releases/tag/v\(version)")
            ?? URL(string: "https://github.com/gafiegarcia/scriber/releases")!
    }
}

public enum AutomaticUpdatePreference {
    public static func resolve(stored: Bool?, legacyAutomaticChecks: Bool?) -> Bool {
        stored ?? legacyAutomaticChecks ?? true
    }
}

public enum UpdateFlowStep: Equatable, Sendable {
    case checking
    case upToDate
    case checkFailed
    case available(version: String)
    case downloading(version: String)
    case downloadFailed(version: String)
    case ready(version: String)

    public var isWorking: Bool {
        switch self {
        case .checking, .downloading: true
        default: false
        }
    }

    public var version: String? {
        switch self {
        case .checking, .upToDate, .checkFailed: nil
        case .available(let version), .downloading(let version), .downloadFailed(let version),
             .ready(let version): version
        }
    }
}

public enum MenuUpdateRows: Equatable, Sendable {
    case none
    case updated(version: String)
    case available(version: String)
    case downloading(version: String)
    case ready(version: String)

    /// Hides silent background downloads when `automaticallyUpdate` is on.
    public static func resolve(
        offer: UpdateOffer,
        automaticallyUpdate: Bool,
        flowIsDownloading: Bool,
        recentUpdate: RecentUpdate?,
        acknowledgedVersion: String?,
        now: Date,
        calendar: Calendar = .current
    ) -> Self {
        switch offer {
        case .ready(let version): return .ready(version: version)
        case .available(let version): return .available(version: version)
        case .downloading(let version) where flowIsDownloading || !automaticallyUpdate:
            return .downloading(version: version)
        case .downloading, .none: break
        }
        guard let recentUpdate,
              recentUpdate.version != acknowledgedVersion,
              recentUpdate.dayPhrase(now: now, calendar: calendar) != nil else { return .none }
        return .updated(version: recentUpdate.version)
    }
}

public enum UpdateStatusLine: Equatable, Sendable {
    case ready(version: String)
    case available(version: String)
    case downloading(version: String)
    case updated(version: String, day: String)
    case failed(String)
    case current(lastChecked: Date)
    case neverChecked

    public static func resolve(
        offer: UpdateOffer,
        checkError: String?,
        recentUpdate: RecentUpdate?,
        lastCheck: Date?,
        now: Date,
        calendar: Calendar = .current
    ) -> Self {
        switch offer {
        case .ready(let version): return .ready(version: version)
        case .available(let version): return .available(version: version)
        case .downloading(let version): return .downloading(version: version)
        case .none: break
        }
        if let checkError { return .failed(checkError) }
        if let recentUpdate, let day = recentUpdate.dayPhrase(now: now, calendar: calendar) {
            return .updated(version: recentUpdate.version, day: day)
        }
        if let lastCheck { return .current(lastChecked: lastCheck) }
        return .neverChecked
    }

    public var whatsNewVersion: String? {
        switch self {
        case .available(let version), .updated(let version, _): version
        default: nil
        }
    }
}

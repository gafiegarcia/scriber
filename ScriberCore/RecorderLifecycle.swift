import Foundation

/// Tracks active recording ID so new recordings supersede in-flight ones and late callbacks are ignored.
public struct RecorderLifecycle: Equatable, Sendable {
    public enum Start: Equatable, Sendable {
        case start
        case supersedeThenStart(abandoning: UUID)
    }

    public enum Stop: Equatable, Sendable {
        case stop(UUID)
        case nothingToStop
    }

    public enum Finish: Equatable, Sendable {
        case deliver(UUID)
        case discard(UUID)
        case alreadyResolved
    }

    private var current: UUID?
    private var discarding = false
    private var stopRequested = false

    public init() {}

    public var activeRecording: UUID? { current }

    public mutating func start(_ id: UUID) -> Start {
        let superseded = current
        current = id
        discarding = false
        stopRequested = false
        if let superseded { return .supersedeThenStart(abandoning: superseded) }
        return .start
    }

    public mutating func stop() -> Stop {
        guard let current, !stopRequested else { return .nothingToStop }
        stopRequested = true
        return .stop(current)
    }

    public mutating func cancel() -> Stop {
        guard let current else { return .nothingToStop }
        discarding = true
        guard !stopRequested else { return .nothingToStop }
        stopRequested = true
        return .stop(current)
    }

    public mutating func finished(_ id: UUID) -> Finish {
        guard current == id else { return .alreadyResolved }
        let discard = discarding
        resolve()
        return discard ? .discard(id) : .deliver(id)
    }

    public mutating func timedOut(_ id: UUID) -> Finish {
        guard current == id else { return .alreadyResolved }
        resolve()
        return .discard(id)
    }

    private mutating func resolve() {
        current = nil
        discarding = false
        stopRequested = false
    }
}

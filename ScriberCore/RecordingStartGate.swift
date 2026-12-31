import Foundation

/// Buffers early stop, cancel, and promote gestures while the capture session opens asynchronously.
public struct RecordingStartGate: Equatable, Sendable {
    public enum Resolution: Equatable, Sendable {
        case stop
        case cancel
    }

    public enum State: Equatable, Sendable {
        case idle
        case starting(mode: RecordingMode, resolution: Resolution?)
        case running(mode: RecordingMode)
    }

    public enum Event: Equatable, Sendable {
        case startRequested(mode: RecordingMode)
        case sessionOpened
        case startFailed
        case shortcut(ShortcutAction)
        case stopRequested
        case cancelRequested
        case endedByDevice
    }

    public enum Decision: Equatable, Sendable {
        case ignore
        case beginStart(mode: RecordingMode)
        case beginMetering(mode: RecordingMode)
        case promote(mode: RecordingMode)
        case stop
        case cancel
        case abandonOpenedSession
        case cancelPendingStart
        case startDidNotOpen
    }

    private var state: State = .idle

    public init() {}

    public var isIdle: Bool { state == .idle }

    public var isStarting: Bool {
        if case .starting = state { return true }
        return false
    }

    /// Treats opening starts as elapsed 0 so accidental held chords like `fn`+Delete cancel immediately.
    public func cancelsForTyping(elapsed: TimeInterval) -> Bool {
        switch state {
        case .idle:
            false
        case .starting(let mode, _):
            RecordingCancellationPolicy.cancelsForNonModifierKey(mode: mode, elapsed: 0)
        case .running(let mode):
            RecordingCancellationPolicy.cancelsForNonModifierKey(mode: mode, elapsed: elapsed)
        }
    }

    /// Cancel outranks stop so ending order does not matter (matching `RecorderLifecycle`).
    private static func combine(_ existing: Resolution?, _ incoming: Resolution) -> Resolution {
        existing == .cancel || incoming == .cancel ? .cancel : .stop
    }

    public mutating func apply(_ event: Event) -> Decision {
        switch (state, event) {
        case (.idle, .startRequested(let mode)):
            state = .starting(mode: mode, resolution: nil)
            return .beginStart(mode: mode)
        case (.starting, .startRequested), (.running, .startRequested):
            return .ignore

        case (.starting(let mode, nil), .sessionOpened):
            state = .running(mode: mode)
            return .beginMetering(mode: mode)
        case (.starting(_, .some), .sessionOpened):
            state = .idle
            return .abandonOpenedSession
        case (.idle, .sessionOpened), (.running, .sessionOpened):
            return .ignore

        // Report start failure even if a stop or cancel arrived while waiting.
        case (.starting, .startFailed):
            state = .idle
            return .startDidNotOpen
        case (.idle, .startFailed), (.running, .startFailed):
            return .ignore

        case (.idle, .shortcut(.pressed)):
            state = .starting(mode: .held, resolution: nil)
            return .beginStart(mode: .held)
        case (.starting(let mode, let resolution), .shortcut(.pressed)):
            guard ShortcutAction.pressed.stopsRecording(mode: mode) else { return .ignore }
            state = .starting(mode: mode, resolution: Self.combine(resolution, .stop))
            return .ignore
        case (.running(let mode), .shortcut(.pressed)):
            guard ShortcutAction.pressed.stopsRecording(mode: mode) else { return .ignore }
            state = .idle
            return .stop

        case (.starting(.held, let resolution), .shortcut(.releasedAsTap)):
            state = .starting(mode: .locked, resolution: resolution)
            return .ignore
        case (.running(.held), .shortcut(.releasedAsTap)):
            state = .running(mode: .locked)
            return .promote(mode: .locked)
        case (.idle, .shortcut(.releasedAsTap)),
             (.starting(.locked, _), .shortcut(.releasedAsTap)),
             (.running(.locked), .shortcut(.releasedAsTap)):
            return .ignore

        case (.starting(let mode, let resolution), .shortcut(.releasedAfterHold)):
            guard ShortcutAction.releasedAfterHold.stopsRecording(mode: mode) else { return .ignore }
            state = .starting(mode: mode, resolution: Self.combine(resolution, .stop))
            return .ignore
        case (.running(let mode), .shortcut(.releasedAfterHold)):
            guard ShortcutAction.releasedAfterHold.stopsRecording(mode: mode) else { return .ignore }
            state = .idle
            return .stop
        case (.idle, .shortcut(.releasedAfterHold)):
            return .ignore

        case (_, .shortcut(.cancel)):
            return .ignore

        case (.starting(let mode, let resolution), .stopRequested):
            state = .starting(mode: mode, resolution: Self.combine(resolution, .stop))
            return .ignore
        case (.running, .stopRequested):
            state = .idle
            return .stop
        case (.idle, .stopRequested):
            return .ignore

        case (.running, .endedByDevice):
            state = .idle
            return .ignore
        // Leave `.starting` alone: `.sessionOpened` is queued ahead of device-end
        // callbacks on the same queue, so resolving here orphans the pending start.
        case (.starting, .endedByDevice), (.idle, .endedByDevice):
            return .ignore

        case (.starting(let mode, let resolution), .cancelRequested):
            state = .starting(mode: mode, resolution: Self.combine(resolution, .cancel))
            return .cancelPendingStart
        case (.running, .cancelRequested):
            state = .idle
            return .cancel
        case (.idle, .cancelRequested):
            return .ignore
        }
    }
}

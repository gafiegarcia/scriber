import Foundation
import os

/// Temporary run-loop observer for measuring main-thread stalls (delete with the delivery roadmap item).
/// Log timestamps mark the end of a busy pass; subtract `ms` to align with surrounding logs.
@MainActor
final class MainThreadStallMonitor {
    private static let log = Logger(
        subsystem: "com.gafiegarcia.scriber",
        category: "dictation"
    )

    private let threshold: TimeInterval
    private var observer: CFRunLoopObserver?
    private var passBeganAt: CFAbsoluteTime?
    private var passBeganCPU: UInt64 = 0

    private static func threadCPUNanoseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    }

    init(threshold: TimeInterval = 0.016) {
        self.threshold = threshold
    }

    func start() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue
            | CFRunLoopActivity.beforeWaiting.rawValue
        // Main run loop observer; must run inline or a hop measures a later pass.
        observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, activities, true, 0
        ) { _, activity in
            MainActor.assumeIsolated {
                switch activity {
                case .afterWaiting:
                    self.passBeganAt = CFAbsoluteTimeGetCurrent()
                    self.passBeganCPU = Self.threadCPUNanoseconds()
                case .beforeWaiting:
                    guard let began = self.passBeganAt else { return }
                    self.passBeganAt = nil
                    let elapsed = CFAbsoluteTimeGetCurrent() - began
                    guard elapsed >= self.threshold else { return }
                    let cpu = Self.threadCPUNanoseconds() - self.passBeganCPU
                    Self.log.notice(
                        "main thread stalled ms=\(Int(elapsed * 1_000), privacy: .public) cpuMs=\(Int(cpu / 1_000_000), privacy: .public)"
                    )
                default:
                    return
                }
            }
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    func stop() {
        guard let observer else { return }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = nil
        passBeganAt = nil
    }
}

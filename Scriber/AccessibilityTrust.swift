import ApplicationServices
import Foundation
#if SWIFT_PACKAGE
import ScriberCore
#endif

enum AccessibilityTrust {
    // On macOS 27.3+, plain AXIsProcessTrusted() returns true for per-app access;
    // check kAXTrustedCheckTargetAllApplications first to distinguish partial vs full.
    static var current: AccessibilityAccessState {
        if #available(macOS 27.3, *) {
            let options = [
                kAXTrustedCheckOptionTargetBundleIdentifier: kAXTrustedCheckTargetAllApplications
            ] as CFDictionary
            if AXIsProcessTrustedWithOptions(options) {
                return .full
            }
            return AXIsProcessTrusted() ? .partial : .denied
        }
        return AXIsProcessTrusted() ? .full : .denied
    }

    static var isFullyTrusted: Bool { current == .full }

    @discardableResult
    static func requestAccess() -> Bool {
        // Swift 6 rejects kAXTrustedCheckOptionPrompt as non-isolated; use its raw string key.
        if #available(macOS 27.3, *) {
            let options: [CFString: Any] = [
                "AXTrustedCheckOptionPrompt" as CFString: true,
                kAXTrustedCheckOptionTargetBundleIdentifier: kAXTrustedCheckTargetAllApplications
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
}

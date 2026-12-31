import AppKit
import Foundation
import os
import ServiceManagement
#if SWIFT_PACKAGE
import ScriberCore
#endif

/// Platform: `SMAppService` does not report launch cause; only the startup Apple event carries `keyAELaunchedAsLogInItem`.
/// Sample across startup phases and keep the first non-`noEvent` reading.
@MainActor
enum LoginItemLaunch {
    enum Reading: String {
        case noEvent
        case yes
        case no
    }

    private(set) static var isLoginItemLaunch = false
    private(set) static var reading: Reading = .noEvent

    private static let log = Logger(subsystem: "com.gafiegarcia.scriber", category: "window-lifecycle")

    static func capture(phase: String) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let found: Reading
        if let event {
            let launchedAtLogin = event.eventID == kAEOpenApplication
                && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
            found = launchedAtLogin ? .yes : .no
        } else {
            found = .noEvent
        }
        log.notice(
            """
            launchEvent: phase=\(phase, privacy: .public) reading=\(found.rawValue, privacy: .public) \
            \(describe(event), privacy: .public)
            """
        )
        guard found != .noEvent, reading == .noEvent else { return }
        reading = found
        isLoginItemLaunch = found == .yes
    }

#if DEBUG
    static func simulateLoginLaunch() {
        reading = .yes
        isLoginItemLaunch = true
    }
#endif

    private static func describe(_ event: NSAppleEventDescriptor?) -> String {
        guard let event else { return "event=none" }
        var parts = [
            "eventClass=\(fourCharacterCode(event.eventClass))",
            "eventID=\(fourCharacterCode(event.eventID))"
        ]
        if let property = event.paramDescriptor(forKeyword: keyAEPropData) {
            parts.append("propData=\(fourCharacterCode(property.enumCodeValue))")
        } else {
            parts.append("propData=absent")
        }
        parts.append("items=\(event.numberOfItems)")
        return parts.joined(separator: " ")
    }

    private static func fourCharacterCode(_ code: OSType) -> String {
        let scalars = [24, 16, 8, 0].compactMap { shift -> Character? in
            let byte = UInt8((code >> UInt32(shift)) & 0xFF)
            guard let scalar = Unicode.Scalar(UInt32(byte)), byte >= 32, byte < 127 else { return nil }
            return Character(scalar)
        }
        return scalars.count == 4 ? String(scalars) : String(format: "0x%08X", code)
    }
}

struct LaunchAtLoginService: Sendable {
    /// `SMAppService.status` emits no change notification; callers must poll.
    static var state: LaunchAtLoginState {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        default: .disabled
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
        } else if SMAppService.mainApp.status == .enabled {
            try SMAppService.mainApp.unregister()
        }
    }
}

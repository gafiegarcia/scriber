@preconcurrency import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import os
#if SWIFT_PACKAGE
import ScriberCore
#endif

@MainActor
final class GlobalShortcutService {
    private static let log = Logger(subsystem: "com.gafiegarcia.scriber", category: "permissions")

    var onAction: ((ShortcutAction) -> Void)?
    /// Must stay cheap and synchronous; called inline inside the event tap callback.
    var pillConsumesEscape: (() -> Bool)?
    var onNonModifierKeyDown: (() -> Void)?
    var onAvailabilityChanged: ((Bool) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var machine: ShortcutTapMachine
    private var pendingEffects: [ShortcutTapEffect] = []
    private var isDrainScheduled = false

    init(dictation: ShortcutChord) {
        machine = ShortcutTapMachine(dictation: dictation)
    }

    func update(dictation: ShortcutChord) {
        machine.reconfigure(dictation: dictation)
    }

    func setMode(_ mode: ShortcutMonitorMode) {
        machine.setMode(mode)
    }

    func setMatchingSuspended(_ suspended: Bool, for reason: ShortcutMatchingSuspension) {
        machine.setMatchingSuspended(suspended, for: reason)
    }

    private static let machTimebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private static func seconds(fromMachTime machTime: UInt64) -> TimeInterval {
        let nanoseconds = Double(machTime) * Double(machTimebase.numer) / Double(machTimebase.denom)
        return nanoseconds / 1_000_000_000
    }

    /// Never call from the tap callback; `stop()` releases the active `CFMachPort` while its callout is on the stack.
    func start() {
        stop()
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
            | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<GlobalShortcutService>.fromOpaque(userInfo).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated { service.reenableTap(timedOut: type == .tapDisabledByTimeout) }
                return Unmanaged.passUnretained(event)
            }
            guard let kind = ShortcutTapInput.Kind(type) else {
                return Unmanaged.passUnretained(event)
            }
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            var modifiers: KeyModifiers = []
            if flags.contains(.maskCommand) { modifiers.insert(.command) }
            if flags.contains(.maskAlternate) { modifiers.insert(.option) }
            if flags.contains(.maskControl) { modifiers.insert(.control) }
            if flags.contains(.maskShift) { modifiers.insert(.shift) }
            if flags.contains(.maskSecondaryFn) { modifiers.insert(.function) }
            let input = ShortcutTapInput(
                kind: kind,
                keyCode: keyCode,
                modifiers: modifiers,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                // Hardware event timestamp, so main-thread stalls do not turn a tap into a hold.
                timestamp: GlobalShortcutService.seconds(fromMachTime: event.timestamp)
            )
            // Main-run-loop tap; must decide synchronously to return nil and suppress the event.
            let suppress = MainActor.assumeIsolated { service.process(input) }
            return suppress ? nil : Unmanaged.passUnretained(event)
        }
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        eventTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: pointer
        )
        guard let eventTap else {
            onAvailabilityChanged?(false)
            return
        }
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        if let runLoopSource { CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        onAvailabilityChanged?(true)
    }

    func stop() {
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: false) }
        runLoopSource = nil
        eventTap = nil
        machine.reset()
        pendingEffects.removeAll()
    }

    private func reenableTap(timedOut: Bool) {
        guard let eventTap else { return }
        let access = AccessibilityTrust.current
        Self.log.notice(
            "shortcutTap: disabled reason=\(timedOut ? "timeout" : "userInput", privacy: .public) access=\(access.rawValue, privacy: .public)"
        )
        // Platform: tear down revoked taps immediately; re-arming a head-inserted HID tap freezes input.
        // Deleting the privacy row while running still stalls input up to macOS 27.2 beta 2 (FB24936656); see MANUAL_CHECKS.md.
        guard access.isFull else {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            onAvailabilityChanged?(false)
            // Deferred: `stop()` releases the CFMachPort whose callout is running now.
            Task { @MainActor in self.stop() }
            return
        }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        machine.reset()
        onAvailabilityChanged?(CGEvent.tapIsEnabled(tap: eventTap))
    }

    private func process(_ input: ShortcutTapInput) -> Bool {
        let outcome = machine.handle(input, pillConsumesEscape: pillConsumesEscape?() ?? false)
        schedule(outcome.effects)
        return outcome.suppressesEvent
    }

    // Deferred out of the tap callback so effects never stall input or re-enter `stop()`.
    // One drained buffer preserves FIFO order (unstructured Tasks can reorder press/release).
    private func schedule(_ effects: [ShortcutTapEffect]) {
        guard !effects.isEmpty else { return }
        pendingEffects.append(contentsOf: effects)
        guard !isDrainScheduled else { return }
        isDrainScheduled = true
        Task { @MainActor in self.drainPendingEffects() }
    }

    private func drainPendingEffects() {
        isDrainScheduled = false
        let pending = pendingEffects
        pendingEffects.removeAll(keepingCapacity: true)
        for effect in pending {
            switch effect {
            case .action(let action): onAction?(action)
            case .nonModifierKeyDown: onNonModifierKeyDown?()
            }
        }
    }
}

extension ShortcutTapInput.Kind {
    init?(_ type: CGEventType) {
        switch type {
        case .keyDown: self = .keyDown
        case .keyUp: self = .keyUp
        case .flagsChanged: self = .flagsChanged
        default: return nil
        }
    }
}


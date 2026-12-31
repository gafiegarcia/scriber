import AppKit
import SwiftUI
#if SWIFT_PACKAGE
import ScriberCore
#endif

struct ShortcutPicker: View {
    @Binding var chord: ShortcutChord
    @Binding var customChord: ShortcutChord?
    @Binding var activeRecorderID: String?
    let isEditable: Bool
    let refusalResetToken: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Preset") {
                ForEach(SuggestedShortcuts.offers, id: \.self) { preset in
                    choice(preset)
                }
            }
            Divider()
            row("Custom") {
                if let customChord { choice(customChord) }
                ShortcutRecorderButton(
                    identifier: "dictation",
                    chord: Binding(
                        get: { customChord ?? chord },
                        set: { recorded in
                            customChord = recorded
                            chord = recorded
                        }
                    ),
                    activeRecorderID: $activeRecorderID,
                    isCaptureAllowed: isEditable,
                    refusalResetToken: refusalResetToken
                )
            }
        }
    }

    private func row(
        _ label: String,
        @ViewBuilder controls: () -> some View
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            controls()
            Spacer(minLength: 0)
        }
    }

    /// Disabled while dictating: `ShortcutTapMachine.reconfigure` resets held-key
    /// state, stranding a hold-to-dictate recording without a release event.
    @ViewBuilder
    private func choice(_ candidate: ShortcutChord) -> some View {
        let button = Button(candidate.displayName) { chord = candidate }
            .accessibilityIdentifier("shortcut-choice-\(candidate.displayName)")
            .disabled(!isEditable)
        if candidate == chord {
            button
                .buttonStyle(.borderedProminent)
                .accessibilityAddTraits(.isSelected)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

struct ShortcutRecorderButton: View {
    let identifier: String
    @Binding var chord: ShortcutChord
    @Binding var activeRecorderID: String?
    let isCaptureAllowed: Bool
    /// Bumped on Settings close to clear stale refusal errors.
    let refusalResetToken: Int

    @State private var monitor: Any?
    @State private var modifierCapture = ModifierChordCaptureState()
    @State private var heldKeys = HeldModifierKeys()
    @State private var liveChord: ShortcutChord?
    @State private var error: String?

    private var isRecording: Bool { activeRecorderID == identifier }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(isRecording ? (liveChord?.displayName ?? "Press shortcut…") : "Record…") {
                isRecording ? stopRecording() : startRecording()
            }
            .disabled(!isCaptureAllowed || (activeRecorderID != nil && !isRecording))
            .accessibilityIdentifier("shortcut-record-\(identifier)")
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { stopRecording() }
        .onChange(of: activeRecorderID) { _, activeRecorderID in
            if activeRecorderID != identifier { stopMonitoring() }
        }
        .onChange(of: isCaptureAllowed) { _, isCaptureAllowed in
            if !isCaptureAllowed { stopRecording() }
        }
        .onChange(of: refusalResetToken) { _, _ in
            stopRecording()
            error = nil
        }
    }

    private func startRecording() {
        guard isCaptureAllowed else { return }
        guard activeRecorderID == nil || activeRecorderID == identifier else { return }
        error = nil
        modifierCapture.reset()
        heldKeys.reset()
        liveChord = nil
        activeRecorderID = identifier
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            if event.type == .keyDown, event.keyCode == 53 {
                stopRecording()
                return nil
            }
            let modifiers = KeyModifiers(event.modifierFlags)
            if event.type == .flagsChanged {
                heldKeys.observe(keyCode: event.keyCode, modifiers: modifiers)
                modifierCapture.observe(modifiers, heldKeys: heldKeys.keys)
                if !modifierCapture.peakModifiers.isEmpty {
                    liveChord = modifierCapture.peakChord
                }
                if let chord = modifierCapture.commitOnFirstModifierRelease(currentModifiers: modifiers) {
                    commit(chord)
                }
                return nil
            }
            guard !modifiers.isEmpty else {
                reject("Include at least one modifier.")
                return nil
            }
            let capturedChord = ShortcutChord(modifiers: modifiers, keyCode: event.keyCode)
            liveChord = capturedChord
            commit(capturedChord)
            return nil
        }
    }

    private func commit(_ value: ShortcutChord) {
        guard value.isValid else { return reject("Include at least one modifier.") }
        if let refusal = ReservedShortcuts.refusal(for: value) { return reject(refusal) }
        chord = value
        stopRecording()
    }

    /// Call `stopRecording()` first so the local monitor is removed while `error` stays visible.
    private func reject(_ message: String) {
        stopRecording()
        error = message
    }

    private func stopRecording() {
        if activeRecorderID == identifier { activeRecorderID = nil }
        stopMonitoring()
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        modifierCapture.reset()
        heldKeys.reset()
        liveChord = nil
    }
}

/// Uses a local monitor because the global event tap does not run until setup completes.
struct ShortcutKeyCapTester: View {
    let target: ShortcutChord
    /// Pauses listening while a recorder holds its own local monitor.
    let isPaused: Bool
    @Binding var isConfirmed: Bool

    @State private var monitor: Any?
    @State private var isHeld = false
    /// Tracks key side so left/right modifier twins do not cross-match.
    @State private var heldKeys = HeldModifierKeys()

    var body: some View {
        VStack(spacing: 14) {
            keyCap
            Label(
                isConfirmed ? "\(target.displayName) works" : "Press \(target.displayName)",
                systemImage: isConfirmed ? "checkmark.circle.fill" : "keyboard"
            )
            .font(.callout)
            .foregroundStyle(isConfirmed ? Color.green : Color.secondary)
            .accessibilityIdentifier(isConfirmed ? "shortcut-test-confirmed" : "shortcut-test-waiting")
        }
        .onAppear(perform: start)
        .onDisappear(perform: stop)
        .onChange(of: isPaused) { _, paused in
            paused ? stop() : start()
        }
        .onChange(of: target) { _, _ in
            stop()
            isConfirmed = false
            start()
        }
    }

    private var keyCap: some View {
        Text(target.displayName)
            .font(.system(size: 20, weight: .medium, design: .rounded))
            .foregroundStyle(isHeld ? Color.accentColor : .primary)
            .frame(minWidth: 96)
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isHeld ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.background))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isHeld ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
            .animation(.easeOut(duration: 0.08), value: isHeld)
            .accessibilityHidden(true)
    }

    private func start() {
        guard monitor == nil, !isPaused else { return }
        let matcher = ShortcutMatcher(dictation: target)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { event in
            let modifiers = KeyModifiers(event.modifierFlags)
            if event.type == .flagsChanged {
                heldKeys.observe(keyCode: event.keyCode, modifiers: modifiers)
            }
            let matched = target.keyCode == nil
                ? event.type == .flagsChanged
                    && matcher.matches(modifiers: modifiers, keyCode: nil, heldKeys: heldKeys.keys)
                : event.type == .keyDown
                    && matcher.matches(modifiers: modifiers, keyCode: event.keyCode)
            // Update bindings only on transitions; held keys auto-repeat.
            let nowHeld: Bool
            if matched {
                nowHeld = true
            } else if event.type == .keyUp, event.keyCode == target.keyCode {
                nowHeld = false
            } else if event.type == .flagsChanged {
                // Gate on `isHeld`: `stillHeld` only checks modifiers, so alone it
                // lights the cap before a chord's key is pressed.
                nowHeld = isHeld && matcher.stillHeld(modifiers: modifiers, heldKeys: heldKeys.keys)
            } else {
                nowHeld = isHeld
            }
            if nowHeld != isHeld { isHeld = nowHeld }
            if matched, !isConfirmed { isConfirmed = true }
            // Platform: consume matched key-downs to suppress the macOS alert beep; never
            // consume `flagsChanged` or the focused app stays stuck with a modifier held.
            if matched, event.type == .keyDown { return nil }
            return event
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isHeld = false
        heldKeys.reset()
    }
}

extension KeyModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.function) { insert(.function) }
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import ScriberCore

@Suite("Shortcut matching")
struct ShortcutMatcherTests {
    @Test("The dictation chord matches exactly, modifiers and key alike")
    func defaultShortcut() {
        let matcher = ShortcutMatcher(dictation: .defaultDictation)
        #expect(matcher.matches(modifiers: [.function], keyCode: nil))
        #expect(!matcher.matches(modifiers: [.function, .control], keyCode: nil))
        #expect(!matcher.matches(modifiers: [.function], keyCode: 49))
    }

    /// One shortcut serves both modes, so which one stops a recording depends on
    /// the mode it is in rather than on which chord arrived.
    @Test("A held recording stops on release; a hands-free one on the next press")
    func stopSemantics() {
        #expect(ShortcutAction.releasedAfterHold.stopsRecording(mode: .held))
        #expect(!ShortcutAction.releasedAfterHold.stopsRecording(mode: .locked))
        #expect(ShortcutAction.pressed.stopsRecording(mode: .locked))
        #expect(!ShortcutAction.pressed.stopsRecording(mode: .held))
        #expect(!ShortcutAction.releasedAsTap.stopsRecording(mode: .held))
    }

    @Test("Canceling is permitted in every recording mode; confirming only while locked")
    func handsFreePillActionPermissions() {
        let held = AppPhase.recording(mode: .held, elapsed: 1, untilLimit: RecordingLimit.maximumDuration, level: -20)
        let locked = AppPhase.recording(mode: .locked, elapsed: 1, untilLimit: RecordingLimit.maximumDuration, level: -20)

        #expect(held.permitsCancelRecording)
        #expect(!held.showsConfirmRecordingControl)
        #expect(HandsFreePillAction.cancel.disposition(for: held) == .cancelRecording)
        #expect(HandsFreePillAction.confirm.disposition(for: held) == nil)
        #expect(locked.permitsCancelRecording)
        #expect(locked.showsConfirmRecordingControl)
        #expect(HandsFreePillAction.cancel.disposition(for: locked) == .cancelRecording)
        #expect(HandsFreePillAction.confirm.disposition(for: locked) == .finishRecording)
        // Cancel reaches transcribing too — it is the pointer's version of
        // Escape, and Escape cancels at every stage of a dictation. Confirm does
        // not: there is nothing left to stop early.
        #expect(
            HandsFreePillAction.cancel.disposition(for: .transcribing(attempt: 1, retryDelay: nil))
                == .cancelTranscription
        )
        #expect(HandsFreePillAction.confirm.disposition(for: .transcribing(attempt: 1, retryDelay: nil)) == nil)
    }

    @Test("Held recording draws Cancel only while hovering; hands-free draws it either way")
    func cancelControlVisibility() {
        let held = AppPhase.recording(mode: .held, elapsed: 1, untilLimit: RecordingLimit.maximumDuration, level: -20)
        let locked = AppPhase.recording(mode: .locked, elapsed: 1, untilLimit: RecordingLimit.maximumDuration, level: -20)

        #expect(!held.showsCancelControl(isHovering: false))
        #expect(held.showsCancelControl(isHovering: true))
        #expect(locked.showsCancelControl(isHovering: false))
        #expect(locked.showsCancelControl(isHovering: true))
        // Transcribing draws it without a hover, so the control does not move as
        // a recording becomes a transcription.
        #expect(AppPhase.transcribing(attempt: 1, retryDelay: nil).showsCancelControl(isHovering: false))
        #expect(
            HandsFreePillAction.cancel.disposition(for: .transcribing(attempt: 1, retryDelay: nil))
                == .cancelTranscription
        )
        #expect(!AppPhase.idle.showsCancelControl(isHovering: true))
        #expect(HandsFreePillAction.cancel.disposition(for: .idle) == nil)
    }

    @Test("Busy state is limited to recording and transcription")
    func busyState() {
        #expect(AppPhase.recording(mode: .held, elapsed: 0, untilLimit: RecordingLimit.maximumDuration, level: -80).isBusy)
        #expect(AppPhase.transcribing(attempt: 1, retryDelay: nil).isBusy)
        #expect(!AppPhase.message("Already transcribing").isBusy)
        #expect(!AppPhase.dictationCopied(text: "hi", message: "No target").isBusy)
    }

    @Test("Every notice phase still accepts the next dictation")
    func noticePhasesAcceptRecordingStart() {
        // A notice describes a dictation that already ended, so speaking again must
        // not wait on its pill. `.noSpeechDetected` is the trap: it is exactly when
        // the user is likeliest to try again straight away.
        #expect(AppPhase.noSpeechDetected.acceptsRecordingStart)
        // The likeliest phase of all to be followed by an immediate retry: the user
        // just spoke into a microphone that produced nothing, and the obvious next
        // move is to fix it and speak again.
        #expect(AppPhase.noAudioSignal.acceptsRecordingStart)
        #expect(AppPhase.idle.acceptsRecordingStart)
        #expect(AppPhase.message("Copied").acceptsRecordingStart)
        #expect(AppPhase.canceledTranscript.acceptsRecordingStart)
        #expect(AppPhase.dictationCopied(text: "hi", message: "No target").acceptsRecordingStart)
        #expect(AppPhase.permissionsRequired([.microphone]).acceptsRecordingStart)
        #expect(AppPhase.credentialsUnusable(.missingAPIKey(.elevenLabs)).acceptsRecordingStart)
        #expect(AppPhase.transcriptCopied.acceptsRecordingStart)
        #expect(AppPhase.transcriptionFailed("Timed out").acceptsRecordingStart)
        #expect(!AppPhase.recording(mode: .held, elapsed: 0, untilLimit: RecordingLimit.maximumDuration, level: -80).acceptsRecordingStart)
        #expect(!AppPhase.transcribing(attempt: 1, retryDelay: nil).acceptsRecordingStart)
    }

    @Test("Names every key a shortcut can realistically bind")
    func namesBoundKeys() {
        #expect(ShortcutChord(modifiers: [.function], keyCode: 49).displayName == "fn+Space")
        #expect(ShortcutChord(modifiers: [.command, .shift], keyCode: 12).displayName == "⇧+⌘+Q")
        #expect(
            ShortcutChord(
                modifiers: [.function, .control, .option, .shift, .command],
                keyCode: 12
            ).displayName == "fn+⌃+⌥+⇧+⌘+Q"
        )
        #expect(KeyCodeNames.name(for: 122) == "F1")
        #expect(KeyCodeNames.name(for: 43) == ",")
        #expect(KeyCodeNames.name(for: 126) == "↑")
        // Anything unmapped still produces a stable, if ugly, label.
        #expect(KeyCodeNames.name(for: 250) == "Key 250")
    }

    @Test("Modifier recorder commits the largest simultaneous snapshot")
    func modifierRecorderCapturesFullChord() {
        var capture = ModifierChordCaptureState()
        capture.observe([.function])
        capture.observe([.function, .control])
        capture.observe([.function, .control, .option])

        #expect(capture.commitOnFirstModifierRelease(currentModifiers: [.function, .option]) == ShortcutChord(
            modifiers: [.function, .control, .option],
            keyCode: nil
        ))
    }

    @Test("Modifier recorder does not union separate snapshots")
    func modifierRecorderDoesNotInventChord() {
        var capture = ModifierChordCaptureState()
        capture.observe([.function, .control])
        capture.observe([.function, .option])

        #expect(capture.commitOnFirstModifierRelease(currentModifiers: []) == ShortcutChord(
            modifiers: [.function, .control],
            keyCode: nil
        ))
    }

    @Test("Modifier recorder commits at the first release, not the last")
    func modifierRecorderCommitsOnFirstRelease() {
        // Listening until every key is up makes it look as though releasing one can
        // still edit the chord. It cannot: the peak is what commits.
        var capture = ModifierChordCaptureState()
        capture.observe([.function, .control, .option])

        #expect(capture.commitOnFirstModifierRelease(currentModifiers: [.function, .control]) == ShortcutChord(
            modifiers: [.function, .control, .option],
            keyCode: nil
        ))
        // And it reset, so the keys still held cannot start a second chord.
        #expect(capture.commitOnFirstModifierRelease(currentModifiers: []) == nil)
    }

    @Test("Modifier recorder does not commit while the chord is still building")
    func modifierRecorderIgnoresBuildUp() {
        var capture = ModifierChordCaptureState()
        capture.observe([.function])
        // The plateau between the last press and the first release: equal sets are
        // not a release, or holding a chord steady would commit it immediately.
        #expect(capture.commitOnFirstModifierRelease(currentModifiers: [.function]) == nil)
        capture.observe([.function, .control])
        #expect(capture.commitOnFirstModifierRelease(currentModifiers: [.function, .control]) == nil)
    }

    @Test("Modifier recorder commits the full chord whichever key is released first")
    func modifierRecorderHandlesAllReleaseOrders() {
        let fullChord: KeyModifiers = [.function, .control, .option]

        for firstReleased in [KeyModifiers.function, .control, .option] {
            var capture = ModifierChordCaptureState()
            capture.observe(fullChord)
            var remaining = fullChord
            remaining.remove(firstReleased)

            #expect(capture.commitOnFirstModifierRelease(currentModifiers: remaining) == ShortcutChord(
                modifiers: fullChord,
                keyCode: nil
            ))
        }
    }
}

@Suite("Permission readiness")
struct PermissionReadinessTests {
    @Test("Names the Accessibility privacy pane for each macOS version")
    func accessibilityPaneNameByOSVersion() {
        let v26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0)
        let v27_0 = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        let v27_2 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)
        let v27_3 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        let v27_3_1 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 1)
        let v28 = OperatingSystemVersion(majorVersion: 28, minorVersion: 0, patchVersion: 0)

        #expect(ScriberPermission.accessibilityPaneName(for: v26) == "Accessibility")
        #expect(ScriberPermission.accessibilityPaneName(for: v27_0) == "Device Control and Data Access")
        #expect(ScriberPermission.accessibilityPaneName(for: v27_2) == "Device Control and Data Access")
        #expect(ScriberPermission.accessibilityPaneName(for: v27_3) == "System & App Protection Override")
        #expect(ScriberPermission.accessibilityPaneName(for: v27_3_1) == "System & App Protection Override")
        #expect(ScriberPermission.accessibilityPaneName(for: v28) == "System & App Protection Override")
    }

    @Test("Reports each missing requirement in a stable order")
    func missingRequirements() {
        let readiness = PermissionReadiness(microphoneGranted: false, accessibilityGranted: false)

        #expect(readiness.missingPermissions == [.microphone, .accessibility])
        #expect(!readiness.isReady)
        #expect(!readiness.accessibilityPartial)
        #expect(readiness.recoveryMessage.contains(
            "Microphone, then \(ScriberPermission.accessibilityPaneName)"
        ))
    }

    @Test("Treats partial per-app access as not ready and names the all-apps requirement")
    func partialAccessibilityState() {
        let partial = PermissionReadiness(microphoneGranted: true, accessibilityAccess: .partial)
        let denied = PermissionReadiness(microphoneGranted: true, accessibilityAccess: .denied)
        let bothMissingWithPartial = PermissionReadiness(microphoneGranted: false, accessibilityAccess: .partial)

        #expect(!partial.isReady)
        #expect(partial.accessibilityPartial)
        #expect(partial.missingPermissions == [.accessibility])
        #expect(partial.recoveryMessage.contains("for all apps"))
        #expect(bothMissingWithPartial.recoveryMessage.contains("for all apps"))
        #expect(PermissionRecoveryPolicy.shouldPresent(
            previous: denied,
            current: partial,
            onboardingDismissed: true,
            force: false
        ))
    }

    @Test("Becomes ready only when both permissions are granted")
    func readyState() {
        #expect(PermissionReadiness(microphoneGranted: true, accessibilityGranted: true).isReady)
        #expect(!PermissionReadiness(microphoneGranted: true, accessibilityGranted: false).isReady)
        #expect(!PermissionReadiness(microphoneGranted: false, accessibilityGranted: true).isReady)
    }

    @Test("Presents recovery after revocation without repeating every poll")
    func recoveryPresentation() {
        let ready = PermissionReadiness(microphoneGranted: true, accessibilityGranted: true)
        let missing = PermissionReadiness(microphoneGranted: true, accessibilityGranted: false)

        #expect(PermissionRecoveryPolicy.shouldPresent(
            previous: ready,
            current: missing,
            onboardingDismissed: true,
            force: false
        ))
        #expect(!PermissionRecoveryPolicy.shouldPresent(
            previous: missing,
            current: missing,
            onboardingDismissed: true,
            force: false
        ))
        #expect(PermissionRecoveryPolicy.shouldPresent(
            previous: missing,
            current: missing,
            onboardingDismissed: true,
            force: true
        ))
        #expect(!PermissionRecoveryPolicy.shouldPresent(
            previous: ready,
            current: missing,
            onboardingDismissed: false,
            force: true
        ))
    }

    @Test("Forces missing-permission recovery only once per completed-onboarding launch")
    func launchRecoveryPresentation() {
        var gate = PermissionRecoveryLaunchGate()

        let beforeOnboarding = gate.consume(onboardingDismissed: false)
        let firstCompletedLaunch = gate.consume(onboardingDismissed: true)
        let repeatedActivation = gate.consume(onboardingDismissed: true)

        #expect(!beforeOnboarding)
        #expect(firstCompletedLaunch)
        #expect(!repeatedActivation)
    }
}

@Suite("Launch at login state")
struct LaunchAtLoginStateTests {
    @Test("Reads as on only when macOS has the login item enabled")
    func onState() {
        #expect(LaunchAtLoginState.enabled.isOn)
        #expect(!LaunchAtLoginState.disabled.isOn)
        #expect(!LaunchAtLoginState.requiresApproval.isOn)
    }

    @Test("Explains only the state the user has to resolve in System Settings")
    func advice() {
        #expect(LaunchAtLoginState.enabled.recoveryAdvice == nil)
        #expect(LaunchAtLoginState.disabled.recoveryAdvice == nil)
        #expect(LaunchAtLoginState.requiresApproval.recoveryAdvice?.contains("Background App Activity") == true)
    }
}

@Suite("Pill screen")
struct PillScreenTests {
    /// A laptop display with an external one to its right, and a third stacked
    /// above the laptop — the arrangements whose shared edges a pointer can sit on.
    let laptop = CGRect(x: 0, y: 0, width: 1470, height: 956)
    let right = CGRect(x: 1470, y: -200, width: 2560, height: 1440)
    let above = CGRect(x: 0, y: 956, width: 1920, height: 1080)

    @Test("The pill goes on the display the pointer is on")
    func pointerInside() {
        #expect(PillScreen.index(holding: CGPoint(x: 700, y: 400), in: [laptop, right]) == 0)
        #expect(PillScreen.index(holding: CGPoint(x: 2000, y: 400), in: [laptop, right]) == 1)
    }

    @Test("A shared vertical edge belongs to the display on its right")
    func sideBySideEdge() {
        #expect(PillScreen.index(holding: CGPoint(x: 1470, y: 400), in: [laptop, right]) == 1)
        #expect(PillScreen.index(holding: CGPoint(x: 1469.5, y: 400), in: [laptop, right]) == 0)
    }

    @Test("A shared horizontal edge belongs to the display below it")
    func stackedEdge() {
        #expect(PillScreen.index(holding: CGPoint(x: 700, y: 956), in: [laptop, above]) == 0)
        #expect(PillScreen.index(holding: CGPoint(x: 700, y: 956.5), in: [laptop, above]) == 1)
    }

    @Test("A display's own top row is on it, and its bottom row is not")
    func singleDisplayEdges() {
        #expect(PillScreen.index(holding: CGPoint(x: 700, y: 956), in: [laptop]) == 0)
        #expect(PillScreen.index(holding: CGPoint(x: 700, y: 0), in: [laptop]) == nil)
    }

    @Test("A pointer on no display leaves the choice to the caller")
    func pointerOutside() {
        #expect(PillScreen.index(holding: CGPoint(x: -10, y: 400), in: [laptop, right]) == nil)
        #expect(PillScreen.index(holding: CGPoint(x: 700, y: 400), in: []) == nil)
    }
}

@Suite("Pill dismissal")
struct PillDismissalTests {
    @Test("Escape passes through when no pill is presented")
    func hiddenPill() {
        #expect(AppPhase.recording(mode: .held, elapsed: 0, untilLimit: RecordingLimit.maximumDuration, level: -80)
            .pillDismissalAction(isPresented: false) == .passThrough)
        #expect(AppPhase.idle.pillDismissalAction(isPresented: false) == .passThrough)
    }

    @Test("A visible recording is canceled")
    func recording() {
        #expect(AppPhase.recording(mode: .locked, elapsed: 2, untilLimit: RecordingLimit.maximumDuration, level: -20)
            .pillDismissalAction(isPresented: true) == .cancelRecording)
    }

    @Test("A visible transcription is canceled")
    func transcribing() {
        #expect(AppPhase.transcribing(attempt: 2, retryDelay: 3)
            .pillDismissalAction(isPresented: true) == .cancelTranscription)
    }

    @Test("Visible terminal pills are dismissed")
    func terminalPills() {
        #expect(AppPhase.dictationCopied(text: "Done", message: "Copied")
            .pillDismissalAction(isPresented: true) == .dismiss)
        #expect(AppPhase.transcriptionFailed("Offline")
            .pillDismissalAction(isPresented: true) == .dismiss)
        #expect(AppPhase.permissionsRequired([.accessibility])
            .pillDismissalAction(isPresented: true) == .dismiss)
    }
}

@Suite("Wordless recordings")
struct WordlessRecordingTests {
    @Test("A change of mind closes without a verdict")
    func shortRelease() {
        #expect(!RecordingCancellationPolicy.reportsMissingSpeech(elapsed: 1))
        #expect(!RecordingCancellationPolicy.reportsMissingSpeech(elapsed: 2.9))
    }

    @Test("A dictation someone gave is told why nothing arrived")
    func spokenAttempt() {
        #expect(RecordingCancellationPolicy.reportsMissingSpeech(elapsed: 3))
        #expect(RecordingCancellationPolicy.reportsMissingSpeech(elapsed: 12))
    }

    @Test("Held longer than no signal is tolerated for")
    func longerThanMissingAudio() {
        #expect(RecordingCancellationPolicy.speechReportThreshold
            > RecordingCancellationPolicy.recoveryThreshold)
    }
}

@Suite("No internet connection")
struct NoInternetPhaseTests {
    @Test("Reads as the offer it is, not as a failure")
    func neutral() {
        #expect(AppPhase.noInternetConnection.pillTone == .neutral)
    }

    @Test("Carries the recovery layout, like the cancellation it resembles")
    func shape() {
        #expect(AppPhase.noInternetConnection.pillShapeStyle
            == AppPhase.canceledTranscript.pillShapeStyle)
    }

    @Test("A resting notice does not hold up the next dictation")
    func doesNotBlockRecording() {
        #expect(AppPhase.noInternetConnection.acceptsRecordingStart)
        #expect(!AppPhase.noInternetConnection.isBusy)
    }
}

@Suite("Canceled transcription recovery")
struct CanceledTranscriptionTests {
    @Test("A request still in flight is waited for, never restarted")
    func stillRunning() {
        #expect(CanceledTranscriptionOutcome.stillRunning.recovery == .waitForTranscript)
    }

    @Test("A transcript that already arrived is delivered rather than fetched again")
    func arrived() {
        #expect(CanceledTranscriptionOutcome.transcript("hello").recovery == .deliver("hello"))
    }

    @Test("An empty result is reported, not retranscribed")
    func empty() {
        #expect(CanceledTranscriptionOutcome.noWords.recovery == .reportNoWords)
    }

    @Test("A failure is the only outcome that spends a second request")
    func failure() {
        #expect(CanceledTranscriptionOutcome.failed("Offline").recovery == .transcribeAgain)
    }
}

@Suite("Recording cancellation")
struct RecordingCancellationTests {
    @Test("One second begins recoverable cancellation")
    func recoveryBoundary() {
        #expect(!RecordingCancellationPolicy.retainsAudio(elapsed: 0.999, detectedSignal: true))
        #expect(RecordingCancellationPolicy.retainsAudio(elapsed: 1, detectedSignal: true))
        #expect(!RecordingCancellationPolicy.retainsAudio(elapsed: 2, detectedSignal: false))
    }

    @Test("Typing only cancels an early held recording")
    func typingWindow() {
        #expect(RecordingCancellationPolicy.cancelsForNonModifierKey(mode: .held, elapsed: 0.5))
        #expect(!RecordingCancellationPolicy.cancelsForNonModifierKey(mode: .held, elapsed: 1))
        #expect(!RecordingCancellationPolicy.cancelsForNonModifierKey(mode: .locked, elapsed: 0.5))
    }

    /// A slipped finger and `fn` used as somebody else's modifier both land here,
    /// and neither asked Scriber for anything.
    @Test("A press too brief to be a dictation is a misclick")
    func misclickBoundary() {
        #expect(RecordingCancellationPolicy.isMisclick(elapsed: 0.03))
        #expect(RecordingCancellationPolicy.isMisclick(elapsed: 0.249))
        #expect(!RecordingCancellationPolicy.isMisclick(elapsed: 0.25))
        #expect(!RecordingCancellationPolicy.isMisclick(elapsed: 1))
    }

    /// The misclick window sits inside the window that discards audio, so nothing
    /// silently dropped here could have been kept for a retry.
    @Test("A misclick is always inside the discarding window")
    func misclickIsNeverRecoverable() {
        #expect(RecordingCancellationPolicy.misclickThreshold < RecordingCancellationPolicy.recoveryThreshold)
        #expect(!RecordingCancellationPolicy.retainsAudio(
            elapsed: RecordingCancellationPolicy.misclickThreshold,
            detectedSignal: true
        ))
    }

    @Test("A silent recording is reported only when it was long enough to have been a dictation")
    func reportsMissingAudioOnlyForARealAttempt() {
        // The burst: taps land inside the recovery threshold and say nothing.
        #expect(!RecordingCancellationPolicy.reportsMissingAudio(elapsed: 0.4, detectedSignal: false))
        #expect(!RecordingCancellationPolicy.reportsMissingAudio(elapsed: 0.99, detectedSignal: false))
        // A dictation into a dead microphone still needs telling.
        #expect(RecordingCancellationPolicy.reportsMissingAudio(elapsed: 1, detectedSignal: false))
        #expect(RecordingCancellationPolicy.reportsMissingAudio(elapsed: 4, detectedSignal: false))
        // Signal reaching the recorder is never this message, at any length.
        #expect(!RecordingCancellationPolicy.reportsMissingAudio(elapsed: 4, detectedSignal: true))
        #expect(!RecordingCancellationPolicy.reportsMissingAudio(elapsed: 0.1, detectedSignal: true))
    }
}

@Suite("Pill shape")
struct PillShapeTests {
    @Test("Expanded result and cancellation recovery use the fixed corner radius")
    func copiedResultShape() {
        let copied = AppPhase.dictationCopied(text: String(repeating: "Long text ", count: 20), message: "Copied")

        #expect(copied.pillShapeStyle == .roundedRectangle)
        #expect(copied.pillCornerRadius(height: 230) == 24)
        #expect(AppPhase.canceledTranscript.pillShapeStyle == .roundedRectangle)
    }

    /// The two failures are told apart by whether a history row survived, and the
    /// shape is where the user sees that: one is a one-liner because History
    /// carries its message, the other is a box because nothing else will.
    @Test("Only the failure with no history row behind it gets the box")
    func failuresDifferByShape() {
        #expect(AppPhase.dictationFailed("Cannot Record").pillShapeStyle == .roundedRectangle)
        #expect(AppPhase.dictationFailed("Cannot Record").pillCornerRadius(height: 90) == 24)
        #expect(AppPhase.transcriptionFailed("Offline").pillShapeStyle == .capsule)
    }

    @Test("Phases after a copied result restore their capsule radius")
    func restoresCapsuleAfterCopiedResult() {
        let destinations: [(AppPhase, Double)] = [
            (.recording(mode: .held, elapsed: 1, untilLimit: RecordingLimit.maximumDuration, level: -20), 62),
            (.transcribing(attempt: 1, retryDelay: nil), 62),
            (.message("Copied"), 62),
            (.permissionsRequired([.microphone, .accessibility]), 76),
            (.transcriptCopied, 62),
            (.transcriptionFailed("Offline"), 72)
        ]

        for (phase, height) in destinations {
            #expect(phase.pillShapeStyle == .capsule)
            #expect(phase.pillCornerRadius(height: height) == height / 2)
        }
    }
}

/// Every phase in this file appears in both suites below. Neither switch carries
/// a `default:`, so a new phase is a compile error rather than an untinted pill
/// or an inert click — but only while every case is also asserted here.
private let everyPhase: [AppPhase] = [
    .idle,
    .recording(mode: .held, elapsed: 1, untilLimit: RecordingLimit.maximumDuration, level: -20),
    .transcribing(attempt: 1, retryDelay: nil),
    .canceledTranscript,
    .noInternetConnection,
    .inputDisconnected,
    .dictationCopied(text: "hi", message: "No target"),
    .permissionsRequired([.microphone, .accessibility]),
    .credentialsUnusable(.missingAPIKey(.elevenLabs)),
    .transcriptionFailed("Offline"),
    .dictationFailed("Cannot Record"),
    .noSpeechDetected,
    .retryFoundNoWords,
    .noAudioSignal,
    .transcriptCopied,
    .dictationBlockedBySecureField(text: "hi", message: "Paste it yourself"),
    .message("Copied")
]

@Suite("Pill tone")
struct PillToneTests {
    @Test("Every copied phase reports success")
    func success() {
        #expect(AppPhase.dictationCopied(text: "hi", message: "No target").pillTone == .success)
        #expect(AppPhase.transcriptCopied.pillTone == .success)
    }

    @Test("Recoverable outcomes warn")
    func warning() {
        let warning: [AppPhase] = [
            .permissionsRequired([.accessibility]),
            .credentialsUnusable(.missingAPIKey(.elevenLabs)),
            .transcriptionFailed("Offline"),
            .noSpeechDetected,
            .noAudioSignal,
            .inputDisconnected
        ]
        for phase in warning { #expect(phase.pillTone == .warning) }
    }

    /// The one warning that offers a working button. It is tinted for the state
    /// of the recording behind it — cut off mid-sentence — where the offline
    /// pill holds a whole recording and stays neutral. The pair is asserted
    /// together so neither can be tidied into agreeing with the other.
    @Test("A disconnected input warns where an absent network does not")
    func aTruncatedRecordingWarnsWhereAWaitingOneDoesNot() {
        #expect(AppPhase.inputDisconnected.pillTone == .warning)
        #expect(AppPhase.noInternetConnection.pillTone == .neutral)
        #expect(AppPhase.inputDisconnected.pillShapeStyle == .roundedRectangle)
        #expect(AppPhase.inputDisconnected.pillCornerRadius(height: 104) == 24)
    }

    @Test("A dictation in flight, and a cancellation, carry no tint")
    func neutral() {
        let neutral: [AppPhase] = [
            .idle,
            .recording(mode: .locked, elapsed: 3, untilLimit: RecordingLimit.maximumDuration, level: -20),
            .transcribing(attempt: 2, retryDelay: 3),
            .canceledTranscript,
            .message("Copied")
        ]
        for phase in neutral { #expect(phase.pillTone == .neutral) }
    }

    /// Red is reserved for the toast stack. Every pill phase that could claim it
    /// keeps the transcript and offers a way out on the pill itself, so escalating
    /// them would misreport what happened.
    @Test("No phase claims the failure tone")
    func neverFailure() {
        for phase in everyPhase { #expect(phase.pillTone != .failure) }
    }

    @Test("The pill agrees with the toast the copy route posts")
    func agreesWithToastStack() {
        #expect(AppPhase.transcriptCopied.pillTone == Toast.transcriptCopied().tone)
    }
}

@Suite("Keyboard focus redirect")
struct KeyboardFocusRedirectPolicyTests {
    private let scriber: Int32 = 100
    private let frontmost: Int32 = 200
    private let panelOwner: Int32 = 300

    @Test("Follows focus into a nonactivating panel that owns a text field")
    func followsFocusIntoPanel() {
        // Observed live: Raycast's command bar is an AXTextField owned by an
        // LSUIElement process, while Finder remained frontmost.
        #expect(KeyboardFocusRedirectPolicy.redirects(
            focusOwnerPID: panelOwner,
            frontmostPID: frontmost,
            scriberPID: scriber,
            focusExposesTextInput: true
        ))
    }

    @Test("Leaves an ordinary app alone")
    func ordinaryAppIsUnaffected() {
        #expect(!KeyboardFocusRedirectPolicy.redirects(
            focusOwnerPID: frontmost,
            frontmostPID: frontmost,
            scriberPID: scriber,
            focusExposesTextInput: true
        ))
    }

    @Test("Never redirects into a focus with no text input")
    func requiresTextInput() {
        #expect(!KeyboardFocusRedirectPolicy.redirects(
            focusOwnerPID: panelOwner,
            frontmostPID: frontmost,
            scriberPID: scriber,
            focusExposesTextInput: false
        ))
    }

    @Test("Never redirects into Scriber itself")
    func neverTargetsScriber() {
        // Scriber's pill is the same species of nonactivating panel. Its own
        // windows need no redirect: they are frontmost when focused, so the
        // Dictation search field stays reachable.
        #expect(!KeyboardFocusRedirectPolicy.redirects(
            focusOwnerPID: scriber,
            frontmostPID: frontmost,
            scriberPID: scriber,
            focusExposesTextInput: true
        ))
        #expect(!KeyboardFocusRedirectPolicy.redirects(
            focusOwnerPID: scriber,
            frontmostPID: scriber,
            scriberPID: scriber,
            focusExposesTextInput: true
        ))
    }
}

@Suite("Paste confirmation")
struct PasteConfirmationTests {
    @Test("Nothing confirms a delivery nobody asked for")
    func nothingAskedIsNeverInsertion() {
        // Measured on a freshly opened Calendar, three deliveries in a row: a real
        // AXSearchField held the cursor, nothing was ever inserted, and nothing
        // asked for the promised transcript. The engine reported all three as
        // inserted because the focused field was taken as proof. It is not proof:
        // focus says where a paste would land, never that one did.
        #expect(!PasteConfirmationPolicy.confirmsInsertion(pasteboardDataRequested: false))
    }

    @Test("A destination that took the transcript inserted it")
    func requestConfirms() {
        // The transcript is published only as a promised string, so it does not
        // exist until something asks. Asking is pasting.
        #expect(PasteConfirmationPolicy.confirmsInsertion(pasteboardDataRequested: true))
    }
}

@Suite("Scribe validation")
struct ScribeValidationTests {
    @Test("Trims and removes empty keyterms")
    func trimsKeyterms() throws {
        let result = try ScribeClient.validateKeyterms(["  Scriber  ", "", "Studio Delapan"])
        #expect(result == ["Scriber", "Studio Delapan"])
    }

    @Test("Accepts a keyterm of exactly 50 characters and rejects 51")
    func keytermLength() throws {
        let fifty = String(repeating: "a", count: 50)
        #expect(try ScribeClient.validateKeyterms([fifty]) == [fifty])
        #expect(throws: ScribeError.self) {
            try ScribeClient.validateKeyterms([fifty + "a"])
        }
    }

    @Test("Adding stops at the keyterm limit")
    func addingStopsAtLimit() throws {
        let full = (1...ScribeClient.keytermLimit).map { "term\($0)" }
        let almostFull = Array(full.dropLast())
        #expect(try ScribeClient.addingKeyterm("last", to: almostFull).count == ScribeClient.keytermLimit)
        #expect(throws: ScribeError.self) {
            try ScribeClient.addingKeyterm("one more", to: full)
        }
    }

    @Test("Transcription still accepts a list saved above the keyterm limit")
    func transcriptionAcceptsLegacyList() throws {
        let legacy = (1...(ScribeClient.keytermLimit + 1)).map { "term\($0)" }
        #expect(try ScribeClient.validateKeyterms(legacy).count == legacy.count)
    }

    @Test("Rejects unsupported characters")
    func rejectsUnsupportedCharacters() {
        #expect(throws: ScribeError.self) {
            try ScribeClient.validateKeyterms(["bad[keyterm]"])
        }
    }

    @Test("Classifies retryable failures")
    func retryability() {
        #expect(ScribeError.rateLimited(.elevenLabs).retryable)
        #expect(ScribeError.serviceUnavailable(.groq).retryable)
        #expect(ScribeError.network("offline").retryable)
        #expect(!ScribeError.authentication(.elevenLabs).retryable)
        #expect(ScribeError.authentication(.groq).invalidatesAPIKey)
        #expect(ScribeError.authorization("restricted").invalidatesAPIKey)
        #expect(!ScribeError.network("offline").invalidatesAPIKey)
        #expect(!ScribeError.insufficientCredits.invalidatesAPIKey)
        #expect(!ScribeError.insufficientCredits.retryable)
        #expect(!ScribeError.invalidRequest("bad input").retryable)
    }

    @Test("Accepts a successful response with empty text")
    func acceptsEmptySuccessfulResponse() throws {
        let response = try ScribeClient.decodeResponse(Data(#"{"text":"","language_code":"en"}"#.utf8))
        #expect(response.text.isEmpty)
        #expect(TranscriptContent.normalized(response.text) == nil)
    }

    @Test("Classifies credit-free API key checks")
    func apiKeyValidationResponses() {
        let success = ScribeClient.apiKeyValidationError(statusCode: 200, data: Data())
        #expect(success == nil)

        let missingSentinel = ScribeClient.apiKeyValidationError(statusCode: 404, data: Data())
        #expect(missingSentinel == nil)

        let invalidSentinelID = ScribeClient.apiKeyValidationError(statusCode: 422, data: Data())
        #expect(invalidSentinelID == nil)

        let unauthorized = ScribeClient.apiKeyValidationError(statusCode: 401, data: Data())
        #expect(unauthorized?.errorDescription == "ElevenLabs rejected this API key. Check that it is correct and enabled.")

        let forbidden = ScribeClient.apiKeyValidationError(statusCode: 403, data: Data())
        #expect(forbidden?.errorDescription?.contains("scope") == true)
        #expect(forbidden?.invalidatesAPIKey == true)

        let unavailable = ScribeClient.apiKeyValidationError(statusCode: 503, data: Data())
        #expect(unavailable?.retryable == true)

        let exhausted = ScribeClient.apiKeyValidationError(statusCode: 401, data: Self.quotaExceededBody)
        #expect(exhausted == nil)
    }

    @Test("Reads an exhausted quota out of a 401 body")
    func quotaExhaustionIsNotAnAuthenticationFailure() {
        #expect(ScribeClient.exhaustsCredits(statusCode: 401, data: Self.quotaExceededBody))
        #expect(ScribeClient.errorMarker(data: Self.quotaExceededBody) == "quota_exceeded")

        // The code moved from `detail.status` to `detail.code`; both are answered.
        let currentField = Data(#"{"detail":{"code":"quota_exceeded","message":"You have 0 credits remaining."}}"#.utf8)
        #expect(ScribeClient.exhaustsCredits(statusCode: 401, data: currentField))

        // No code at all, only the sentence ElevenLabs writes.
        let prose = Data(#"{"detail":{"message":"This request exceeds your quota of 10000."}}"#.utf8)
        #expect(ScribeClient.exhaustsCredits(statusCode: 401, data: prose))

        // A genuinely rejected key stays a rejected key.
        let rejected = Data(#"{"detail":{"status":"invalid_api_key","message":"Invalid API key."}}"#.utf8)
        #expect(!ScribeClient.exhaustsCredits(statusCode: 401, data: rejected))
        #expect(!ScribeClient.exhaustsCredits(statusCode: 401, data: Data()))
        #expect(ScribeClient.apiKeyValidationError(statusCode: 401, data: rejected)?.invalidatesAPIKey == true)

        // A status that never means quota is not reinterpreted by its body.
        #expect(!ScribeClient.exhaustsCredits(statusCode: 429, data: Self.quotaExceededBody))
        #expect(ScribeClient.exhaustsCredits(statusCode: 402, data: Data()))
    }

    private static let quotaExceededBody = Data(#"""
    {"detail":{"status":"quota_exceeded","message":"This request exceeds your quota of 10000. You have 0 credits remaining, while 91 credits are required for this request."}}
    """#.utf8)

    @Test("Decodes subscription credit usage and extension policy")
    func subscriptionUsage() throws {
        let limited = try ScribeClient.decodeSubscriptionUsage(Data(#"""
        {
            "tier":"free",
            "character_count":9800,
            "character_limit":10000,
            "max_credit_limit_extension":0,
            "can_extend_character_limit":false,
            "next_character_count_reset_unix":1780000000
        }
        """#.utf8))
        #expect(limited.remainingCredits == 200)
        #expect(!limited.shouldBlockDictation)
        let restored = try JSONDecoder().decode(
            ElevenLabsSubscriptionUsage.self,
            from: JSONEncoder().encode(limited)
        )
        #expect(restored == limited)

        let exhausted = ElevenLabsSubscriptionUsage(
            tier: "free",
            usedCredits: 10_000,
            totalCredits: 10_000,
            canExtendCredits: false,
            resetAt: nil
        )
        #expect(exhausted.shouldBlockDictation)

        let unlimited = try ScribeClient.decodeSubscriptionUsage(Data(#"""
        {
            "tier":"creator",
            "character_count":10000,
            "character_limit":10000,
            "max_credit_limit_extension":"unlimited",
            "can_extend_character_limit":false
        }
        """#.utf8))
        #expect(unlimited.canExtendCredits)
        #expect(!unlimited.shouldBlockDictation)
    }

    @Test("Reserves 0 and 100 percent for empty and full credits")
    func remainingPercentage() {
        func usage(used: Int, total: Int) -> ElevenLabsSubscriptionUsage {
            ElevenLabsSubscriptionUsage(
                tier: "free",
                usedCredits: used,
                totalCredits: total,
                canExtendCredits: false,
                resetAt: nil
            )
        }

        #expect(usage(used: 0, total: 10_000).remainingPercentage == 100)
        #expect(usage(used: 10_000, total: 10_000).remainingPercentage == 0)
        #expect(usage(used: 9_800, total: 10_000).remainingPercentage == 2)
        #expect(usage(used: 3_333, total: 10_000).remainingPercentage == 67)
        #expect(usage(used: 9_999, total: 10_000).remainingPercentage == 1)
        #expect(usage(used: 1, total: 10_000).remainingPercentage == 99)
        #expect(usage(used: 0, total: 0).remainingPercentage == nil)
    }

    @Test("Only a definite zero input volume refuses a dictation")
    func inputVolumePolicy() {
        #expect(InputVolumePolicy.reading(scalar: 0) == .zero)
        #expect(InputVolumePolicy.reading(scalar: 0.01) == .audible)
        #expect(InputVolumePolicy.reading(scalar: 1) == .audible)
        // No volume control published for this device, or the read failed.
        #expect(InputVolumePolicy.reading(scalar: nil) == .unknown)
        #expect(InputVolumePolicy.reading(scalar: .nan) == .unknown)
        #expect(InputVolumePolicy.reading(scalar: .infinity) == .unknown)

        #expect(InputVolumePolicy.refusesDictation(.zero))
        // Unknown is not zero. A microphone whose gain macOS does not publish —
        // a USB interface with a knob — must never be refused for it.
        #expect(!InputVolumePolicy.refusesDictation(.unknown))
        // Measured: 1% clears the -60 dBFS floor and transcribes, so the guard is
        // for zero alone and never for "too quiet".
        #expect(!InputVolumePolicy.refusesDictation(.audible))
    }

    @Test("Names every documented ElevenLabs tier without its underscores or date")
    func planName() {
        func usage(tier: String) -> ElevenLabsSubscriptionUsage {
            ElevenLabsSubscriptionUsage(
                tier: tier,
                usedCredits: 0,
                totalCredits: 10_000,
                canExtendCredits: false,
                resetAt: nil
            )
        }

        #expect(usage(tier: "free").planName == "Free")
        #expect(usage(tier: "starter").planName == "Starter")
        #expect(usage(tier: "go").planName == "Go")
        #expect(usage(tier: "creator").planName == "Creator")
        #expect(usage(tier: "pro").planName == "Pro")
        #expect(usage(tier: "growing_business").planName == "Growing Business")
        #expect(usage(tier: "scale_2024_08_10").planName == "Scale")
        #expect(usage(tier: "grant_tier_1_2025_07_23").planName == "Grant Tier 1")
        #expect(usage(tier: "grant_tier_2_2025_07_23").planName == "Grant Tier 2")
        #expect(usage(tier: "grant").planName == "Grant")
        #expect(usage(tier: "trial").planName == "Trial")
        #expect(usage(tier: "enterprise").planName == "Enterprise")

        // A tier whose trailing numbers are not a date keeps them.
        #expect(usage(tier: "scale_2_4_8").planName == "Scale 2 4 8")
        #expect(usage(tier: "").planName == nil)
    }

    @Test("Unavailable usage presents cached credits as stale with one retry")
    func unavailableUsagePresentation() {
        let presentation = SubscriptionUsagePresentation(
            hasCachedUsage: true,
            usageUnavailable: true
        )

        #expect(presentation.cachedUsageIsStale)
        #expect(!presentation.showsCachedUsageRefresh)
        #expect(presentation.showsUnavailableRetry)
    }

    @Test("Available usage presents current credits with its refresh action")
    func availableUsagePresentation() {
        let presentation = SubscriptionUsagePresentation(
            hasCachedUsage: true,
            usageUnavailable: false
        )

        #expect(!presentation.cachedUsageIsStale)
        #expect(presentation.showsCachedUsageRefresh)
        #expect(!presentation.showsUnavailableRetry)
    }
}

@Suite("Credential state")
struct CredentialStateTests {
    @Test("Rejects validation results from an older credential revision")
    func rejectsStaleValidationResults() {
        var revision = CredentialRevision()
        let launchValidationRevision = revision.current

        #expect(revision.matches(launchValidationRevision))
        revision.advance()
        #expect(!revision.matches(launchValidationRevision))
        #expect(revision.matches(revision.current))
    }

    @Test("Clears credential pills only after the replacement is configured and valid")
    func resolvesCredentialPills() {
        #expect(AppPhase.credentialsUnusable(.invalidAPIKey(.elevenLabs)).resolvingCredentialBlock(
            provider: .elevenLabs,
            apiKeyConfigured: true,
            apiKeyValidity: .valid,
            apiCreditsExhausted: false
        ) == .idle)
        #expect(AppPhase.credentialsUnusable(.creditsExhausted).resolvingCredentialBlock(
            provider: .elevenLabs,
            apiKeyConfigured: true,
            apiKeyValidity: .valid,
            apiCreditsExhausted: false
        ) == .idle)
    }

    @Test("Restates a credential block whose reason changed")
    func restatesChangedCredentialBlock() {
        #expect(AppPhase.credentialsUnusable(.invalidAPIKey(.elevenLabs)).resolvingCredentialBlock(
            provider: .elevenLabs,
            apiKeyConfigured: false,
            apiKeyValidity: .valid,
            apiCreditsExhausted: false
        ) == .credentialsUnusable(.missingAPIKey(.elevenLabs)))
    }

    @Test("Leaves unrelated phases untouched")
    func ignoresUnrelatedPhases() {
        #expect(AppPhase.transcriptionFailed("Offline").resolvingCredentialBlock(
            provider: .elevenLabs,
            apiKeyConfigured: true,
            apiKeyValidity: .valid,
            apiCreditsExhausted: false
        ) == .transcriptionFailed("Offline"))
    }
}

@Suite("Credential readiness")
struct CredentialReadinessTests {
    @Test("Classifies each way a credential can block dictation")
    func classifiesBlockingStates() {
        #expect(CredentialReadiness(
            provider: .elevenLabs, apiKeyConfigured: false, apiKeyValidity: .unchecked, apiCreditsExhausted: false
        ) == .missingAPIKey(.elevenLabs))
        #expect(CredentialReadiness(
            provider: .elevenLabs, apiKeyConfigured: true, apiKeyValidity: .invalid, apiCreditsExhausted: false
        ) == .invalidAPIKey(.elevenLabs))
        #expect(CredentialReadiness(
            provider: .elevenLabs, apiKeyConfigured: true, apiKeyValidity: .valid, apiCreditsExhausted: true
        ) == .creditsExhausted)
        #expect(CredentialReadiness(
            provider: .elevenLabs, apiKeyConfigured: true, apiKeyValidity: .valid, apiCreditsExhausted: false
        ) == .ready)
    }

    @Test("A stored exhaustion stops warning once its reset has passed")
    func creditsWarningExpiresAtReset() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CreditsReset.warns(exhausted: true, resetAt: now.addingTimeInterval(3600), now: now))
        #expect(!CreditsReset.warns(exhausted: true, resetAt: now.addingTimeInterval(-1), now: now))
        // No reading of the account at all — a key without User → Read. The
        // refused dictation that set this is the only evidence there is, so it
        // stands until something answers.
        #expect(CreditsReset.warns(exhausted: true, resetAt: nil, now: now))
        #expect(!CreditsReset.warns(exhausted: false, resetAt: nil, now: now))

        #expect(CreditsReset.phrase(now.addingTimeInterval(-1), now: now) == nil)
        #expect(CreditsReset.phrase(nil, now: now) == nil)
        #expect(CreditsReset.phrase(now.addingTimeInterval(3 * 3600), now: now) != nil)
    }

    /// Nothing is blocked by exhausted credits, so nothing about them is worth
    /// interrupting the user to say. A dictation that is actually refused raises
    /// its own pill; this governs only the uninvited ones.
    @Test("Exhausted credits never present a pill on their own")
    func exhaustedCreditsDoNotPresentThemselves() {
        #expect(!CredentialRecoveryPolicy.shouldPresent(
            previous: .ready, current: .creditsExhausted, onboardingDismissed: true, force: true
        ))
        #expect(CredentialRecoveryPolicy.shouldPresent(
            previous: .ready, current: .invalidAPIKey(.elevenLabs), onboardingDismissed: true, force: true
        ))
        #expect(CredentialRecoveryPolicy.shouldPresent(
            previous: .creditsExhausted, current: .missingAPIKey(.elevenLabs), onboardingDismissed: true, force: false
        ))
    }

    @Test("An unreachable check is not a credential problem")
    func uncheckedKeyStaysReady() {
        // Validation could not reach ElevenLabs. Blocking here would strand the
        // user offline with a key that is probably fine.
        #expect(CredentialReadiness(
            provider: .elevenLabs, apiKeyConfigured: true, apiKeyValidity: .unchecked, apiCreditsExhausted: false
        ) == .ready)
    }

    @Test("Only exhausted credits route to the usage panel")
    func routesRecoveryToTheRightPlace() {
        #expect(CredentialReadiness.creditsExhausted.resolvesInUsageSettings)
        #expect(!CredentialReadiness.missingAPIKey(.elevenLabs).resolvesInUsageSettings)
        #expect(!CredentialReadiness.invalidAPIKey(.elevenLabs).resolvesInUsageSettings)
    }

    @Test("Presents a launch-time problem that never changed state")
    func presentsUnchangedProblemOnLaunch() {
        // The stored key was already invalid when Scriber started, so nothing
        // transitions. Without the forced check the user is never told.
        #expect(CredentialRecoveryPolicy.shouldPresent(
            previous: .invalidAPIKey(.elevenLabs),
            current: .invalidAPIKey(.elevenLabs),
            onboardingDismissed: true,
            force: true
        ))
        #expect(!CredentialRecoveryPolicy.shouldPresent(
            previous: .invalidAPIKey(.elevenLabs),
            current: .invalidAPIKey(.elevenLabs),
            onboardingDismissed: true,
            force: false
        ))
        #expect(!CredentialRecoveryPolicy.shouldPresent(
            previous: .ready,
            current: .ready,
            onboardingDismissed: true,
            force: true
        ))
        #expect(!CredentialRecoveryPolicy.shouldPresent(
            previous: .ready,
            current: .invalidAPIKey(.elevenLabs),
            onboardingDismissed: false,
            force: true
        ))
    }
}

@Suite("Groq")
struct GroqProviderTests {
    @Test("Decodes a verbose transcription and turns its language name into a code")
    func decodesVerboseJSON() throws {
        let result = try ScribeClient.decodeGroqResponse(Data(#"""
        {"task":"transcribe","language":"indonesian","duration":2.1,"text":" Halo semua.","segments":[]}
        """#.utf8))
        #expect(result.text == " Halo semua.")
        #expect(result.languageCode == "id")
        #expect(result.languageProbability == nil)
    }

    @Test("Maps Whisper's language names to ISO codes")
    func languageCodes() {
        #expect(GroqTranscription.languageCode("english") == "en")
        #expect(GroqTranscription.languageCode("Japanese") == "ja")
        #expect(GroqTranscription.languageCode("en") == "en")
        #expect(GroqTranscription.languageCode("") == nil)
        #expect(GroqTranscription.languageCode("klingon") == nil)
    }

    @Test("Names Groq, not ElevenLabs, in what the user reads")
    func namesTheProvider() {
        #expect(ScribeError.authentication(.groq).errorDescription
            == "Groq rejected this API key. Check that it is correct and enabled.")
        #expect(ScribeError.rateLimited(.groq).errorDescription == "Groq rate limit exceeded")
        #expect(ScribeError.serviceUnavailable(.groq).errorDescription == "Groq is unavailable")
    }

    @Test("Classifies key checks against Groq's models endpoint")
    func keyValidation() {
        #expect(ScribeClient.groqKeyValidationError(statusCode: 200, data: Data()) == nil)
        #expect(ScribeClient.groqKeyValidationError(statusCode: 401, data: Data())?.invalidatesAPIKey == true)
        #expect(ScribeClient.groqKeyValidationError(statusCode: 403, data: Data())?.invalidatesAPIKey == true)
        #expect(ScribeClient.groqKeyValidationError(statusCode: 429, data: Data())?.retryable == true)
        #expect(ScribeClient.groqKeyValidationError(statusCode: 498, data: Data())?.retryable == true)
        #expect(ScribeClient.groqKeyValidationError(statusCode: 503, data: Data())?.retryable == true)
    }

    @Test("Classifies transcription failures, with no notion of credits")
    func transcriptionErrors() {
        func error(_ status: Int, _ body: String = "") -> ScribeError {
            ScribeClient.transcriptionError(provider: .groq, statusCode: status, data: Data(body.utf8), message: "m")
        }
        #expect(error(401).invalidatesAPIKey)
        #expect(error(403).invalidatesAPIKey)
        #expect(!error(413).retryable)
        #expect(error(429).retryable)
        #expect(error(498).retryable)
        #expect(error(502).retryable)
        // ElevenLabs' quota sentence in a Groq body means nothing to Groq.
        if case .insufficientCredits = error(401, #"{"detail":{"status":"quota_exceeded"}}"#) {
            Issue.record("A Groq rejection was read as exhausted credit")
        }
    }

    @Test("Reads Groq's error body")
    func errorBody() {
        let body = Data(#"""
        {"error":{"message":"Invalid API Key","type":"invalid_request_error","code":"invalid_api_key"}}
        """#.utf8)
        #expect(ScribeClient.errorMessage(data: body) == "Invalid API Key")
        #expect(ScribeClient.errorMarker(data: body) == "invalid_api_key")
    }

    @Test("Credits never block a provider that has none")
    func noCreditsForGroq() {
        #expect(CredentialReadiness(
            provider: .groq, apiKeyConfigured: true, apiKeyValidity: .valid, apiCreditsExhausted: true
        ) == .ready)
        #expect(CredentialReadiness(
            provider: .groq, apiKeyConfigured: false, apiKeyValidity: .unchecked, apiCreditsExhausted: false
        ) == .missingAPIKey(.groq))
        #expect(CredentialReadiness.invalidAPIKey(.groq).title == "Groq API key is invalid")
    }

    @Test("Each provider owns its models, recommended first")
    func models() {
        #expect(TranscriptionProvider.elevenLabs.models == [.scribeV3])
        #expect(TranscriptionProvider.groq.recommendedModel == .whisperLargeV3)
        #expect(TranscriptionModel.whisperLargeV3Turbo.provider == .groq)
        #expect(TranscriptionModel.whisperLargeV3.rawValue == "whisper-large-v3")
        #expect(TranscriptionModel.whisperLargeV3Turbo.rawValue == "whisper-large-v3-turbo")
    }
}

@Suite("Credential persistence")
struct CredentialPersistenceTests {
    @Test("Saves, trims, and updates the login credential")
    func savesAndUpdatesLoginCredential() throws {
        let backend = FakeCredentialStorageBackend()
        let store = VerifiedCredentialStore(backend: backend, policy: .loginKeychain)

        try store.save("  first-key \n")
        #expect(backend.values[.legacy] == "first-key")
        try store.save("second-key")
        #expect(backend.values[.legacy] == "second-key")
        #expect(backend.readCounts[.dataProtection, default: 0] == 0)
        #expect(backend.deleteCounts[.dataProtection, default: 0] == 0)
    }

    @Test("Rejects a save when login readback is missing")
    func rejectsMissingReadback() {
        let backend = FakeCredentialStorageBackend()
        backend.discardWrites.insert(.legacy)
        let store = VerifiedCredentialStore(backend: backend, policy: .loginKeychain)

        #expect(throws: CredentialStoreError.persistenceVerificationFailed) {
            try store.save("valid-key")
        }
    }

    @Test("Rejects a save when login readback differs")
    func rejectsMismatchedReadback() {
        let backend = FakeCredentialStorageBackend()
        backend.writeReplacements[.legacy] = "different-key"
        let store = VerifiedCredentialStore(backend: backend, policy: .loginKeychain)

        #expect(throws: CredentialStoreError.persistenceVerificationFailed) {
            try store.save("valid-key")
        }
    }

    @Test("Migrates a legacy credential into protected storage")
    func migratesLegacyCredential() throws {
        let backend = FakeCredentialStorageBackend(values: [.legacy: "legacy-key"])
        let store = VerifiedCredentialStore(backend: backend, policy: .dataProtectionKeychain)

        #expect(try store.read() == "legacy-key")
        #expect(backend.values[.dataProtection] == "legacy-key")
        #expect(backend.values[.legacy] == nil)
        #expect(backend.deleteCounts[.legacy] == 1)
    }

    @Test("Restores protected storage if legacy cleanup removes it")
    func restoresAfterDestructiveLegacyCleanup() throws {
        let backend = FakeCredentialStorageBackend(values: [.legacy: "legacy-key"])
        backend.legacyDeletionAlsoDeletesProtectedValue = true
        let store = VerifiedCredentialStore(backend: backend, policy: .dataProtectionKeychain)

        #expect(try store.read() == "legacy-key")
        #expect(backend.values[.dataProtection] == "legacy-key")
        #expect(backend.values[.legacy] == nil)
        #expect(backend.protectedWriteCount == 2)
    }

    @Test("A replacement supersedes and removes a stale legacy credential")
    func replacementSupersedesLegacyCredential() throws {
        let backend = FakeCredentialStorageBackend(values: [
            .dataProtection: "old-protected-key",
            .legacy: "stale-legacy-key",
        ])
        let store = VerifiedCredentialStore(backend: backend, policy: .dataProtectionKeychain)

        try store.save("replacement-key")
        #expect(backend.values[.dataProtection] == "replacement-key")
        #expect(backend.values[.legacy] == nil)
        #expect(backend.deleteCounts[.legacy] == 1)
    }

    @Test("Login-mode deletion never touches protected storage")
    func deletesOnlyLoginCredential() throws {
        let backend = FakeCredentialStorageBackend(values: [
            .dataProtection: "protected-key",
            .legacy: "legacy-key",
        ])
        let store = VerifiedCredentialStore(backend: backend, policy: .loginKeychain)

        try store.save("  \n")
        #expect(backend.values[.dataProtection] == "protected-key")
        #expect(backend.values[.legacy] == nil)
        #expect(backend.deleteCounts[.dataProtection, default: 0] == 0)
        #expect(backend.deleteCounts[.legacy] == 1)
    }
}

private final class FakeCredentialStorageBackend: CredentialStorageBackend, @unchecked Sendable {
    var values: [CredentialStorageDomain: String]
    var readCounts: [CredentialStorageDomain: Int] = [:]
    var deleteCounts: [CredentialStorageDomain: Int] = [:]
    var discardWrites: Set<CredentialStorageDomain> = []
    var writeReplacements: [CredentialStorageDomain: String] = [:]
    var legacyDeletionAlsoDeletesProtectedValue = false
    private(set) var protectedWriteCount = 0

    init(values: [CredentialStorageDomain: String] = [:]) {
        self.values = values
    }

    func read(from domain: CredentialStorageDomain) throws -> String? {
        readCounts[domain, default: 0] += 1
        return values[domain]
    }

    func write(_ value: String, to domain: CredentialStorageDomain) throws {
        if domain == .dataProtection {
            protectedWriteCount += 1
        }
        guard !discardWrites.contains(domain) else { return }
        values[domain] = writeReplacements[domain] ?? value
    }

    func delete(from domain: CredentialStorageDomain) throws {
        deleteCounts[domain, default: 0] += 1
        values[domain] = nil
        if domain == .legacy, legacyDeletionAlsoDeletesProtectedValue {
            values[.dataProtection] = nil
        }
    }
}

@Suite("Retained audio retention")
struct RetainedAudioRetentionPolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private let period = RetainedAudioRetention.sevenDays.period!

    @Test("Expires only at the full retention period")
    func retentionBoundary() {
        #expect(!RetainedAudioRetentionPolicy.hasExpired(
            createdAt: now.addingTimeInterval(-period + 1), retention: .sevenDays, now: now
        ))
        #expect(RetainedAudioRetentionPolicy.hasExpired(
            createdAt: now.addingTimeInterval(-period), retention: .sevenDays, now: now
        ))
        #expect(!RetainedAudioRetentionPolicy.hasExpired(
            createdAt: now, retention: .sevenDays, now: now
        ))
    }

    @Test("A longer period keeps what a shorter one would have taken")
    func longerPeriodKeepsWhatShorterTakes() {
        let createdAt = now.addingTimeInterval(-period)
        #expect(!RetainedAudioRetentionPolicy.hasExpired(
            createdAt: createdAt, retention: .thirtyDays, now: now
        ))
        #expect(!RetainedAudioRetentionPolicy.hasExpired(
            createdAt: .distantPast, retention: .never, now: now
        ))
    }

    @Test("Never keeps everything, including a recording that went missing")
    func neverKeepsEverything() {
        #expect(RetainedAudioRetentionPolicy.disposition(
            createdAt: .distantPast,
            retention: .never,
            retainedAudioPath: "recording.m4a",
            retainedAudioExistsOnDisk: false,
            now: now
        ) == .keep)
        #expect(RetainedAudioRetentionPolicy.disposition(
            createdAt: .distantPast,
            retention: .never,
            retainedAudioPath: nil,
            retainedAudioExistsOnDisk: nil,
            now: now
        ) == .keep)
    }

    @Test("Keeps a dictation whose recording is still worth retrying")
    func keepsRetryableDictation() {
        #expect(RetainedAudioRetentionPolicy.disposition(
            createdAt: now.addingTimeInterval(-60),
            retention: .sevenDays,
            retainedAudioPath: "recording.m4a",
            retainedAudioExistsOnDisk: true,
            now: now
        ) == .keep)
    }

    @Test("Takes the recording and the entry together at the period")
    func discardsExpiredDictationWithItsAudio() {
        #expect(RetainedAudioRetentionPolicy.disposition(
            createdAt: now.addingTimeInterval(-period),
            retention: .sevenDays,
            retainedAudioPath: "recording.m4a",
            retainedAudioExistsOnDisk: true,
            now: now
        ) == .deleteAudioAndDiscardEntry)
    }

    @Test("Drops a row offering a Retry whose recording is gone")
    func discardsDictationWhoseAudioVanished() {
        #expect(RetainedAudioRetentionPolicy.disposition(
            createdAt: now.addingTimeInterval(-60),
            retention: .sevenDays,
            retainedAudioPath: "recording.m4a",
            retainedAudioExistsOnDisk: false,
            now: now
        ) == .discardEntry)
    }

    @Test("Keeps every row when the audio directory cannot be read")
    func keepsEverythingWhenTheDirectoryIsUnreadable() {
        #expect(RetainedAudioRetentionPolicy.disposition(
            createdAt: now.addingTimeInterval(-60),
            retention: .sevenDays,
            retainedAudioPath: "recording.m4a",
            retainedAudioExistsOnDisk: nil,
            now: now
        ) == .keep)
    }

    @Test("A dictation with no recording waits out the same period")
    func audiolessDictationWaitsOutThePeriod() {
        #expect(RetainedAudioRetentionPolicy.disposition(
            createdAt: now.addingTimeInterval(-60),
            retention: .sevenDays,
            retainedAudioPath: nil,
            retainedAudioExistsOnDisk: nil,
            now: now
        ) == .keep)
        #expect(RetainedAudioRetentionPolicy.disposition(
            createdAt: now.addingTimeInterval(-period),
            retention: .sevenDays,
            retainedAudioPath: nil,
            retainedAudioExistsOnDisk: nil,
            now: now
        ) == .discardEntry)
    }

    @Test("Carries the replaced toggle's answer across, without inventing 30 days")
    func migratesFromTheToggle() {
        #expect(RetainedAudioRetention.migrating(fromDeletesExpiredRetainedAudio: true) == .sevenDays)
        #expect(RetainedAudioRetention.migrating(fromDeletesExpiredRetainedAudio: false) == .never)
    }
}

@Suite("Orphaned audio import")
struct OrphanedAudioImportPolicyTests {
    private let recordingID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private var relativePath: String { "\(recordingID.uuidString).m4a" }

    @Test("Imports a recording no dictation can account for")
    func importsUnknownRecording() {
        #expect(OrphanedAudioImportPolicy.shouldImport(
            recordingID: recordingID,
            relativePath: relativePath,
            knownRecordIDs: [],
            referencedAudioPaths: []
        ))
    }

    @Test("Never reimports audio a dictation already references")
    func skipsReferencedRecording() {
        #expect(!OrphanedAudioImportPolicy.shouldImport(
            recordingID: recordingID,
            relativePath: relativePath,
            knownRecordIDs: [recordingID],
            referencedAudioPaths: [relativePath]
        ))
    }

    @Test("Never reimports audio left behind by a succeeded dictation")
    func protectsSavedTranscriptFromUpsert() {
        // The record dropped its audio reference after saving its transcript, but
        // deleting the file failed. Reimporting would upsert over that record.
        #expect(!OrphanedAudioImportPolicy.shouldImport(
            recordingID: recordingID,
            relativePath: relativePath,
            knownRecordIDs: [recordingID],
            referencedAudioPaths: []
        ))
    }
}

@Suite("Transcript content")
struct TranscriptContentTests {
    @Test("Rejects empty and punctuation-only results")
    func rejectsNoWords() {
        #expect(TranscriptContent.normalized("   \n") == nil)
        #expect(TranscriptContent.normalized("... — !") == nil)
    }

    @Test("Trims a transcript containing words")
    func normalizesWords() {
        #expect(TranscriptContent.normalized("  Hello, world. \n") == "Hello, world.")
    }
}

@Suite("Audio input policy")
struct AudioInputPolicyTests {
    @Test("Prefers a built-in microphone on first launch")
    func prefersBuiltInInput() {
        let devices = [
            AudioInputDeviceDescriptor(id: "usb", name: "USB Microphone", isBuiltIn: false),
            AudioInputDeviceDescriptor(id: "built-in", name: "MacBook Microphone", isBuiltIn: true),
        ]
        #expect(AudioInputSelection.initialSelection(from: devices) == .device(id: "built-in", name: "MacBook Microphone"))
        #expect(AudioInputSelection.initialSelection(from: []) == .automatic)
    }

    @Test("Uses a low, monotonic signal threshold")
    func signalThreshold() {
        #expect(!AudioSignal.isDetected(decibels: -80))
        #expect(!AudioSignal.isDetected(decibels: AudioSignal.detectionThreshold))
        #expect(AudioSignal.isDetected(decibels: -59.9))
        #expect(AudioSignal.normalized(decibels: -80) == 0)
        #expect(AudioSignal.normalized(decibels: -30) < AudioSignal.normalized(decibels: -10))
        #expect(AudioSignal.normalized(decibels: 0) == 1)
    }

    @Test("Other audio stays muted through a Bluetooth headset leaving call mode")
    func bluetoothInputHoldsTheMuteLonger() {
        #expect(OtherAudioMutePolicy.restoreDelay(afterBluetoothInput: false) == 0.2)
        #expect(OtherAudioMutePolicy.restoreDelay(afterBluetoothInput: true) == 2)
    }
}

@Suite("Text input target policy")
struct TextInputTargetPolicyTests {
    @Test("Accepts standard text roles without writable Accessibility values")
    func acceptsStandardTextRoles() {
        #expect(TextInputTargetPolicy.accepts(
            role: "AXTextArea",
            subrole: nil,
            selectedTextSettable: false,
            exposesCharacterCount: false,
            enabled: true
        ))
        #expect(TextInputTargetPolicy.accepts(
            role: "AXTextField",
            subrole: "AXSearchField",
            selectedTextSettable: false,
            exposesCharacterCount: false,
            enabled: nil
        ))
    }

    @Test("Accepts custom controls that expose editable character counts")
    func acceptsCustomEditableControls() {
        #expect(TextInputTargetPolicy.accepts(
            role: "AXGroup",
            subrole: nil,
            selectedTextSettable: false,
            exposesCharacterCount: true,
            enabled: true
        ))
    }

    @Test("Accepts web controls that explicitly report editability")
    func acceptsExplicitlyEditableWebControls() {
        #expect(TextInputTargetPolicy.accepts(
            role: "AXGroup",
            subrole: nil,
            selectedTextSettable: false,
            exposesCharacterCount: false,
            explicitlyEditable: true,
            enabled: true
        ))
    }

    @Test("Rejects secure, disabled, and non-text controls")
    func rejectsUnsafeTargets() {
        #expect(!TextInputTargetPolicy.accepts(
            role: "AXTextField",
            subrole: "AXSecureTextField",
            selectedTextSettable: true,
            exposesCharacterCount: true,
            enabled: true
        ))
        #expect(!TextInputTargetPolicy.accepts(
            role: "AXTextArea",
            subrole: nil,
            selectedTextSettable: true,
            exposesCharacterCount: true,
            enabled: false
        ))
        #expect(!TextInputTargetPolicy.accepts(
            role: "AXButton",
            subrole: nil,
            selectedTextSettable: false,
            exposesCharacterCount: false,
            enabled: true
        ))
    }
}

@Suite("Shortcut tap")
struct ShortcutTapMachineTests {
    /// The chord that wedged the machine: Hold bound to a key, not a bare
    /// modifier. Only a keyed chord auto-repeats, which is why the default `Fn`
    /// configuration never showed any of this.
    private let keyedHold = ShortcutChord(modifiers: [.command, .shift], keyCode: 2)

    /// Past `tapThreshold`, so a release at this time reads as a hold.
    private let heldLongEnough: TimeInterval = 1

    private func machine(dictation: ShortcutChord) -> ShortcutTapMachine {
        ShortcutTapMachine(dictation: dictation)
    }

    private func down(
        _ keyCode: UInt16,
        _ modifiers: KeyModifiers,
        repeating: Bool = false,
        at timestamp: TimeInterval = 0
    ) -> ShortcutTapInput {
        ShortcutTapInput(
            kind: .keyDown, keyCode: keyCode, modifiers: modifiers,
            isRepeat: repeating, timestamp: timestamp
        )
    }

    private func up(
        _ keyCode: UInt16,
        _ modifiers: KeyModifiers,
        at timestamp: TimeInterval = 1
    ) -> ShortcutTapInput {
        ShortcutTapInput(kind: .keyUp, keyCode: keyCode, modifiers: modifiers, timestamp: timestamp)
    }

    private func flags(_ modifiers: KeyModifiers, at timestamp: TimeInterval = 0) -> ShortcutTapInput {
        ShortcutTapInput(kind: .flagsChanged, keyCode: 0, modifiers: modifiers, timestamp: timestamp)
    }

    @Test("A held chord's auto-repeat starts one recording, not eleven")
    func heldChordStartsOnce() {
        var machine = machine(dictation: keyedHold)
        var starts = 0

        if machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false)
            .effects.contains(.action(.pressed)) { starts += 1 }
        machine.setMode(.held)
        for _ in 0..<10 {
            if machine.handle(down(2, [.command, .shift], repeating: true), pillConsumesEscape: false)
                .effects.contains(.action(.pressed)) { starts += 1 }
        }

        #expect(starts == 1)
    }

    @Test("A typing cancel cannot be restarted by the chord still being held")
    func canceledHoldDoesNotRestartItself() {
        var machine = machine(dictation: keyedHold)
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false).effects == [.action(.pressed)])
        machine.setMode(.held)
        #expect(machine.handle(down(2, [.command, .shift], repeating: true), pillConsumesEscape: false).effects.isEmpty)

        // What `cancelRecording` does: it clears the latch. If that re-opens the
        // start guard, the next repeat begins a whole new recording and the one
        // after cancels it again, at the key-repeat rate, forever.
        machine.setMode(.idle)
        #expect(machine.handle(down(2, [.command, .shift], repeating: true), pillConsumesEscape: false).effects.isEmpty)

        // Releasing and pressing again is still how you start the next one.
        _ = machine.handle(up(2, [.command, .shift], at: heldLongEnough), pillConsumesEscape: false)
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false).effects == [.action(.pressed)])
    }

    /// The dictation before this one is still delivering when the next press
    /// latches, so its `returnToIdle` reaches `setMode(.idle)` afterwards. A mode
    /// change that cleared the latch took this release with it, and the recording
    /// it belonged to ran on with nothing able to stop it — reproduced by hand by
    /// starting a hold at the moment the previous transcript landed.
    @Test("A hold latched before the previous dictation goes idle still stops")
    func holdSurvivesLateIdle() {
        var machine = machine(dictation: keyedHold)
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false).effects == [.action(.pressed)])

        machine.setMode(.idle)

        #expect(
            machine.handle(up(2, [.command, .shift], at: heldLongEnough), pillConsumesEscape: false)
                .effects == [.action(.releasedAfterHold)]
        )
    }

    @Test("The held chord's repeats never reach the app in front")
    func heldChordRepeatsAreSwallowed() {
        var machine = machine(dictation: keyedHold)
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false).suppressesEvent)
        machine.setMode(.held)
        for _ in 0..<3 {
            #expect(machine.handle(down(2, [.command, .shift], repeating: true), pillConsumesEscape: false).suppressesEvent)
        }
        #expect(machine.handle(up(2, [.command, .shift]), pillConsumesEscape: false).suppressesEvent)
    }

    @Test("The hold chord is not typing")
    func heldChordIsNotTyping() {
        var machine = machine(dictation: keyedHold)
        _ = machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false)
        machine.setMode(.held)

        let outcome = machine.handle(down(2, [.command, .shift], repeating: true), pillConsumesEscape: false)
        #expect(!outcome.effects.contains(.nonModifierKeyDown))
    }

    @Test("Any other key while held still counts as typing")
    func otherKeysStillCountAsTyping() {
        var machine = machine(dictation: keyedHold)
        _ = machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false)
        machine.setMode(.held)

        let outcome = machine.handle(down(0, []), pillConsumesEscape: false)
        #expect(outcome.effects == [.nonModifierKeyDown])
        #expect(!outcome.suppressesEvent)
    }

    @Test("Letting go quickly asks for hands-free; holding on does not")
    func tapAndHoldAreTold() {
        var machine = machine(dictation: .defaultDictation)
        #expect(machine.handle(flags([.function], at: 0), pillConsumesEscape: false)
            .effects == [.action(.pressed)])
        #expect(machine.handle(flags([], at: 0.1), pillConsumesEscape: false)
            .effects == [.action(.releasedAsTap)])

        _ = machine.handle(flags([.function], at: 10), pillConsumesEscape: false)
        #expect(machine.handle(flags([], at: 11), pillConsumesEscape: false)
            .effects == [.action(.releasedAfterHold)])
    }

    /// On the threshold is a hold. Recording has already started either way, so
    /// the only thing this decides is whether letting go also stops it.
    @Test("The tap threshold is a floor, not a gap")
    func tapThresholdBoundary() {
        let threshold = DictationShortcutTiming.tapThreshold
        var machine = machine(dictation: .defaultDictation)

        _ = machine.handle(flags([.function], at: 0), pillConsumesEscape: false)
        #expect(machine.handle(flags([], at: threshold - 0.001), pillConsumesEscape: false)
            .effects == [.action(.releasedAsTap)])

        _ = machine.handle(flags([.function], at: 10), pillConsumesEscape: false)
        #expect(machine.handle(flags([], at: 10 + threshold), pillConsumesEscape: false)
            .effects == [.action(.releasedAfterHold)])
    }

    /// The whole point of the pivot: one chord starts a hands-free recording and
    /// the same chord stops it, with no second binding to discover.
    @Test("A tap starts hands-free and the next press stops it")
    func handsFreeRoundTrip() {
        var machine = machine(dictation: .defaultDictation)
        _ = machine.handle(flags([.function], at: 0), pillConsumesEscape: false)
        #expect(machine.handle(flags([], at: 0.1), pillConsumesEscape: false)
            .effects == [.action(.releasedAsTap)])
        machine.setMode(.locked)

        #expect(machine.handle(flags([.function], at: 5), pillConsumesEscape: false)
            .effects == [.action(.pressed)])
        #expect(ShortcutAction.pressed.stopsRecording(mode: .locked))
    }

    @Test("A press and its release survive a mode that has not caught up")
    func releaseArrivesBeforeTheModeDoes() {
        var machine = machine(dictation: .defaultDictation)
        #expect(machine.handle(flags([.function]), pillConsumesEscape: false).effects == [.action(.pressed)])

        // No `setMode`: the press reaches the coordinator a run-loop turn later, and
        // a release landing first must not be dropped — that leaves a recording
        // running with nothing left to stop it.
        #expect(machine.handle(flags([], at: heldLongEnough), pillConsumesEscape: false)
            .effects == [.action(.releasedAfterHold)])
    }

    @Test("A second press before the mode catches up starts nothing")
    func secondPressStartsNothing() {
        var machine = machine(dictation: keyedHold)
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false).effects == [.action(.pressed)])
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false).effects.isEmpty)
    }

    @Test("Escape is consumed only while a pill wants it")
    func escapeFollowsThePill() {
        var machine = machine(dictation: .defaultDictation)

        let ignored = machine.handle(down(53, []), pillConsumesEscape: false)
        #expect(!ignored.suppressesEvent)
        #expect(ignored.effects.isEmpty)

        let taken = machine.handle(down(53, []), pillConsumesEscape: true)
        #expect(taken.suppressesEvent)
        #expect(taken.effects == [.action(.cancel)])

        // Holding Escape must not queue a cancel per repeat.
        let repeated = machine.handle(down(53, [], repeating: true), pillConsumesEscape: true)
        #expect(repeated.suppressesEvent)
        #expect(repeated.effects.isEmpty)
    }

    @Test("Suspended matching passes every key through")
    func suspendedMatchingPassesEverythingThrough() {
        var machine = machine(dictation: keyedHold)
        machine.setMatchingSuspended(true, for: .settingsRecorder)

        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false) == .passedThrough)
        #expect(machine.handle(down(49, [.function]), pillConsumesEscape: false) == .passedThrough)
        #expect(machine.handle(flags([.function]), pillConsumesEscape: false) == .passedThrough)
        #expect(machine.handle(down(53, []), pillConsumesEscape: true) == .passedThrough)
    }

    /// A chord with a key in it is swallowed by the tap, so setup's shortcut step
    /// cannot see its own test press while matching is live. Both surfaces that
    /// suspend it can be open at once, and the one that finishes first must not
    /// speak for the other.
    @Test("Matching resumes only once every reason has cleared")
    func matchingResumesOnlyWhenEveryReasonClears() {
        var machine = machine(dictation: keyedHold)
        machine.setMatchingSuspended(true, for: .setupBeforeDictationStep)
        machine.setMatchingSuspended(true, for: .settingsRecorder)

        machine.setMatchingSuspended(false, for: .settingsRecorder)
        #expect(machine.isMatchingSuspended)
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false) == .passedThrough)

        machine.setMatchingSuspended(false, for: .setupBeforeDictationStep)
        #expect(!machine.isMatchingSuspended)
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false)
            .effects == [.action(.pressed)])
    }

    /// Clearing a reason that was never set must not resume matching under the
    /// one that is: the step's own teardown runs on routes where it never ran.
    @Test("Clearing a reason that was never set changes nothing")
    func clearingAnUnsetReasonChangesNothing() {
        var machine = machine(dictation: keyedHold)
        machine.setMatchingSuspended(true, for: .setupBeforeDictationStep)

        machine.setMatchingSuspended(false, for: .settingsRecorder)
        #expect(machine.isMatchingSuspended)
        #expect(machine.handle(down(2, [.command, .shift]), pillConsumesEscape: false) == .passedThrough)
    }

    @Test("A modifier-only chord presses and releases exactly once")
    func modifierOnlyChordStillWorks() {
        var machine = machine(dictation: .defaultDictation)
        #expect(machine.handle(flags([.function], at: 0), pillConsumesEscape: false)
            .effects == [.action(.pressed)])
        machine.setMode(.held)
        #expect(machine.handle(flags([.function], at: 0.5), pillConsumesEscape: false).effects.isEmpty)
        #expect(machine.handle(flags([], at: heldLongEnough), pillConsumesEscape: false)
            .effects == [.action(.releasedAfterHold)])
        #expect(machine.handle(flags([], at: 2), pillConsumesEscape: false).effects.isEmpty)
    }

    /// A keyed chord can shed a modifier before its key comes up, and that ends
    /// the hold — otherwise the recording outlives the chord that started it.
    @Test("Releasing a modifier ends a keyed chord's hold")
    func keyedChordReleasesOnModifier() {
        var machine = machine(dictation: keyedHold)
        _ = machine.handle(down(2, [.command, .shift], at: 0), pillConsumesEscape: false)
        machine.setMode(.held)
        #expect(machine.handle(flags([.command], at: heldLongEnough), pillConsumesEscape: false)
            .effects == [.action(.releasedAfterHold)])
    }
}

@Suite("Sided modifiers")
struct SidedModifierTests {
    private let rightOption = ShortcutChord(modifiers: [.option], keyCode: nil, modifierKeyCodes: [61])

    /// The flags say Option is down and never which Option, so the side has to
    /// come from the key that changed them.
    @Test("A sided chord answers only to its own key")
    func onlyItsOwnKey() {
        let matcher = ShortcutMatcher(dictation: rightOption)
        #expect(matcher.matches(modifiers: [.option], keyCode: nil, heldKeys: [61]))
        #expect(!matcher.matches(modifiers: [.option], keyCode: nil, heldKeys: [58]))
    }

    @Test("A chord with no side still answers to either key")
    func sidelessTakesBoth() {
        let matcher = ShortcutMatcher(dictation: ShortcutChord(modifiers: [.control, .option], keyCode: nil))
        #expect(matcher.matches(modifiers: [.control, .option], keyCode: nil, heldKeys: [59, 58]))
        #expect(matcher.matches(modifiers: [.control, .option], keyCode: nil, heldKeys: [62, 61]))
    }

    /// Sides mean nothing once an ordinary key is in the chord: which ⇧ a hand
    /// reaches for while typing ⌃⇧D is not a choice anyone makes.
    @Test("Sides are dropped once the chord contains a key")
    func sidesDroppedOnKeyedChords() {
        #expect(ShortcutChord(modifiers: [.option], keyCode: nil, modifierKeyCodes: [61]).isSided)
        #expect(!ShortcutChord(modifiers: [.option], keyCode: 2, modifierKeyCodes: [61]).isSided)
    }

    /// A MacBook has no right ⌃ at all, and right ⇧ types capitals all day.
    /// Naming sides for those would invent a distinction the keyboard does not
    /// make — and would show `⌃+⌥` as "Left ⌃+Left ⌥" while `fn+⌃+⌥` stayed
    /// plain, which is the same chord family described two different ways.
    @Test("Only ⌘ and ⌥ carry sides")
    func onlyCommandAndOptionAreSided() {
        #expect(ShortcutChord(modifiers: [.command, .option], keyCode: nil, modifierKeyCodes: [54, 61]).isSided)
        #expect(!ShortcutChord(modifiers: [.control, .option], keyCode: nil, modifierKeyCodes: [59, 61]).isSided)
        #expect(!ShortcutChord(modifiers: [.shift], keyCode: nil, modifierKeyCodes: [60]).isSided)
        #expect(!ShortcutChord(modifiers: [.function, .option], keyCode: nil, modifierKeyCodes: [61]).isSided)

        // And so the two describe themselves the same way.
        #expect(ShortcutChord(modifiers: [.control, .option], keyCode: nil, modifierKeyCodes: [59, 61]).displayName == "⌃+⌥")
        #expect(ShortcutChord(modifiers: [.function, .control, .option], keyCode: nil).displayName == "fn+⌃+⌥")
    }

    /// Binding a ⌘ combination starts a recording on the way into every ⌘⌥I and
    /// ⌘⇧4. On the right it clears all of them, for the same reason a lone
    /// Right ⌘ does.
    @Test("A ⌘ combination is refused unless it is entirely right-handed")
    func commandCombinationsNeedTheRightHand() {
        let bothRight = ShortcutChord(modifiers: [.command, .option], keyCode: nil, modifierKeyCodes: [54, 61])
        let bothLeft = ShortcutChord(modifiers: [.command, .option], keyCode: nil, modifierKeyCodes: [55, 58])
        let oneOfEach = ShortcutChord(modifiers: [.command, .option], keyCode: nil, modifierKeyCodes: [55, 61])

        #expect(ReservedShortcuts.refusal(for: bothRight) == nil)
        #expect(ReservedShortcuts.reserves(bothLeft))
        #expect(ReservedShortcuts.reserves(oneOfEach))
        // ⌃ and ⇧ have no right-hand answer, so these are simply refused.
        #expect(ReservedShortcuts.reserves(ShortcutChord(modifiers: [.command, .shift], keyCode: nil)))
        #expect(ReservedShortcuts.reserves(ShortcutChord(modifiers: [.command, .control], keyCode: nil)))
        // Combinations without ⌘ are unaffected, including the no-fn suggestion.
        #expect(ReservedShortcuts.refusal(for: ShortcutChord(modifiers: [.control, .option], keyCode: nil)) == nil)
        #expect(ReservedShortcuts.refusal(for: SuggestedShortcuts.withoutFunctionKey) == nil)
    }

    /// The reason this exists: a chord of two right-hand modifiers is the best
    /// free trigger on a keyboard with no `fn`, and it has to refuse the pair of
    /// left twins that report identical flags.
    @Test("Right ⌘+Right ⌥ refuses Left ⌘+Left ⌥")
    func twoSidedChordRefusesTheLeftPair() {
        let bothRight = ShortcutChord(modifiers: [.command, .option], keyCode: nil, modifierKeyCodes: [54, 61])
        let matcher = ShortcutMatcher(dictation: bothRight)
        let flags: KeyModifiers = [.command, .option]

        #expect(matcher.matches(modifiers: flags, keyCode: nil, heldKeys: [54, 61]))
        #expect(!matcher.matches(modifiers: flags, keyCode: nil, heldKeys: [55, 58]))
        // One of each is not the chord either.
        #expect(!matcher.matches(modifiers: flags, keyCode: nil, heldKeys: [55, 61]))
        #expect(bothRight.displayName == "Right ⌘+Right ⌥")
    }

    /// Every key of a two-sided chord has to be watched: letting go of one is
    /// the end of the hold even while the other keeps its flag set.
    @Test("A two-sided chord ends when either of its keys comes up")
    func twoSidedChordReleasesOnEitherKey() {
        var machine = ShortcutTapMachine(
            dictation: ShortcutChord(modifiers: [.command, .option], keyCode: nil, modifierKeyCodes: [54, 61])
        )
        func flags(_ keyCode: UInt16, _ modifiers: KeyModifiers, at t: TimeInterval) -> ShortcutTapInput {
            ShortcutTapInput(kind: .flagsChanged, keyCode: keyCode, modifiers: modifiers, timestamp: t)
        }
        _ = machine.handle(flags(54, [.command], at: 0), pillConsumesEscape: false)
        #expect(machine.handle(flags(61, [.command, .option], at: 0.1), pillConsumesEscape: false)
            .effects == [.action(.pressed)])
        machine.setMode(.held)

        // Left Option goes down as well: both flags stay set, and so does the hold.
        #expect(machine.handle(flags(58, [.command, .option], at: 0.5), pillConsumesEscape: false)
            .effects.isEmpty)
        // Right Option comes up while the left one still reports Option down.
        #expect(machine.handle(flags(61, [.command, .option], at: 1), pillConsumesEscape: false)
            .effects == [.action(.releasedAfterHold)])
    }

    @Test("Held keys track presses and releases through a twin")
    func heldKeysFollowTheTwin() {
        var held = HeldModifierKeys()
        held.observe(keyCode: 61, modifiers: [.option])
        #expect(held.keys == [61])
        held.observe(keyCode: 58, modifiers: [.option])
        #expect(held.keys == [61, 58])
        // The right one comes up; the left keeps the flag set.
        held.observe(keyCode: 61, modifiers: [.option])
        #expect(held.keys == [58])
        // The flag clears, so nothing can still be down.
        held.observe(keyCode: 58, modifiers: [])
        #expect(held.keys.isEmpty)
    }

    /// Keys pressed before the tap was armed are never seen going down, so a
    /// flag that has since cleared is the only proof they came up.
    @Test("A key never seen pressed is dropped once its flag clears")
    func heldKeysSelfHeal() {
        var held = HeldModifierKeys()
        held.observe(keyCode: 61, modifiers: [.option])
        held.observe(keyCode: 55, modifiers: [.command])
        #expect(held.keys == [55])
    }

    @Test("Right Command and Right Option are bindable alone; their left twins are not")
    func onlyTheRightTwinsAreFree() {
        for modifier in [KeyModifiers.command, .option] {
            let right = ShortcutChord(modifiers: modifier, keyCode: nil, modifierSide: .right)
            let left = ShortcutChord(modifiers: modifier, keyCode: nil, modifierSide: .left)
            #expect(ReservedShortcuts.refusal(for: right) == nil)
            #expect(ReservedShortcuts.reserves(left))
        }
        // Shift is how every capital is typed and Control still opens shortcuts,
        // so neither is free on either side.
        for modifier in [KeyModifiers.shift, .control] {
            let right = ShortcutChord(modifiers: modifier, keyCode: nil, modifierSide: .right)
            #expect(ReservedShortcuts.reserves(right))
        }
    }

    /// Refusing a lone left modifier is the one moment someone learns the right
    /// one is available, so the reason has to say so.
    @Test("Refusing a left twin points at the right one")
    func refusalNamesTheAlternative() {
        let left = ShortcutChord(modifiers: [.command], keyCode: nil, modifierSide: .left)
        #expect(ReservedShortcuts.refusal(for: left)?.contains("right") == true)
    }

    @Test("Every offer setup makes is bindable")
    func offersAreBindable() {
        for chord in SuggestedShortcuts.offers {
            #expect(ReservedShortcuts.refusal(for: chord) == nil, "\(chord.displayName) is refused")
        }
        #expect(SuggestedShortcuts.offers.first == .defaultDictation)
    }

    @Test("A sided chord names its side")
    func displayNamesTheSide() {
        #expect(rightOption.displayName == "Right ⌥")
        #expect(ShortcutChord(modifiers: [.command], keyCode: nil, modifierSide: .left).displayName == "Left ⌘")
        #expect(ShortcutChord(modifiers: [.option], keyCode: nil).displayName == "⌥")
    }

    /// The build before this one stored one side for the whole chord. A binding
    /// made there has to keep answering to the key it was bound to.
    @Test("A chord stored with the older single side still names its key")
    func singleSideFormDecodes() throws {
        let stored = Data(#"{"modifiers":1,"modifierSide":"right"}"#.utf8)
        let chord = try JSONDecoder().decode(ShortcutChord.self, from: stored)
        #expect(chord.modifierKeyCodes == [54])
        #expect(chord.displayName == "Right ⌘")
    }

    @Test("A sided chord survives a round trip")
    func sidedChordRoundTrips() throws {
        let chord = ShortcutChord(modifiers: [.command, .option], keyCode: nil, modifierKeyCodes: [54, 61])
        let decoded = try JSONDecoder().decode(
            ShortcutChord.self, from: JSONEncoder().encode(chord)
        )
        #expect(decoded == chord)
    }

    /// Stored chords predate the side, and one decoding as sided would answer to
    /// a key the user never chose.
    @Test("A chord stored before sides existed decodes with none")
    func legacyChordDecodesSideless() throws {
        let stored = Data(#"{"modifiers":2}"#.utf8)
        let chord = try JSONDecoder().decode(ShortcutChord.self, from: stored)
        #expect(chord.modifiers == [.option])
        #expect(!chord.isSided)
    }

    /// The twin holds the flag down, so a release read from the flags alone
    /// never arrives and the recording has nothing to stop it.
    @Test("Holding the left twin cannot strand a recording on the right one")
    func twinDoesNotStrandTheRecording() {
        var machine = ShortcutTapMachine(dictation: rightOption)
        let press = ShortcutTapInput(
            kind: .flagsChanged, keyCode: 61, modifiers: [.option], timestamp: 0
        )
        #expect(machine.handle(press, pillConsumesEscape: false).effects == [.action(.pressed)])
        machine.setMode(.held)

        // The left Option goes down: the flag stays set either way.
        let twin = ShortcutTapInput(
            kind: .flagsChanged, keyCode: 58, modifiers: [.option], timestamp: 0.5
        )
        #expect(machine.handle(twin, pillConsumesEscape: false).effects.isEmpty)

        // The right Option comes back up while the left still holds the flag.
        let release = ShortcutTapInput(
            kind: .flagsChanged, keyCode: 61, modifiers: [.option], timestamp: 1
        )
        #expect(machine.handle(release, pillConsumesEscape: false).effects == [.action(.releasedAfterHold)])
    }

    @Test("The left twin never starts a recording bound to the right one")
    func leftTwinStartsNothing() {
        var machine = ShortcutTapMachine(dictation: rightOption)
        let left = ShortcutTapInput(
            kind: .flagsChanged, keyCode: 58, modifiers: [.option], timestamp: 0
        )
        #expect(machine.handle(left, pillConsumesEscape: false).effects.isEmpty)
    }

    @Test("Capture keeps every side it saw")
    func captureKeepsEverySide() {
        var capture = ModifierChordCaptureState()
        capture.observe([.command], heldKeys: [54])
        #expect(capture.peakChord.modifierKeyCodes == [54])

        capture.observe([.command, .option], heldKeys: [54, 61])
        #expect(capture.peakChord.modifierKeyCodes == [54, 61])
        #expect(capture.peakChord.displayName == "Right ⌘+Right ⌥")
        #expect(ReservedShortcuts.refusal(for: capture.peakChord) == nil)
    }

    /// `fn` has no side at all, so a chord containing it can never name one for
    /// every modifier — and half a chord's sides is not a thing to match on.
    @Test("A chord that cannot name every side is stored unsided")
    func partialSidesAreDropped() {
        var capture = ModifierChordCaptureState()
        capture.observe([.function, .option], heldKeys: [61])
        #expect(!capture.peakChord.isSided)
        #expect(capture.peakChord.modifiers == [.function, .option])
    }
}

@Suite("Setup shortcut suggestion")
struct SuggestedShortcutTests {
    /// Setup prints this as a suggestion, so a refused one would send the user
    /// to record a chord the recorder then rejects.
    @Test("The no-fn suggestion is bindable")
    func suggestionIsBindable() {
        #expect(ReservedShortcuts.refusal(for: SuggestedShortcuts.withoutFunctionKey) == nil)
    }

    /// The entire reason it is suggested.
    @Test("The no-fn suggestion needs no fn key")
    func suggestionAvoidsTheFunctionKey() {
        #expect(!SuggestedShortcuts.withoutFunctionKey.usesFunctionKey)
    }

    @Test("It does not collide with the default it stands in for")
    func suggestionDiffersFromTheDefault() {
        #expect(SuggestedShortcuts.withoutFunctionKey != .defaultDictation)
    }
}

@Suite("Reserved shortcuts")
struct ReservedShortcutsTests {
    private func chord(_ modifiers: KeyModifiers, _ key: String) -> ShortcutChord {
        ShortcutChord(modifiers: modifiers, keyCode: KeyCodeNames.code(for: key))
    }

    @Test("Command with a single key is never bindable")
    func singleCommandIsRefused() {
        for key in ["Q", "W", "H", "M", "C", "V", "X", "Z", "A", "Space", "Tab", "`"] {
            #expect(ReservedShortcuts.reserves(chord([.command], key)), "⌘\(key) should be refused")
        }
        // Bare Command as a modifier-only chord would swallow every Command
        // shortcut on the system.
        #expect(ReservedShortcuts.reserves(ShortcutChord(modifiers: [.command], keyCode: nil)))
    }

    @Test("A single modifier held alone is refused, except fn")
    func loneModifiersAreRefused() {
        for modifier in [KeyModifiers.command, .shift, .control, .option] {
            let chord = ShortcutChord(modifiers: modifier, keyCode: nil)
            #expect(ReservedShortcuts.reserves(chord), "\(chord.displayName) alone should be refused")
        }
        // fn alone is the default dictation binding and must stay bindable.
        #expect(ReservedShortcuts.refusal(for: .defaultDictation) == nil)
        // Two modifiers together are a deliberate chord, not a key someone leans on.
        #expect(ReservedShortcuts.refusal(for: ShortcutChord(modifiers: [.control, .option], keyCode: nil)) == nil)
    }

    @Test("⌘⇧D stays bindable")
    func commandShiftDIsAllowed() {
        // The user uses this one. Nothing in macOS claims it, and the single-Command
        // rule must never be widened to "any chord containing Command".
        #expect(ReservedShortcuts.refusal(for: chord([.command, .shift], "D")) == nil)
    }

    @Test("Named system combinations are refused")
    func systemCombinationsAreRefused() {
        let reserved: [(KeyModifiers, String)] = [
            ([.command, .shift], "3"), ([.command, .shift], "4"), ([.command, .shift], "5"),
            ([.command, .shift], "6"), ([.control, .command, .shift], "4"),
            ([.option, .command], "Space"), ([.control, .command], "Space"),
            ([.control], "Space"), ([.control, .option], "Space"),
            ([.control], "↑"), ([.control], "↓"), ([.control], "←"), ([.control], "→"),
            ([.control], "1"), ([.control], "5"), ([.control], "9"),
            ([.option, .command], "D"),
            ([.control, .command], "Q"), ([.command, .shift], "Q"),
            ([.option, .command, .shift], "Q"), ([.option, .command], "Escape"),
            ([.command, .shift], "W"), ([.control, .command], "F"),
            ([.command], "F5"), ([.option, .command], "F5"), ([.option, .command], "8"),
            ([.option, .command], "="), ([.option, .command], "-"),
            ([.control, .option, .command], "8"),
            ([.control], "F1"), ([.control], "F8"), ([.command], "F1"),
            ([.command, .shift], "/"),
            ([.control], "A"), ([.control], "D"), ([.control], "K"), ([.control], "Y"),
        ]
        for (modifiers, key) in reserved {
            let value = chord(modifiers, key)
            let refusal = ReservedShortcuts.refusal(for: value)
            #expect(refusal != nil, "\(value.displayName) should be refused")
        }
    }

    @Test("A refusal names the chord it is refusing")
    func refusalNamesTheChord() {
        let refusal = ReservedShortcuts.refusal(for: chord([.command, .shift], "4"))
        #expect(refusal?.contains("⇧+⌘+4") == true)
    }

    @Test("Arrow and function chords are refused whichever way macOS spells them")
    func functionFlagIsNormalized() {
        // macOS sets the function modifier on these keys itself, so the chord
        // arrives carrying a modifier the user never pressed.
        #expect(ReservedShortcuts.reserves(chord([.control], "↑")))
        #expect(ReservedShortcuts.reserves(chord([.control, .function], "↑")))
        #expect(ReservedShortcuts.reserves(chord([.control], "F3")))
        #expect(ReservedShortcuts.reserves(chord([.control, .function], "F3")))

        // But the flag is only dropped for those keys. fn⌘Q is not ⌘Q.
        #expect(!ReservedShortcuts.reserves(chord([.function, .command], "Q")))
    }

    @Test("An ordinary chord is allowed")
    func ordinaryChordsAreAllowed() {
        #expect(ReservedShortcuts.refusal(for: .defaultDictation) == nil)
        #expect(ReservedShortcuts.refusal(for: chord([.control, .shift], "D")) == nil)
        #expect(ReservedShortcuts.refusal(for: chord([.option], "R")) == nil)
        #expect(ReservedShortcuts.refusal(for: ShortcutChord(modifiers: [.function, .control, .option], keyCode: nil)) == nil)
    }

    @Test("A stored reserved chord is replaced on load")
    func storedReservedChordIsReplaced() {
        let stored = ShortcutChord(modifiers: [.command], keyCode: KeyCodeNames.code(for: "Q"))
        #expect(ShortcutPreferences.resolve(dictation: stored) == .defaultDictation)
    }

    @Test("An already-valid chord is returned untouched")
    func validChordSurvives() {
        let stored = ShortcutChord(modifiers: [.command, .shift], keyCode: 2)
        #expect(ShortcutPreferences.resolve(dictation: stored) == stored)
    }

    /// Loading replaces an unbindable chord with the default and says nothing, so
    /// every refusal rule added later is a chance to take someone's binding away
    /// on the next launch. These are the shapes people are actually holding.
    @Test("Shortcuts people already have survive a load")
    func establishedChordsSurvive() throws {
        let storedForms = [
            #"{"modifiers":22}"#,                          // fn+⌃+⌥
            #"{"modifiers":6}"#,                            // ⌃+⌥
            #"{"modifiers":16}"#,                           // fn
            #"{"modifiers":1,"modifierSide":"right"}"#,     // Right ⌘, as build 155 wrote it
            #"{"modifiers":2,"modifierKeyCodes":[61]}"#,    // Right ⌥, as build 156 wrote it
        ]
        for form in storedForms {
            let chord = try JSONDecoder().decode(ShortcutChord.self, from: Data(form.utf8))
            #expect(
                ShortcutPreferences.resolve(dictation: chord) == chord,
                "\(chord.displayName) was replaced on load"
            )
        }
    }

    /// A recorded chord is offered as a button to switch back to, so one that is
    /// no longer bindable has to stop being offered rather than sit there binding
    /// what the recorder would refuse.
    @Test("A recorded chord that is no longer bindable stops being offered")
    func unbindableCustomIsDropped() {
        let refused = ShortcutChord(modifiers: [.command, .shift], keyCode: nil)
        #expect(ReservedShortcuts.reserves(refused))
        #expect(ShortcutPreferences.resolve(custom: refused) == nil)

        let fine = ShortcutChord(modifiers: [.control, .option], keyCode: nil)
        #expect(ShortcutPreferences.resolve(custom: fine) == fine)
        #expect(ShortcutPreferences.resolve(custom: nil) == nil)
    }

    /// The one shape that does lose its binding: a ⌘ combination bound before
    /// that was refused. Nothing tells the user, which is the cost of the rule.
    @Test("A newly refused chord is replaced with the default")
    func newlyRefusedChordIsReplaced() throws {
        let stored = try JSONDecoder().decode(
            ShortcutChord.self,
            from: Data(#"{"modifiers":3,"modifierKeyCodes":[55,58]}"#.utf8) // Left ⌘+Left ⌥
        )
        #expect(ReservedShortcuts.reserves(stored))
        #expect(ShortcutPreferences.resolve(dictation: stored) == .defaultDictation)
    }
}

@Suite("Transcription budget")
struct TranscriptionBudgetTests {
    @Test("A short dictation keeps the 90-second budget and 30-second idle timeout")
    func shortDictation() {
        #expect(ScribeClient.transcriptionBudget(forAudioDuration: 5) == 90)
        #expect(ScribeClient.transcriptionBudget(forAudioDuration: 600) == 90)
        #expect(ScribeClient.transcriptionIdleTimeout(forAudioDuration: 5) == 30)
    }

    @Test("A recording at the limit gets time in proportion to its length")
    func recordingAtTheLimit() {
        let limit = RecordingLimit.maximumDuration
        #expect(ScribeClient.transcriptionBudget(forAudioDuration: limit) == 90 * limit / 600)
        #expect(ScribeClient.transcriptionIdleTimeout(forAudioDuration: limit) == 30 * limit / 600)
    }

    @Test("A timeout is retried automatically only for a recording of a minute or less")
    func timeoutRetryStopsForLongRecordings() {
        #expect(!ScribeClient.timeoutEndsAttempts(forAudioDuration: 5))
        #expect(!ScribeClient.timeoutEndsAttempts(forAudioDuration: 60))
        #expect(ScribeClient.timeoutEndsAttempts(forAudioDuration: 61))
        #expect(ScribeClient.timeoutEndsAttempts(forAudioDuration: RecordingLimit.maximumDuration))
    }

    @Test("A warmed connection is used only while it is fresh")
    func warmConnectionExpires() {
        let opened = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(ScribeClient.usesWarmConnection(openedAt: opened, now: opened.addingTimeInterval(5)))
        #expect(ScribeClient.usesWarmConnection(openedAt: opened, now: opened.addingTimeInterval(89)))
        #expect(!ScribeClient.usesWarmConnection(openedAt: opened, now: opened.addingTimeInterval(90)))
        #expect(!ScribeClient.usesWarmConnection(openedAt: opened, now: opened.addingTimeInterval(1_200)))
    }
}

@Suite("Recording timer")
struct RecordingTimerTests {
    @Test("The timer counts up until the limit is a minute away")
    func countsUp() {
        let timer = RecordingLimit.timer(elapsed: 1_139.9, untilLimit: 60)
        #expect(timer == RecordingTimer(seconds: 1_139, isCountdown: false))
    }

    @Test("The last minute counts down from 0:59 to 0:00")
    func countsDownTheLastMinute() {
        #expect(RecordingLimit.timer(elapsed: 1_140, untilLimit: 59.9) == RecordingTimer(seconds: 59, isCountdown: true))
        #expect(RecordingLimit.timer(elapsed: 1_199, untilLimit: 0.5) == RecordingTimer(seconds: 0, isCountdown: true))
        #expect(RecordingLimit.timer(elapsed: 1_200, untilLimit: -0.1) == RecordingTimer(seconds: 0, isCountdown: true))
    }
}

@Suite("Transcription deadline")
struct TranscriptionDeadlineTests {
    @Test("An attempt still running at its deadline is cut off there")
    func cutsOffAtDeadline() async {
        let started = Date()
        var timedOut = false
        do {
            _ = try await ScribeClient.withDeadline(Date().addingTimeInterval(0.2)) {
                try await Task.sleep(for: .seconds(10))
                return 0
            }
        } catch ScribeError.timedOut {
            timedOut = true
        } catch {}
        #expect(timedOut)
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test("An attempt that finishes in time returns its result")
    func returnsInTime() async throws {
        let value = try await ScribeClient.withDeadline(Date().addingTimeInterval(5)) { 42 }
        #expect(value == 42)
    }
}

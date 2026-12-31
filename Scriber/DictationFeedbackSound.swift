import AppKit

enum DictationFeedbackCue: Equatable, Sendable {
    case dictationStarted
    case dictationCanceled
    case dictationDidNotLand
}

@MainActor
protocol DictationFeedbackSoundPlaying: AnyObject {
    func play(_ cue: DictationFeedbackCue)
    func fadeOut()
    func stop()
}

@MainActor
final class DictationFeedbackSoundPlayer: DictationFeedbackSoundPlaying {
    private let startSound: NSSound?
    private let cancelSound: NSSound?
    private let volume: Float
    private var fade: Task<Void, Never>?

    init(volume: Float = 0.75) {
        self.volume = volume
        startSound = NSSound(named: NSSound.Name("Frog"))
        cancelSound = NSSound(named: NSSound.Name("Tink"))
        startSound?.volume = volume
        cancelSound?.volume = volume
    }

    // Known: idle built-in speakers can pop on playback; skipped warm-up to avoid adding latency to every cue.
    func play(_ cue: DictationFeedbackCue) {
        stop()
        switch cue {
        case .dictationStarted:
            _ = startSound?.play()
        case .dictationCanceled:
            // Platform: `NSSound.beep()` is rendered out-of-process, so the active other-audio mute tap silences it;
            // cancellation must play an in-process `NSSound` instead.
            _ = cancelSound?.play()
        case .dictationDidNotLand:
            // Platform: newer macOS alert sounds live outside `/System/Library/Sounds`; use `beep()` to honor user choice.
            NSSound.beep()
        }
    }

    /// Only `startSound` can be cut mid-attack (short presses); ending cues finish unimpeded.
    func fadeOut() {
        guard let startSound, startSound.isPlaying else { return }
        fade?.cancel()
        fade = Task { @MainActor [weak self] in
            let steps = 8
            for step in stride(from: steps - 1, through: 0, by: -1) {
                guard !Task.isCancelled, let self else { return }
                startSound.volume = volume * Float(step) / Float(steps)
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard !Task.isCancelled, let self else { return }
            startSound.stop()
            startSound.volume = volume
        }
    }

    func stop() {
        fade?.cancel()
        fade = nil
        startSound?.stop()
        startSound?.volume = volume
        cancelSound?.stop()
    }
}

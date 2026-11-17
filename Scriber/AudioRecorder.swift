@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import os
#if SWIFT_PACKAGE
import ScriberCore
#endif

enum AudioRecorderError: LocalizedError {
    case microphoneDenied
    case inputUnavailable(String)
    case couldNotStart
    case notRecording
    case didNotFinish

    var errorDescription: String? {
        switch self {
        // These reach the user, on a pill with no recovery to offer, so each says
        // what happened to their dictation rather than what the recorder found.
        // "No recording is active" was here and read as a state machine talking.
        case .microphoneDenied:
            "Microphone access is required."
        case .inputUnavailable(let name):
            "The selected microphone “\(name)” is unavailable."
        case .couldNotStart:
            "The microphone could not be opened."
        case .notRecording:
            "The recording ended before it could be saved."
        case .didNotFinish:
            "The recording did not finish saving."
        }
    }
}

enum MicrophonePermissionState: String, Equatable {
    case notDetermined
    case allowed
    case denied
}

struct CompletedRecording: Sendable {
    let id: UUID
    let url: URL
    let relativePath: String
    let duration: TimeInterval
    let maximumPeakLevel: Float

    var detectedSignal: Bool {
        AudioSignal.isDetected(decibels: maximumPeakLevel)
    }
}

@MainActor
final class AudioRecorder {
    private let backend = CaptureBackend()

    // Platform: `AVCaptureDevice.authorizationStatus` answers from a per-process
    // cache, so a grant switched off in System Settings while Scriber runs — and
    // the user picks Later on macOS's Quit & Reopen prompt — still reads as
    // authorized until relaunch, while every capture opened afterwards delivers
    // exact digital silence. `AVAudioApplication` reads the change within one
    // permission poll. The request goes through it too: after a reset to
    // undetermined, `AVCaptureDevice.requestAccess` answered true from the same
    // cache without raising the prompt.
    static var microphoneAuthorized: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    static var microphonePermissionState: MicrophonePermissionState {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            .allowed
        case .undetermined:
            .notDetermined
        default:
            .denied
        }
    }

    static func requestMicrophoneAccess() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    static func availableInputDevices() -> [AudioInputDeviceDescriptor] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone],
            mediaType: .audio,
            position: .unspecified
        ).devices
            .map { device in
                AudioInputDeviceDescriptor(
                    id: device.uniqueID,
                    name: device.localizedName,
                    isBuiltIn: UInt32(bitPattern: device.transportType) == kAudioDeviceTransportTypeBuiltIn
                )
            }
            .sorted { lhs, rhs in
                if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    func start(id: UUID = UUID(), selection: AudioInputSelection) async throws {
        guard Self.microphoneAuthorized else { throw AudioRecorderError.microphoneDenied }
        let directory = try Self.pendingAudioDirectory()
        try await backend.startRecording(id: id, directory: directory, selection: selection)
    }

    func startMonitoring(selection: AudioInputSelection) async throws {
        guard Self.microphoneAuthorized else { throw AudioRecorderError.microphoneDenied }
        try await backend.startMonitoring(selection: selection)
    }

    func stopMonitoring() {
        backend.stopMonitoring()
    }

    func updateMeter() -> Float {
        backend.latestLevel()
    }

    /// When audio first reached the current recording, or `nil` while none has.
    /// The timer counts from here rather than from the capture session reporting
    /// itself running, which can lead it by seconds.
    func firstAudioArrival() -> ContinuousClock.Instant? {
        backend.firstBufferInstant()
    }

    /// Whether the most recent recording was captured from a Bluetooth
    /// microphone, which the other-audio mute has to outlast.
    var lastRecordingInputWasBluetooth: Bool {
        backend.lastRecordingInputWasBluetooth.withLock { $0 }
    }

    func stop() async throws -> CompletedRecording {
        try await backend.stopRecording()
    }

    func cancel() {
        backend.cancelRecording()
    }

    /// Called when the capture stack ended a recording nobody asked it to end,
    /// which only the input device disappearing does. Carries whatever survived,
    /// or `nil` when nothing usable did, and the name of the device that went.
    func onEndedByDevice(_ handler: @escaping @MainActor (CompletedRecording?, String) -> Void) {
        backend.onEndedByDevice = { completed, deviceName in
            Task { @MainActor in handler(completed, deviceName) }
        }
    }

    nonisolated static func url(for relativePath: String) throws -> URL {
        try pendingAudioDirectory().appendingPathComponent(relativePath)
    }

    static func delete(relativePath: String) {
        guard let url = try? url(for: relativePath) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// The same removal, for callers with no reason to hold the main thread
    /// while the file system works. Nothing here touches main-actor state.
    nonisolated static func deleteOffMainThread(relativePath: String) {
        guard let url = try? url(for: relativePath) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Moves a deleted dictation's recording somewhere undo can reach it, and
    /// reports whether it got there. A `false` means the caller still owns the
    /// file and must delete it, or the recording outlives every record naming it.
    ///
    /// Platform: `contentsOfDirectory` does not descend, and every listing here
    /// filters to `.m4a`, so a subdirectory of `PendingAudio` is invisible to
    /// `recoverableAudioFiles` — which is what keeps orphan recovery from
    /// reimporting a held recording as a fresh failed dictation on the next
    /// launch. Do not flatten this into a filename prefix in the same directory.
    static func holdDeletedAudio(relativePath: String) -> Bool {
        guard let source = try? url(for: relativePath),
              let destination = try? deletedAudioDirectory().appendingPathComponent(relativePath)
        else { return false }
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: source, to: destination)
            return true
        } catch {
            return false
        }
    }

    /// Puts a held recording back where a record expects to find it. Undoing a
    /// deletion restores the row either way; this is what also restores Retry.
    @discardableResult
    static func restoreDeletedAudio(relativePath: String) -> Bool {
        guard let source = try? deletedAudioDirectory().appendingPathComponent(relativePath),
              let destination = try? url(for: relativePath)
        else { return false }
        do {
            try FileManager.default.moveItem(at: source, to: destination)
            return true
        } catch {
            return false
        }
    }

    /// Empties the hold. Called once at launch: an undo stack does not survive a
    /// relaunch, so nothing still in here can be undone, and a build that crashed
    /// mid-session is collected by the next start rather than kept forever.
    static func purgeDeletedAudio() {
        guard let directory = try? deletedAudioDirectory(),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              )
        else { return }
        for file in files { try? FileManager.default.removeItem(at: file) }
    }

    static func recoverableAudioFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: pendingAudioDirectory(),
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension.localizedCaseInsensitiveCompare("m4a") == .orderedSame }
    }

    static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url),
              file.processingFormat.sampleRate > 0 else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    nonisolated private static func pendingAudioDirectory() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = support.appendingPathComponent("Scriber/PendingAudio", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Where a deleted dictation's recording waits for an undo that may never come.
    /// Inside `PendingAudio` on purpose — see `holdDeletedAudio`.
    nonisolated private static func deletedAudioDirectory() throws -> URL {
        let directory = try pendingAudioDirectory().appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private final class CaptureBackend: NSObject, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.gafiegarcia.scriber.audio-capture")

    /// Closes capture sessions away from `queue`, in the order they were retired.
    private static let teardownQueue = DispatchQueue(label: "com.gafiegarcia.scriber.audio-teardown")
    private var session: AVCaptureSession?
    private var dataOutput: AVCaptureAudioDataOutput?
    private var fileOutput: AVCaptureAudioFileOutput?
    /// How long to wait for AVFoundation to report a file output finishing before
    /// giving up on it. A stop that is never reported would otherwise leave the
    /// recording on the books for the rest of the session, and every later start
    /// would be refused. Generous, because a real finish only finalizes a file.
    private static let finishReportTimeout: DispatchTimeInterval = .seconds(5)

    /// The ordering rules, which carry their own tests. This class owns only what
    /// needs AVFoundation to answer.
    private var lifecycle = RecorderLifecycle()
    private var recordingURL: URL?
    private var startedAt: Date?
    /// What the open actually got, so a recording that ends when the device goes
    /// can name it. `.automatic` does not know it any other way.
    private var openedDeviceName: String?
    /// Whether the last recording's microphone was Bluetooth. Locked rather than
    /// queue-owned: the other-audio mute reads it from the main thread after
    /// the recording has ended, and `.automatic` resolves the device only here.
    let lastRecordingInputWasBluetooth = OSAllocatedUnfairLock(initialState: false)
    /// A recording the capture stack ended on its own, with whatever it managed
    /// to keep — `nil` when nothing usable survived. Called on `queue`.
    var onEndedByDevice: ((CompletedRecording?, String) -> Void)?
    /// The only capture state read from off `queue`: the meter polls it ten times
    /// a second, and a `queue.sync` for it would queue behind a session opening.
    /// `maximumPeakLevel` stays queue-owned because nothing outside reads it.
    private let currentLevel = OSAllocatedUnfairLock(initialState: Float(-160))
    /// When this recording's first sample buffer arrived — the moment the
    /// microphone genuinely began feeding the file. Locked rather than
    /// queue-owned for the reason `currentLevel` is: the meter reads it.
    ///
    /// Measured: a capture session can report itself running 1.9 s before its
    /// first buffer lands, while coreaudiod rebuilds its component registry
    /// behind a process tap being created. Nothing spoken in that window reaches
    /// the file, so nothing may count it as recorded.
    private let firstBufferAt = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    private var maximumPeakLevel: Float = -160
    /// When the microphone last sent anything at all, so a stream that goes silent
    /// mid-recording can be told from a recording that simply ends quietly.
    private var stopContinuation: CheckedContinuation<CompletedRecording, Error>?

    /// `startRunning` is documented as slow enough to need a background queue, and
    /// a Bluetooth headset proves it: opening the microphone drags the headset out
    /// of music mode and the caller waits out the whole switch. The caller is the
    /// main thread, which also carries the shortcut event tap.
    func startRecording(id: UUID, directory: URL, selection: AudioInputSelection) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    // Reads `recordingURL` and `stopContinuation` while they still describe
                    // the superseded recording, which the assignments below then replace.
                    if case .supersedeThenStart = self.lifecycle.start(id) { self.abandonSupersededRecording() }
                    self.tearDownSession()

                    let output = AVCaptureAudioFileOutput()
                    let capture = try self.makeSession(selection: selection, fileOutput: output)
                    // Platform: an `AVCaptureAudioFileOutput` that is not yet in a
                    // session discards `audioSettings` the moment they are set, and
                    // reads back empty. The file is then written in the device's
                    // own format: 48 kHz AAC at about 128 kbps from the built-in
                    // microphone. Set here, after the output has joined, they hold.
                    output.audioSettings = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44_100,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderBitRateKey: 64_000,
                        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
                    ]
                    let url = directory.appendingPathComponent("\(id.uuidString).m4a")

                    self.recordingURL = url
                    self.currentLevel.withLock { $0 = -160 }
                    self.firstBufferAt.withLock { $0 = nil }
                    self.maximumPeakLevel = -160
                    self.session = capture.session
                    self.dataOutput = capture.dataOutput
                    self.fileOutput = output

                    capture.session.startRunning()
                    // Platform: `startRecording` raises an Objective-C exception when
                    // there is no active connection behind it, and an Objective-C
                    // exception is not catchable from Swift — it aborts the process.
                    // A device that dies between the session opening and this line
                    // leaves exactly that, which is what a Bluetooth input tearing
                    // down as the shortcut is pressed produces.
                    //
                    // Known and unfixed: this narrows the window rather than closing
                    // it. A device disappearing between the check and the call still
                    // aborts, and only an Objective-C exception handler could catch
                    // that one.
                    guard capture.session.isRunning,
                          output.connection(with: .audio)?.isActive == true else {
                        // Off the books as well as closed. Nothing was ever recorded,
                        // so leaving the lifecycle holding this id would make the next
                        // start supersede a recording that never began.
                        let name = self.openedDeviceName ?? "System Default"
                        self.recordingURL = nil
                        self.openedDeviceName = nil
                        self.lifecycle = RecorderLifecycle()
                        self.tearDownSession()
                        throw AudioRecorderError.inputUnavailable(name)
                    }
                    // After the open, not before it. It backs the duration fallback,
                    // and the time spent opening is not recorded audio.
                    self.startedAt = .now
                    output.startRecording(to: url, outputFileType: .m4a, recordingDelegate: self)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func startMonitoring(selection: AudioInputSelection) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.lifecycle.activeRecording == nil else {
                    continuation.resume()
                    return
                }
                do {
                    self.tearDownSession()
                    let capture = try self.makeSession(selection: selection, fileOutput: nil)
                    self.currentLevel.withLock { $0 = -160 }
                    self.maximumPeakLevel = -160
                    self.session = capture.session
                    self.dataOutput = capture.dataOutput
                    capture.session.startRunning()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Nothing reads the result, and a recording start runs this first — waiting
    /// on it would put the teardown back in front of the open.
    func stopMonitoring() {
        queue.async {
            guard self.lifecycle.activeRecording == nil else { return }
            self.tearDownSession()
        }
    }

    func latestLevel() -> Float {
        currentLevel.withLock { $0 }
    }

    func firstBufferInstant() -> ContinuousClock.Instant? {
        firstBufferAt.withLock { $0 }
    }

    func stopRecording() async throws -> CompletedRecording {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let fileOutput = self.fileOutput, self.stopContinuation == nil,
                      case .stop(let id) = self.lifecycle.stop() else {
                    continuation.resume(throwing: AudioRecorderError.notRecording)
                    return
                }
                self.stopContinuation = continuation
                fileOutput.stopRecording()
                self.scheduleFinishWatchdog(for: id)
            }
        }
    }

    func cancelRecording() {
        queue.async {
            switch self.lifecycle.cancel() {
            case .stop(let id):
                guard let fileOutput = self.fileOutput else {
                    // On the books with no output left to stop, which nothing else
                    // would clear.
                    self.abandonSupersededRecording()
                    self.lifecycle = RecorderLifecycle()
                    self.tearDownSession()
                    return
                }
                fileOutput.stopRecording()
                self.scheduleFinishWatchdog(for: id)
            case .nothingToStop:
                // A stop already in flight resolves this recording, and its own
                // watchdog covers it. With nothing recording, only a monitoring
                // session can be left over.
                if self.lifecycle.activeRecording == nil { self.tearDownSession() }
            }
        }
    }

    /// Drops the recording the lifecycle has already moved past, so the capture
    /// stack keeps no trace of it.
    private func abandonSupersededRecording() {
        let url = recordingURL
        let continuation = stopContinuation
        recordingURL = nil
        startedAt = nil
        stopContinuation = nil
        if let url { try? FileManager.default.removeItem(at: url) }
        continuation?.resume(throwing: CancellationError())
    }

    /// A file output that never began writing can finish without AVFoundation ever
    /// calling the delegate, and a session that fails at runtime never gets there at
    /// all. Either way the stop is never reported, so nothing would clear the
    /// recording and every later start would be refused for the rest of the session.
    private func scheduleFinishWatchdog(for id: UUID) {
        queue.asyncAfter(deadline: .now() + Self.finishReportTimeout) { [weak self] in
            guard let self, case .discard = lifecycle.timedOut(id) else { return }
            let continuation = stopContinuation
            // The file stays for the orphan sweep to judge; it is the only copy of
            // whatever was captured, and this path cannot tell whether it is usable.
            recordingURL = nil
            startedAt = nil
            stopContinuation = nil
            tearDownSession()
            continuation?.resume(throwing: AudioRecorderError.didNotFinish)
        }
    }

    private func makeSession(
        selection: AudioInputSelection,
        fileOutput: AVCaptureAudioFileOutput?
    ) throws -> (session: AVCaptureSession, dataOutput: AVCaptureAudioDataOutput) {
        let device: AVCaptureDevice
        switch selection {
        case .automatic:
            guard let defaultDevice = AVCaptureDevice.default(for: .audio) else {
                throw AudioRecorderError.inputUnavailable("System Default")
            }
            device = defaultDevice
        case .device(let id, let name):
            guard let selectedDevice = AVCaptureDevice(uniqueID: id) else {
                throw AudioRecorderError.inputUnavailable(name)
            }
            device = selectedDevice
        }

        // Platform: a device that is going away is still listed for a moment after
        // it stops being openable — a Bluetooth input tearing down is the case
        // that produces it — and AVFoundation answers the open with "Cannot
        // Record", a title with the whole explanation in its recovery suggestion.
        // The user's question is the same one `.inputUnavailable` already
        // answers, so it is answered in Scriber's words rather than that pair.
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw AudioRecorderError.inputUnavailable(device.localizedName)
        }
        openedDeviceName = device.localizedName
        if fileOutput != nil {
            let transport = UInt32(bitPattern: device.transportType)
            lastRecordingInputWasBluetooth.withLock {
                $0 = transport == kAudioDeviceTransportTypeBluetooth
                    || transport == kAudioDeviceTransportTypeBluetoothLE
            }
        }
        let dataOutput = AVCaptureAudioDataOutput()
        dataOutput.setSampleBufferDelegate(self, queue: queue)
        let session = AVCaptureSession()
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(dataOutput) else {
            session.commitConfiguration()
            throw AudioRecorderError.couldNotStart
        }
        session.addInput(input)
        session.addOutput(dataOutput)
        if let fileOutput {
            guard session.canAddOutput(fileOutput) else {
                session.commitConfiguration()
                throw AudioRecorderError.couldNotStart
            }
            session.addOutput(fileOutput)
        }
        session.commitConfiguration()
        return (session, dataOutput)
    }

    private func tearDownSession() {
        dataOutput?.setSampleBufferDelegate(nil, queue: nil)
        let closing = session
        session = nil
        dataOutput = nil
        fileOutput = nil
        currentLevel.withLock { $0 = -160 }
        guard let closing, closing.isRunning else { return }
        // `stopRunning` asks the main thread to acknowledge the capture graph
        // stopping and waits for the answer. Held on this queue, that round trip
        // would put every later start behind a teardown that is waiting on a
        // thread with its own work to finish. Nothing below reads the session
        // again, so it can close on its own time.
        Self.teardownQueue.async { closing.stopRunning() }
    }

    private func finishRecording(url: URL, error: Error?) {
        // A superseded recording still reports itself finishing, and its file is the
        // only thing that identifies it. Resolving on that report would clear the
        // bookkeeping of whichever recording is running now, leaving the recorder
        // sure it is idle with the microphone open.
        guard recordingURL == url, let current = lifecycle.activeRecording else { return }
        let outcome = lifecycle.finished(current)
        let startedAt = startedAt
        let duration = max(fileOutput?.recordedDuration.seconds ?? 0, startedAt.map { Date.now.timeIntervalSince($0) } ?? 0)
        let peak = maximumPeakLevel
        let continuation = stopContinuation
        // Nobody asked for this stop, so the input device ended it. A cancel is
        // the one other way to get here with no continuation, and it arrives as
        // `.discard` below, which returns before this is read.
        let endedByDevice = continuation == nil
        let deviceName = openedDeviceName ?? "The microphone"

        recordingURL = nil
        self.startedAt = nil
        stopContinuation = nil
        openedDeviceName = nil
        tearDownSession()

        if case .discard = outcome {
            try? FileManager.default.removeItem(at: url)
            continuation?.resume(throwing: CancellationError())
            return
        }

        if let error {
            let recordingSucceeded = (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
            if !recordingSucceeded {
                if endedByDevice { onEndedByDevice?(nil, deviceName) } else { continuation?.resume(throwing: error) }
                return
            }
        }

        guard case .deliver(let id) = outcome, startedAt != nil else {
            if endedByDevice { onEndedByDevice?(nil, deviceName) } else {
                continuation?.resume(throwing: AudioRecorderError.notRecording)
            }
            return
        }
        let completed = CompletedRecording(
            id: id,
            url: url,
            relativePath: url.lastPathComponent,
            duration: duration,
            maximumPeakLevel: peak
        )
        // Do not: drop this because nothing is waiting on it. Resuming a nil
        // continuation here is what lost every mid-dictation disconnect — the
        // audio stayed on disk unreferenced until the next launch swept it up,
        // and the release that came afterwards found no recording to stop.
        if endedByDevice { onEndedByDevice?(completed, deviceName) } else { continuation?.resume(returning: completed) }
    }
}

extension CaptureBackend: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        firstBufferAt.withLock { if $0 == nil { $0 = ContinuousClock().now } }
        let channels = connection.audioChannels
        guard !channels.isEmpty else { return }
        currentLevel.withLock { $0 = channels.map(\.averagePowerLevel).max() ?? -160 }
        let peak = channels.map(\.peakHoldLevel).max() ?? -160
        maximumPeakLevel = max(maximumPeakLevel, peak)
    }
}

extension CaptureBackend: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        queue.async {
            self.finishRecording(url: outputFileURL, error: error)
        }
    }
}

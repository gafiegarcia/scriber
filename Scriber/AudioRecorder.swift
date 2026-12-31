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

    // Platform: `AVCaptureDevice` caches mic permission per process, reading granted after
    // live revoke (yielding digital silence) or reset; `AVAudioApplication` reads and prompts live.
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

    /// Timer counts from first received buffer; `startRunning` can lead it by seconds.
    func firstAudioArrival() -> ContinuousClock.Instant? {
        backend.firstBufferInstant()
    }

    var lastRecordingInputWasBluetooth: Bool {
        backend.lastRecordingInputWasBluetooth.withLock { $0 }
    }

    func stop() async throws -> CompletedRecording {
        try await backend.stopRecording()
    }

    func cancel() {
        backend.cancelRecording()
    }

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

    nonisolated static func deleteOffMainThread(relativePath: String) {
        guard let url = try? url(for: relativePath) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Returns `false` if the move fails (caller must still delete the file).
    /// Platform: stored in a `PendingAudio` subdirectory so non-recursive `recoverableAudioFiles` ignores it.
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

    nonisolated private static func deletedAudioDirectory() throws -> URL {
        let directory = try pendingAudioDirectory().appendingPathComponent("Deleted", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private final class CaptureBackend: NSObject, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.gafiegarcia.scriber.audio-capture")

    private static let teardownQueue = DispatchQueue(label: "com.gafiegarcia.scriber.audio-teardown")
    private var session: AVCaptureSession?
    private var dataOutput: AVCaptureAudioDataOutput?
    private var fileOutput: AVCaptureAudioFileOutput?
    private static let finishReportTimeout: DispatchTimeInterval = .seconds(5)

    private var lifecycle = RecorderLifecycle()
    private var recordingURL: URL?
    private var startedAt: Date?
    private var openedDeviceName: String?
    let lastRecordingInputWasBluetooth = OSAllocatedUnfairLock(initialState: false)
    // Called on `queue`.
    var onEndedByDevice: ((CompletedRecording?, String) -> Void)?
    private let currentLevel = OSAllocatedUnfairLock(initialState: Float(-160))
    // Measured: `startRunning` can precede the first buffer by 1.9 s while coreaudiod rebuilds
    // its registry behind a process tap, so record timing starts here instead.
    private let firstBufferAt = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    private var maximumPeakLevel: Float = -160
    private var stopContinuation: CheckedContinuation<CompletedRecording, Error>?

    func startRecording(id: UUID, directory: URL, selection: AudioInputSelection) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    if case .supersedeThenStart = self.lifecycle.start(id) { self.abandonSupersededRecording() }
                    self.tearDownSession()

                    let output = AVCaptureAudioFileOutput()
                    let capture = try self.makeSession(selection: selection, fileOutput: output)
                    // Platform: set `audioSettings` after adding the output to the session, or AVFoundation discards them.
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
                    // Platform: `startRecording` throws an uncatchable ObjC exception without an active connection.
                    // Known race: narrows rather than closes the disconnect window before the call below.
                    guard capture.session.isRunning,
                          output.connection(with: .audio)?.isActive == true else {
                        let name = self.openedDeviceName ?? "System Default"
                        self.recordingURL = nil
                        self.openedDeviceName = nil
                        self.lifecycle = RecorderLifecycle()
                        self.tearDownSession()
                        throw AudioRecorderError.inputUnavailable(name)
                    }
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
                    self.abandonSupersededRecording()
                    self.lifecycle = RecorderLifecycle()
                    self.tearDownSession()
                    return
                }
                fileOutput.stopRecording()
                self.scheduleFinishWatchdog(for: id)
            case .nothingToStop:
                if self.lifecycle.activeRecording == nil { self.tearDownSession() }
            }
        }
    }

    private func abandonSupersededRecording() {
        let url = recordingURL
        let continuation = stopContinuation
        recordingURL = nil
        startedAt = nil
        stopContinuation = nil
        if let url { try? FileManager.default.removeItem(at: url) }
        continuation?.resume(throwing: CancellationError())
    }

    // AVFoundation may never invoke the finish delegate if writing never started or the session failed.
    private func scheduleFinishWatchdog(for id: UUID) {
        queue.asyncAfter(deadline: .now() + Self.finishReportTimeout) { [weak self] in
            guard let self, case .discard = lifecycle.timedOut(id) else { return }
            let continuation = stopContinuation
            // Leave the file for orphan recovery; this timeout cannot tell whether it is usable.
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

        // Platform: disconnecting devices stay listed briefly and fail open with AVFoundation's "Cannot Record".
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
        // `stopRunning` waits on the main thread; close off `queue` so later starts are not blocked.
        Self.teardownQueue.async { closing.stopRunning() }
    }

    private func finishRecording(url: URL, error: Error?) {
        guard recordingURL == url, let current = lifecycle.activeRecording else { return }
        let outcome = lifecycle.finished(current)
        let startedAt = startedAt
        let duration = max(fileOutput?.recordedDuration.seconds ?? 0, startedAt.map { Date.now.timeIntervalSince($0) } ?? 0)
        let peak = maximumPeakLevel
        let continuation = stopContinuation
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

import CoreAudio
import Foundation

// Called on Core Audio's real-time IO thread; must stay nonisolated and discard buffers.
private func discardAudioIOProc(
    _ device: AudioObjectID,
    _ now: UnsafePointer<AudioTimeStamp>,
    _ inputData: UnsafePointer<AudioBufferList>,
    _ inputTime: UnsafePointer<AudioTimeStamp>,
    _ outputData: UnsafeMutablePointer<AudioBufferList>,
    _ outputTime: UnsafePointer<AudioTimeStamp>,
    _ clientData: UnsafeMutableRawPointer?
) -> OSStatus {
    noErr
}

enum OtherAudioMutingOutcome: Equatable, Sendable {
    case muted
    case alreadyMuted
    case unavailable(OSStatus)
}

enum OtherAudioUnmutingOutcome: Equatable, Sendable {
    case restored
    case alreadyRestored
    case unavailable(OSStatus)
}

enum OtherAudioMuteStatus: Equatable, Sendable {
    case unableToRestore

    var message: String {
        switch self {
        case .unableToRestore:
            "Scriber could not restore other app audio. Quit Scriber if it remains silent."
        }
    }
}

protocol OtherAudioMuting: AnyObject, Sendable {
    @discardableResult
    func beginMuting() async -> OtherAudioMutingOutcome

    @discardableResult
    func endMuting() async -> OtherAudioUnmutingOutcome

    /// Termination only; prevents an active tap from outliving the process.
    @discardableResult
    func endMutingImmediately() -> OtherAudioUnmutingOutcome
}

/// Platform: Core Audio only drives a process tap once an aggregate device + IOProc reads it.
/// Excludes both PID object and bundle ID so exclusions survive process-object recreation.
final class OtherAudioMuteService: OtherAudioMuting, @unchecked Sendable {
    // Serial background queue: tap creation blocks on coreaudiod and begin/end must not interleave.
    private let queue = DispatchQueue(label: "com.gafiegarcia.scriber.audio-mute")
    private var tapID: AudioObjectID?
    private var aggregateDeviceID: AudioObjectID?
    private var ioProcID: AudioDeviceIOProcID?

    deinit {
        if let aggregateDeviceID, let ioProcID {
            AudioDeviceStop(aggregateDeviceID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
        }
        if let aggregateDeviceID { AudioHardwareDestroyAggregateDevice(aggregateDeviceID) }
        if let tapID { AudioHardwareDestroyProcessTap(tapID) }
    }

    /// Platform: macOS triggers System Audio Recording permission on `AudioDeviceStart`, not tap creation.
    /// Uses an `.unmuted` tap and blocks until answered; call off the main thread.
    nonisolated static func requestAccess() -> OSStatus {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "Scriber audio access check"
        description.isPrivate = true
        description.muteBehavior = CATapMuteBehavior.unmuted

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)
        guard tapStatus == noErr, tapID != kAudioObjectUnknown else {
            return tapStatus == noErr ? kAudioHardwareUnspecifiedError : tapStatus
        }
        defer { AudioHardwareDestroyProcessTap(tapID) }

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Scriber audio access check",
            kAudioAggregateDeviceUIDKey: "com.gafiegarcia.scriber.access.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: false
            ]]
        ]
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary, &aggregateID
        )
        guard aggregateStatus == noErr, aggregateID != kAudioObjectUnknown else {
            return aggregateStatus == noErr ? kAudioHardwareUnspecifiedError : aggregateStatus
        }
        defer { AudioHardwareDestroyAggregateDevice(aggregateID) }

        var ioProcID: AudioDeviceIOProcID?
        let ioProcStatus = AudioDeviceCreateIOProcID(aggregateID, discardAudioIOProc, nil, &ioProcID)
        guard ioProcStatus == noErr, let ioProcID else {
            return ioProcStatus == noErr ? kAudioHardwareUnspecifiedError : ioProcStatus
        }
        defer { AudioDeviceDestroyIOProcID(aggregateID, ioProcID) }

        let startStatus = AudioDeviceStart(aggregateID, ioProcID)
        if startStatus == noErr { AudioDeviceStop(aggregateID, ioProcID) }
        return startStatus
    }

    @discardableResult
    func beginMuting() async -> OtherAudioMutingOutcome {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.beginMutingOnQueue()) }
        }
    }

    @discardableResult
    func endMuting() async -> OtherAudioUnmutingOutcome {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.endMutingOnQueue()) }
        }
    }

    @discardableResult
    func endMutingImmediately() -> OtherAudioUnmutingOutcome {
        queue.sync { endMutingOnQueue() }
    }

    private func beginMutingOnQueue() -> OtherAudioMutingOutcome {
        if tapID != nil, aggregateDeviceID != nil, ioProcID != nil {
            return .alreadyMuted
        }
        if tapID != nil || aggregateDeviceID != nil || ioProcID != nil,
           case .unavailable(let status) = endMutingOnQueue() {
            return .unavailable(status)
        }

        let description = CATapDescription(
            stereoGlobalTapButExcludeProcesses: excludedProcessObjectIDs()
        )
        description.name = "Scriber temporary audio mute"
        description.isExclusive = true
        description.isPrivate = true
        description.muteBehavior = CATapMuteBehavior.muted
        description.isProcessRestoreEnabled = true

        if let bundleIdentifier = Bundle.main.bundleIdentifier, !bundleIdentifier.isEmpty {
            description.bundleIDs = [bundleIdentifier]
        }

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &createdTapID)
        guard status == noErr else {
            return .unavailable(status)
        }
        guard createdTapID != kAudioObjectUnknown else {
            return .unavailable(kAudioHardwareUnspecifiedError)
        }

        let aggregateUID = "com.gafiegarcia.scriber.mute.\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Scriber temporary audio mute",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: false
            ]]
        ]
        var createdAggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &createdAggregateDeviceID
        )
        guard aggregateStatus == noErr, createdAggregateDeviceID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(createdTapID)
            return .unavailable(aggregateStatus == noErr ? kAudioHardwareUnspecifiedError : aggregateStatus)
        }

        var createdIOProcID: AudioDeviceIOProcID?
        let ioProcStatus = AudioDeviceCreateIOProcID(
            createdAggregateDeviceID,
            discardAudioIOProc,
            nil,
            &createdIOProcID
        )
        guard ioProcStatus == noErr, let createdIOProcID else {
            AudioHardwareDestroyAggregateDevice(createdAggregateDeviceID)
            AudioHardwareDestroyProcessTap(createdTapID)
            return .unavailable(ioProcStatus == noErr ? kAudioHardwareUnspecifiedError : ioProcStatus)
        }

        let startStatus = AudioDeviceStart(createdAggregateDeviceID, createdIOProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(createdAggregateDeviceID, createdIOProcID)
            AudioHardwareDestroyAggregateDevice(createdAggregateDeviceID)
            AudioHardwareDestroyProcessTap(createdTapID)
            return .unavailable(startStatus)
        }

        tapID = createdTapID
        aggregateDeviceID = createdAggregateDeviceID
        ioProcID = createdIOProcID
        return .muted
    }

    private func endMutingOnQueue() -> OtherAudioUnmutingOutcome {
        guard tapID != nil || aggregateDeviceID != nil || ioProcID != nil else {
            return .alreadyRestored
        }

        var firstFailure: OSStatus?
        if let aggregateDeviceID, let ioProcID {
            let stopStatus = AudioDeviceStop(aggregateDeviceID, ioProcID)
            if stopStatus != noErr { firstFailure = firstFailure ?? stopStatus }
            let destroyIOStatus = AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            if destroyIOStatus == noErr {
                self.ioProcID = nil
            } else {
                firstFailure = firstFailure ?? destroyIOStatus
            }
        }
        if let aggregateDeviceID {
            let aggregateStatus = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            if aggregateStatus == noErr {
                self.aggregateDeviceID = nil
                self.ioProcID = nil
            } else {
                firstFailure = firstFailure ?? aggregateStatus
            }
        }
        if let tapID {
            let tapStatus = AudioHardwareDestroyProcessTap(tapID)
            if tapStatus == noErr {
                self.tapID = nil
            } else {
                firstFailure = firstFailure ?? tapStatus
            }
        }

        if let firstFailure { return .unavailable(firstFailure) }
        return .restored
    }

    private func excludedProcessObjectIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var processID = getpid()
        var objectID = kAudioObjectUnknown
        var byteCount = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &processID) { processIDPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<pid_t>.size),
                processIDPointer,
                &byteCount,
                &objectID
            )
        }

        guard status == noErr, objectID != kAudioObjectUnknown else { return [] }
        return [objectID]
    }
}

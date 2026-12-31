import CoreAudio
import Foundation
import SwiftUI
#if SWIFT_PACKAGE
import ScriberCore
#endif

/// Reads System Settings' **Input volume** scalar rather than sample levels.
/// Platform: macOS keeps sending signal on an awake built-in input for seconds even at volume 0.
enum InputVolume {
    /// Platform: `AVCaptureDevice.uniqueID` matches Core Audio UID on built-in mics, not guaranteed for all classes.
    static func deviceID(for selection: AudioInputSelection) -> AudioDeviceID? {
        switch selection {
        case .automatic:
            return defaultInputDeviceID()
        case .device(let id, _):
            return translate(uid: id)
        }
    }

    static func reading(for selection: AudioInputSelection) -> InputVolumeReading {
        guard let device = deviceID(for: selection) else { return .unknown }
        return InputVolumePolicy.reading(scalar: scalar(of: device))
    }

    // Measured: `kAudioHardwarePropertyTranslateUIDToDevice` takes 0.006 ms, so no `AudioDeviceID` is cached.
    private static func translate(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = uid as CFString
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                pointer,
                &size,
                &device
            )
        }
        guard status == noErr, device != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return device
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        guard status == noErr, device != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return device
    }

    // Platform: many inputs omit master element 0 and publish per-channel volume on elements 1/2.
    private static func scalar(of device: AudioDeviceID) -> Float? {
        for element in volumeElements {
            var address = volumeAddress(element: element)
            guard AudioObjectHasProperty(device, &address) else { continue }
            var value = Float(0)
            var size = UInt32(MemoryLayout<Float>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr {
                return value
            }
        }
        return nil
    }

    private static let volumeElements: [UInt32] = [0, 1, 2]

    private static func volumeAddress(element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: element
        )
    }
}

enum InputVolumeCopy {
    static let recommendation = "Input volume is a macOS setting — halfway along the slider is recommended."
    static let zeroTitle = "Input volume is zero"
}

@MainActor
final class InputVolumeMonitor: ObservableObject {
    @Published private(set) var reading: InputVolumeReading = .unknown
    var onChange: ((InputVolumeReading) -> Void)?

    private var selection: AudioInputSelection?
    private var observed: [(AudioDeviceID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?

    func start(selection: AudioInputSelection) {
        stop()
        self.selection = selection
        refresh()
        observe(selection: selection)
    }

    func stop() {
        for (device, address, block) in observed {
            var address = address
            AudioObjectRemovePropertyListenerBlock(device, &address, nil, block)
        }
        observed = []
        if let defaultDeviceListener {
            var address = Self.defaultDeviceAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, nil, defaultDeviceListener
            )
            self.defaultDeviceListener = nil
        }
        selection = nil
    }

    func refresh() {
        guard let selection else { return }
        reading = InputVolume.reading(for: selection)
        onChange?(reading)
    }

    private func observe(selection: AudioInputSelection) {
        // Register before `deviceID(for:)` so `.automatic` still notices a mic arriving when none is connected.
        if case .automatic = selection {
            var address = Self.defaultDeviceAddress
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, let selection = self.selection else { return }
                    self.start(selection: selection)
                }
            }
            if AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, nil, block
            ) == noErr {
                defaultDeviceListener = block
            }
        }
        guard let device = InputVolume.deviceID(for: selection) else { return }
        for element in Self.volumeElements {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: element
            )
            guard AudioObjectHasProperty(device, &address) else { continue }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            }
            if AudioObjectAddPropertyListenerBlock(device, &address, nil, block) == noErr {
                observed.append((device, address, block))
            }
        }
    }

    private static let volumeElements: [UInt32] = [0, 1, 2]

    private static var defaultDeviceAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

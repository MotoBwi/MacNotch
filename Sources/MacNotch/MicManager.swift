import CoreAudio
import Foundation

/// Reads and toggles the mute state of the default audio input device (microphone).
@MainActor
final class MicManager: ObservableObject {
    @Published private(set) var isMuted = false
    @Published private(set) var isAvailable = false

    init() {
        read()
        listenForDeviceChanges()
    }

    func toggleMute() {
        guard let device = Self.defaultInputDevice() else { return }
        var muteFlag: UInt32 = isMuted ? 0 : 1
        var address = Self.muteAddress
        let status = AudioObjectSetPropertyData(
            device, &address, 0, nil,
            UInt32(MemoryLayout<UInt32>.size), &muteFlag
        )
        if status == noErr {
            isMuted = muteFlag != 0
        } else {
            read()
        }
    }

    private func read() {
        guard let device = Self.defaultInputDevice() else {
            isAvailable = false
            isMuted = false
            return
        }
        var address = Self.muteAddress
        guard AudioObjectHasProperty(device, &address) else {
            isAvailable = false
            return
        }
        var muteFlag: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muteFlag) == noErr {
            isAvailable = true
            isMuted = muteFlag != 0
        } else {
            isAvailable = false
        }
    }

    private func listenForDeviceChanges() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, .main
        ) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    private static var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        return status == noErr && device != 0 ? device : nil
    }
}

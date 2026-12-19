import AudioToolbox // kAudioHardwareServiceDeviceProperty_VirtualMainVolume
import CoreAudio
import Foundation

/// Reads and changes the output volume of the default audio device (CoreAudio).
@MainActor
final class VolumeManager: ObservableObject {
    static let shared = VolumeManager()

    @Published private(set) var volume: Float = 0 // 0...1
    @Published private(set) var isMuted = false
    /// Increments on every change, so the view can open the notch.
    @Published private(set) var changeCount = 0

    private static let step: Float = 1.0 / 16 // same step as macOS

    private init() {
        read()
        listenForDeviceChanges()
    }

    // MARK: Actions used by the media key tap

    func up() { set(volume + Self.step, mute: false) }
    func down() { set(volume - Self.step, mute: false) }
    func toggleMute() { set(volume, mute: !isMuted) }

    private func set(_ newValue: Float, mute: Bool) {
        guard let device = Self.defaultOutputDevice() else { return }
        var value = min(max(newValue, 0), 1)
        var muteFlag: UInt32 = (mute || value == 0) ? 1 : 0

        var volumeAddress = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        AudioObjectSetPropertyData(device, &volumeAddress, 0, nil,
                                   UInt32(MemoryLayout<Float>.size), &value)
        var muteAddress = Self.address(kAudioDevicePropertyMute)
        AudioObjectSetPropertyData(device, &muteAddress, 0, nil,
                                   UInt32(MemoryLayout<UInt32>.size), &muteFlag)
        read()
        changeCount += 1
    }

    // MARK: Reading

    private func read() {
        guard let device = Self.defaultOutputDevice() else { return }
        var value: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        var volumeAddress = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        if AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &value) == noErr {
            volume = value
        }
        var muteFlag: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        var muteAddress = Self.address(kAudioDevicePropertyMute)
        if AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &size, &muteFlag) == noErr {
            isMuted = muteFlag != 0
        }
    }

    /// Re-read when the user switches speakers / headphones.
    private func listenForDeviceChanges() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                            &address, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    // MARK: Helpers

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }
}

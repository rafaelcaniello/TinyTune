import AudioToolbox
import CoreAudio
import Foundation
import Observation

/// The Mac's output volume (default output device), kept in sync both ways:
/// the TinyTune slider changes it, and keyboard/Control Center changes show up here.
@MainActor
@Observable
final class SystemVolume {
    /// 0...1, or nil when the current output has no adjustable volume (e.g. some HDMI/USB).
    private(set) var level: Float?
    private(set) var isMuted = false

    @ObservationIgnored private var deviceID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var deviceListener: AudioObjectPropertyListenerBlock?

    init() {
        attachToDefaultDevice()

        var defaultDevice = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultDevice, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachToDefaultDevice() }
        }
    }

    func set(_ value: Float) {
        guard deviceID != kAudioObjectUnknown else { return }
        var volume = max(0, min(1, value))
        var address = Self.volumeAddress
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
        if isMuted, volume > 0 { setMuted(false) }
        level = volume
    }

    func toggleMute() {
        setMuted(!isMuted)
    }

    // MARK: - Private

    private static var volumeAddress: AudioObjectPropertyAddress {
        address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
    }

    private static var muteAddress: AudioObjectPropertyAddress {
        address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
    }

    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private func attachToDefaultDevice() {
        // Stop listening to the previous device.
        if deviceID != kAudioObjectUnknown, let listener = deviceListener {
            var volume = Self.volumeAddress
            var mute = Self.muteAddress
            AudioObjectRemovePropertyListenerBlock(deviceID, &volume, .main, listener)
            AudioObjectRemovePropertyListenerBlock(deviceID, &mute, .main, listener)
        }

        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        deviceID = id

        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.read() }
        }
        deviceListener = listener
        var volume = Self.volumeAddress
        var mute = Self.muteAddress
        AudioObjectAddPropertyListenerBlock(deviceID, &volume, .main, listener)
        AudioObjectAddPropertyListenerBlock(deviceID, &mute, .main, listener)
        read()
    }

    private func read() {
        var address = Self.volumeAddress
        guard deviceID != kAudioObjectUnknown, AudioObjectHasProperty(deviceID, &address) else {
            level = nil
            return
        }
        var settable: DarwinBoolean = false
        AudioObjectIsPropertySettable(deviceID, &address, &settable)

        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume)
        level = (status == noErr && settable.boolValue) ? volume : nil

        var muteAddress = Self.muteAddress
        var muted: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(deviceID, &muteAddress),
           AudioObjectGetPropertyData(deviceID, &muteAddress, 0, nil, &size, &muted) == noErr {
            isMuted = muted != 0
        } else {
            isMuted = false
        }
    }

    private func setMuted(_ muted: Bool) {
        var address = Self.muteAddress
        guard deviceID != kAudioObjectUnknown, AudioObjectHasProperty(deviceID, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        isMuted = muted
    }
}

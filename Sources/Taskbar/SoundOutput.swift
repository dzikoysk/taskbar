import AudioToolbox
import CoreAudio
import Foundation

struct SoundOutput: Equatable {
    let device: AudioDeviceID
    let name: String
    let volume: Double?
    let canSetVolume: Bool
    let isMuted: Bool?
    let canMute: Bool

    static func current() -> SoundOutput? {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let system = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        guard let device = get(systemObject, system, initial: AudioDeviceID(kAudioObjectUnknown)),
              device != kAudioObjectUnknown else { return nil }

        let nameAddress = address(kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal)
        let name = get(device, nameAddress, initial: Optional<Unmanaged<CFString>>.none)?
            .map { $0.takeRetainedValue() as String } ?? "Sound output"
        let volumeAddresses = volumeProperties(for: device)
        let volumes = volumeAddresses.compactMap { get(device, $0, initial: Float32(0)) }
        let muteAddresses = muteProperties(for: device)
        let mutes = muteAddresses.compactMap { get(device, $0, initial: UInt32(0)) }

        return SoundOutput(
            device: device,
            name: name,
            volume: volumes.isEmpty ? nil : Double(volumes.reduce(0, +) / Float(volumes.count)),
            canSetVolume: volumeAddresses.contains { settable(device, $0) },
            isMuted: mutes.isEmpty ? nil : mutes.allSatisfy { $0 != 0 },
            canMute: muteAddresses.contains { settable(device, $0) }
        )
    }

    func setVolume(_ value: Double) {
        for property in Self.volumeProperties(for: device) where Self.settable(device, property) {
            Self.set(device, property, value: Float32(min(1, max(0, value))))
        }
    }

    func setMuted(_ muted: Bool) {
        for property in Self.muteProperties(for: device) where Self.settable(device, property) {
            Self.set(device, property, value: UInt32(muted ? 1 : 0))
        }
    }

    private static func volumeProperties(for device: AudioDeviceID) -> [AudioObjectPropertyAddress] {
        let virtual = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        if hasProperty(device, virtual) { return [virtual] }
        return channelProperties(kAudioDevicePropertyVolumeScalar, for: device)
    }

    private static func muteProperties(for device: AudioDeviceID) -> [AudioObjectPropertyAddress] {
        channelProperties(kAudioDevicePropertyMute, for: device)
    }

    private static func channelProperties(
        _ selector: AudioObjectPropertySelector, for device: AudioDeviceID
    ) -> [AudioObjectPropertyAddress] {
        let main = address(selector)
        if hasProperty(device, main) { return [main] }
        return [address(selector, channel: 1), address(selector, channel: 2)].filter { hasProperty(device, $0) }
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput,
        channel: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: channel)
    }

    private static func hasProperty(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress) -> Bool {
        var property = property
        return AudioObjectHasProperty(object, &property)
    }

    private static func settable(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress) -> Bool {
        var property = property
        var result: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(object, &property, &result)
        return status == noErr && result.boolValue
    }

    private static func get<T>(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress, initial: T) -> T? {
        var property = property
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { buffer in
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, buffer.baseAddress!)
        }
        return status == noErr ? value : nil
    }

    private static func set<T>(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress, value: T) {
        var property = property
        withUnsafeBytes(of: value) { buffer in
            _ = AudioObjectSetPropertyData(object, &property, 0, nil, UInt32(buffer.count), buffer.baseAddress!)
        }
    }
}

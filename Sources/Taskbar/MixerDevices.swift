import CoreAudio
import Foundation

extension SoundOutput {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let global = kAudioObjectPropertyScopeGlobal

    static func ids(_ object: UInt32, _ key: UInt32, scope: UInt32 = global) -> [UInt32] {
        var property = address(key, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size) == noErr,
              size > 0, size % 4 == 0 else { return [] }
        var values = [UInt32](repeating: 0, count: Int(size / 4))
        let status = AudioObjectGetPropertyData(object, &property, 0, nil, &size, &values)
        return status == noErr ? Array(values.prefix(Int(size / 4))) : []
    }

    static func string(_ object: UInt32, _ key: UInt32) -> String? {
        get(object, address(key, scope: global), initial: Optional<Unmanaged<CFString>>.none)?
            .map { $0.takeRetainedValue() as String }
    }

    static func write(_ value: UInt32, to object: UInt32, key: UInt32) -> Bool {
        var property = address(key, scope: global)
        var value = value
        return AudioObjectSetPropertyData(object, &property, 0, nil, 4, &value) == noErr
    }
}

enum AudioSide: String, CaseIterable {
    case output = "Output", input = "Input"
    var scope: UInt32 { self == .output ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput }
    var defaultKey: UInt32 {
        self == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice
    }
    var current: UInt32? { SoundOutput.ids(SoundOutput.system, defaultKey).first }
}

struct MixerDevice: Identifiable, Equatable {
    let uid: String
    let object: UInt32
    let name: String
    let side: AudioSide
    let exclusive: Bool
    let builtIn: Bool
    var id: String { side.rawValue + ":" + uid }

    static func connected() -> [MixerDevice] {
        var result = [MixerDevice]()
        for object in SoundOutput.ids(SoundOutput.system, kAudioHardwarePropertyDevices) {
            guard let uid = SoundOutput.string(object, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("io.taskbar.mix."),
                  let name = SoundOutput.string(object, kAudioObjectPropertyName),
                  SoundOutput.ids(object, kAudioDevicePropertyDeviceIsAlive) != [0] else { continue }
            let sides = AudioSide.allCases.filter {
                !SoundOutput.ids(object, kAudioDevicePropertyStreams, scope: $0.scope).isEmpty
            }
            let builtIn = SoundOutput.ids(object, kAudioDevicePropertyTransportType) == [kAudioDeviceTransportTypeBuiltIn]
            let hog = SoundOutput.address(kAudioDevicePropertyHogMode, scope: SoundOutput.global)
            for side in sides where SoundOutput.ids(object, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: side.scope) == [1] {
                result.append(Self(uid: uid, object: object, name: name, side: side,
                                   exclusive: sides.count == 1 && SoundOutput.settable(object, hog), builtIn: builtIn))
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct DeviceSwitches {
    private var deadlines = [AudioSide: TimeInterval]()
    private var pending = Set<AudioSide>()

    func settling(at time: TimeInterval) -> Bool {
        deadlines.values.contains { time < $0 }
    }

    mutating func selected(_ side: AudioSide, at time: TimeInterval) {
        deadlines[side] = time + 2
        pending.remove(side)
    }

    mutating func cancelPreference(_ side: AudioSide) {
        pending.remove(side)
    }

    mutating func replacement(on side: AudioSide, current: UInt32?, devices: [MixerDevice],
                              previous: [MixerDevice], rules: MixerRules, at time: TimeInterval) -> MixerDevice? {
        if let favorite = rules.preferred[side.rawValue],
           let connected = devices.first(where: { $0.id == favorite }) {
            if !previous.contains(where: { $0.id == favorite && $0.object == connected.object }) {
                pending.insert(side)
            }
        } else {
            pending.remove(side)
        }
        guard time >= deadlines[side, default: 0] else { return nil }
        return rules.replacement(for: current, among: devices, applyPreference: pending.remove(side) != nil)
    }
}

struct MixerRules: Codable, Equatable {
    var preferred = [String: String]()
    var disabled = Set<String>()

    func replacement(for current: UInt32?, among devices: [MixerDevice], applyPreference: Bool) -> MixerDevice? {
        let allowed = devices.filter { !disabled.contains($0.id) }
        guard let side = devices.first?.side else { return nil }
        let favorite = allowed.first { $0.id == preferred[side.rawValue] }
        if devices.contains(where: { $0.object == current && disabled.contains($0.id) }) {
            return favorite ?? allowed.first(where: { $0.builtIn }) ?? allowed.first
        }
        guard applyPreference, let favorite, favorite.object != current else { return nil }
        return favorite
    }
}

// Hog mode is a toggle. Only release a device when this process still owns it.
// Do not persistently mute or deactivate streams on hardware that may disconnect.
struct DeviceReservations {
    private(set) var held = [String: UInt32]()
    private let hog = kAudioDevicePropertyHogMode

    private func owner(_ object: UInt32) -> UInt32? { SoundOutput.ids(object, hog).first }

    mutating func release(_ id: String) {
        guard let object = held[id] else { return }
        if owner(object) == UInt32(getpid()) {
            _ = SoundOutput.write(UInt32.max, to: object, key: hog)
            if owner(object) == UInt32(getpid()) { return }
        }
        held[id] = nil
    }

    mutating func sync(_ devices: [MixerDevice], rules: MixerRules) {
        let targets = devices.filter { $0.exclusive && rules.disabled.contains($0.id) && $0.side.current != $0.object }
        for (id, object) in held where !targets.contains(where: { $0.id == id && $0.object == object })
            || owner(object) != UInt32(getpid()) { release(id) }
        for device in targets where held[device.id] == nil {
            let object = device.object
            guard owner(object) == UInt32.max,
                  SoundOutput.ids(object, kAudioDevicePropertyDeviceIsRunningSomewhere) == [0],
                  SoundOutput.write(UInt32.max, to: object, key: hog),
                  owner(object) == UInt32(getpid()) else { continue }
            held[device.id] = object
        }
    }

    mutating func stop() {
        for id in Array(held.keys) { release(id) }
    }
}

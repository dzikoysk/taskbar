import CoreAudio
import Foundation
import Synchronization

struct MixLevel: Codable, Equatable {
    var volume: Double = 1
    var muted = false
    var gain: Float { muted ? 0 : Float(min(1, max(0, volume))) }
}

// The audio thread only touches preallocated buffers and lock-free scalar state.
final class MixerGain: Sendable {
    private let bits = Atomic<UInt32>(Float(1).bitPattern)
    let invalid = Atomic<Bool>(false)
    let started = Atomic<Bool>(false)

    func set(_ gain: Float) { bits.store(gain.bitPattern, ordering: .relaxed) }

    func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        let sources = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let destinations = UnsafeMutableAudioBufferListPointer(output)
        for buffer in destinations {
            if let bytes = buffer.mData { memset(bytes, 0, Int(buffer.mDataByteSize)) }
        }
        guard sources.count == 1, destinations.count == 1,
              sources[0].mNumberChannels == destinations[0].mNumberChannels,
              sources[0].mDataByteSize == destinations[0].mDataByteSize,
              let source = sources[0].mData, let destination = destinations[0].mData else {
            invalid.store(true, ordering: .relaxed)
            return
        }
        let count = Int(sources[0].mDataByteSize) / MemoryLayout<Float>.size
        let gain = Float(bitPattern: bits.load(ordering: .relaxed))
        let from = source.assumingMemoryBound(to: Float.self)
        let to = destination.assumingMemoryBound(to: Float.self)
        for i in 0..<count { to[i] = from[i] * gain }
        started.store(true, ordering: .relaxed)
    }
}

struct MixerRoute: Equatable {
    let processes: [UInt32]
    let output: UInt32
    let uid: String
    let rate: Double
}

final class MixerTap {
    enum Failure: Error { case unsupported, capture(OSStatus) }
    let route: MixerRoute
    let gain = MixerGain()
    private var tap: UInt32 = 0
    private var aggregate: UInt32 = 0
    private var callback: AudioDeviceIOProcID?
    private var deadline: TimeInterval = 0

    init(route: MixerRoute) { self.route = route }

    var healthy: Bool {
        !gain.invalid.load(ordering: .relaxed) &&
            (gain.started.load(ordering: .relaxed) || ProcessInfo.processInfo.systemUptime < deadline)
    }

    private func check(_ code: OSStatus) throws {
        if code != noErr { throw Failure.capture(code) }
    }

    func start(_ level: MixLevel) throws {
        let streams = SoundOutput.ids(route.output, kAudioDevicePropertyStreams, scope: AudioSide.output.scope)
        guard streams.count == 1, !route.processes.isEmpty else { throw Failure.unsupported }
        let description = CATapDescription(processes: route.processes,
                                           deviceUID: route.uid, stream: 0)
        description.name = "Taskbar mixer"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(description, &tap))
        let configuration: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Taskbar mixer",
            kAudioAggregateDeviceUIDKey: "io.taskbar.mix." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: route.uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: route.uid,
                                                       kAudioSubDeviceInputChannelsKey: 0] as [String: Any]],
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                kAudioSubTapDriftCompensationKey: true] as [String: Any]]
        ]
        try check(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &aggregate))
        // Refuse ambiguous layouts instead of accidentally monitoring a hardware microphone.
        let formats = try AudioSide.allCases.map { side -> AudioStreamBasicDescription in
            let streams = SoundOutput.ids(aggregate, kAudioDevicePropertyStreams, scope: side.scope)
            guard streams.count == 1,
                  let format = SoundOutput.get(streams[0], SoundOutput.address(kAudioStreamPropertyVirtualFormat,
                      scope: SoundOutput.global), initial: AudioStreamBasicDescription()),
                  format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mBitsPerChannel == 32, format.mBytesPerFrame == 4 * format.mChannelsPerFrame,
                  format.mSampleRate == route.rate else { throw Failure.unsupported }
            return format
        }
        guard formats[0].mChannelsPerFrame == formats[1].mChannelsPerFrame else { throw Failure.unsupported }
        gain.set(level.gain)
        try check(AudioDeviceCreateIOProcIDWithBlock(&callback, aggregate, nil) { [gain] _, input, _, output, _ in
            gain.render(input, output)
        })
        guard let callback else { throw Failure.unsupported }
        try check(AudioDeviceStart(aggregate, callback))
        deadline = ProcessInfo.processInfo.systemUptime + 2
    }

    // A restarted audio service can reuse the old numeric IDs for unrelated objects.
    func invalidateAfterServiceRestart() {
        callback = nil
        aggregate = 0
        tap = 0
    }

    deinit {
        if let callback {
            AudioDeviceStop(aggregate, callback)
            AudioDeviceDestroyIOProcID(aggregate, callback)
        }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    }
}

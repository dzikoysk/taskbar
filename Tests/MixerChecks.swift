import CoreAudio
import Foundation

@main
enum MixerChecks {
    @MainActor private static func checkBrowserHelper() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let browser = root.appendingPathComponent("Test Browser.app")
        let helper = browser.appendingPathComponent("Contents/Frameworks/Audio Helper.app/Contents/MacOS/Audio Helper")
        try files.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: helper)
        let process = Process()
        process.executableURL = helper
        process.arguments = ["10"]
        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        let owner = MixerApplication.applicationURL(for: process.processIdentifier)
        precondition(owner?.resolvingSymlinksInPath().path == browser.resolvingSymlinksInPath().path,
                     "Audio helper must resolve to the outer browser app")
        precondition(MixerApplication.applicationURL(for: 0) == nil)
    }

    @MainActor static func main() throws {
        try checkBrowserHelper()
        let builtin = MixerDevice(uid: "internal", object: 1, name: "Mac", side: .input, exclusive: true, builtIn: true)
        let usb = MixerDevice(uid: "usb", object: 2, name: "USB", side: .input, exclusive: false, builtIn: false)
        let headset = MixerDevice(uid: "bt", object: 3, name: "BT", side: .input, exclusive: true, builtIn: false)
        let speaker = MixerDevice(uid: "bt", object: 4, name: "BT", side: .output, exclusive: true, builtIn: false)
        let inputs = [headset, usb, builtin]
        let suite = "io.taskbar.test.star." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mixer = AudioMixer(defaults: defaults)
        defer { mixer.stop() }
        // Synthetic endpoints cannot be selected through Core Audio. Starring must still work.
        mixer.favorite(usb)
        mixer.favorite(speaker)
        precondition(mixer.warning == nil && mixer.current.isEmpty)
        let restored = AudioMixer(defaults: defaults)
        precondition(restored.rules.preferred == ["Input": usb.id, "Output": speaker.id])
        mixer.favorite(usb)
        precondition(mixer.rules.preferred == ["Output": speaker.id])
        var rules = MixerRules()
        precondition(rules.replacement(for: 3, among: inputs, applyPreference: true) == nil)
        rules.disabled.insert(headset.id)
        precondition(!rules.disabled.contains(speaker.id))
        precondition(rules.replacement(for: 3, among: inputs, applyPreference: false) == builtin)
        precondition(rules.replacement(for: 3, among: [headset], applyPreference: true) == nil)
        rules.preferred[AudioSide.input.rawValue] = usb.id
        precondition(rules.replacement(for: 3, among: inputs, applyPreference: false) == usb)
        precondition(rules.replacement(for: 1, among: inputs, applyPreference: false) == nil)
        precondition(rules.replacement(for: 1, among: inputs, applyPreference: true) == usb)
        let saved = try JSONDecoder().decode(MixerRules.self, from: JSONEncoder().encode(rules))
        precondition(saved == rules)
        let gain = MixerGain()
        var samples: [Float] = [1, -1, 0.25, -0.75]
        var result = [Float](repeating: 0, count: 4)
        func render(_ level: MixLevel, channels: UInt32 = 2) {
            gain.set(level.gain)
            samples.withUnsafeMutableBytes { source in
                result.withUnsafeMutableBytes { target in
                    var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: 16, mData: source.baseAddress))
                    var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                        mNumberChannels: channels, mDataByteSize: 16, mData: target.baseAddress))
                    gain.render(&input, &output)
                }
            }
        }
        render(MixLevel(volume: 0.25))
        precondition(result == samples.map { $0 * 0.25 })
        render(MixLevel(volume: 0.8, muted: true))
        precondition(result.allSatisfy { $0 == 0 })
        render(MixLevel(volume: 2))
        precondition(result == samples)
        render(MixLevel(), channels: 1)
        precondition(gain.invalid.load(ordering: .relaxed) && result.allSatisfy { $0 == 0 })
        print("Mixer: verified browser helper detection, device rules, fallback, preference persistence, gain, mute and format mismatch.")
    }
}

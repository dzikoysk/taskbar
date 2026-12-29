import Combine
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

    @MainActor private static func checkPlayback() {
        let radio = MediaSession(id: "local.radio", name: "Radio", track: ProviderTrack(title: "Radio", playing: true))
        let spotify = MediaSession(id: "builtin.spotify", name: "Spotify", track: ProviderTrack(playing: true, controls: [.playPause]))
        let suite = "media-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(PlayerStyle.TextOrder.initial(in: defaults) == .artistFirst)
        defaults.set(false, forKey: "mediaArtist")
        precondition(PlayerStyle.TextOrder.initial(in: defaults) == .title)
        defaults.set(true, forKey: "mediaArtist")
        precondition(PlayerStyle.TextOrder.initial(in: defaults) == .artistFirst)
        var song = radio
        precondition(song.label(order: .titleFirst) == "Radio")
        song.track.artist = "Artist"
        precondition(song.label(order: .title) == "Radio")
        precondition(song.label(order: .artistFirst) == "Artist · Radio")
        precondition(song.label(order: .titleFirst) == "Radio · Artist")
        let preferences = MediaPreferences(store: defaults)
        let plugin = MediaSession(id: "local.test", name: "Test", track: ProviderTrack(playing: true, controls: [.playPause]))
        precondition(preferences.sorted(["local.Z", "local.A"]) == ["local.A", "local.Z"])
        let sources = [radio, plugin, spotify]
        let available = Set(sources.map(\.id))
        precondition(MediaSession.ranked(sources, by: preferences, available: available).first == spotify)
        preferences.reorder([plugin.id, radio.id, spotify.id])
        precondition(MediaSession.ranked(sources, by: preferences, available: available).first == plugin)
        preferences.togglePin(spotify.id)
        precondition(MediaSession.ranked(sources, by: MediaPreferences(store: defaults), available: available) == [spotify])
        precondition(MediaSession.ranked([radio], by: preferences, available: available).isEmpty)
        precondition(MediaSession.ranked([radio], by: preferences, available: [radio.id]) == [radio])
        preferences.togglePin(radio.id)
        precondition(MediaSession.ranked(sources, by: preferences, available: available) == [radio, spotify])
        defaults.set(["browsers", "com.spotify.client"], forKey: "mediaPriority")
        defaults.set(["browsers"], forKey: "mediaPins")
        let upgraded = MediaPreferences(store: defaults)
        precondition(upgraded.sorted(Array(available)).first == spotify.id)
        precondition(MediaSession.ranked(sources, by: upgraded, available: available).first == spotify)
        var paused = spotify
        paused.track = ProviderTrack(playing: false)
        precondition(MediaSession.ranked([paused, radio], by: preferences, available: available).first == radio)
    }

    @MainActor static func main() throws {
        try checkBrowserHelper()
        checkPlayback()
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
        mixer.setOpen(true)
        var resets = 0
        let observation = mixer.$current.dropFirst().sink { if $0.isEmpty { resets += 1 } }
        mixer.serviceRestarted()
        precondition(resets > 0)
        mixer.stop()
        let stopped = resets
        mixer.serviceRestarted()
        precondition(resets == stopped)
        observation.cancel()
        let starred = AudioMixer(defaults: defaults)
        // Synthetic endpoints cannot be selected through Core Audio. Starring must still work.
        starred.favorite(usb)
        starred.favorite(speaker)
        precondition(starred.warning == nil && starred.current.isEmpty)
        let restored = AudioMixer(defaults: defaults)
        precondition(restored.rules.preferred == ["Input": usb.id, "Output": speaker.id])
        starred.favorite(usb)
        precondition(starred.rules.preferred == ["Output": speaker.id])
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
        var switches = DeviceSwitches()
        func reconnect(_ time: Double, changed: Bool) -> MixerDevice? {
            switches.replacement(on: .input, current: 1, devices: inputs, previous: changed ? [builtin] : inputs, rules: rules, at: time)
        }
        switches.selected(.input, at: 1)
        precondition(reconnect(2, changed: true) == nil)
        precondition(reconnect(3, changed: false) == usb)
        precondition(reconnect(4, changed: false) == nil)
        switches.selected(.input, at: 5)
        precondition(reconnect(6, changed: true) == nil)
        switches.selected(.input, at: 6)
        precondition(reconnect(9, changed: false) == nil)
        precondition(switches.replacement(on: .input, current: 1, devices: [usb, builtin],
            previous: inputs, rules: rules, at: 10) == nil)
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

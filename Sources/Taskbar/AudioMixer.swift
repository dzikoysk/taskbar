import AppKit
import CoreAudio

struct MixerApplication: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    var processes: [UInt32]
    var outputs: Set<UInt32>

    var route: MixerRoute? {
        guard outputs.count == 1, let output = outputs.first,
              let uid = SoundOutput.string(output, kAudioDevicePropertyDeviceUID),
              let rate = SoundOutput.get(output, SoundOutput.address(kAudioDevicePropertyNominalSampleRate,
                  scope: SoundOutput.global), initial: Double.zero) else { return nil }
        return MixerRoute(processes: processes.sorted(), output: output, uid: uid, rate: rate)
    }

    static func applicationURL(for pid: pid_t) -> URL? {
        guard pid > 0 else { return nil }
        let app = NSRunningApplication(processIdentifier: pid)
        // Chromium audio helpers can own a Core Audio stream without registering with AppKit.
        guard var parent = app?.executableURL ?? executableURL(for: pid) else { return app?.bundleURL }
        var outer = app?.bundleURL
        while parent.pathComponents.count > 1 {
            if parent.pathExtension == "app" { outer = parent }
            parent.deleteLastPathComponent()
        }
        return outer
    }

    private static func executableURL(for pid: pid_t) -> URL? {
        // Swift cannot import the PROC_PIDPATHINFO_MAXSIZE macro.
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return nil }
        return URL(fileURLWithPath: FileManager.default.string(withFileSystemRepresentation: path, length: Int(length)))
    }

    static func playingApp(_ object: AudioObjectID) -> (String, Bundle)? {
        guard SoundOutput.ids(object, kAudioProcessPropertyIsRunningOutput) == [1],
              let raw = SoundOutput.ids(object, kAudioProcessPropertyPID).first,
              raw != UInt32(getpid()), let pid = pid_t(exactly: raw),
              let url = applicationURL(for: pid), let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return nil }
        return (id, bundle)
    }

    @MainActor static func active() -> [Self] {
        var groups = [String: Self]()
        for object in SoundOutput.ids(SoundOutput.system, kAudioHardwarePropertyProcessObjectList) {
            guard let (id, bundle) = playingApp(object) else { continue }
            let bundleURL = bundle.bundleURL
            if groups[id] == nil {
                let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundleURL.deletingPathExtension().lastPathComponent
                groups[id] = Self(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: bundleURL.path),
                                  processes: [], outputs: [])
            }
            groups[id]?.processes.append(object)
            groups[id]?.outputs.formUnion(SoundOutput.ids(object, kAudioProcessPropertyDevices, scope: AudioSide.output.scope))
        }
        return groups.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private struct AudioChange: Hashable {
    let object: AudioObjectID
    let selector: AudioObjectPropertySelector
    var scope = SoundOutput.global
    var address: AudioObjectPropertyAddress { SoundOutput.address(selector, scope: scope) }
}

private final class AudioListener {
    let change: AudioChange
    let callback: AudioObjectPropertyListenerBlock

    init?(_ change: AudioChange, callback: @escaping AudioObjectPropertyListenerBlock) {
        self.change = change
        self.callback = callback
        var address = change.address
        guard AudioObjectAddPropertyListenerBlock(change.object, &address, .main, callback) == noErr else { return nil }
    }

    deinit {
        var address = change.address
        AudioObjectRemovePropertyListenerBlock(change.object, &address, .main, callback)
    }
}

// The player runs even with the mixer closed. Keep HAL calls and listener teardown off the UI thread.
private actor PlaybackMonitor {
    private let queue = DispatchSerialQueue(label: "io.taskbar.playback", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func run(publish: @MainActor @Sendable (Set<String>) -> Void) async {
        while !Task.isCancelled { await observe(publish: publish) }
    }

    private func observe(publish: @MainActor @Sendable (Set<String>) -> Void) async {
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var listeners = [AudioChange: AudioListener]()
        var retry: Task<Void, Never>?
        defer { retry?.cancel(); signal.finish() }
        signal.yield()
        for await _ in events {
            if Task.isCancelled { break }
            let processes = SoundOutput.ids(SoundOutput.system, kAudioHardwarePropertyProcessObjectList)
            var wanted = Set(processes.map { AudioChange(object: $0, selector: kAudioProcessPropertyIsRunningOutput) })
            wanted.insert(AudioChange(object: SoundOutput.system, selector: kAudioHardwarePropertyProcessObjectList))
            wanted.insert(AudioChange(object: SoundOutput.system, selector: kAudioHardwarePropertyServiceRestarted))
            listeners = listeners.filter { wanted.contains($0.key) }
            let previous = listeners.count
            for change in wanted where listeners[change] == nil {
                listeners[change] = AudioListener(change) { @Sendable _, _ in
                    if change.selector == kAudioHardwarePropertyServiceRestarted { signal.finish() }
                    else { signal.yield() }
                }
            }
            retry?.cancel()
            if listeners.count < wanted.count {
                retry = Task {
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { signal.yield() }
                }
            }
            let ids = Set(processes.compactMap { MixerApplication.playingApp($0)?.0 })
            await publish(ids)
            // A new process might have appeared before its list listener was installed.
            if listeners.count > previous { signal.yield() }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }
}

@MainActor
final class AudioMixer: ObservableObject {
    static let shared = AudioMixer()
    @Published private(set) var output: SoundOutput?
    @Published private(set) var applications: [MixerApplication] = []
    @Published private(set) var devices: [MixerDevice] = []
    @Published private(set) var current = [AudioSide: UInt32]()
    @Published private(set) var rules: MixerRules
    @Published private(set) var levels: [String: MixLevel]
    @Published private(set) var errors = [String: String]()
    @Published private(set) var reservations = DeviceReservations()
    @Published var warning: String?
    private var taps = [String: MixerTap]()
    private var failed = [String: MixerRoute]()
    private var timer: Timer?
    private var listeners: [AudioChange: AudioListener] = [:]
    private var pendingRefresh: Task<Void, Never>?
    private var playback: Task<Void, Never>?
    @Published private(set) var playing = Set<String>()
    private(set) var watchesPlayback = false
    private var running = false
    private var open = false
    private var switches = DeviceSwitches()
    private var listenerGeneration = 0
    private var recoveryRetry: Task<Void, Never>?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rules = (try? JSONDecoder().decode(MixerRules.self, from: defaults.data(forKey: "mixerDevices") ?? Data())) ?? MixerRules()
        levels = (try? JSONDecoder().decode([String: MixLevel].self, from: defaults.data(forKey: "mixerLevels") ?? Data())) ?? [:]
    }

    func watchPlayback(_ enabled: Bool) {
        guard watchesPlayback != enabled else { return }
        watchesPlayback = enabled
        updatePlayback()
    }

    private func updatePlayback() {
        guard running, watchesPlayback, !open, levels.isEmpty else {
            playback?.cancel()
            playback = nil
            let ids = running && watchesPlayback ? Set(applications.map(\.id)) : []
            if playing != ids { playing = ids }
            return
        }
        guard playback == nil else { return }
        playback = Task { [weak self] in
            await PlaybackMonitor().run { [weak self] ids in
                guard !Task.isCancelled, let self, self.playing != ids else { return }
                self.playing = ids
            }
        }
    }

    func refreshOutput() { output = SoundOutput.current() }

    func start() {
        running = true
        refresh()
    }

    func setOpen(_ visible: Bool) {
        open = visible
        if visible {
            warning = nil
            start()
        } else {
            // Closing a popup should not synchronously enumerate audio hardware.
            enqueueRefresh()
        }
    }

    func stop() {
        running = false
        updatePlayback()
        stopMonitoring()
        taps.removeAll()
        reservations.stop()
    }

    private func stopMonitoring() {
        listenerGeneration &+= 1
        recoveryRetry?.cancel()
        recoveryRetry = nil
        listeners.removeAll()
        pendingRefresh?.cancel()
        pendingRefresh = nil
        timer?.invalidate()
        timer = nil
    }

    func serviceRestarted() {
        guard running else { return }
        let interrupted = Set(taps.keys)
        stopMonitoring()
        for tap in taps.values { tap.invalidateAfterServiceRestart() }
        taps.removeAll()
        failed.removeAll()
        errors.removeAll()
        reservations = DeviceReservations()
        switches = DeviceSwitches()
        devices = []
        current = [:]
        applications = []
        output = nil
        refresh()
        guard !interrupted.isEmpty else { return }
        // Devices can reappear before the service accepts tap creation.
        recoveryRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            for id in interrupted { self.failed[id] = nil }
            self.refresh()
        }
    }

    private func enqueueRefresh() {
        guard running, timer != nil, pendingRefresh == nil else { return }
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            self.pendingRefresh = nil
            self.refresh()
        }
    }

    private func updateMonitoring() {
        updatePlayback()
        guard running else { return }
        let needed = open || rules != MixerRules() || !levels.isEmpty || !reservations.held.isEmpty
        guard needed else { stopMonitoring(); return }
        var changes = Set([kAudioHardwarePropertyServiceRestarted, kAudioHardwarePropertyDevices,
                           kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice].map {
            AudioChange(object: SoundOutput.system, selector: $0)
        })
        for device in devices where device.exclusive && rules.disabled.contains(device.id) {
            changes.insert(AudioChange(object: device.object, selector: kAudioDevicePropertyHogMode))
            changes.insert(AudioChange(object: device.object, selector: kAudioDevicePropertyDeviceIsRunningSomewhere))
        }
        if open || !levels.isEmpty {
            changes.insert(AudioChange(object: SoundOutput.system, selector: kAudioHardwarePropertyProcessObjectList))
            for process in SoundOutput.ids(SoundOutput.system, kAudioHardwarePropertyProcessObjectList) {
                changes.insert(AudioChange(object: process, selector: kAudioProcessPropertyIsRunningOutput))
                changes.insert(AudioChange(object: process, selector: kAudioProcessPropertyDevices, scope: AudioSide.output.scope))
            }
        }
        listeners = listeners.filter { changes.contains($0.key) }
        let existing = listeners.count
        for change in changes where listeners[change] == nil {
            let generation = listenerGeneration
            listeners[change] = AudioListener(change) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.listenerGeneration == generation else { return }
                    if change.selector == kAudioHardwarePropertyServiceRestarted {
                        self.serviceRestarted()
                    } else {
                        self.enqueueRefresh()
                    }
                }
            }
        }
        // Playback can start between reading the process list and attaching listeners.
        defer { if listeners.count > existing { enqueueRefresh() } }
        // Keep checking live tap health, failed registrations and device switch cooldowns.
        let settling = switches.settling(at: ProcessInfo.processInfo.systemUptime)
        let frequent = open || !taps.isEmpty || listeners.count < changes.count || settling
        let interval: TimeInterval = frequent ? 1 : 10
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.running, self.timer != nil else { return }
                self.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refresh() {
        defer { updateMonitoring() }
        if open || rules != MixerRules() || !reservations.held.isEmpty {
            let previous = devices
            devices = MixerDevice.connected()
            for side in AudioSide.allCases {
                let list = devices.filter { $0.side == side }
                current[side] = side.current
                if let replacement = switches.replacement(on: side, current: current[side], devices: list,
                    previous: previous, rules: rules, at: ProcessInfo.processInfo.systemUptime) {
                    select(replacement)
                }
            }
            reservations.sync(devices, rules: rules)
            if open { output = SoundOutput.current() }
        }
        guard open || !levels.isEmpty else { return }
        applications = MixerApplication.active()
        let live = Set(applications.map(\.id))
        taps = taps.filter { live.contains($0.key) }
        failed = failed.filter { live.contains($0.key) }
        errors = errors.filter { live.contains($0.key) }
        for app in applications where levels[app.id] != nil { apply(app) }
    }

    func select(_ device: MixerDevice) {
        warning = nil
        guard !rules.disabled.contains(device.id),
              SoundOutput.string(device.object, kAudioDevicePropertyDeviceUID) == device.uid,
              SoundOutput.write(device.object, to: SoundOutput.system, key: device.side.defaultKey) else {
            warning = "Couldn’t switch devices. Check Sound Settings."
            return
        }
        switches.selected(device.side, at: ProcessInfo.processInfo.systemUptime)
        current[device.side] = device.object
        output = SoundOutput.current()
    }

    func favorite(_ device: MixerDevice) {
        guard !rules.disabled.contains(device.id) else { return }
        warning = nil
        switches.cancelPreference(device.side)
        let key = device.side.rawValue
        rules.preferred[key] = rules.preferred[key] == device.id ? nil : device.id
        saveDevices()
    }

    func toggleDisabled(_ device: MixerDevice) {
        warning = nil
        if rules.disabled.contains(device.id) {
            reservations.release(device.id)
            guard reservations.held[device.id] == nil else {
                warning = "Couldn’t release this device. Try again."
                return
            }
            rules.disabled.remove(device.id)
        } else {
            let list = devices.filter { $0.side == device.side }
            var proposed = rules
            proposed.disabled.insert(device.id)
            if device.side.current == device.object {
                guard let alternative = proposed.replacement(for: device.object, among: list, applyPreference: false) else {
                    warning = "Connect another device before disabling the only available one."
                    return
                }
                select(alternative)
                guard warning == nil else { return }
            }
            if proposed.preferred[device.side.rawValue] == device.id { proposed.preferred[device.side.rawValue] = nil }
            rules = proposed
        }
        reservations.sync(devices, rules: rules)
        saveDevices()
    }

    func resetDevices() {
        switches = DeviceSwitches()
        rules = MixerRules()
        reservations.stop()
        warning = reservations.held.isEmpty ? nil : "Couldn’t release a device. Quit Taskbar to release it."
        saveDevices()
    }

    private func saveDevices() {
        defaults.set(try? JSONEncoder().encode(rules), forKey: "mixerDevices")
        updateMonitoring()
    }

    func setLevel(_ level: MixLevel, for app: MixerApplication) {
        levels[app.id] = level == MixLevel() ? nil : level
        defaults.set(try? JSONEncoder().encode(levels), forKey: "mixerLevels")
        apply(app)
        if !open { updateMonitoring() }
    }

    func retry(_ app: MixerApplication) {
        failed[app.id] = nil
        apply(app)
    }

    func resetApps() {
        taps.removeAll()
        levels.removeAll()
        failed.removeAll()
        errors.removeAll()
        defaults.removeObject(forKey: "mixerLevels")
        updateMonitoring()
    }

    private func apply(_ app: MixerApplication) {
        let id = app.id
        guard let level = levels[id] else {
            taps[id] = nil
            errors[id] = nil
            failed[id] = nil
            return
        }
        guard let route = app.route else {
            taps[id] = nil
            errors[id] = "This app needs a single audio output."
            return
        }
        if let tap = taps[id], tap.route == route {
            if tap.healthy { tap.gain.set(level.gain); return }
            taps[id] = nil
            failed[id] = route
            errors[id] = "Audio unavailable. Check system audio access."
            return
        }
        taps[id] = nil
        guard failed[id] != route else { return }
        let tap = MixerTap(route: route)
        do {
            try tap.start(level)
            taps[id] = tap
            errors[id] = nil
            failed[id] = nil
        } catch {
            failed[id] = route
            switch error {
            case MixerTap.Failure.unsupported: errors[id] = "Unsupported output format. Using normal playback."
            default: errors[id] = "Allow system audio recording in Privacy & Security."
            }
        }
    }
}

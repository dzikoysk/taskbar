import AppKit
import Carbon

struct CommandTap {
    private var press: (key: Int, time: TimeInterval)?
    private var commandHeld = false

    mutating func receive(keyCode: Int, flags: NSEvent.ModifierFlags, at timestamp: TimeInterval) -> Bool {
        let otherModifiers: NSEvent.ModifierFlags = [.shift, .control, .option, .function]
        let wasHeld = commandHeld
        commandHeld = flags.contains(.command)
        guard (keyCode == kVK_RightCommand || keyCode == kVK_Command), flags.intersection(otherModifiers).isEmpty else {
            cancel()
            return false
        }
        if commandHeld {
            press = wasHeld ? nil : (keyCode, timestamp)
            return false
        }
        defer { cancel() }
        guard let press, press.key == keyCode else { return false }
        return (0...0.65).contains(timestamp - press.time)
    }

    mutating func cancel() { press = nil }
}

struct ShortcutPreferences: Equatable {
    let launcher: Bool
    let mode: SlotMode

    init(defaults: UserDefaults = .standard) {
        launcher = defaults.object(forKey: "commandLauncher") as? Bool ?? true
        mode = defaults.string(forKey: SlotMode.key).flatMap(SlotMode.init(rawValue:)) ?? .off
    }
}

@MainActor
final class TaskbarShortcuts: ObservableObject {
    @Published private(set) var commandHeld = false
    @Published private(set) var selection: SlotInput.Selection?
    @Published private(set) var launcherHint: String?
    @Published private(set) var unavailable = false
    private let store: WindowStore
    private let open: () -> Void
    private let focus: (ShelfWindow) -> Void
    private var launcherEnabled = false
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var tap = CommandTap()
    private var input = SlotInput() {
        didSet {
            if selection != input.selection { selection = input.selection }
        }
    }

    init(store: WindowStore, open: @escaping () -> Void, focus: @escaping (ShelfWindow) -> Void) {
        self.store = store
        self.open = open
        self.focus = focus
    }

    func configure(trusted: Bool, preferences: ShortcutPreferences) {
        stop()
        guard trusted else {
            if preferences.launcher { launcherHint = "Enable Window Access to tap Command" }
            return
        }
        launcherEnabled = preferences.launcher
        if launcherEnabled { launcherHint = "Tap either Command key" }
        if preferences.mode != .off {
            if installFilter() { return }
            unavailable = true
        }
        startLauncherMonitors()
    }

    private func startLauncherMonitors() {
        guard launcherEnabled else { return }
        // Launcher-only mode needs observation but never consumes an event.
        let events: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.observe(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.observe(event) }
            return event
        }
        if globalMonitor == nil || localMonitor == nil { launcherHint = "Command shortcut unavailable" }
    }

    private func installFilter() -> Bool {
        let events: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, kind, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let shortcuts = Unmanaged<TaskbarShortcuts>.fromOpaque(context).takeUnretainedValue()
                let handled = MainActor.assumeIsolated { shortcuts.consume(kind, event: event) }
                return handled ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        self.port = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard CGEvent.tapIsEnabled(tap: port) else {
            removeFilter()
            return false
        }
        return true
    }

    private func removeFilter() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
    }

    func stop() {
        removeFilter()
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        launcherEnabled = false
        launcherHint = nil
        unavailable = false
        reset()
    }

    private func reset() {
        tap = CommandTap()
        input = SlotInput()
        commandHeld = false
    }

    private func observe(_ event: NSEvent) {
        guard event.type == .flagsChanged else { tap.cancel(); return }
        checkLauncher(key: Int(event.keyCode), flags: event.modifierFlags, time: event.timestamp)
    }

    private func checkLauncher(key: Int, flags: NSEvent.ModifierFlags, time: TimeInterval) {
        guard launcherEnabled, NSEvent.pressedMouseButtons == 0 else { tap = CommandTap(); return }
        if tap.receive(keyCode: key, flags: flags, at: time) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.launcherEnabled else { return }
                self.open()
            }
        }
    }

    private func consume(_ kind: CGEventType, event: CGEvent) -> Bool {
        switch kind {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            reset()
            if kind == .tapDisabledByTimeout, let port {
                CGEvent.tapEnable(tap: port, enable: true)
                if CGEvent.tapIsEnabled(tap: port) { return false }
            }
            removeFilter()
            unavailable = true
            startLauncherMonitors()
        case .flagsChanged:
            let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
            let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let held = flags.contains(.command)
            if commandHeld != held { commandHeld = held }
            if !held && (key == kVK_Command || key == kVK_RightCommand) {
                if let id = input.release(in: store.slots) {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.port != nil, self.store.isTrusted,
                              let window = self.store.windows.first(where: { $0.id == id }) else { return }
                        self.focus(window)
                    }
                }
            } else {
                input.cancel()
            }
            checkLauncher(key: key, flags: flags, time: Double(event.timestamp) / 1e9)
        case .keyDown:
            tap.cancel()
            let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
            return input.keyDown(Int(event.getIntegerValueField(.keyboardEventKeycode)), flags: flags,
                                 repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0, slots: store.slots)
        case .keyUp:
            return input.keyUp(Int(event.getIntegerValueField(.keyboardEventKeycode)))
        default:
            tap.cancel()
            input.cancel()
        }
        return false
    }
}

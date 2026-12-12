import AppKit
import Carbon

enum LauncherShortcut: String, CaseIterable {
    case off, command, control

    static let key = "launcherShortcut"

    static func read(from defaults: UserDefaults) -> Self {
        if let value = defaults.string(forKey: key) { return Self(rawValue: value) ?? .off }
        // Earlier versions stored only the on/off switch.
        return defaults.object(forKey: "commandLauncher") as? Bool == false ? .off : .command
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .command: "⌘ Command"
        case .control: "⌃ Control"
        }
    }

    var flag: NSEvent.ModifierFlags {
        switch self {
        case .off: []
        case .command: .command
        case .control: .control
        }
    }

    func matches(_ code: Int) -> Bool {
        switch self {
        case .off: false
        case .command: code == kVK_Command || code == kVK_RightCommand
        case .control: code == kVK_Control || code == kVK_RightControl
        }
    }
}

struct LauncherTap {
    static let maximumPress: TimeInterval = 0.35
    let shortcut: LauncherShortcut

    init(_ shortcut: LauncherShortcut) {
        self.shortcut = shortcut
    }

    private var press: (key: Int, time: TimeInterval)?
    private var firstRelease: (key: Int, time: TimeInterval)?
    private var modifierHeld = false

    mutating func receive(keyCode: Int, flags: NSEvent.ModifierFlags, at timestamp: TimeInterval,
                          mouseDown: Bool = false) -> Bool {
        let modifiers: NSEvent.ModifierFlags = [.command, .shift, .control, .option, .function]
        let wasHeld = modifierHeld
        modifierHeld = flags.contains(shortcut.flag)
        guard !mouseDown, shortcut.matches(keyCode),
              flags.intersection(modifiers).subtracting(shortcut.flag).isEmpty else {
            cancel()
            return false
        }
        if modifierHeld {
            guard !wasHeld else { cancel(); return false }
            press = (keyCode, timestamp)
            return false
        }
        guard let press, press.key == keyCode, (0...Self.maximumPress).contains(timestamp - press.time) else {
            cancel()
            return false
        }
        self.press = nil
        if let firstRelease, firstRelease.key == keyCode, (0...0.45).contains(press.time - firstRelease.time) {
            self.firstRelease = nil
            return true
        }
        firstRelease = (keyCode, timestamp)
        return false
    }

    mutating func cancel() {
        press = nil
        firstRelease = nil
    }
}

struct ShortcutPreferences: Equatable {
    static let delayKey = "windowNumberDelayMS"
    static let defaultDelay = 180.0
    static let delayRange = 100.0...350.0
    let launcher: LauncherShortcut
    let mode: SlotMode
    let delay: Double

    init(defaults: UserDefaults = .standard) {
        launcher = .read(from: defaults)
        mode = defaults.string(forKey: SlotMode.key).flatMap(SlotMode.init(rawValue:)) ?? .off
        let value = defaults.double(forKey: Self.delayKey)
        delay = Self.delayRange.contains(value) ? value : Self.defaultDelay
    }

    var sharesCommand: Bool { mode == .command && launcher == .command }
}

@MainActor
final class TaskbarShortcuts: ObservableObject {
    @Published private(set) var numbersRevealed = false
    private var pendingReveal: Task<Void, Never>?
    private var activePreferences: ShortcutPreferences?
    @Published private(set) var selection: SlotInput.Selection?
    @Published private(set) var launcherHint: String?
    @Published private(set) var unavailable = false
    private let store: WindowStore
    private let open: () -> Void
    private let focus: (ShelfWindow) -> Void
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var tap = LauncherTap(.off)
    private var input = SlotInput() {
        didSet {
            if selection != input.selection {
                selection = input.selection
                if selection != nil { updateNumbers(held: true, waitForTap: false) }
            }
        }
    }

    init(store: WindowStore, open: @escaping () -> Void, focus: @escaping (ShelfWindow) -> Void) {
        self.store = store
        self.open = open
        self.focus = focus
    }

    func configure(trusted: Bool, preferences: ShortcutPreferences) {
        // Moving the delay slider does not need to reinstall the keyboard filter.
        if trusted, let activePreferences, activePreferences.launcher == preferences.launcher,
           activePreferences.mode == preferences.mode {
            self.activePreferences = preferences
            return
        }
        stop()
        guard trusted else {
            if preferences.launcher != .off { launcherHint = "Enable Window Access to use the launcher shortcut" }
            return
        }
        tap = LauncherTap(preferences.launcher)
        activePreferences = preferences
        if tap.shortcut != .off { launcherHint = "Double-tap \(tap.shortcut.title)" }
        if preferences.mode != .off {
            if installFilter() { return }
            unavailable = true
        }
        startLauncherMonitors()
    }

    private func startLauncherMonitors() {
        guard tap.shortcut != .off else { return }
        // Launcher-only mode needs observation but never consumes an event.
        let events: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.observe(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.observe(event) }
            return event
        }
        if globalMonitor == nil || localMonitor == nil { launcherHint = "Launcher shortcut unavailable" }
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
        tap = LauncherTap(.off)
        activePreferences = nil
        launcherHint = nil
        unavailable = false
        reset()
    }

    private func reset() {
        tap = LauncherTap(tap.shortcut)
        input = SlotInput()
        updateNumbers(held: false, waitForTap: false)
    }

    // A digit bypasses the delay. Once the hint appears, this press is a hold.
    func updateNumbers(held: Bool, waitForTap: Bool) {
        if held && waitForTap {
            guard !numbersRevealed, pendingReveal == nil else { return }
            let delay = activePreferences?.delay ?? ShortcutPreferences.defaultDelay
            pendingReveal = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                self?.pendingReveal = nil
                self?.tap.cancel()
                self?.numbersRevealed = true
            }
        } else {
            pendingReveal?.cancel()
            pendingReveal = nil
            if numbersRevealed != held { numbersRevealed = held }
        }
    }

    private func observe(_ event: NSEvent) {
        guard event.type == .flagsChanged else { tap.cancel(); return }
        checkLauncher(key: Int(event.keyCode), flags: event.modifierFlags, time: event.timestamp)
    }

    private func checkLauncher(key: Int, flags: NSEvent.ModifierFlags, time: TimeInterval) {
        guard tap.shortcut != .off else { return }
        if tap.receive(keyCode: key, flags: flags, at: time, mouseDown: NSEvent.pressedMouseButtons != 0) {
            DispatchQueue.main.async { [weak self, shortcut = tap.shortcut] in
                guard let self, self.tap.shortcut == shortcut else { return }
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
            updateNumbers(held: held, waitForTap: activePreferences?.sharesCommand == true)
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
            tap.cancel()
            return input.keyUp(Int(event.getIntegerValueField(.keyboardEventKeycode)))
        default:
            tap.cancel()
            input.cancel()
        }
        return false
    }
}

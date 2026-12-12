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

@MainActor
final class LauncherShortcut {
    static let title = "Tap either Command key"
    private let open: () -> Void
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var tap = CommandTap()

    init(open: @escaping () -> Void) {
        self.open = open
    }

    func start() -> Bool {
        guard globalMonitor == nil else { return true }
        let events: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
        }
        guard globalMonitor != nil else { return false }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
            return event
        }
        return true
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        tap = CommandTap()
    }

    private func receive(_ event: NSEvent) {
        guard event.type == .flagsChanged else { tap.cancel(); return }
        guard NSEvent.pressedMouseButtons == 0 else { tap = CommandTap(); return }
        if tap.receive(keyCode: Int(event.keyCode), flags: event.modifierFlags, at: event.timestamp) {
            DispatchQueue.main.async { [weak self] in self?.open() }
        }
    }
}

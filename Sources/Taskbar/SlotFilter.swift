import AppKit
import Synchronization

// Only the filter thread owns the event ports and SlotInput. The UI publishes
// immutable window mappings and receives actions without a synchronous hop.
final class SlotFilter: Sendable {
    enum Action: Sendable {
        case flags(Int, UInt64, TimeInterval)
        case reset
        case cancel
        case focus(SlotInput.Selection)
        case unavailable
    }

    private let slots: Mutex<WindowSlots?>
    private let wake = Mutex<(@Sendable () -> Void)?>(nil)
    private let deliver: @MainActor @Sendable (SlotFilter, Action) -> Void

    init(slots: WindowSlots, deliver: @escaping @MainActor @Sendable (SlotFilter, Action) -> Void) {
        self.slots = Mutex(slots)
        self.deliver = deliver
    }

    func update(_ next: WindowSlots) {
        slots.withLock { if $0 != nil { $0 = next } }
    }

    func start() {
        Thread.detachNewThread { [self] in
            Thread.current.name = "Taskbar window shortcuts"
            Thread.current.qualityOfService = .userInteractive
            let loop = CFRunLoopGetCurrent()!
            nonisolated(unsafe) let target = loop
            wake.withLock { callback in
                callback = {
                    CFRunLoopPerformBlock(target, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
                    CFRunLoopWakeUp(target)
                }
            }
            defer { wake.withLock { $0 = nil } }
            guard slots.withLock({ $0 != nil }) else { return }
            Worker(owner: self).run(on: loop)
            if slots.withLock({ $0 != nil }) { post(.unavailable) }
        }
    }

    func stop() {
        slots.withLock { $0 = nil }
        let signal = wake.withLock { $0 }
        signal?()
    }

    private func post(_ action: Action) {
        let deadline = DispatchTime.now() + .milliseconds(750)
        DispatchQueue.main.async { [self] in
            // Never replay old window switches after a UI stall.
            if case .unavailable = action { deliver(self, action) }
            else { deliver(self, .now() > deadline ? .reset : action) }
        }
    }

    final class Worker {
        let owner: SlotFilter
        var input = SlotInput()
        var disabled = false
        var needsCancellation = false

        init(owner: SlotFilter) { self.owner = owner }

        func run(on loop: CFRunLoop) {
            var ports: [CFMachPort] = []
            defer {
                for port in ports { CFMachPortInvalidate(port) }
            }
            // Observe mouse activity only to cancel pending chords. It must
            // never wait for the UI or the keyboard filter to process it.
            let groups: [(CGEventTapOptions, [CGEventType])] = [
                (.listenOnly, [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]),
                (.defaultTap, [.flagsChanged, .keyDown, .keyUp])
            ]
            for (options, kinds) in groups {
                let mask = kinds.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
                guard let port = CGEvent.tapCreate(
                    tap: .cgSessionEventTap, place: .headInsertEventTap, options: options, eventsOfInterest: mask,
                    callback: { _, kind, event, context in
                        guard let context else { return Unmanaged.passUnretained(event) }
                        let worker = Unmanaged<Worker>.fromOpaque(context).takeUnretainedValue()
                        return worker.consume(kind, event) ? nil : Unmanaged.passUnretained(event)
                    }, userInfo: Unmanaged.passUnretained(self).toOpaque()
                ) else { return }
                ports.append(port)
                guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
                CFRunLoopAddSource(loop, source, .defaultMode)
                guard CGEvent.tapIsEnabled(tap: port) else { return }
            }
            withExtendedLifetime(self) { CFRunLoopRun() }
        }

        func consume(_ kind: CGEventType, _ event: CGEvent) -> Bool {
            if kind == .tapDisabledByTimeout || kind == .tapDisabledByUserInput {
                // Leave the filter disabled until the user explicitly retries.
                disabled = true
                CFRunLoopStop(CFRunLoopGetCurrent())
                return false
            }
            guard !disabled else { return false }
            var key: Int { Int(event.getIntegerValueField(.keyboardEventKeycode)) }
            switch kind {
            case .flagsChanged:
                input.cancel()
                needsCancellation = true
                owner.post(.flags(key, event.flags.rawValue, Double(event.timestamp) / 1e9))
            case .keyDown:
                cancelLauncher()
                // If the mapping is being replaced, leave the shortcut to macOS.
                let snapshot = owner.slots.withLockIfAvailable { $0 } ?? nil
                let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let before = input.selection
                let handled = input.keyDown(key, flags: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)),
                                            repeating: repeating, slots: snapshot) { owner.post(.focus($0)) }
                if before != nil && input.selection == nil { owner.post(.cancel) }
                return handled
            case .keyUp:
                cancelLauncher()
                return input.keyUp(key)
            default:
                if input.selection != nil { owner.post(.cancel) }
                input.cancel()
                cancelLauncher()
            }
            return false
        }

        func cancelLauncher() {
            if needsCancellation { owner.post(.cancel) }
            needsCancellation = false
        }
    }
}

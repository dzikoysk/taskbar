import AppKit
import Carbon

enum WindowSlotChecks {
    static func run() {
        let primary = ShelfDisplay(id: 1, bounds: .zero, isPrimary: true)
        let left = ShelfDisplay(id: 2, bounds: CGRect(x: -1200, y: 0, width: 1200, height: 900), isPrimary: false)
        let right = ShelfDisplay(id: 3, bounds: CGRect(x: 1400, y: 0, width: 1200, height: 900), isPrimary: false)
        let displays = [right, left, primary]
        func window(_ id: UInt64, _ display: CGDirectDisplayID?) -> ShelfWindow {
            ShelfWindow(id: id, pid: 12, appName: "Finder", title: "Desktop", frame: nil,
                        displayID: display, isMinimized: id == 22, isFocused: id == 11)
        }
        let windows = [window(33, 2), window(11, 1), window(44, 3), window(22, 1), window(55, nil)]
        let slots = WindowSlots(windows: windows, displays: displays)
        precondition(slots.target(0) == nil && slots.target(5) == nil && slots.number(for: 55) == nil)
        for (index, id) in ([11, 22, 33, 44] as [UInt64]).enumerated() {
            precondition(slots.target(index + 1) == id && slots.number(for: id) == index + 1)
        }
        let moved = WindowSlots(windows: windows.reversed(), displays: displays)
        precondition(moved.number(for: 11) == 2 && moved.number(for: 22) == 1)
        let switched = WindowSlots(windows: windows, displays: [
            ShelfDisplay(id: 2, bounds: left.bounds, isPrimary: true),
            ShelfDisplay(id: 1, bounds: primary.bounds, isPrimary: false)
        ])
        precondition(switched.target(1) == 33 && switched.target(2) == 11 && switched.number(for: 44) == nil)
        for held in [false, true] {
            precondition(!SlotMode.off.showsNumbers(commandHeld: held))
            precondition(SlotMode.command.showsNumbers(commandHeld: held) == held)
            precondition(SlotMode.always.showsNumbers(commandHeld: held))
        }

        var input = SlotInput()
        func press(_ key: Int, _ flags: NSEvent.ModifierFlags = .command, in order: WindowSlots? = nil) -> Bool {
            input.keyDown(key, flags: flags, repeating: false, slots: order ?? slots)
        }
        for flags: NSEvent.ModifierFlags in [[], .shift, [.command, .shift], [.command, .option],
                                             [.command, .control], [.command, .function]] {
            precondition(!press(kVK_ANSI_1, flags) && !input.keyUp(kVK_ANSI_1))
        }
        precondition(!press(kVK_ANSI_C) && !press(kVK_ANSI_0) && !press(kVK_ANSI_5))
        precondition(press(kVK_ANSI_2))
        precondition(input.keyDown(kVK_ANSI_2, flags: .command, repeating: true, slots: slots))
        precondition(input.selection?.number == 2 && input.release(in: slots) == 22)
        precondition(input.keyUp(kVK_ANSI_2) && !input.keyUp(kVK_ANSI_2))
        precondition(press(kVK_ANSI_Keypad3, [.command, .numericPad]) && input.release(in: slots) == 33)
        precondition(press(kVK_ANSI_1) && input.release(in: moved) == nil)
        precondition(press(kVK_ANSI_1) && press(kVK_Escape) && input.keyUp(kVK_Escape) && input.release(in: slots) == nil)
        precondition(!press(kVK_Escape))
        precondition(press(kVK_ANSI_2) && !press(kVK_ANSI_C) && input.release(in: slots) == nil)
        precondition(press(kVK_ANSI_1) && press(kVK_ANSI_9) && input.release(in: slots) == nil)
        let many = WindowSlots(windows: (1...12).map { window(UInt64($0 + 100), 1) }, displays: displays)
        for (key, expected) in [(kVK_ANSI_0, 110), (kVK_ANSI_1, 111), (kVK_ANSI_2, 112)] {
            precondition(press(kVK_ANSI_1, in: many) && input.keyUp(kVK_ANSI_1))
            precondition(press(key, in: many) && input.keyUp(key))
            precondition(input.release(in: many) == UInt64(expected))
        }
        print("Window numbers: verified display order, reordering, visibility, modifiers, key repeats, cancellation and two-digit shortcuts.")
    }
}

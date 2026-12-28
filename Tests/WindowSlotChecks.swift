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
        var pending = window(66, 1)
        pending.isConfirmed = false
        precondition(WindowSlots(windows: [pending] + windows, displays: displays) == slots)
        var shared = SharedWindowOrder()
        let initial = shared.arrange([pending] + windows, displays: displays)
        precondition(WindowSlots(ordered: initial) == slots)
        shared.move(initial[2], relativeTo: initial[0], after: false)
        let mirrored = shared.arrange(windows, displays: displays)
        precondition(mirrored.map(\.id) == [33, 11, 22, 44])
        precondition(mirrored.first?.displayID == 2 && mirrored[2].isMinimized)
        precondition(WindowSlots(ordered: mirrored).target(1) == 33)
        precondition(WindowSlots(windows: windows, displays: displays) == slots)
        shared.move(mirrored[0], relativeTo: mirrored[2], after: true)
        precondition(shared.arrange(windows, displays: [primary]).map(\.id) == [11, 22])
        precondition(shared.arrange(windows, displays: displays).map(\.id) == [11, 22, 33, 44])

        let separate = WindowSpaces(active: [1, 2], known: [1, 2, 3])
        precondition(separate.remoteTarget([(11, [3])]) == 11)
        precondition(separate.remoteTarget([(11, [3]), (22, [2])]) == nil)
        precondition(separate.remoteTarget([(11, [1, 3])]) == nil)
        precondition(separate.remoteTarget([(11, [9]), (22, [])]) == nil)
        precondition(WindowSpaces.unavailable.remoteTarget([(11, [3])]) == nil)
        precondition(separate.remoteTarget([]) == nil)
        precondition(separate.remoteTarget([(11, []), (22, [3])]) == 22)
        precondition(separate.remoteTarget([(11, [2]), (22, [3])]) == nil)
        let saved = [window(77, 1), window(88, 2)]
        let incoming = separate.incomingWindows(on: 1, activeWindows: initial, saved: saved)
        precondition(shared.arrange(incoming, displays: displays).map(\.id) == [33, 44, 77])
        let linked = WindowSpaces(active: [1], known: [1, 2])
        for display in [primary, left] {
            precondition(linked.incomingWindows(on: display.id, activeWindows: initial, saved: saved) == saved)
        }
        var original = window(90, 2)
        original.nativeWindow = NativeWindow(pid: original.pid, number: 42)
        var replacement = window(91, 1)
        replacement.nativeWindow = original.nativeWindow
        _ = shared.arrange([original] + windows, displays: displays)
        shared.move(original, relativeTo: initial[0], after: false)
        shared.retain(native: [original.nativeWindow!], ids: [11, 22, 33, 44])
        precondition(shared.arrange([replacement] + windows, displays: displays).first?.id == 91)
        shared.retain(native: [], ids: [11, 22, 33, 44])
        precondition(shared.arrange([replacement] + windows, displays: displays).last?.id == 91)
        print("Shared buttons: verified ordering, slots, display removal, Spaces and wake recovery.")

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
        var focused: [UInt64] = []
        func press(_ key: Int, _ flags: NSEvent.ModifierFlags = .command, in order: WindowSlots? = nil) -> Bool {
            input.keyDown(key, flags: flags, repeating: false, slots: order ?? slots) { focused.append($0.id) }
        }
        for flags: NSEvent.ModifierFlags in [[], .shift, [.command, .shift], [.command, .option],
                                             [.command, .control], [.command, .function]] {
            precondition(!press(kVK_ANSI_1, flags) && !input.keyUp(kVK_ANSI_1))
        }
        precondition(!press(kVK_ANSI_C) && !press(kVK_ANSI_0) && !press(kVK_ANSI_5))
        precondition(press(kVK_ANSI_2))
        precondition(input.keyDown(kVK_ANSI_2, flags: .command, repeating: true, slots: slots) { focused.append($0.id) })
        precondition(input.keyDown(kVK_ANSI_2, flags: .command, repeating: true, slots: nil) { focused.append($0.id) })
        precondition(input.selection?.number == 2 && focused == [22])
        precondition(input.keyUp(kVK_ANSI_2) && !input.keyUp(kVK_ANSI_2))
        precondition(press(kVK_ANSI_Keypad3, [.command, .numericPad]) && focused.last == 33)
        precondition(!press(kVK_Escape) && !input.keyUp(kVK_Escape) && input.selection == nil)
        precondition(press(kVK_ANSI_2) && !press(kVK_ANSI_C) && input.selection == nil)
        precondition(press(kVK_ANSI_1) && !press(kVK_ANSI_9) && input.selection == nil)
        let many = WindowSlots(windows: (1...12).map { window(UInt64($0 + 100), 1) }, displays: displays)
        func sequence(_ keys: [Int], in order: WindowSlots, expected: [UInt64]) {
            input.cancel()
            focused.removeAll()
            for (index, key) in keys.enumerated() {
                precondition(press(key, in: order))
                precondition(focused == Array(expected.prefix(index + 1)))
                precondition(input.keyUp(key))
            }
            precondition(focused == expected)
        }
        sequence([kVK_ANSI_1, kVK_ANSI_2], in: slots, expected: [11, 22])
        sequence([kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3], in: many, expected: [101, 112, 103])
        sequence([kVK_ANSI_1, kVK_ANSI_8], in: many, expected: [101, 108])
        sequence([kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_1, kVK_ANSI_0], in: many, expected: [105, 106, 101, 110])
        sequence([kVK_ANSI_1, kVK_ANSI_1], in: many, expected: [101, 111])
        sequence([kVK_ANSI_1], in: many, expected: [101])
        input.cancel() // Command released
        precondition(press(kVK_ANSI_2, in: many) && focused == [101, 102])
        precondition(press(kVK_ANSI_1, in: moved) && press(kVK_ANSI_2, in: many) && focused.last == 102)
        precondition(!press(kVK_ANSI_0, in: many) && input.selection == nil)
        print("Window numbers: verified immediate combination, fallback, release reset, reordering and repeat handling.")
    }
}

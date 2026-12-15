import AppKit
import Carbon

enum SlotMode: String, CaseIterable {
    case off, command, always

    static let key = "windowSlotMode"

    var title: String {
        switch self {
        case .off: "Off"
        case .command: "While holding ⌘"
        case .always: "Always"
        }
    }

    func showsNumbers(commandHeld: Bool) -> Bool {
        self == .always || (self == .command && commandHeld)
    }
}

struct WindowSlots: Equatable {
    private let ids: [ShelfWindow.ID]
    private let positions: [ShelfWindow.ID: Int]

    init(windows: [ShelfWindow], displays: [ShelfDisplay]) {
        let groups = Dictionary(grouping: windows.filter(\.isConfirmed), by: \.displayID)
        let screens = displays.sorted { a, b in
            if a.isPrimary != b.isPrimary { return a.isPrimary }
            if a.bounds.minX != b.bounds.minX { return a.bounds.minX < b.bounds.minX }
            if a.bounds.minY != b.bounds.minY { return a.bounds.minY < b.bounds.minY }
            return a.id < b.id
        }
        ids = screens.flatMap { groups[$0.id, default: []].map(\.id) }
        positions = Dictionary(uniqueKeysWithValues: zip(ids, 1...))
    }

    func number(for id: ShelfWindow.ID) -> Int? { positions[id] }

    func target(_ number: Int) -> ShelfWindow.ID? {
        guard number > 0, number <= ids.count else { return nil }
        return ids[number - 1]
    }
}

// Each digit focuses immediately. Extend the current number only while its window still owns that slot.
struct SlotInput {
    struct Selection: Equatable {
        let number: Int
        let id: ShelfWindow.ID
    }

    private static let digits = [
        kVK_ANSI_0: 0, kVK_ANSI_1: 1, kVK_ANSI_2: 2, kVK_ANSI_3: 3, kVK_ANSI_4: 4,
        kVK_ANSI_5: 5, kVK_ANSI_6: 6, kVK_ANSI_7: 7, kVK_ANSI_8: 8, kVK_ANSI_9: 9,
        kVK_ANSI_Keypad0: 0, kVK_ANSI_Keypad1: 1, kVK_ANSI_Keypad2: 2, kVK_ANSI_Keypad3: 3, kVK_ANSI_Keypad4: 4,
        kVK_ANSI_Keypad5: 5, kVK_ANSI_Keypad6: 6, kVK_ANSI_Keypad7: 7, kVK_ANSI_Keypad8: 8, kVK_ANSI_Keypad9: 9
    ]
    private var consumed = Set<Int>()
    private(set) var selection: Selection?

    mutating func keyDown(_ key: Int, flags: NSEvent.ModifierFlags, repeating: Bool, slots: WindowSlots?,
                          focus: (Selection) -> Void) -> Bool {
        if repeating { return consumed.contains(key) }
        consumed.remove(key)
        guard let slots, flags.intersection([.command, .shift, .control, .option, .function]) == .command,
              let digit = Self.digits[key] else {
            cancel()
            return false
        }
        var number = digit
        if let previous = selection, slots.target(previous.number) == previous.id {
            let combined = previous.number * 10 + digit
            if slots.target(combined) != nil { number = combined }
        }
        guard let id = slots.target(number) else {
            cancel()
            return false
        }
        let target = Selection(number: number, id: id)
        selection = target
        consumed.insert(key)
        focus(target)
        return true
    }

    mutating func keyUp(_ key: Int) -> Bool {
        consumed.remove(key) != nil
    }

    mutating func cancel() {
        selection = nil
    }
}

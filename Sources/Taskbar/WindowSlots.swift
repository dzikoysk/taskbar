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
        let groups = Dictionary(grouping: windows, by: \.displayID)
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

// Commit on Command release so every window is reachable, including 10 and up.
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
    private var invalid = false

    mutating func keyDown(_ key: Int, flags: NSEvent.ModifierFlags, repeating: Bool, slots: WindowSlots) -> Bool {
        if repeating { return consumed.contains(key) }
        consumed.remove(key)
        if key == kVK_Escape && (selection != nil || invalid) {
            cancel()
            consumed.insert(key)
            return true
        }
        guard flags.intersection([.command, .shift, .control, .option, .function]) == .command,
              let digit = Self.digits[key] else {
            cancel()
            return false
        }
        let prefix = selection?.number ?? 0
        let next = prefix * 10 + digit
        guard !invalid, let id = slots.target(next) else {
            if selection == nil && !invalid { return false }
            // An out-of-range continuation must not focus the shorter prefix.
            invalid = true
            selection = nil
            consumed.insert(key)
            return true
        }
        selection = Selection(number: next, id: id)
        consumed.insert(key)
        return true
    }

    mutating func keyUp(_ key: Int) -> Bool {
        consumed.remove(key) != nil
    }

    mutating func cancel() {
        selection = nil
        invalid = false
    }

    mutating func release(in slots: WindowSlots) -> ShelfWindow.ID? {
        defer { cancel() }
        guard let selection, slots.target(selection.number) == selection.id else { return nil }
        return selection.id
    }
}

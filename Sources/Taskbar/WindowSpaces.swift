import AppKit
import ApplicationServices

// AppKit only exposes isOnActiveSpace for our own NSWindows. Resolve the
// WindowServer queries at runtime so an OS change cannot prevent launch.
struct WindowSpaces: Sendable, Equatable {
    typealias ID = UInt64
    let active: Set<ID>
    let known: Set<ID>
    var byDisplay: [CGDirectDisplayID: ID] = [:]
    var fullScreen: Set<ID> = []
    var knownByDisplay: [CGDirectDisplayID: Set<ID>] = [:]
    static let unavailable = Self(active: [], known: [])
    static let fallback = Self(active: [0], known: [0])

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }

    private static let connection = symbol("CGSMainConnectionID", as: (@convention(c) () -> Int32).self)
    private static let displays = symbol("CGSCopyManagedDisplaySpaces",
        as: (@convention(c) (Int32) -> Unmanaged<CFArray>?).self)
    private static let memberships = symbol("CGSCopySpacesForWindows",
        as: (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?).self)
    private static let number = symbol("_AXUIElementGetWindow",
        as: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)

    static func current() -> Self {
        guard let connection, let displays, memberships != nil, number != nil else { return .fallback }
        guard let rows = displays(connection())?.takeRetainedValue() as? [[String: Any]],
              !rows.isEmpty else { return .unavailable }
        var byDisplay: [CGDirectDisplayID: ID] = [:]
        var active = Set<ID>()
        var fullScreen = Set<ID>()
        var knownByDisplay: [CGDirectDisplayID: Set<ID>] = [:]
        var known = Set<ID>()
        for row in rows {
            guard let current = row["Current Space"] as? [String: Any],
                  let id = current["ManagedSpaceID"] as? ID,
                  let list = row["Spaces"] as? [[String: Any]] else { return .unavailable }
            let ids = list.compactMap { $0["ManagedSpaceID"] as? ID }
            guard ids.count == list.count, ids.contains(id) else { return .unavailable }
            if let type = current["type"] as? Int, type != 0 { fullScreen.insert(id) }
            var display: CGDirectDisplayID = 0
            if let name = row["Display Identifier"] as? String, let uuid = UUID(uuidString: name),
               let value = CFUUIDCreateFromString(nil, uuid.uuidString as CFString) {
                display = CGDisplayGetDisplayIDFromUUID(value)
            } else if row["Display Identifier"] as? String == "Main" {
                display = CGMainDisplayID()
            }
            if display != 0 {
                byDisplay[display] = id
                knownByDisplay[display] = Set(ids)
            }
            active.insert(id)
            known.formUnion(ids)
        }
        return Self(active: active, known: known, byDisplay: byDisplay,
                    fullScreen: fullScreen, knownByDisplay: knownByDisplay)
    }

    func desktop(on display: CGDirectDisplayID) -> ID? {
        if self == .fallback { return nil }
        return byDisplay[display] ?? (active.count == 1 ? active.first : nil)
    }

    func keepsPanel(space: ID?, on display: CGDirectDisplayID) -> Bool {
        guard desktop(on: display) != nil else { return space == nil }
        guard let space, !fullScreen.contains(space) else { return false }
        return (knownByDisplay[display] ?? known).contains(space)
    }

    static func windowID(_ element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard number?(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    static func spaces(for id: CGWindowID) -> Set<ID> {
        guard let connection, let memberships,
              let ids = memberships(connection(), 7, [id] as CFArray)?.takeRetainedValue() as? [ID] else { return [] }
        return Set(ids)
    }

    func owner(of memberships: Set<ID>, display: CGDirectDisplayID? = nil, includeFullScreen: Bool = false) -> ID? {
        if self == .fallback { return 0 }
        if let display, let local = byDisplay[display], memberships.contains(local) {
            return !includeFullScreen && fullScreen.contains(local) ? nil : local
        }
        let matches = active.intersection(memberships)
        return matches.subtracting(fullScreen).min() ?? (includeFullScreen ? matches.min() : nil)
    }
}

// Only reconcile active Spaces. An AX window disappearing while its desktop
// is inactive says nothing about whether the window has closed.
struct SpaceInventory<Key: WindowIdentifier>: Sendable {
    private var inventories: [WindowSpaces.ID: WindowInventory<Key>] = [:]
    private var active = Set<WindowSpaces.ID>()
    private var nextID: UInt64 = 0

    // Keep the last scanned set separate from the desktop currently displayed.
    // A rapid switch can skip the intermediate desktop's scan entirely.
    private var scanned = Set<WindowSpaces.ID>()

    func validatedCache(for spaces: WindowSpaces, matches: (Key, WindowSpaces.ID) -> Bool)
        -> [WindowSpaces.ID: Set<Key>] {
        var valid: [WindowSpaces.ID: Set<Key>] = [:]
        for id in spaces.active.subtracting(active) {
            guard let inventory = inventories[id] else { continue }
            valid[id] = Set(inventory.identities.filter { matches($0, id) })
        }
        return valid
    }

    mutating func activate(_ spaces: WindowSpaces, validated: [WindowSpaces.ID: Set<Key>]) {
        for id in spaces.active.subtracting(active) {
            inventories[id]?.retainCached(validated[id] ?? [])
        }
        active = spaces.active
    }

    mutating func reconcile(_ windows: [WindowSnapshot<Key>], spaces: WindowSpaces,
                            unreachable: Set<pid_t>, at time: TimeInterval, running: Set<pid_t>) {
        let arrivals = scanned.isEmpty ? [] : spaces.active.subtracting(scanned)
        scanned = spaces.active
        // If a full scan wins the race with activation, its incoming cache
        // hasn't been validated. Don't retain stale buttons on AX timeout.
        let unvalidated = spaces.active.subtracting(active)
        active = spaces.active
        inventories = inventories.filter { spaces.known.contains($0.key) }
        let groups = Dictionary(grouping: windows, by: \.space)
        for id in active {
            var inventory = inventories.removeValue(forKey: id) ?? WindowInventory()
            // IDs must stay unique across Spaces for preview and shortcut safety.
            inventory.nextID = nextID
            inventory.reconcile(groups[id] ?? [], unreachable: unvalidated.contains(id) ? [] : unreachable,
                                at: time, running: running, confirmImmediately: arrivals.contains(id))
            nextID = inventory.nextID
            inventories[id] = inventory
        }
    }

    mutating func clear() { inventories.removeAll(); scanned.removeAll(); active.removeAll() }
    mutating func windows(names: [pid_t: String], displays: [ShelfDisplay]) -> [ShelfWindow] {
        active.sorted().flatMap { inventories[$0]?.windows(names: names, displays: displays) ?? [] }
    }
    // Rendering an inactive panel must never make its windows actionable.
    func savedWindows(on space: WindowSpaces.ID, names: [pid_t: String], displays: [ShelfDisplay]) -> [ShelfWindow] {
        guard var saved = inventories[space] else { return [] }
        return saved.windows(names: names, displays: displays)
    }

    mutating func suspend() { active.removeAll() }
    var pendingPreviewIDs: Set<UInt64> {
        var ids = Set<UInt64>()
        for (space, inventory) in inventories {
            ids.formUnion(inventory.pendingPreviewIDs)
            if !active.contains(space) { ids.formUnion(inventory.windowIDs) }
        }
        return ids
    }
    func identity(for id: UInt64) -> Key? {
        for space in active {
            if let key = inventories[space]?.identity(for: id) { return key }
        }
        return nil
    }
    func contains(_ key: Key) -> Bool {
        inventories.values.contains { $0.id(for: key) != nil }
    }
    func id(for key: Key) -> UInt64? {
        for space in active {
            if let id = inventories[space]?.id(for: key) { return id }
        }
        return nil
    }
    mutating func updateTitle(_ title: String?, for key: Key, id: UInt64) -> Bool {
        for space in active {
            if inventories[space]?.updateTitle(title, for: key, id: id) == true { return true }
        }
        return false
    }
    mutating func move(_ source: UInt64, relativeTo target: UInt64, after: Bool) {
        for space in active { inventories[space]?.move(source, relativeTo: target, after: after) }
    }
}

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
    var fullScreenWindows: [CGWindowID: ID] = [:]
    var uuids: [ID: String] = [:]
    private(set) var origins: [ID: ID] = [:]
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
        var fullScreenWindows: [CGWindowID: ID] = [:]
        var uuids: [ID: String] = [:]
        var knownByDisplay: [CGDirectDisplayID: Set<ID>] = [:]
        var known = Set<ID>()
        for row in rows {
            guard let current = row["Current Space"] as? [String: Any],
                  let id = current["ManagedSpaceID"] as? ID,
                  let list = row["Spaces"] as? [[String: Any]] else { return .unavailable }
            let ids = list.compactMap { $0["ManagedSpaceID"] as? ID }
            guard ids.count == list.count, ids.contains(id) else { return .unavailable }
            for (space, spaceID) in zip(list, ids) {
                uuids[spaceID] = space["uuid"] as? String
                guard space["type"] as? Int == 4 else { continue }
                fullScreen.insert(spaceID)
                if let window = space["fs_wid"] as? CGWindowID, window != 0 {
                    fullScreenWindows[window] = spaceID
                }
            }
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
                    fullScreen: fullScreen, knownByDisplay: knownByDisplay,
                    fullScreenWindows: fullScreenWindows, uuids: uuids)
    }

    // Numeric Space IDs can be reused. Save only UUID pairs, never window titles or app IDs.
    static let originsKey = "fullScreenDesktopOrigins"
    var savedOrigins: [String: String] {
        var pairs: [String: String] = [:]
        for (full, origin) in origins {
            if let uuid = uuids[full] { pairs[uuid] = uuids[origin] }
        }
        return pairs
    }

    // WindowServer moves the window into a new Space without retaining its old membership.
    // Bind once at creation. Visiting an existing full-screen Space must never reparent it.
    func linkingFullScreen(from previous: Self, defaults: UserDefaults = .standard) -> Self {
        var next = self
        next.origins.removeAll()
        let saved = previous.active.isEmpty && !fullScreen.isEmpty
            ? defaults.dictionary(forKey: Self.originsKey) as? [String: String] : nil
        for full in fullScreen {
            let display = knownByDisplay.first { $0.value.contains(full) }
            let desktops = (display?.value ?? known).subtracting(fullScreen)
            let existing = previous.fullScreen.contains(full) && sameSpace(full, asIn: previous)
            if existing, let origin = previous.origins[full], desktops.contains(origin), sameSpace(origin, asIn: previous) {
                next.origins[full] = origin
            } else if let uuid = uuids[full], let source = saved?[uuid],
                      let desktop = desktops.first(where: { uuids[$0] == source }) {
                next.origins[full] = desktop
            } else if desktops.count == 1 {
                next.origins[full] = desktops.first
            } else if !existing, let prior = display.flatMap({ previous.desktop(on: $0.key) }) ?? previous.onlyActive {
                let origin = previous.barID(prior)
                if desktops.contains(origin), sameSpace(origin, asIn: previous) { next.origins[full] = origin }
            }
        }
        return next
    }

    private func sameSpace(_ id: ID, asIn previous: Self) -> Bool {
        guard let uuid = uuids[id], let prior = previous.uuids[id] else { return true }
        return uuid == prior
    }

    private var onlyActive: ID? { active.count == 1 ? active.first : nil }
    func barID(_ space: ID) -> ID { origins[space] ?? space }
    var activeBars: Set<ID> { Set(active.map(barID)) }
    var buttonSpaces: Set<ID> {
        let bars = activeBars
        return bars.union(origins.compactMap { bars.contains($0.value) ? $0.key : nil })
    }

    // During the animation the membership query can briefly return no Space.
    func linkedSpace(for window: CGWindowID, memberships: Set<ID>, previous: ID) -> ID? {
        let bar = barID(previous)
        if let full = fullScreenWindows[window], barID(full) == bar { return full }
        return memberships.first { barID($0) == bar }
    }

    func desktop(on display: CGDirectDisplayID) -> ID? {
        if self == .fallback { return nil }
        return byDisplay[display] ?? onlyActive
    }

    func incomingWindows(on display: CGDirectDisplayID, activeWindows: [ShelfWindow],
                         saved: [ShelfWindow]) -> [ShelfWindow] {
        // With separate Spaces disabled, all screens switch together.
        if active.count == 1 { return saved }
        return activeWindows.filter { $0.displayID != display } + saved.filter { $0.displayID == display }
    }

    func keepsPanel(space: ID?, on display: CGDirectDisplayID) -> Bool {
        guard desktop(on: display) != nil else { return space == nil }
        guard let space, !fullScreen.contains(space) else { return false }
        return (knownByDisplay[display] ?? known).contains(space)
    }

    // Finder owns the desktop itself. Only a real window on another Space
    // should take us away from the current desktop.
    func remoteTarget(_ windows: [(CGWindowID, Set<ID>)]) -> CGWindowID? {
        guard !active.isEmpty, windows.allSatisfy({ active.isDisjoint(with: $0.1) }) else { return nil }
        return windows.first { !known.isDisjoint(with: $0.1) }?.0
    }

    static func windowID(_ element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard number?(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    static func spaces(for id: CGWindowID) -> Set<ID> {
        membershipsIfAvailable(for: id) ?? []
    }

    static func membershipsIfAvailable(for id: CGWindowID) -> Set<ID>? {
        guard let connection, let memberships,
              let ids = memberships(connection(), 7, [id] as CFArray)?.takeRetainedValue() as? [ID] else { return nil }
        return Set(ids)
    }

    func owner(of memberships: Set<ID>, display: CGDirectDisplayID? = nil, includeFullScreen: Bool = false) -> ID? {
        if self == .fallback { return 0 }
        if let display, let local = byDisplay[display], memberships.contains(local) {
            return !includeFullScreen && fullScreen.contains(local) ? nil : local
        }
        let matches = active.intersection(memberships)
        if let desktop = matches.subtracting(fullScreen).min() { return desktop }
        guard includeFullScreen else { return nil }
        return matches.min() ?? buttonSpaces.intersection(memberships).min()
    }
}

// Only reconcile active Spaces. An AX window disappearing while its desktop
// is inactive says nothing about whether the window has closed.
struct SpaceInventory<Key: WindowIdentifier>: Sendable {
    private var inventories: [WindowSpaces.ID: WindowInventory<Key>] = [:]
    private var active = Set<WindowSpaces.ID>()
    private var nextID: UInt64 = 0

    // A notification may arrive before AX finishes scanning the outgoing desktop.
    private(set) var lastScan = WindowSpaces.unavailable

    func resolve(_ current: WindowSpaces, after previous: WindowSpaces) -> WindowSpaces {
        current.linkingFullScreen(from: previous.active.isEmpty ? lastScan : previous)
    }

    func validatedCache(for spaces: WindowSpaces, matches: (Key, WindowSpaces.ID) -> Bool)
        -> [WindowSpaces.ID: Set<Key>] {
        var valid: [WindowSpaces.ID: Set<Key>] = [:]
        for id in spaces.activeBars.subtracting(active) {
            guard let inventory = inventories[id] else { continue }
            valid[id] = Set(inventory.identities.filter { matches($0, id) })
        }
        return valid
    }

    mutating func activate(_ spaces: WindowSpaces, validated: [WindowSpaces.ID: Set<Key>]) {
        let bars = spaces.activeBars
        for id in bars.subtracting(active) {
            inventories[id]?.retainCached(validated[id] ?? [])
        }
        active = bars
    }

    func pruneSharedOrder(_ order: inout SharedWindowOrder) {
        let native = Set(inventories.values.flatMap(\.orderedWindows))
        let ids = Set(inventories.values.flatMap { $0.windowIDs + $0.pendingPreviewIDs })
        order.retain(native: native, ids: ids)
    }

    func hiddenWindows(in spaces: WindowSpaces, pids: Set<pid_t>) -> [Key] {
        spaces.activeBars.flatMap { inventories[$0]?.restoreCandidates(for: pids) ?? [] }
    }

    func orderedWindows(in spaces: WindowSpaces) -> Set<NativeWindow> {
        Set(spaces.activeBars.flatMap { inventories[$0]?.orderedWindows ?? [] })
    }

    mutating func reconcile(_ windows: [WindowSnapshot<Key>], spaces: WindowSpaces,
                            unreachable: Set<pid_t>, at time: TimeInterval, running: Set<pid_t>,
                            surviving: Set<NativeWindow> = []) {
        let bars = spaces.activeBars
        let arrivals = lastScan.active.isEmpty ? [] : bars.subtracting(lastScan.activeBars)
        lastScan = spaces
        // If a full scan wins the race with activation, its incoming cache
        // hasn't been validated. Don't retain stale buttons on AX timeout.
        let unvalidated = bars.subtracting(active)
        active = bars
        inventories = inventories.filter { spaces.known.contains($0.key) }
        let groups = Dictionary(grouping: windows) { spaces.barID($0.space) }
        for id in active {
            var inventory = inventories.removeValue(forKey: id) ?? WindowInventory()
            // IDs must stay unique across Spaces for preview and shortcut safety.
            inventory.nextID = nextID
            inventory.reconcile(groups[id] ?? [], unreachable: unvalidated.contains(id) ? [] : unreachable,
                                at: time, running: running, confirmImmediately: arrivals.contains(id),
                                surviving: surviving)
            nextID = inventory.nextID
            inventories[id] = inventory
        }
    }

    mutating func clear() { inventories.removeAll(); lastScan = .unavailable; active.removeAll() }
    mutating func windows(names: [pid_t: String], displays: [ShelfDisplay],
                          onActiveSpace: (Key) -> Bool = { _ in true }) -> [ShelfWindow] {
        active.sorted().flatMap { inventories[$0]?.windows(names: names, displays: displays, onActiveSpace: onActiveSpace) ?? [] }
    }
    // Rendering an inactive panel must never make its windows actionable.
    func savedWindows(on space: WindowSpaces.ID, names: [pid_t: String], displays: [ShelfDisplay]) -> [ShelfWindow] {
        guard var saved = inventories[space] else { return [] }
        return saved.windows(names: names, displays: displays)
    }

    func linkedWindows(in spaces: WindowSpaces, excluding unreachable: Set<pid_t>)
        -> [(bar: WindowSpaces.ID, identity: Key, minimized: Bool)] {
        let linked = Set(spaces.origins.values).union(lastScan.origins.values).intersection(spaces.activeBars)
        var windows: [(WindowSpaces.ID, Key, Bool)] = []
        for bar in linked {
            guard let inventory = inventories[bar] else { continue }
            for key in inventory.identities where !unreachable.contains(key.pid) {
                windows.append((bar, key, inventory.isMinimized(key)))
            }
        }
        return windows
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
    mutating func updateFrame(_ frame: CGRect, for key: Key, id: UInt64) -> Bool {
        for space in active {
            if inventories[space]?.updateFrame(frame, for: key, id: id) == true { return true }
        }
        return false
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

import CoreGraphics
import Foundation

enum FastMinimize {
    static let key = "fastMinimize"

    // Only ignore invisible backing windows with a successful, empty Space lookup.
    static func isBackingWindow(onScreen: Bool, fullScreen: Bool, memberships: Set<UInt64>?) -> Bool {
        !onScreen && !fullScreen && memberships?.isEmpty == true
    }

    // AX can omit windows on other desktops. Require both inventories to agree.
    static func canHide(target: CGWindowID, accessibility: [CGWindowID?],
                        desktopWindows: Set<CGWindowID>) -> Bool {
        target != 0 && accessibility == [target] && desktopWindows == [target]
    }
}

struct WindowPolling {
    static let activeInterval: TimeInterval = 0.25
    static let idleInterval: TimeInterval = 4
    private var activeUntil: TimeInterval = 0

    mutating func interval(at time: TimeInterval, activity: Bool, subscribed: Bool) -> TimeInterval {
        // Keep scanning through the one-second window confirmation period.
        if activity { activeUntil = time + 1.5 }
        if time < activeUntil { return Self.activeInterval }
        return subscribed ? Self.idleInterval : 2
    }
}

struct NativeWindow: Hashable, Sendable {
    let pid: pid_t
    let number: CGWindowID
}

protocol WindowIdentifier: Hashable, Sendable {
    var pid: pid_t { get }
    var number: CGWindowID? { get }
}

extension WindowIdentifier {
    var nativeWindow: NativeWindow? {
        guard let number, number != kCGNullWindowID else { return nil }
        return NativeWindow(pid: pid, number: number)
    }
}

struct WindowSnapshot<Identifier: WindowIdentifier> {
    let identity: Identifier
    let title: String?
    let frame: CGRect?
    let isMinimized: Bool
    let isFocused: Bool
    var space: UInt64 = 0
    var isFullScreen = false
}

struct ShelfWindow: Equatable, Identifiable {
    let id: UInt64
    let pid: pid_t
    let appName: String
    let title: String
    let frame: CGRect?
    let displayID: CGDirectDisplayID?
    let isMinimized: Bool
    let isFocused: Bool
    var isConfirmed = true
    var onActiveSpace = true
    var nativeWindow: NativeWindow?
    var captureID: CGWindowID?
    var isFullScreen = false
}

struct WindowInventory<Identifier: WindowIdentifier>: Sendable {
    private struct Entry {
        let id: UInt64
        var identity: Identifier
        var confirmAfter: TimeInterval?
        var title: String?
        var lastFrame: CGRect?
        var lastDisplayID: CGDirectDisplayID?
        var isMinimized = false
        var isFocused = false
        var isFullScreen = false
        var unavailableSince: TimeInterval?
    }

    var nextID: UInt64 = 0
    var windowIDs: [UInt64] { entries.values.map(\.id) }
    private var entries: [Identifier: Entry] = [:]
    // Keep only the identity for brief gaps in AX lists. Missing windows must not
    // be actionable or occupy a slot while waiting for the next scan.
    private var missing: [Identifier: (id: UInt64, until: TimeInterval, confirmed: Bool)] = [:]
    // Only the position survives a replaced AX handle. Actions and previews
    // must still resolve through the current entry and its own ID.
    private enum Position: Hashable {
        case native(NativeWindow)
        case accessibility(Identifier)

        init(_ key: Identifier) {
            self = key.nativeWindow.map(Self.native) ?? .accessibility(key)
        }
    }
    private var order: [Position] = []
    var orderedWindows: [NativeWindow] {
        order.compactMap { if case let .native(window) = $0 { window } else { nil } }
    }

    var pendingPreviewIDs: Set<UInt64> { Set(missing.values.map(\.id)) }

    mutating func reconcile(
        _ windows: [WindowSnapshot<Identifier>], unreachable: Set<pid_t>, at time: TimeInterval,
        running: Set<pid_t> = [], confirmImmediately: Bool = false, surviving: Set<NativeWindow> = []
    ) {
        missing = missing.filter { running.contains($0.key.pid) && $0.value.until > time }

        var next: [Identifier: Entry] = [:]
        var ordered = Set(order)
        var seen = Set<Position>()
        for window in windows {
            let position = Position(window.identity)
            guard next[window.identity] == nil, seen.insert(position).inserted else { continue }
            if ordered.insert(position).inserted { order.append(position) }
            var entry: Entry
            if let existing = entries[window.identity] {
                entry = existing
                if let deadline = entry.confirmAfter, time >= deadline {
                    entry.confirmAfter = nil
                }
            } else if let previous = missing.removeValue(forKey: window.identity) {
                entry = Entry(id: previous.id, identity: window.identity,
                              confirmAfter: previous.confirmed ? nil : time + 1)
            } else {
                nextID += 1
                entry = Entry(id: nextID, identity: window.identity, confirmAfter: time + 1)
            }
            if confirmImmediately { entry.confirmAfter = nil }
            entry.identity = window.identity
            if let title = window.title { entry.title = title }
            if let frame = window.frame, !window.isMinimized || entry.lastFrame == nil {
                entry.lastFrame = frame
            }
            entry.isFullScreen = window.isFullScreen
            entry.isMinimized = window.isMinimized
            entry.isFocused = window.isFocused && !window.isMinimized
            entry.unavailableSince = nil
            next[window.identity] = entry
        }
        for (identity, var entry) in entries where next[identity] == nil && unreachable.contains(identity.pid) {
            let since = entry.unavailableSince ?? time
            guard time - since < 3, seen.insert(Position(identity)).inserted else { continue }
            entry.unavailableSince = since
            entry.isFocused = false
            next[identity] = entry
        }
        for (identity, entry) in entries where next[identity] == nil && running.contains(identity.pid) {
            let expiry = (entry.unavailableSince ?? time) + 3
            if expiry > time { missing[identity] = (entry.id, expiry, entry.confirmAfter == nil) }
        }
        entries = next
        seen.formUnion(missing.keys.map(Position.init))
        seen.formUnion(surviving.map(Position.native))
        order.removeAll { !seen.contains($0) }
    }

    // A transient lookup failure moves a hidden app's window into missing.
    // The scanner must revalidate the handle and Space before restoring it.
    func restoreCandidates(for pids: Set<pid_t>) -> [Identifier] {
        identities.filter { pids.contains($0.pid) } + missing.keys.filter { pids.contains($0.pid) }
    }

    var identities: [Identifier] { entries.values.map(\.identity) }

    mutating func retainCached(_ valid: Set<Identifier>) {
        entries = entries.filter { valid.contains($0.key) }
        order.removeAll {
            guard case let .accessibility(key) = $0 else { return false }
            return entries[key] == nil && missing[key] == nil
        }
    }

    mutating func clear() {
        entries.removeAll()
        missing.removeAll()
        order.removeAll()
    }

    mutating func move(_ source: UInt64, relativeTo target: UInt64, after: Bool) {
        guard source != target, let sourceKey = identity(for: source), let targetKey = identity(for: target),
              let from = order.firstIndex(of: Position(sourceKey)),
              let to = order.firstIndex(of: Position(targetKey)) else { return }
        let identity = order.remove(at: from)
        let targetIndex = from < to ? to - 1 : to
        order.insert(identity, at: after ? targetIndex + 1 : targetIndex)
    }

    func isMinimized(_ identity: Identifier) -> Bool { entries[identity]?.isMinimized == true }

    func id(for identity: Identifier) -> UInt64? { entries[identity]?.id }

    mutating func updateFrame(_ frame: CGRect, for identity: Identifier, id: UInt64) -> Bool {
        guard let entry = entries[identity], entry.id == id, !entry.isMinimized,
              !frame.isEmpty, frame != entry.lastFrame else { return false }
        entries[identity]?.lastFrame = frame
        return true
    }

    mutating func updateTitle(_ title: String?, for identity: Identifier, id: UInt64) -> Bool {
        guard let title, !title.isEmpty, let entry = entries[identity],
              entry.id == id, entry.title != title else { return false }
        entries[identity]?.title = title
        return true
    }

    func identity(for id: UInt64) -> Identifier? {
        entries.values.first { $0.id == id }?.identity
    }

    mutating func windows(names: [pid_t: String], displays: [ShelfDisplay],
                          onActiveSpace: (Identifier) -> Bool = { _ in true }) -> [ShelfWindow] {
        let connected = Set(displays.map(\.id))
        let visible = Dictionary(uniqueKeysWithValues: entries.values.map { (Position($0.identity), $0.identity) })
        return order.compactMap { position in
            guard let identity = visible[position], let window = entries[identity] else { return nil }
            // Changing the main display moves the coordinate origin. A minimized
            // window can keep reporting its frame from the previous layout.
            let display: CGDirectDisplayID?
            if window.isMinimized, let previous = window.lastDisplayID, connected.contains(previous) {
                display = previous
            } else {
                display = DisplayLayout.display(for: window.lastFrame, among: displays)
                if let display { entries[identity]?.lastDisplayID = display }
            }
            let pid = window.identity.pid
            let appName = names[pid] ?? "Window"
            return ShelfWindow(
                id: window.id,
                pid: pid,
                appName: appName,
                title: window.title ?? appName,
                frame: window.lastFrame,
                displayID: display,
                isMinimized: window.isMinimized,
                isFocused: window.isFocused,
                isConfirmed: window.confirmAfter == nil,
                onActiveSpace: onActiveSpace(window.identity),
                nativeWindow: window.identity.nativeWindow,
                isFullScreen: window.isFullScreen
            )
        }
    }
}

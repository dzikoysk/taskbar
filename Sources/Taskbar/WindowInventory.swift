import CoreGraphics
import Foundation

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

protocol WindowIdentifier: Hashable, Sendable {
    var pid: pid_t { get }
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
    private var order: [Identifier] = []

    var pendingPreviewIDs: Set<UInt64> { Set(missing.values.map(\.id)) }

    mutating func reconcile(
        _ windows: [WindowSnapshot<Identifier>], unreachable: Set<pid_t>, at time: TimeInterval,
        running: Set<pid_t> = [], confirmImmediately: Bool = false
    ) {
        missing = missing.filter { running.contains($0.key.pid) && $0.value.until > time }
        order.removeAll { entries[$0] == nil && missing[$0] == nil }
        var next: [Identifier: Entry] = [:]
        for window in windows where next[window.identity] == nil {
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
                order.append(window.identity)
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
            guard time - since < 3 else { continue }
            entry.unavailableSince = since
            entry.isFocused = false
            next[identity] = entry
        }
        for (identity, entry) in entries where next[identity] == nil && running.contains(identity.pid) {
            let expiry = (entry.unavailableSince ?? time) + 3
            if expiry > time { missing[identity] = (entry.id, expiry, entry.confirmAfter == nil) }
        }
        entries = next
        order.removeAll { entries[$0] == nil && missing[$0] == nil }
    }

    var identities: [Identifier] { entries.values.map(\.identity) }

    mutating func retainCached(_ valid: Set<Identifier>) {
        entries = entries.filter { valid.contains($0.key) }
        order.removeAll { entries[$0] == nil && missing[$0] == nil }
    }

    mutating func clear() {
        entries.removeAll()
        missing.removeAll()
        order.removeAll()
    }

    mutating func move(_ source: UInt64, relativeTo target: UInt64, after: Bool) {
        guard source != target, let from = order.firstIndex(where: { entries[$0]?.id == source }),
              let to = order.firstIndex(where: { entries[$0]?.id == target }) else { return }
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
        return order.compactMap { identity in
            guard let window = entries[identity] else { return nil }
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
                isFullScreen: window.isFullScreen
            )
        }
    }
}

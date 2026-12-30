import Foundation
import CoreGraphics

enum DesktopAction: Sendable {
    case minimizeWindow, hideApplication
}

// A hung app gets one timeout per desktop restore, regardless of its window count.
struct RestoreProgress: Sendable {
    private var stalled = Set<pid_t>()
    private let started = ProcessInfo.processInfo.systemUptime

    mutating func timedOut(_ pid: pid_t) { stalled.insert(pid) }
    func canContact(_ pid: pid_t) -> Bool { !stalled.contains(pid) }
    var mayRetry: Bool { ProcessInfo.processInfo.systemUptime - started < 1 }

    var mayRefocus: Bool { mayRetry && hasNoNewInput }

    // Queueing time limits retries, not the user's initial request.
    var hasNoNewInput: Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        return [CGEventType.leftMouseDown, .rightMouseDown, .keyDown].allSatisfy {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) >= elapsed
        }
    }
}

// Dock animations can list a window before its stack settles. For unhide,
// waiting an extra frame can leave a background window visibly in front.
struct DesktopReadiness: Sendable {
    static let dockDelayMilliseconds = 350

    let expected: Set<NativeWindow>
    let deadline: ContinuousClock.Instant
    private let waitsForDock: Bool
    private var previous: [NativeWindow]?

    var sampleInterval: DispatchTimeInterval { .milliseconds(waitsForDock ? 12 : 5) }

    init(expected: Set<NativeWindow>, waitsForDock: Bool) {
        self.expected = expected
        self.waitsForDock = waitsForDock
        deadline = .now + .milliseconds(waitsForDock ? Self.dockDelayMilliseconds : 140)
    }

    mutating func ready(_ visible: [NativeWindow]) -> Bool {
        let stack = visible.filter(expected.contains)
        guard Set(stack) == expected else {
            previous = nil
            return false
        }
        guard waitsForDock else { return true }
        defer { previous = stack }
        return previous == stack
    }
}

struct DesktopRestore<Window: Hashable & Sendable>: Sendable {
    private struct Target: Sendable {
        let window: Window
        let appID: String?
        let presentationOnly: Bool
        let action: DesktopAction

        func allowed(in visibility: AppVisibility) -> Bool {
            if visibility.isPresenting { return appID.map(visibility.includes) == true }
            return !presentationOnly
        }
    }

    private var saved: [Target] = []
    private var expectedOpen: Set<Window> = []
    private(set) var originalFocus: Window?
    private var ranks: [Window: Int] = [:]

    var restoredRanks: [Window: Int] {
        ranks.filter { expectedOpen.contains($0.key) }
    }

    var restoredFocus: Window? {
        guard let originalFocus, expectedOpen.contains(originalFocus) else { return nil }
        return originalFocus
    }

    mutating func beginShowDesktop(open: Set<Window>, minimized: [Window], hidden: [Window] = [], appID: (Window) -> String?) {
        forgetStack()
        expectedOpen = open
        // Never downgrade a window deferred from an earlier Show Desktop.
        saved.removeAll { $0.presentationOnly }
        let deferred = Set(saved.map(\.window))
        for window in minimized + hidden where !deferred.contains(window) {
            guard let id = appID(window) else { continue }
            saved.append(Target(window: window, appID: id, presentationOnly: true,
                                action: hidden.contains(window) ? .hideApplication : .minimizeWindow))
        }
    }

    mutating func record(_ window: Window, appID: String?, action: DesktopAction = .minimizeWindow,
                         focused: Bool = false, rank: Int? = nil) {
        ranks[window] = rank
        if focused { originalFocus = window }
        expectedOpen.remove(window)
        saved.removeAll { $0.window == window }
        saved.append(Target(window: window, appID: appID, presentationOnly: false, action: action))
    }

    // A Space or presentation change may interrupt confirmation after submission.
    mutating func submitted(_ window: Window) {
        expectedOpen.insert(window)
    }

    mutating func confirm(in visibility: AppVisibility, where restored: (Window, DesktopAction) -> Bool) {
        saved.removeAll { target in
            guard target.allowed(in: visibility), restored(target.window, target.action) else { return false }
            expectedOpen.insert(target.window)
            return true
        }
    }

    @discardableResult
    mutating func cancelIfChanged(open: Set<Window>) -> Bool {
        guard !saved.isEmpty else { return false }
        if open.isSubset(of: expectedOpen) {
            saved.removeAll { open.contains($0.window) }
            return false
        }
        self = Self()
        return true
    }

    mutating func discardQuitApps(stillRunning: (Window) -> Bool) {
        saved.removeAll { !stillRunning($0.window) }
        if saved.isEmpty {
            expectedOpen.removeAll()
        } else {
            expectedOpen = expectedOpen.filter(stillRunning)
        }
    }

    func hasTargets(in visibility: AppVisibility, matching: (Window) -> Bool = { _ in true }) -> Bool {
        saved.contains { $0.allowed(in: visibility) && matching($0.window) }
    }

    mutating func restore(in visibility: AppVisibility, needsRetry: (Window, DesktopAction) -> Bool) {
        // Each unhide or deminiaturize can bring a window to the front.
        // Restore the back of the stack first and leave keyboard focus until last.
        saved.sort { left, right in
            if left.window == originalFocus { return false }
            if right.window == originalFocus { return true }
            return (ranks[left.window] ?? .max) > (ranks[right.window] ?? .max)
        }
        confirm(in: visibility) { !needsRetry($0, $1) }
    }

    mutating func forgetStack() {
        ranks.removeAll()
        originalFocus = nil
    }

    mutating func finishRestore(in visibility: AppVisibility) {
        forgetStack()
        saved.removeAll { $0.presentationOnly && !$0.allowed(in: visibility) }
    }
}

extension WindowSpaces {
    func hasTargets<Key>(_ records: [ID: DesktopRestore<Key>], in visibility: AppVisibility) -> Bool {
        active.contains { records[$0]?.hasTargets(in: visibility) == true }
    }

    func restore<Key>(_ records: inout [ID: DesktopRestore<Key>], in visibility: AppVisibility,
                      needsRetry: (Key, ID, DesktopAction) -> Bool) {
        let ordered = active.sorted { left, right in
            let lhs = records[left]?.originalFocus != nil
            let rhs = records[right]?.originalFocus != nil
            return lhs == rhs ? left < right : rhs
        }
        for space in ordered {
            records[space]?.restore(in: visibility) { needsRetry($0, space, $1) }
        }
    }
}

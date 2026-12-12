import CoreGraphics

enum WindowInventoryChecks {
    private struct Identity: WindowIdentifier {
        let pid: pid_t
        let window: Int
    }

    static func run() {
        let first = Identity(pid: 50, window: 1)
        let second = Identity(pid: 50, window: 2)
        let otherApp = Identity(pid: 51, window: 1)
        let names: [pid_t: String] = [50: "Editor", 51: "Terminal"]
        let primary = ShelfDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), isPrimary: true)
        let external = ShelfDisplay(id: 2, bounds: CGRect(x: -1920, y: -240, width: 1920, height: 1080), isPrimary: false)
        let left = CGRect(x: -1200, y: 65, width: 700, height: 530)
        let right = CGRect(x: 100, y: 65, width: 700, height: 530)
        let displays = [primary, external]
        var inventory = WindowInventory<Identity>()
        func observe(
            _ identity: Identity, frame: CGRect? = nil, minimized: Bool = false, focused: Bool = false,
            title: String? = "Untitled"
        ) -> WindowSnapshot<Identity> {
            WindowSnapshot(identity: identity, title: title, frame: frame, isMinimized: minimized, isFocused: focused)
        }

        inventory.reconcile([observe(first, frame: right), observe(second, frame: left), observe(otherApp, frame: right)],
                            unreachable: [], at: 1)
        let initial = inventory.windows(names: names, displays: displays)
        precondition(initial.map(\.appName) == ["Editor", "Editor", "Terminal"])
        precondition(initial.map(\.title) == ["Untitled", "Untitled", "Untitled"])
        precondition(Set(initial.map(\.id)).count == 3)
        precondition(initial.map(\.displayID) == [1, 2, 1])
        precondition(initial.map { inventory.identity(for: $0.id) } == [first, second, otherApp])
        checkPreviewMatch(initial[0], left: left, right: right)

        inventory.reconcile([
            observe(second, frame: right, minimized: true, focused: true, title: nil),
            observe(second, frame: left),
            observe(first, frame: left, focused: true, title: "Work")
        ], unreachable: [], at: 2)
        let updated = inventory.windows(names: names, displays: displays)
        precondition(updated.map(\.id) == Array(initial.prefix(2)).map(\.id))
        precondition(updated.map(\.displayID) == [2, 2])
        precondition(updated.map(\.isMinimized) == [false, true])
        precondition(updated.map(\.isFocused) == [true, false])
        precondition(updated.map(\.title) == ["Work", "Untitled"])
        precondition(inventory.identity(for: initial[2].id) == nil)
        let switched = [
            ShelfDisplay(id: 1, bounds: external.bounds, isPrimary: false),
            ShelfDisplay(id: 2, bounds: primary.bounds, isPrimary: true)
        ]
        precondition(inventory.windows(names: names, displays: []).allSatisfy { $0.displayID == nil })
        precondition(inventory.windows(names: names, displays: switched).map(\.displayID) == [1, 2])
        precondition(inventory.windows(names: names, displays: [primary]).map(\.displayID) == [1, 1])

        inventory.reconcile([observe(second, frame: left, focused: true)], unreachable: [50], at: 3)
        let partial = inventory.windows(names: names, displays: displays)
        precondition(partial.map(\.id) == updated.map(\.id))
        precondition(partial.map(\.isMinimized) == [false, false])
        precondition(partial.map(\.isFocused) == [false, true])
        precondition(inventory.windows(names: names, displays: [primary]).map(\.displayID) == [1, 1])
        inventory.move(updated[0].id, relativeTo: updated[1].id, after: true)
        precondition(inventory.windows(names: names, displays: displays).map(\.id) == [updated[1].id, updated[0].id])
        inventory.reconcile([observe(first, frame: left), observe(second, frame: left)], unreachable: [], at: 3.1)
        precondition(inventory.windows(names: names, displays: displays).map(\.id) == [updated[1].id, updated[0].id])
        inventory.move(updated[0].id, relativeTo: updated[1].id, after: false)
        precondition(inventory.windows(names: names, displays: displays).map(\.id) == updated.map(\.id))
        inventory.move(updated[0].id, relativeTo: updated[0].id, after: true)
        precondition(inventory.windows(names: names, displays: displays).map(\.id) == updated.map(\.id))
        inventory.reconcile([observe(second, frame: left, focused: true)], unreachable: [50], at: 3.2)

        inventory.reconcile([], unreachable: [50], at: 6.3)
        let retained = inventory.windows(names: names, displays: displays)
        precondition(retained.map(\.id) == [updated[1].id])
        inventory.clear()
        precondition(inventory.windows(names: names, displays: displays).isEmpty)
        print("Window inventory: 24 checks passed")
    }

    private static func checkPreviewMatch(_ window: ShelfWindow, left: CGRect, right: CGRect) {
        let sameTitle = PreviewWindowCandidate(id: 1, pid: window.pid, title: window.title, frame: left)
        let correct = PreviewWindowCandidate(id: 2, pid: window.pid, title: window.title, frame: right)
        let otherApp = PreviewWindowCandidate(id: 3, pid: window.pid + 1, title: window.title, frame: right)
        let differentTitle = PreviewWindowCandidate(id: 4, pid: window.pid, title: "Different", frame: right)
        let ambiguous = PreviewWindowCandidate(id: 5, pid: window.pid, title: window.title, frame: right)
        let untitled = PreviewWindowCandidate(id: 6, pid: window.pid, title: nil, frame: right)
        let titleBarDifference = PreviewWindowCandidate(id: 7, pid: window.pid, title: window.title,
                                                      frame: CGRect(x: right.minX, y: right.minY + 8, width: right.width, height: right.height - 8))
        precondition(PreviewWindowMatch.find(window, in: [sameTitle, correct, otherApp, differentTitle]) == correct.id)
        precondition(PreviewWindowMatch.find(window, in: [correct, ambiguous]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [sameTitle, otherApp, differentTitle]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [correct, untitled]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [titleBarDifference, otherApp], allowsTitleBarDifference: true) == 7)
        precondition(PreviewWindowMatch.find(window, in: [titleBarDifference, sameTitle], allowsTitleBarDifference: true) == nil)
        precondition(PreviewWindowMatch.find(window, in: [sameTitle, otherApp]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [untitled], requiresTitle: true) == nil)
        precondition(PreviewWindowMatch.find(window, in: [correct], requiresTitle: true) == 2)
        print("Preview matching: 9 checks passed")
    }
}

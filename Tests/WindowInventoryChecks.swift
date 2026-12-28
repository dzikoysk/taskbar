import CoreGraphics

enum WindowInventoryChecks {
    private struct Identity: WindowIdentifier {
        var number: CGWindowID? = nil
        let pid: pid_t
        let window: Int
    }

    static func run() {
        precondition(FastMinimize.canHide(target: 4, accessibility: [4], desktopWindows: [4]))
        precondition(!FastMinimize.canHide(target: 4, accessibility: [4], desktopWindows: [4, 8]))
        precondition(!FastMinimize.canHide(target: 4, accessibility: [4, nil], desktopWindows: [4]))
        precondition(!FastMinimize.canHide(target: 4, accessibility: [4], desktopWindows: []))
        precondition(!FastMinimize.canHide(target: 4, accessibility: [8], desktopWindows: [4]))
        precondition(!FastMinimize.canHide(target: 0, accessibility: [0], desktopWindows: [0]))
        precondition(FastMinimize.isBackingWindow(onScreen: false, fullScreen: false, memberships: []))
        precondition(!FastMinimize.isBackingWindow(onScreen: false, fullScreen: false, memberships: nil))
        precondition(!FastMinimize.isBackingWindow(onScreen: false, fullScreen: false, memberships: [42]))
        precondition(!FastMinimize.isBackingWindow(onScreen: false, fullScreen: true, memberships: []))
        precondition(!FastMinimize.isBackingWindow(onScreen: true, fullScreen: false, memberships: []))

        var polling = WindowPolling()
        precondition(polling.interval(at: 0, activity: false, subscribed: true) == 4)
        precondition(polling.interval(at: 10, activity: true, subscribed: true) == 0.25)
        precondition(polling.interval(at: 11.25, activity: false, subscribed: true) == 0.25)
        precondition(polling.interval(at: 11.4, activity: true, subscribed: true) == 0.25)
        precondition(polling.interval(at: 12, activity: false, subscribed: true) == 0.25)
        precondition(polling.interval(at: 13, activity: false, subscribed: true) == 4)
        precondition(polling.interval(at: 20, activity: true, subscribed: true) == 0.25)

        precondition(polling.interval(at: 22, activity: false, subscribed: false) == 2)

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
        let frameID = inventory.id(for: first)!
        precondition(!inventory.updateFrame(left, for: second, id: frameID))
        precondition(!inventory.updateFrame(.zero, for: first, id: frameID))
        precondition(inventory.updateFrame(left, for: first, id: frameID))
        precondition(inventory.windows(names: names, displays: displays).first?.displayID == external.id)
        precondition(inventory.updateFrame(right, for: first, id: frameID))
        var timing = WindowInventory<Identity>()
        func sample(_ time: Double, _ snapshots: [WindowSnapshot<Identity>], unreachable: Set<pid_t> = []) -> [ShelfWindow] {
            timing.reconcile(snapshots, unreachable: unreachable, at: time, running: [50])
            return timing.windows(names: names, displays: displays)
        }
        let main = observe(first, frame: right)
        let popup = observe(second, frame: left, title: nil)
        let early = sample(0, [main, popup])
        precondition(early.count == 2 && !early.contains(where: \.isConfirmed))
        precondition(sample(0.999, [main, popup]).filter(\.isConfirmed).isEmpty)
        let ready = sample(1, [observe(first, frame: right, minimized: true)])
        precondition(ready.count == 1 && ready[0].isConfirmed && ready[0].isMinimized && ready[0].id == early[0].id)
        precondition(sample(1.25, [main, popup]).filter(\.isConfirmed).map(\.id) == [early[0].id])
        precondition(sample(2.25, [], unreachable: [50]).filter(\.isConfirmed).count == 1)
        precondition(sample(2.5, [main, popup]).filter(\.isConfirmed).count == 2)
        precondition(sample(2.75, []).isEmpty)
        precondition(sample(3, [main]).first?.isConfirmed == true)
        timing.clear()
        precondition(sample(4, [main]).first?.isConfirmed == false)
        print("Window timing: verified one-second confirmation, short popups, early minimize and scan gaps.")

        let browser = Identity(number: 123, pid: 51, window: 2)
        let replacement = Identity(number: 123, pid: 51, window: 3)
        let native = browser.nativeWindow!
        var wake = WindowInventory<Identity>()
        wake.reconcile([main, observe(browser)], unreachable: [], at: 0, confirmImmediately: true)
        let oldID = wake.id(for: browser)!
        wake.move(oldID, relativeTo: wake.id(for: first)!, after: false)
        let reordered = wake
        func visibleIDs() -> [UInt64] { wake.windows(names: names, displays: displays).map(\.id) }
        let mainID = wake.id(for: first)!
        precondition(visibleIDs() == [oldID, mainID])
        wake.reconcile([main], unreachable: [], at: 300, running: [50, 51], surviving: [native])
        precondition(visibleIDs() == [mainID] && wake.identity(for: oldID) == nil)
        precondition(wake.restoreCandidates(for: [51]) == [browser])
        var recovered = wake
        recovered.reconcile([main, observe(browser, minimized: true)], unreachable: [], at: 301, running: [50, 51])
        precondition(recovered.id(for: browser) == oldID)
        wake.reconcile([main], unreachable: [], at: 305.5, running: [50, 51], surviving: [native])
        precondition(wake.restoreCandidates(for: [51]).isEmpty)
        precondition(wake.pendingPreviewIDs.isEmpty && visibleIDs() == [mainID])
        wake.reconcile([main, observe(browser)], unreachable: [], at: 306)
        precondition(visibleIDs() == [wake.id(for: browser)!, mainID] && wake.id(for: browser) != oldID)

        wake = reordered
        wake.reconcile([main, observe(replacement)], unreachable: [], at: 301, running: [50, 51])
        precondition(visibleIDs() == [wake.id(for: replacement)!, mainID] && wake.identity(for: oldID) == nil)
        wake = reordered
        wake.reconcile([main], unreachable: [], at: 300, running: [50], surviving: [native])
        wake.reconcile([main, observe(replacement)], unreachable: [], at: 310)
        precondition(visibleIDs() == [wake.id(for: replacement)!, mainID])
        wake = reordered
        wake.reconcile([main], unreachable: [], at: 300, running: [50])
        wake.reconcile([main, observe(replacement)], unreachable: [], at: 310)
        precondition(visibleIDs() == [mainID, wake.id(for: replacement)!])
        print("Window order: verified delayed wake, AX replacement, process omission and closure.")

        let initial = inventory.windows(names: names, displays: displays)
        precondition(initial.map(\.appName) == ["Editor", "Editor", "Terminal"])
        precondition(initial.map(\.title) == ["Untitled", "Untitled", "Untitled"])
        precondition(Set(initial.map(\.id)).count == 3)
        precondition(initial.map(\.displayID) == [1, 2, 1])
        precondition(initial.map { inventory.identity(for: $0.id) } == [first, second, otherApp])
        let originalID = initial[0].id
        precondition(inventory.id(for: first) == originalID)
        precondition(inventory.updateTitle("New channel", for: first, id: originalID))
        precondition(!inventory.updateTitle("New channel", for: first, id: originalID))
        precondition(!inventory.updateTitle(nil, for: first, id: originalID))
        precondition(!inventory.updateTitle("", for: first, id: originalID))
        precondition(!inventory.updateTitle("Stale", for: second, id: originalID))
        let renamed = inventory.windows(names: names, displays: displays)
        precondition(renamed.map(\.title) == ["New channel", "Untitled", "Untitled"])
        precondition(renamed.map(\.id) == initial.map(\.id))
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
        inventory.reconcile([observe(second, frame: left)], unreachable: [], at: 3.12, running: [first.pid, second.pid])
        precondition(inventory.identity(for: updated[0].id) == nil)
        inventory.reconcile([observe(second, frame: left), observe(first, frame: left, minimized: true)],
                            unreachable: [], at: 3.15, running: [first.pid, second.pid])
        precondition(inventory.windows(names: names, displays: displays).map(\.id) == updated.map(\.id))
        inventory.reconcile([observe(second, frame: left, focused: true)], unreachable: [50], at: 3.2)

        inventory.reconcile([], unreachable: [50], at: 6.3)
        let retained = inventory.windows(names: names, displays: displays)
        precondition(retained.map(\.id) == [updated[1].id])
        inventory.clear()
        precondition(inventory.windows(names: names, displays: displays).isEmpty)
        inventory.reconcile([observe(first, frame: right)], unreachable: [], at: 7, running: [50])
        let original = inventory.windows(names: names, displays: displays)[0]
        inventory.reconcile([], unreachable: [50], at: 7.5, running: [50])
        inventory.reconcile([], unreachable: [], at: 8, running: [50])
        precondition(inventory.pendingPreviewIDs == [original.id] && inventory.identity(for: original.id) == nil)
        precondition(inventory.windows(names: names, displays: displays).isEmpty)
        inventory.reconcile([observe(first, frame: right, minimized: true)], unreachable: [], at: 9, running: [50])
        precondition(inventory.windows(names: names, displays: displays)[0].id == original.id)
        inventory.reconcile([], unreachable: [], at: 10, running: [50])
        inventory.reconcile([observe(first, frame: right)], unreachable: [], at: 13, running: [50])
        precondition(inventory.windows(names: names, displays: displays)[0].id != original.id)
        precondition(!inventory.updateTitle("Stale", for: first, id: original.id))
        inventory.reconcile([], unreachable: [], at: 14, running: [])
        precondition(inventory.pendingPreviewIDs.isEmpty)
        print("Window inventory: verified routing, transient gaps, expiry and app exit.")
    }

    private static func checkPreviewMatch(_ window: ShelfWindow, left: CGRect, right: CGRect) {
        let sameTitle = PreviewWindowCandidate(id: 1, pid: window.pid, title: window.title, frame: left, isOnScreen: true)
        let correct = PreviewWindowCandidate(id: 2, pid: window.pid, title: window.title, frame: right, isOnScreen: true)
        let otherApp = PreviewWindowCandidate(id: 3, pid: window.pid + 1, title: window.title, frame: right, isOnScreen: true)
        let differentTitle = PreviewWindowCandidate(id: 4, pid: window.pid, title: "Different", frame: right, isOnScreen: true)
        let ambiguous = PreviewWindowCandidate(id: 5, pid: window.pid, title: window.title, frame: right, isOnScreen: true)
        let untitled = PreviewWindowCandidate(id: 6, pid: window.pid, title: nil, frame: right, isOnScreen: true)
        let titleBarDifference = PreviewWindowCandidate(id: 7, pid: window.pid, title: window.title,
                                                      frame: CGRect(x: right.minX, y: right.minY + 8, width: right.width, height: right.height - 8), isOnScreen: true)
        precondition(PreviewWindowMatch.find(window, in: [sameTitle, correct, otherApp, differentTitle]) == correct.id)
        precondition(PreviewWindowMatch.find(window, in: [correct, ambiguous]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [sameTitle, otherApp, differentTitle]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [correct, untitled]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [titleBarDifference, otherApp]) == 7)
        precondition(PreviewWindowMatch.find(window, in: [titleBarDifference, sameTitle]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [sameTitle, otherApp]) == nil)
        let peer = ShelfWindow(id: 55, pid: window.pid, appName: window.appName, title: "Other", frame: right,
                               displayID: 1, isMinimized: false, isFocused: false)
        precondition(PreviewWindowMatch.find(window, in: [untitled], peers: [peer]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [correct], peers: [peer]) == 2)
        let drift = PreviewWindowCandidate(id: 8, pid: window.pid, title: window.title,
                                           frame: right.offsetBy(dx: 4, dy: 0), isOnScreen: true)
        precondition(PreviewWindowMatch.find(window, in: [drift]) == drift.id)
        precondition(PreviewWindowMatch.find(window, in: [drift, sameTitle]) == nil)
        let nearPeer = ShelfWindow(id: 56, pid: window.pid, appName: window.appName, title: window.title,
                                   frame: drift.frame, displayID: 1, isMinimized: false, isFocused: false)
        let middle = PreviewWindowCandidate(id: 10, pid: window.pid, title: window.title,
                                            frame: right.offsetBy(dx: 2, dy: 0), isOnScreen: true)
        precondition(PreviewWindowMatch.find(window, in: [middle], peers: [nearPeer]) == nil)
        precondition(PreviewWindowMatch.find(window, in: [sameTitle, correct], previousID: sameTitle.id) == nil)
        precondition(PreviewWindowMatch.find(window, in: [correct, ambiguous], previousID: correct.id) == correct.id)
        precondition(PreviewWindowMatch.find(window, in: [otherApp], previousID: otherApp.id) == nil)
        precondition(PreviewWindowMatch.find(window, in: [sameTitle], previousID: sameTitle.id) == nil)
        precondition(PreviewWindowMatch.find(window, in: [differentTitle], previousID: differentTitle.id) == differentTitle.id)
        let minimized = ShelfWindow(id: 66, pid: window.pid, appName: window.appName, title: window.title, frame: right,
                                    displayID: 1, isMinimized: true, isFocused: false)
        let offscreen = PreviewWindowCandidate(id: 9, pid: window.pid, title: window.title, frame: right, isOnScreen: false)
        precondition(PreviewWindowMatch.find(minimized, in: [correct]) == nil)
        precondition(PreviewWindowMatch.find(minimized, in: [correct, offscreen]) == offscreen.id)
        precondition(PreviewWindowMatch.find(minimized, in: [offscreen], peers: [window]) == nil)
        precondition(PreviewWindowMatch.find(minimized, in: [correct, offscreen], peers: [window]) == offscreen.id)
        precondition(PreviewWindowMatch.find(window, in: [correct, offscreen], peers: [minimized]) == correct.id)
        precondition(PreviewWindowMatch.find(window, in: [correct, ambiguous], peers: [minimized]) == nil)
        print("Preview matching: verified frame tolerance, duplicate titles, previous source IDs and minimized windows.")
    }
}

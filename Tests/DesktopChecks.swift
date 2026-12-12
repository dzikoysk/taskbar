import AppKit
import ApplicationServices
import Carbon
import Darwin
import SwiftUI

@main
@MainActor
final class DesktopChecks: NSObject, NSApplicationDelegate {
    private let store = WindowStore()
    private let catalog = AppCatalog()
    private lazy var controller = ScreenPanels(store: store, catalog: catalog)

    static func main() {
        let application = NSApplication.shared
        let checks = DesktopChecks()
        application.delegate = checks
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(checks) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await run()
                controller.close()
                exit(0)
            } catch {
                controller.close()
                fputs("Desktop check failed: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    private func run() async throws {
        try checkLauncherTap()
        let displayIDs = NSScreen.screens.compactMap(Self.displayID)
        try require(!displayIDs.isEmpty, "AppKit sees no displays.")
        controller.update()
        try require(store.primaryDisplayID == CGMainDisplayID(), "Wrong primary display after setup.")

        let bars = NSApp.windows.filter { $0.isVisible && $0.accessibilityLabel() == "Taskbar" }
        try require(bars.count == displayIDs.count, "Expected \(displayIDs.count) visible bars. Found \(bars.count).")
        for display in displayIDs {
            let matching = bars.filter { $0.screen.flatMap(Self.displayID) == display }
            try require(matching.count == 1, "Expected one shelf on display \(display). Found \(matching.count).")
            guard let bar = matching.first else { throw Failure("No panel for display \(display).") }
            guard let screen = bar.screen else { throw Failure("The shelf on display \(display) has no screen.") }
            let usable = screen.visibleFrame
            let expected = CGRect(x: usable.minX, y: usable.minY, width: usable.width, height: 32)
            guard let background = bar.parent else { throw Failure("No background for the shelf controls.") }
            try require(background.frame == expected && background.isVisible, "Expected a flush, full-width 32-point shelf.")
            try require(background.ignoresMouseEvents && !bar.ignoresMouseEvents, "Only the controls should handle the pointer.")
            try require(bar.frame == expected.divided(atDistance: 4, from: .maxYEdge).remainder,
                        "Shelf controls intercept the app's resize border or miss the bottom edge.")
            try require(!bar.canBecomeKey, "The shelf can steal keyboard focus on display \(display).")
            try require(bar.isOpaque && background.isOpaque, "The shelf should cover the full reserved area.")

            for kind in [ShelfPopup.drawer, .calendar, .sound] {
                controller.showPopup(kind, on: display)
                let popups = NSApp.windows.filter { $0.isVisible && $0.level == .popUpMenu }
                if display != CGMainDisplayID() {
                    try require(popups.isEmpty, "A utility bar opened a global popup.")
                    continue
                }
                try require(popups.count == 1, "Expected one \(kind) popup on display \(display). Found \(popups.count).")
                guard let popup = popups.first else { throw Failure("Couldn’t open \(kind).") }
                try require(popup.screen.flatMap(Self.displayID) == display, "\(kind) opened on the wrong display.")
                try require(screen.visibleFrame.contains(popup.frame), "\(kind) is outside the visible frame.")
                let expectedEdge = kind == .drawer ? bar.frame.minX : bar.frame.maxX
                let actualEdge = kind == .drawer ? popup.frame.minX : popup.frame.maxX
                try require(abs(expectedEdge - actualEdge) <= 1, "\(kind) is aligned to the wrong edge.")
                controller.showPopup(kind, on: display)
            }
        }

        for _ in 0..<40 where catalog.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!catalog.isLoading && !catalog.apps.isEmpty, "The drawer did not load any applications.")
        guard let app = catalog.apps.first(where: { !catalog.pinnedIDs.contains($0.id) }) else {
            throw Failure("The drawer did not list an unpinned app.")
        }
        // Keep the user's shortcuts and defaults out of this check.
        let suite = "io.taskbar.desktop-check.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("Couldn’t use isolated test preferences.") }
        defer { defaults.removePersistentDomain(forName: suite) }
        try require(ShortcutPreferences(defaults: defaults).mode == .off, "Window numbers should require opt-in.")
        defaults.set(false, forKey: "commandLauncher")
        for mode in SlotMode.allCases {
            defaults.set(mode.rawValue, forKey: SlotMode.key)
            let preferences = ShortcutPreferences(defaults: defaults)
            try require(preferences.mode == mode && !preferences.launcher, "Shortcut preferences should persist independently.")
        }
        defaults.set("unknown", forKey: SlotMode.key)
        try require(ShortcutPreferences(defaults: defaults).mode == .off, "Unknown shortcut mode enabled interception.")
        let isolatedCatalog = AppCatalog(defaults: defaults)
        isolatedCatalog.reload()
        for _ in 0..<40 where isolatedCatalog.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        isolatedCatalog.togglePin(app)
        try require(isolatedCatalog.pinnedApps.contains { $0.id == app.id }, "The app did not appear in the tray after pinning.")
        if !isolatedCatalog.quickAccessIDs.contains(app.id) { isolatedCatalog.toggleQuickAccess(app) }
        isolatedCatalog.togglePin(app)
        try require(!isolatedCatalog.pinnedApps.contains { $0.id == app.id }, "The app remained in the tray after unpinning.")
        let reopenedCatalog = AppCatalog(defaults: defaults)
        try require(reopenedCatalog.quickAccessIDs.contains(app.id), "Quick Access pin was lost after unpinning from the tray.")
        try require(!reopenedCatalog.pinnedIDs.contains(app.id), "The tray pin was restored with the Quick Access pin.")
        isolatedCatalog.setMode(.icon, for: app)
        try require(isolatedCatalog.pinnedApps.filter { $0.id == app.id }.count == 1, "Missing icon-only app.")
        isolatedCatalog.togglePin(app)
        try require(isolatedCatalog.pinnedApps.filter { $0.id == app.id }.count == 1, "Duplicate icon-only pin.")
        try require(AppCatalog(defaults: defaults).modes[app.id] == .icon, "Forgot icon mode.")
        isolatedCatalog.setMode(.excluded, for: app)
        let excluded = AppCatalog(defaults: defaults)
        try require(excluded.modes[app.id] == .excluded, "Forgot exclusion.")
        try require(!(excluded.pinnedApps + excluded.quickAccessApps).contains { $0.id == app.id }, "Exclusion leaked.")
        isolatedCatalog.setMode(.windows, for: app)
        try require(isolatedCatalog.pinnedApps.contains { $0.id == app.id } &&
                    isolatedCatalog.quickAccessApps.contains { $0.id == app.id }, "Lost original pins.")
        try require(AppCatalog(defaults: defaults).modes.isEmpty, "Default mode still hidden.")
        try await checkDrawerKeys(defaults: defaults)

        controller.showSettings()
        controller.showSettings()
        let settings = NSApp.windows.filter { $0.title == "Taskbar Settings" && $0.isVisible }
        try require(settings.count == 1, "Expected a single Settings window.")
        settings.first?.close()
        controller.showSettings()
        try require(settings.first?.isVisible == true, "Settings did not reopen.")
        let fakePrimary = CGMainDisplayID() &+ 123
        store.setDisplays([ShelfDisplay(id: fakePrimary, bounds: .zero, isPrimary: true)], shelfHeight: 32)
        controller.showPopup(.drawer, on: CGMainDisplayID())
        try require(!NSApp.windows.contains { $0.isVisible && $0.level == .popUpMenu }, "Former primary opened the drawer.")

        let backgrounds = bars.compactMap(\.parent)
        controller.update()
        try require(store.primaryDisplayID == CGMainDisplayID(), "Main display did not recover.")
        try require(bars.allSatisfy { $0.isVisible && $0.parent?.isVisible == true },
                    "A display refresh detached the shelf controls.")
        controller.close()
        try require((bars + backgrounds).allSatisfy { !$0.isVisible }, "A shelf panel survived shutdown.")

        print("Desktop: verified \(bars.count) bars, primary-only popups, settings, app modes and independent pins.")
        print("Desktop runner trusted for Accessibility: \(AXIsProcessTrusted())")
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func checkDrawerKeys(defaults: UserDefaults) async throws {
        defaults.set([], forKey: "pinnedApplicationIDs")
        defaults.set([], forKey: "quickAccessApplicationIDs")
        let fixtures = AppCatalog(defaults: defaults)
        for name in ["Other", "Ab1", "Ab2", "Ab3"] {
            fixtures.togglePin(ShelfApp(url: URL(fileURLWithPath: "/tmp/\(name).app")))
        }
        var launches: [String] = []
        controller.toggleLauncher()
        guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.level == .popUpMenu }) else {
            throw Failure("No drawer for keyboard test.")
        }
        try await Task.sleep(for: .milliseconds(150))
        try require(panel.firstResponder is NSTextView, "The launcher did not focus the search field.")
        panel.contentView = NSHostingView(rootView: DrawerView(catalog: fixtures) { launches.append($0.name) })
        try await Task.sleep(for: .milliseconds(150))
        try require(panel.firstResponder is NSTextView, "Search did not take keyboard focus.")
        func key(_ characters: String, _ code: Int) async throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: code == kVK_DownArrow || code == kVK_UpArrow ? [.numericPad, .function] : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: UInt16(code)) else { throw Failure("Could not create key event.") }
            panel.sendEvent(event)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await key("a", kVK_ANSI_A)
        try await key("\u{f701}", kVK_DownArrow)
        try await key("\u{f701}", kVK_DownArrow)
        try await key("\u{f700}", kVK_UpArrow)
        try await key("\r", kVK_Return)
        try await key("a", kVK_ANSI_A)
        try await key("\u{f701}", kVK_DownArrow)
        try await key("b", kVK_ANSI_B)
        try await key("\r", kVK_Return)
        try await key("z", kVK_ANSI_Z)
        try await key("\r", kVK_Return)
        try require(launches == ["Ab2", "Ab1"], "Unexpected drawer launches: \(launches)")
        try await key("\u{1b}", kVK_Escape)
        try require(!panel.isVisible, "Escape did not dismiss search.")
        print("Drawer: verified focus, search, Down, Up, Return, refiltering, empty results and Escape.")
    }

    private func checkLauncherTap() throws {
        var tap = CommandTap()
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 1), "Right Command triggered before release.")
        try require(tap.receive(keyCode: kVK_RightCommand, flags: [], at: 1.1), "A Right Command tap did not trigger.")
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 2)
        tap.cancel()
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: [], at: 2.1), "A canceled keyboard shortcut triggered the launcher.")
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 3)
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: [], at: 3.8), "Holding Right Command triggered the launcher.")
        _ = tap.receive(keyCode: kVK_Command, flags: .command, at: 4)
        try require(tap.receive(keyCode: kVK_Command, flags: [], at: 4.5), "A Left Command tap did not trigger.")
        _ = tap.receive(keyCode: kVK_RightCommand, flags: [.command, .shift], at: 5)
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: .shift, at: 5.1), "A modifier chord triggered the launcher.")
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 6)
        _ = tap.receive(keyCode: kVK_Command, flags: .command, at: 6.1)
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 6.2)
        try require(!tap.receive(keyCode: kVK_Command, flags: [], at: 6.25), "Overlapping Command keys triggered the launcher.")
        _ = tap.receive(keyCode: kVK_Command, flags: .command, at: 7)
        tap.cancel()
        try require(!tap.receive(keyCode: kVK_Command, flags: [], at: 7.1), "A Command shortcut opened the launcher.")
        _ = tap.receive(keyCode: kVK_Command, flags: .command, at: 8)
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 8.1)
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 8.2)
        try require(!tap.receive(keyCode: kVK_Command, flags: [], at: 8.25), "Releasing the second Command key first triggered the launcher.")
        print("Launcher tap: 9 checks passed.")
    }

    private func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

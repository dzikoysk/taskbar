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
        try await checkNumberReveal()
        try checkPalette()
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
            let solid = !UserDefaults.standard.bool(forKey: ShelfAppearance.glassKey)
            try require(bar.isOpaque == solid && background.isOpaque == solid, "Wrong initial background mode.")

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

        let defaultsBeforeGlass = UserDefaults.standard.object(forKey: ShelfAppearance.glassKey)
        defer { UserDefaults.standard.set(defaultsBeforeGlass, forKey: ShelfAppearance.glassKey) }
        for glass in [true, false] {
            UserDefaults.standard.set(glass, forKey: ShelfAppearance.glassKey)
            try await Task.sleep(for: .milliseconds(90))
            for bar in bars {
                guard let back = bar.parent else { throw Failure("Lost the backdrop after changing glass.") }
                try require(bar.isOpaque == !glass && back.isOpaque == !glass, "Glass did not update both panels.")
                try require(back.ignoresMouseEvents && !bar.ignoresMouseEvents && bar.frame.height == 28 &&
                            back.frame.height == 32, "Glass changed the pointer area.")
            }
        }
        for _ in 0..<40 where catalog.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!catalog.isLoading && !catalog.apps.isEmpty, "The drawer did not load any applications.")
        guard let app = catalog.apps.first(where: { !catalog.pinnedIDs.contains($0.id) }) else {
            throw Failure("The drawer did not list an unpinned app.")
        }
        let fullSize = app.icon.size
        try require(app.menuIcon.size == NSSize(width: 16, height: 16) && app.icon.size == fullSize,
                    "Quick Access should use a small copy of the app icon.")
        // Keep the user's shortcuts and defaults out of this check.
        let suite = "io.taskbar.desktop-check.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("Couldn’t use isolated test preferences.") }
        defer { defaults.removePersistentDomain(forName: suite) }
        try checkUpdatePreferences(defaults)
        try require(ShortcutPreferences(defaults: defaults).mode == .off, "Window numbers should require opt-in.")
        try require(ShortcutPreferences(defaults: defaults).launcher == .command, "Unexpected launcher default.")
        try require(ShortcutPreferences(defaults: defaults).delay == 180, "Unexpected hint delay.")
        defaults.set(110.0, forKey: ShortcutPreferences.delayKey)
        try require(ShortcutPreferences(defaults: defaults).delay == 110, "Ignored custom hint delay.")
        defaults.set(0.0, forKey: ShortcutPreferences.delayKey)
        try require(ShortcutPreferences(defaults: defaults).delay == 180, "Invalid delay disabled tap protection.")
        defaults.set(false, forKey: "commandLauncher")
        try require(ShortcutPreferences(defaults: defaults).launcher == .off, "Reset a disabled launcher.")
        defaults.set("unknown", forKey: LauncherShortcut.key)
        try require(ShortcutPreferences(defaults: defaults).launcher == .off, "Unknown launcher enabled monitoring.")
        for mode in SlotMode.allCases {
            defaults.set(mode.rawValue, forKey: SlotMode.key)
            for shortcut in LauncherShortcut.allCases {
                defaults.set(shortcut.rawValue, forKey: LauncherShortcut.key)
                let preferences = ShortcutPreferences(defaults: defaults)
                try require(preferences.mode == mode && preferences.launcher == shortcut,
                            "Shortcut preferences should persist independently.")
                try require(preferences.sharesCommand == (mode == .command && shortcut == .command),
                            "Hint delay should only apply when sharing Command.")
            }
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

    private func checkPalette() throws {
        for rgb in [0x000000, 0xFFFFFF, 0x01AAAF, 0xF86A21] {
            try require(ShelfPalette.rgb(ShelfPalette.color(rgb)) == rgb, "Color lost precision.")
        }
        let light = ShelfPalette(backgroundRGB: 0xFAFAFA, accentRGB: 0xFFFFFF)
        try require(light.scheme == .light && light.symbol == .black, "Unreadable light custom palette.")
        let dark = ShelfPalette(backgroundRGB: 0x151515, accentRGB: 0x121212)
        try require(dark.scheme == .dark && dark.symbol == .white, "Unreadable dark custom palette.")
        let matching = ShelfPalette(backgroundRGB: 0, accentRGB: 0)
        try require(ShelfPalette.rgb(matching.highlight) != 0, "Matching colors hid the selected window.")
        try require(TaskbarTheme.custom.palette(custom: light) == light &&
                    TaskbarTheme.slate.palette(custom: light) == .slate, "Custom palette replaced a preset.")
    }

    private func checkUpdatePreferences(_ defaults: UserDefaults) throws {
        let fresh = UpdateRequest(defaults: defaults)
        try require(fresh.mode == .manual && fresh.channel == .stable && !fresh.checkNow,
                    "A fresh install must wait for update consent.")
        defaults.set("unknown", forKey: "updateMode")
        defaults.set("unknown", forKey: "updateChannel")
        try require(UpdateRequest(defaults: defaults) == fresh, "Unknown update preferences did not fail closed.")
        for mode in [UpdateRequest.Mode.manual, .notify, .install] {
            defaults.set(mode.rawValue, forKey: "updateMode")
            defaults.set("beta", forKey: "updateChannel")
            var request = UpdateRequest(defaults: defaults)
            try require(request.mode == mode && request.channel == .beta, "Lost update preferences.")
            request.checkNow = true
            let data = try JSONEncoder().encode(request)
            let command = try JSONDecoder().decode(UpdateRequest.self, from: data)
            try require(command == request && !UpdateRequest(defaults: defaults).checkNow,
                        "A manual check must be a one-time request.")
        }
    }

    private func checkNumberReveal() async throws {
        let shortcuts = TaskbarShortcuts(store: store, open: {}, focus: { _ in })
        for _ in 0..<2 {
            shortcuts.updateNumbers(held: true, waitForTap: true)
            try await Task.sleep(for: .milliseconds(50))
            try require(!shortcuts.numbersRevealed, "A launcher tap flashed the numbers.")
            shortcuts.updateNumbers(held: false, waitForTap: true)
        }
        let wait = Duration.milliseconds(ShortcutPreferences.defaultDelay + 100)
        try await Task.sleep(for: wait)
        try require(!shortcuts.numbersRevealed, "Numbers appeared after the double tap.")
        shortcuts.updateNumbers(held: true, waitForTap: true)
        try await Task.sleep(for: wait)
        try require(shortcuts.numbersRevealed, "Holding Command did not show numbers.")
        shortcuts.updateNumbers(held: false, waitForTap: true)
        try require(!shortcuts.numbersRevealed, "Releasing Command left numbers visible.")
        shortcuts.updateNumbers(held: true, waitForTap: true)
        shortcuts.updateNumbers(held: true, waitForTap: false)
        try require(shortcuts.numbersRevealed, "Entering a digit did not reveal the selection immediately.")
        shortcuts.stop()
        shortcuts.updateNumbers(held: true, waitForTap: true)
        shortcuts.stop()
        try await Task.sleep(for: wait)
        try require(!shortcuts.numbersRevealed, "A cancelled hint appeared after stopping shortcuts.")
        print("Number hints: verified fast taps, hold, release, immediate digit feedback and cancellation.")
    }

    private func checkLauncherTap() throws {
        var tap = LauncherTap(.command)
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 1), "Right Command triggered before release.")
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: [], at: 1.1), "Single Command opened Applications.")
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 1.25)
        try require(tap.receive(keyCode: kVK_RightCommand, flags: [], at: 1.35), "Right double tap failed.")
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 2)
        tap.cancel()
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: [], at: 2.1), "A canceled keyboard shortcut triggered the launcher.")
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 3)
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: [], at: 3.8), "Holding Right Command triggered the launcher.")
        _ = tap.receive(keyCode: kVK_Command, flags: .command, at: 4)
        try require(!tap.receive(keyCode: kVK_Command, flags: [], at: 4.08), "Single left Command fired.")
        _ = tap.receive(keyCode: kVK_Command, flags: .command, at: 4.25)
        try require(tap.receive(keyCode: kVK_Command, flags: [], at: 4.35), "Left double tap failed.")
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
        func single(_ time: Double, key: Int = kVK_Command) -> Bool {
            _ = tap.receive(keyCode: key, flags: .command, at: time)
            return tap.receive(keyCode: key, flags: [], at: time + 0.06)
        }
        try require(!single(9) && !single(9.8), "Spaced taps opened Applications.")
        try require(!single(10, key: kVK_RightCommand), "Alternating keys counted as a double tap.")
        tap.cancel()
        try require(!single(10.2, key: kVK_RightCommand), "A cancelled tap remained pending.")
        _ = tap.receive(keyCode: kVK_RightCommand, flags: .command, at: 10.35)
        tap.cancel()
        try require(!tap.receive(keyCode: kVK_RightCommand, flags: [], at: 10.40) &&
                    !single(10.52, key: kVK_RightCommand), "A shortcut counted as a tap.")
        tap = LauncherTap(.control)
        try require(!single(11) && !single(11.15), "Command fired with Control selected.")
        func control(_ time: Double, key: Int = kVK_Control) -> Bool {
            _ = tap.receive(keyCode: key, flags: .control, at: time)
            return tap.receive(keyCode: key, flags: [], at: time + 0.06)
        }
        try require(!control(12) && control(12.15), "Left Control double tap failed.")
        try require(!control(13, key: kVK_RightControl) && control(13.15, key: kVK_RightControl),
                    "Right Control double tap failed.")
        try require(!control(14) && !single(14.1) && !control(14.2), "Command failed to interrupt Control.")
        _ = tap.receive(keyCode: kVK_Control, flags: [.control, .command], at: 14.3)
        try require(!tap.receive(keyCode: kVK_Control, flags: .command, at: 14.35), "A chord opened Applications.")
        _ = tap.receive(keyCode: kVK_Control, flags: .control, at: 14.4)
        tap.cancel()
        try require(!tap.receive(keyCode: kVK_Control, flags: [], at: 14.45, mouseDown: true) &&
                    !control(14.55) && control(14.7), "Control-click disrupted the next double tap.")
        tap = LauncherTap(.off)
        try require(!control(15) && !control(15.1) && !single(16) && !single(16.1), "Disabled shortcut fired.")
        print("Launcher: verified Command, Control, Off, hold, timeout, overlapping keys and cancelled shortcuts.")
    }

    private func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

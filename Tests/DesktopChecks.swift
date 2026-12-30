import AppKit
import ApplicationServices
import Carbon
import Darwin
import EventKit
import Quartz
import SwiftUI
import ServiceManagement

private actor FixtureCalendarReader: CalendarReading {
    nonisolated let access: EKAuthorizationStatus
    let start: Date
    let simultaneous: Bool
    private(set) var reads = 0
    private(set) var syncs = 0
    func refreshSources() { syncs += 1 }

    init(access: EKAuthorizationStatus = .fullAccess, simultaneous: Bool = false) {
        self.access = access
        self.simultaneous = simultaneous
        start = Date().addingTimeInterval(simultaneous ? 2 : 600)
    }

    func calendars() -> [AgendaCalendar] {
        reads += 1
        return [AgendaCalendar(id: "work", name: "Team", source: "Google", sourceID: "workAccount", color: .blue),
                AgendaCalendar(id: "home", name: "Personal", source: "iCloud", sourceID: "homeAccount", color: .orange)]
    }

    func events(from lower: Date, to upper: Date, selected: Set<String>?) -> [AgendaEvent] {
        reads += 1
        guard selected?.contains("work") ?? true else { return [] }
        let day = Calendar.current.dateInterval(of: .day, for: Date())!
        if simultaneous {
            return [AgendaEvent(calendarID: "work", title: "Video meeting", start: start,
                                end: start.addingTimeInterval(900), allDay: false, color: .blue,
                                meeting: URL(string: "https://meet.google.com/abc-defg-hij")),
                    AgendaEvent(calendarID: "work", title: "In person", start: start,
                                end: start.addingTimeInterval(900), allDay: false, color: .orange, meeting: nil)]
        }
        return [AgendaEvent(title: "Team day", start: day.start, end: day.end, allDay: true,
                            color: .orange, meeting: nil),
                AgendaEvent(title: "Design review", start: start, end: start.addingTimeInterval(1800),
                            allDay: false, color: .blue, meeting: nil)]
            .filter { $0.occurs(during: DateInterval(start: lower, end: upper)) }
    }
}

@main
@MainActor
final class DesktopChecks: NSObject, NSApplicationDelegate {
    private let store = WindowStore()
    private let panelSuite = "io.taskbar.desktop-check.\(UUID().uuidString)"
    private lazy var catalog = AppCatalog(defaults: UserDefaults(suiteName: panelSuite)!)
    private lazy var controller = ScreenPanels(store: store, catalog: catalog,
                                               agenda: CalendarAgenda(defaults: UserDefaults(suiteName: panelSuite)!,
                                                                      reader: FixtureCalendarReader()),
                                               files: FilesModel(defaults: UserDefaults(suiteName: panelSuite)!,
                                                                downloads: URL(fileURLWithPath: "/tmp/" + panelSuite)))

    static func main() {
        if CommandLine.arguments.dropFirst() == ["--extension-worker"] {
            ExtensionWorker.main()
            return
        }
        let application = NSApplication.shared
        let checks = DesktopChecks()
        application.delegate = checks
        application.setActivationPolicy(CommandLine.arguments.contains("--window-actions") ? .regular : .accessory)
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

    private func checkQuickLookTeardown() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("Preview".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        func preview(in view: NSView) -> QLPreviewView? {
            if let preview = view as? QLPreviewView { return preview }
            for child in view.subviews {
                if let found = preview(in: child) { return found }
            }
            return nil
        }
        for closeWindowFirst in [true, false] {
            let host = NSHostingController(rootView: AnyView(FileQuickLook(url: url).frame(width: 300, height: 200)))
            let window = NSWindow(contentViewController: host)
            window.isReleasedWhenClosed = false
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(350))
            guard let view = preview(in: host.view) else { throw Failure("No Quick Look view") }
            try require(view.previewItem != nil && !view.shouldCloseWithWindow, "Unexpected Quick Look ownership")
            if closeWindowFirst {
                window.close()
                try require(view.previewItem != nil, "Window closed the preview before SwiftUI teardown")
            }
            host.rootView = AnyView(EmptyView())
            for _ in 0..<20 where view.previewItem != nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            try require(view.previewItem == nil, "Preview still retained its file after teardown")
            if !closeWindowFirst { window.close() }
        }
        print("Quick Look: window-first and view-first teardown passed.")
    }

    private func checkPreviewClicks() async throws {
        let size = CGSize(width: 268, height: 184)
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let image = CGContext(data: nil, width: 40, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var raised = 0, closed = 0
        let card = WindowPreviewCard(title: "Example", icon: NSImage(size: .init(width: 16, height: 16)),
            image: image.makeImage(), showingSavedPreview: true, detail: "", canRestore: false,
            media: nil, raiseWindow: { raised += 1 }, closeWindow: { closed += 1 })
        panel.contentView = NSHostingView(rootView: card.padding(9).frame(width: size.width, height: size.height))
        panel.center()
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await click(panel, fromRight: 134, y: 80)
        try await click(panel, fromRight: 30, y: 80)
        try await click(panel, fromRight: 200, y: 164)
        try require(raised == 3 && closed == 0, "Thumbnail, margins or title did not activate window")
        try await click(panel, fromRight: 20, y: 164)
        try require(raised == 3 && closed == 1, "Preview close also activated window")
        print("Window preview: title and thumbnail activate, close is independent.")
    }

    private func checkExtensionPanel() async throws {
        let suite = "io.taskbar.panel." + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = UserDefaults(suiteName: suite)!
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let source = """
        const {ui,state} = taskbar
        taskbar.extension({
          name:"Panel",
          render(){return {text:"Panel",popover:{children:taskbar.visible ?
            [ui.heading("Action preview"),ui.button("Select", "select"),ui.caption("Ready")] : []}}},
          onAction(id){state.set("clicked",id);taskbar.closePanel()}
        })
        """
        let id = "local.panel.js"
        try source.write(to: folder.appending(path: "panel.js"), atomically: true, encoding: .utf8)
        defaults.set(true, forKey: "extension.enabled." + id)
        let extensions = ExtensionStore(directory: folder, defaults: defaults)
        extensions.start()
        defer { extensions.stop() }
        for _ in 0..<100 where extensions.plugins[id]?.item == nil { try await Task.sleep(for: .milliseconds(50)) }
        guard let plugin = extensions.plugins[id], plugin.item != nil else { throw Failure("Panel script failed") }
        let panels = ScreenPanels(store: store, catalog: catalog,
            agenda: CalendarAgenda(defaults: defaults, reader: FixtureCalendarReader()), extensions: extensions)
        panels.update()
        defer { panels.close() }
        let bar = NSPanel(contentRect: NSRect(x: 100, y: 140, width: 100, height: 32),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.contentView = NSHostingView(rootView: ExtensionButton(plugin: plugin, store: extensions,
            metrics: ShelfMetrics(height: 32, displayScale: 2)) {
                panels.showPopup(.plugin(id), on: CGMainDisplayID())
            })
        bar.orderFrontRegardless()
        defer { bar.orderOut(nil) }
        let existing = Set(NSApp.windows.filter(\.isVisible))
        try await Task.sleep(for: .milliseconds(250))
        try await click(bar, fromRight: bar.frame.width / 2, y: bar.frame.height / 2)
        func panel() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && !existing.contains($0) && $0.level == .popUpMenu && $0.frame.width == 330 && $0.frame.height > 80 }
        }
        for _ in 0..<60 where panel() == nil { try await Task.sleep(for: .milliseconds(50)) }
        guard let window = panel(), extensions.plugins[id]?.visible == true else {
            let frames = NSApp.windows.filter { $0.isVisible && !existing.contains($0) }.map { $0.frame.size }
            throw Failure("Expected an attached panel after show. Frames \(frames), bar \(bar.frame.size), visible \(extensions.plugins[id]?.visible == true), error \(extensions.plugins[id]?.error ?? "none")")
        }
        try await Task.sleep(for: .milliseconds(220))
        try await click(window, fromRight: window.frame.width - 40, y: window.frame.height / 2)
        for _ in 0..<60 where window.isVisible || extensions.plugins[id]?.visible == true { try await Task.sleep(for: .milliseconds(50)) }
        try require(!window.isVisible && extensions.plugins[id]?.visible == false && extensions.plugins[id]?.state["clicked"] == #""select""#,
                    "Panel still open \(window.isVisible), state \(extensions.plugins[id]?.state ?? [:]), error \(extensions.plugins[id]?.error ?? "none")")
        print("Extensions: verified asynchronous panel sizing, button action and close.")
    }

    private func checkFieldPaste() throws {
        final class TestEditor: NSTextView {
            override func paste(_ sender: Any?) {
                insertText("test-id", replacementRange: selectedRange())
            }
        }

        let window = ShelfWindowHost(rootView: EmptyView())
        let editor = TestEditor(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        editor.isFieldEditor = true
        window.contentView = editor
        try require(window.makeFirstResponder(editor), "Could not focus test editor")
        for modifier in [NSEvent.ModifierFlags.control, .command] {
            editor.string = "old"
            editor.selectAll(nil)
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifier,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "v",
                charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9) else {
                throw Failure("Could not create paste event")
            }
            window.sendEvent(event)
            try require(editor.string == "test-id", "Paste did not replace the field selection")
        }
    }

    private func checkSpotifyCallback() async throws {
        for expected in [URL(string: "io.taskbar.spotify://callback?code=test"), nil] {
            let result: URL? = await withCheckedContinuation { continuation in
                let callback = OAuthLogin.callback { url in
                    MainActor.preconditionIsolated()
                    continuation.resume(returning: url)
                }
                DispatchQueue.global().async {
                    dispatchPrecondition(condition: .notOnQueue(.main))
                    callback(expected, expected == nil ? CancellationError() : nil)
                }
            }
            try require(result == expected, "Spotify sign-in callback lost its result")
        }
        print("Spotify: verified background sign-in and cancellation callbacks.")
    }

    private func checkPlayerClicks() async throws {
        let metrics = ShelfMetrics(height: BarLayout.baseControlHeight, displayScale: 2)
        let track = ProviderTrack(title: "Go", playing: true, controls: [.open, .previous, .playPause, .next])
        let session = MediaSession(id: "test", name: "Player", track: track)
        var actions: [String] = []
        let widget = MediaPlayerButton(sessions: [session], metrics: metrics,
            style: PlayerStyle(position: .above, width: 140, attachIcon: true),
            selectedID: .constant(nil), toggle: { _ in }, logo: { _ in nil }) { _, action in actions.append(action) }
        let host = NSHostingView(rootView: widget.environment(\.shelfButtonMetrics, metrics).fixedSize())
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        // The short title and controls share a center, shifted by half the cover slot.
        let center = (panel.frame.width + metrics.points(24)) / 2
        let icon = center - 1.5 * metrics.points(23) - metrics.points(24) / 2
        for point in [CGPoint(x: icon, y: 14), CGPoint(x: center, y: 21), CGPoint(x: 5, y: 7),
                      CGPoint(x: center, y: 7)] {
            try await click(panel, fromRight: panel.frame.width - point.x, y: point.y)
        }
        try require(actions == ["open", "open", "open", "playPause"], "Player click routing: \(actions)")
    }

    private func checkMediaLayout() throws {
        let app = NSRunningApplication.current
        guard let id = app.bundleIdentifier else { throw Failure("Missing desktop runner identifier") }
        let track = ProviderTrack(title: String(repeating: "Long title ", count: 40),
                                  playing: true, controls: [.open, .previous, .playPause, .next])
        let preview = PlayerStyle(showPlayback: false)
        try require(!preview.hasButtons(track), "Hidden playback controls reserved a row")
        var withHeart = track
        withHeart.buttons = [.init(id: "remove", icon: "heart.fill", label: "Remove")]
        try require(preview.hasButtons(withHeart), "Hiding playback controls hid custom actions")
        let target = MediaTarget(bundleID: id, eventClass: "test")
        let alternate = MediaSession(id: "local.other", name: "Other", track: track)
        let desktop = MediaSession(id: "builtin.test", name: "Test", track: track, target: target)
        let provider = MediaSession(id: "local.player", name: "Player", track: track)
        for height: CGFloat in [BarLayout.baseControlHeight, 60 - BarLayout.border] {
            let metrics = ShelfMetrics(height: height, displayScale: 2)
            for source in [desktop, provider] {
                let button = MediaPlayerButton(sessions: [source, alternate], metrics: metrics,
                    style: PlayerStyle(), selectedID: .constant(nil), toggle: { _ in }, logo: { _ in nil }) { _, _ in }
                let size = NSHostingView(rootView: button.environment(\.shelfButtonMetrics, metrics).fixedSize()).fittingSize
                let compact = MediaPlayerButton(sessions: [source, alternate], metrics: metrics,
                                                style: PlayerStyle(showTitle: false), selectedID: .constant(nil), toggle: { _ in },
                                                logo: { _ in TrayLogo(app: ShelfApp(url: Bundle.main.bundleURL), custom: nil) }) { _, _ in }
                let compactSize = NSHostingView(rootView: compact.environment(\.shelfButtonMetrics, metrics).fixedSize()).fittingSize
                try require(compactSize.width < size.width && compactSize.height <= height, "Compact player overflow")
                for position in PlayerStyle.Position.allCases {
                    for attached in [false, true] {
                        let style = PlayerStyle(text: .artistFirst, position: position, width: 140, iconLast: true, attachIcon: attached)
                        let sizes = ["A", track.title!].map { name in
                            var session = source
                            session.track.title = name
                            session.track.artist = "Artist"
                            session.track.buttons = [.init(id: "save", icon: "heart", label: "Save")]
                            let widget = MediaPlayerButton(sessions: [session], metrics: metrics, style: style,
                                selectedID: .constant(nil), toggle: { _ in }, logo: { _ in nil }) { _, _ in }
                            return NSHostingView(rootView: widget.environment(\.shelfButtonMetrics, metrics).fixedSize()).fittingSize
                        }
                        try require(sizes[0] == sizes[1] && sizes[0].height <= height, "Unstable \(position) layout: \(sizes)")
                    }
                }
                try require(size.width > metrics.points(160) && size.width <= metrics.points(270) && size.height <= height,
                            "Media controls overflow at height \(height): \(size)")
            }
        }
        let store = WindowStore()
        let panel = UUID()
        let window = ShelfWindow(id: 1, pid: getpid(), appName: "Player", title: "Test", frame: nil,
                                 displayID: 1, isMinimized: false, isFocused: true)
        store.setTestWindows([window], applicationIDs: [getpid(): id])
        store.setPlayer(id, panel: panel)
        var toggled: [ShelfWindow] = []
        var reopened: [String] = []
        func clickPlayer() {
            store.togglePlayer(app, toggle: { window, _ in toggled.append(window) }, reopen: { reopened.append($0.id) })
        }
        clickPlayer()
        try require(store.taskWindows.isEmpty && toggled == [window] && reopened.isEmpty, "Lost widget window target")
        store.setTestWindows([], applicationIDs: [getpid(): id])
        clickPlayer()
        try require(toggled == [window] && reopened == [id], "Closed player window did not request a reopen")
        let minimized = ShelfWindow(id: 2, pid: getpid(), appName: "Player", title: "Test", frame: nil,
                                    displayID: 1, isMinimized: true, isFocused: false)
        store.setTestWindows([minimized], applicationIDs: [getpid(): id])
        clickPlayer()
        try require(toggled == [window, minimized] && reopened == [id], "Minimized player reopened instead of restoring")
        store.setPlayer(nil, panel: panel)
        store.setTestWindows([window], applicationIDs: [getpid(): id, getpid() + 1: id])
        store.setPlayer(id, panel: panel)
        try require(store.taskWindows == [window], "Ambiguous player instance took over a window.")
        store.setPlayer(nil, panel: panel)
        try require(store.taskWindows == [window], "Window button did not return")
        print("Media: verified window replacement, four title positions, stable widths and controls at 32 and 60 points.")
    }

    private func checkTrayLogos() async throws {
        let suite = "io.taskbar.tray-check.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        let app = ShelfApp(url: root.appending(path: "Example.app"))
        let resources = app.url.appending(path: "Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let folder = ExtensionResources.directory.deletingLastPathComponent().appending(path: "TrayIcons")
        let svg = folder.appending(path: "discord.svg")
        let png = try TrayLogoActions.importLogo(svg)
        let file = resources.appending(path: "TrayIconTemplate@2x.png")
        try png.write(to: file)
        try require(TrayIconLoader.validPNG(png), "Imported SVG is not a transparent PNG")
        let image = try TrayLogoActions.importLogo(file)
        try require(await TrayIconLoader().artwork(for: app) == png, "App template missing")
        let catalog = AppCatalog(defaults: defaults)
        catalog.setTrayLogo(image, for: app)
        let reopened = AppCatalog(defaults: defaults)
        try require(reopened.trayLogos[app.id] == image && reopened.customizedIDs.contains(app.id),
                    "Custom logo lost on restart")
        reopened.setTrayLogo(nil, for: app)
        try require(AppCatalog(defaults: defaults).trayLogos.isEmpty, "Logo reset did not persist")
        let other = ShelfApp(url: root.appending(path: "Other.app"))
        let iconOnly = ShelfApp(url: root.appending(path: "Icon.app"))
        defaults.set([String](), forKey: "pinnedApplicationIDs")
        let tray = AppCatalog(defaults: defaults)
        tray.togglePin(app)
        tray.togglePin(other)
        tray.setMode(.icon, for: iconOnly)
        tray.setTransparentPin(false, for: app.id)
        tray.setTransparentPin(true, for: other.id)
        tray.movePins([2], to: 0)
        try require(tray.pinnedApps == [iconOnly, app, other], "Icon-only apps must move alongside pins")
        tray.setPresented(true, for: other)
        tray.setPresented(true, for: iconOnly)
        tray.isPresenting = true
        tray.movePins([1], to: 0)
        tray.isPresenting = false
        try require(tray.pinnedApps == [other, app, iconOnly], "Reordering displaced a hidden app")
        let saved = AppCatalog(defaults: defaults)
        try require(saved.transparentPins == [app.id: false, other.id: true], "Per-icon overrides lost")
        saved.setTransparentPin(nil, for: app.id)
        try require(saved.transparentPins[app.id] == nil, "Default should clear the override")
        try require(defaults.stringArray(forKey: "trayOrder") == tray.pinnedApps.map(\.id), "Tray order lost")
        let solid = root.appending(path: "solid.svg")
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50"><rect width="100" height="50"/></svg>"#
            .write(to: solid, atomically: true, encoding: .utf8)
        try require((try? TrayLogoActions.importLogo(solid)) == nil, "Opaque logo passed via letterboxing")
        let escaped = root.appending(path: "Redirect.app")
        try FileManager.default.createDirectory(at: escaped, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: escaped.appending(path: "Contents"),
                                                   withDestinationURL: app.url.appending(path: "Contents"))
        try require(await TrayIconLoader().artwork(for: ShelfApp(url: escaped)) == nil, "Read outside the selected app")
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where url.pathExtension == "svg" {
            try require((try? TrayLogoActions.importLogo(url)) != nil, "Invalid tray logo: \(url.lastPathComponent)")
        }
        print("Tray logos: verified templates, bundled logos, PNG and SVG import, persistence, reset and isolation.")
    }

    private func checkCalendar() async throws {
        let suite = "io.taskbar.calendar-check.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = PermissionHistory(defaults: defaults)
        func launch(_ ax: Bool, _ recording: Bool, _ calendar: Bool, optional: Bool = true) -> Bool {
            history.record(accessibility: ax, recording: recording, previews: optional, calendar: calendar,
                           events: optional, atLaunch: true)
        }
        try require(!launch(false, false, false), "First denial triggered repair")
        try require(!launch(true, true, true) && !launch(true, false, false, optional: false), "Disabled feature nagged")
        history.record(accessibility: true, recording: true, previews: true, calendar: true, events: true, atLaunch: false)
        try require(launch(true, true, false) && !launch(true, true, false), "Calendar reminder should appear once")
        try require(launch(true, false, false) && launch(false, false, false), "Lost window permissions went unnoticed")

        defaults.set(true, forKey: "calendarCountdown")
        let reader = FixtureCalendarReader()
        let agenda = CalendarAgenda(defaults: defaults, reader: reader)
        agenda.start()
        defer { agenda.stop() }
        try require(!agenda.enabled && !agenda.visible && !agenda.showUpcoming, "Calendar enabled by default")
        await agenda.requestSync()
        try require(await reader.syncs == 0, "Disabled calendar requested a sync")
        try require(await reader.reads == 0, "Read events before opt-in")
        agenda.setEnabled(true)
        let beforeSync = agenda.revision
        await agenda.requestSync()
        try require(await reader.syncs == 1 && agenda.revision > beforeSync, "Manual refresh missed sync or reload")
        agenda.setUpcoming(true)
        for _ in 0..<100 where agenda.nextMeeting == nil { try await Task.sleep(for: .milliseconds(10)) }
        let start = reader.start
        try require(agenda.calendars.count == 2 && agenda.minutesUntilMeeting(at: start.addingTimeInterval(-600)) == 10
                    && agenda.minutesUntilMeeting(at: start.addingTimeInterval(-901)) == nil
                    && agenda.minutesUntilMeeting(at: start) == nil, "Meeting countdown boundaries")
        try require(agenda.nextMeeting?.title == "Design review", "Event without a video link skipped")
        var alertChanges = 0
        agenda.onAlertChange = { alertChanges += 1 }
        agenda.setLeadMinutes(5)
        try require(agenda.minutesUntilMeeting(at: start.addingTimeInterval(-301)) == nil
                    && agenda.minutesUntilMeeting(at: start.addingTimeInterval(-300)) == 5, "Custom lead time ignored")
        agenda.setLeadMinutes(0)
        try require(alertChanges == 1, "Lead change did not update the early meeting panel exactly once")
        agenda.onAlertChange = nil
        let reopened = CalendarAgenda(defaults: defaults, reader: reader)
        try require(reopened.leadMinutes == 5 && reopened.showUpcoming && !reopened.showAlerts, "Badge preferences lost")
        agenda.refresh()
        try require(agenda.nextMeeting != nil, "Badge disappeared during routine refresh")
        agenda.presenting = true
        let now = Date(), later = now.addingTimeInterval(3600)
        await agenda.requestSync()
        try require(await reader.syncs == 1, "Presentation requested a sync")
        let hidden = await agenda.events(from: now, to: later)
        try require(hidden.isEmpty && agenda.nextMeeting == nil && agenda.calendars.isEmpty, "Presentation leaked events")
        agenda.presenting = false
        let shown = await agenda.events(from: now, to: later)
        try require(shown.count == 2, "Events missing after presentation")
        for _ in 0..<100 where agenda.calendars.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        agenda.setKind(.timed, included: false)
        let allDay = await agenda.events(from: now, to: later)
        try require(allDay.count == 1 && allDay.first?.allDay == true && agenda.nextMeeting == nil,
                    "Timed event filter leaked through to calendar or badge")
        agenda.setKind(.allDay, included: false)
        let onlineOnly = await agenda.events(from: now, to: later)
        let saved = CalendarAgenda(defaults: defaults, reader: reader)
        try require(onlineOnly.isEmpty && saved.hiddenKinds == [.allDay, .timed], "Event filters lost")
        agenda.setKind(.timed, included: true)
        agenda.setKind(.allDay, included: true)
        agenda.select(["work", "home"], included: false)
        try require(agenda.selected?.isEmpty == true, "Source off left calendars selected")
        agenda.select(["home"], included: true)
        let filtered = await agenda.events(from: now, to: later)
        let denied = CalendarAgenda(defaults: defaults, reader: FixtureCalendarReader(access: .denied))
        try require(filtered.isEmpty && denied.selected == ["home"] && denied.enabled && !denied.visible
                    && !denied.canRequestAccess, "Selection or denied access not respected")
        agenda.setEnabled(false)
        try require(!agenda.visible && agenda.nextMeeting == nil, "Calendar stayed visible")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 29))!
        let day = calendar.dateInterval(of: .day, for: date)!
        func overlaps(_ from: Date, _ to: Date) -> Bool {
            AgendaEvent(title: "", start: from, end: to, allDay: false, color: .blue, meeting: nil).occurs(during: day)
        }
        let before = date.addingTimeInterval(-3600)
        let meeting = AgendaEvent(title: "Review", start: date, end: day.end, allDay: false, color: .blue,
                                  meeting: URL(string: "https://meet.google.com/abc-defg-hij"))
        try require(meeting.joinLink(at: before) != nil && meeting.joinLink(at: date) != nil
                    && meeting.joinLink(at: day.end) == nil && meeting.joinLink(at: day.end.addingTimeInterval(1)) == nil,
                    "Join should disappear when a meeting ends")
        try require(day.duration == 23 * 3600 && !overlaps(before, date) && overlaps(before, date.addingTimeInterval(1))
                    && overlaps(date, date) && !overlaps(day.end, day.end), "Midnight or DST overlap")
        for link in ["https://meet.google.com/abc-defg-hij", "https://us02web.zoom.us/j/123456789?pwd=ok",
                     "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0"] {
            try require(AgendaEvent.meetingURL(URL(string: link)) != nil, "Missing meeting link")
        }
        for link in ["https://evilzoom.us/j/123", "http://zoom.us/j/123", "https://user@zoom.us/j/123",
                     "https://zoom.us/my/%2e%2e", "https://meet.google.com.example.org/abc-defg-hij"] {
            try require(AgendaEvent.meetingURL(URL(string: link)) == nil, "Invalid meeting link accepted")
        }
        print("Calendar: verified permission history, filtering, presentation, countdown, DST and meeting links.")
    }

    private func click(_ panel: NSWindow, fromRight: CGFloat = 39, y: CGFloat = 25) async throws {
        try await Task.sleep(for: .milliseconds(150))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: panel.frame.width - fromRight, y: y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure("Missing click") }
            panel.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    private func checkMeetingPanel() async throws {
        let suite = "io.taskbar.meetings.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = UserDefaults(suiteName: suite)!
        let agenda = CalendarAgenda(defaults: defaults, reader: FixtureCalendarReader(simultaneous: true))
        let apps = AppCatalog(defaults: defaults)
        let panels = ScreenPanels(store: WindowStore(), catalog: apps, agenda: agenda)
        panels.update()
        defer { panels.close() }
        agenda.setEnabled(true)
        agenda.setAlerts(true)
        try require(!agenda.showUpcoming && agenda.currentAlert == nil, "Early meeting alert")
        agenda.setUpcoming(true)
        for _ in 0..<100 where agenda.nextMeeting == nil { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(150))
        guard let upcoming = agenda.nextMeeting,
              let bar = NSApp.windows.first(where: { $0.isVisible && $0.accessibilityLabel() == "Taskbar"
                  && $0.screen.flatMap(Self.displayID) == CGMainDisplayID() }) else { throw Failure("Missing badge") }
        try await click(bar, fromRight: 100, y: bar.frame.height / 2)
        guard let preview = NSApp.windows.first(where: { $0.isVisible && $0.level == .popUpMenu }),
              preview.frame.width == 350 && preview.frame.height < 200 else {
            throw Failure("Badge did not open a meeting preview")
        }
        try await click(preview, fromRight: 104)
        try require(!preview.isVisible && agenda.nextMeeting == upcoming, "Early Close silenced the reminder")
        panels.showPopup(.meeting(upcoming), on: CGMainDisplayID())
        for _ in 0..<150 where agenda.currentAlert == nil { try await Task.sleep(for: .milliseconds(25)) }
        try require(NSApp.windows.filter { $0.isVisible && $0.level == .popUpMenu }.count == 1,
                    "Preview remained open when the meeting started")
        func alertPanel() -> MeetingPanel? {
            NSApp.windows.compactMap { $0 as? MeetingPanel }.first { $0.isVisible }
        }
        guard let first = agenda.currentAlert, let panel = alertPanel(), first.event.meeting != nil else {
            throw Failure("Meeting did not trigger a panel")
        }
        try require(!panel.isKeyWindow && panel.frame.height > 60, "Alert stole focus or collapsed")
        panel.cancelOperation(nil)
        agenda.refresh()
        panels.showPopup(.calendar, on: CGMainDisplayID())
        try await Task.sleep(for: .milliseconds(150))
        try require(alertPanel() === panel, "Opening another popup dismissed the alert")
        apps.isPresenting = true
        try require(alertPanel() == nil && agenda.currentAlert == nil, "Presentation exposed an alert")
        apps.isPresenting = false
        try require(alertPanel()?.alertID == first.id, "Pending alert lost after presentation")

        var attempts = 0
        let simulated = MeetingPanel(alert: first, open: { _ in attempts += 1; return attempts > 1 }) {
            agenda.dismissAlert(first.id)
        }
        defer { simulated.orderOut(nil) }
        simulated.center()
        simulated.orderFrontRegardless()
        try await click(simulated)
        try require(attempts == 1 && agenda.currentAlert?.id == first.id, "Join failure closed the alert or missed click")
        try await click(simulated)
        simulated.orderOut(nil)
        guard attempts == 2, agenda.currentAlert?.event.title == "In person", let second = alertPanel() else {
            throw Failure("Join did not advance to the second meeting")
        }
        agenda.dismissAlert(first.id)
        try require(second.isVisible, "Stale action dismissed the next alert")
        try await click(second)
        agenda.refresh()
        try await Task.sleep(for: .milliseconds(150))
        try require(agenda.currentAlert == nil && alertPanel() == nil, "Dismissed meeting reappeared")
        let another = CalendarAgenda(defaults: defaults, reader: FixtureCalendarReader(simultaneous: true))
        another.start()
        defer { another.stop() }
        for _ in 0..<100 where another.nextMeeting == nil { try await Task.sleep(for: .milliseconds(10)) }
        guard let skip = another.nextMeeting else { throw Failure("Missing event to skip") }
        another.handleUpcoming(skip)
        for _ in 0..<150 where another.currentAlert == nil { try await Task.sleep(for: .milliseconds(25)) }
        try require(another.currentAlert?.event.title == "In person", "Skipped event resurfaced or hid a simultaneous event")
        print("Meeting alerts: verified badge click, early Close, reminder handoff, skip, queue, presentation and Join retry.")
    }

    private func checkLoginItem() throws {
        final class Service: LoginService {
            var status = SMAppService.Status.notRegistered
            var registrations = 0
            var fail = false
            func register() throws {
                registrations += 1
                if fail { throw CocoaError(.fileWriteNoPermission) }
                status = .enabled
            }
            func unregister() { status = .notRegistered }
        }
        let defaults = UserDefaults(suiteName: panelSuite)!
        let service = Service()
        func launch() -> LoginItem {
            let item = LoginItem(service: service, defaults: defaults)
            item.configureOnce()
            return item
        }
        try require(LoginItem.installed(at: URL(filePath: "/Applications/Taskbar.app")), "System install missed")
        try require(LoginItem.installed(at: URL.homeDirectory.appending(path: "Applications/Taskbar.app")), "User install missed")
        try require(!LoginItem.installed(at: URL(filePath: "/Applications-old/Taskbar.app")), "Wrong path accepted")
        try require(!LoginItem.installed(at: URL(filePath: "/tmp/Taskbar.app")), "Temporary app registered")
        let optOut = LoginItem(service: service, defaults: defaults)
        try require(optOut.needsSetup, "New install missed setup")
        optOut.configureOnce(enable: false)
        try require(!launch().needsSetup && service.registrations == 0, "Skipping setup registered at login")
        defaults.removePersistentDomain(forName: panelSuite)
        service.status = .notFound
        let first = launch()
        try require(first.status == .enabled && service.registrations == 1, "First login setup failed")
        service.status = .notRegistered
        let next = launch()
        try require(next.status == .notRegistered && service.registrations == 1, "External opt-out lost")
        service.fail = true
        next.setEnabled(true)
        try require(next.failure != nil && next.status == .notRegistered, "Failure hidden")
        service.fail = false
        next.setEnabled(true)
        try require(next.failure == nil && next.status == .enabled, "Retry failed")
        next.setEnabled(false)
        try require(launch().status == .notRegistered, "Toggle opt-out lost")
        service.status = .requiresApproval
        defaults.removePersistentDomain(forName: panelSuite)
        let pending = launch()
        try require(pending.status == .requiresApproval && service.registrations == 3, "Approval bypassed")
        service.status = .enabled
        pending.refresh()
        try require(pending.status == .enabled, "External approval missed")
        print("Login: verified install locations, first launch, opt-out, errors, retry and external approval.")
    }

    private func checkSetup() async throws {
        let suite = "io.taskbar.setup-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = DockPreferences(edge: .bottom, autoHide: false)
        var live = initial
        var denied = true
        var failAfterMove = false
        var writes = 0
        var reads = 0
        func controller() -> DockController {
            DockController(defaults: defaults) { target in
                if denied { throw CocoaError(.fileReadNoPermission) }
                if let target {
                    writes += 1
                    live.edge = target.edge
                    if failAfterMove { throw CocoaError(.fileWriteUnknown) }
                    live.autoHide = target.autoHide
                    live.revealDelay = target.revealDelay
                    live.noBouncing = target.noBouncing
                } else {
                    reads += 1
                }
                return live
            }
        }
        let dock = controller()
        await dock.perform(.moveAndHide)
        try require(dock.error != nil && dock.original == nil && writes == 0, "Denied access changed Dock")
        denied = false
        await dock.perform(.read)
        await dock.perform(.edge(.bottom))
        try require(dock.current == initial && dock.original == nil && writes == 0, "Read captured a backup")
        failAfterMove = true
        await dock.perform(.moveAndHide)
        try require(dock.error != nil && live.edge == .left && dock.original == initial, "Lost partial change")
        failAfterMove = false
        await dock.perform(.moveAndHide)
        await dock.perform(.edge(.right))
        live.edge = .bottom
        await dock.perform(.visibility(.visible))
        try require(live == initial && dock.original == initial, "Overwrote an external Dock change")
        await dock.perform(.moveAndHide)
        let reopened = controller()
        try require(reopened.original == initial, "Original Dock lost after relaunch")
        failAfterMove = true
        await reopened.perform(.restore)
        try require(reopened.original == initial && reopened.error != nil, "Failed restore lost backup")
        failAfterMove = false
        await reopened.perform(.restore)
        try require(live == initial && controller().original == nil, "Restore did not clear the backup")

        final class Service: LoginService {
            var status = SMAppService.Status.notRegistered
            func register() throws { status = .enabled }
            func unregister() { status = .notRegistered }
        }
        let login = LoginItem(service: Service(), defaults: defaults)
        let history = SetupHistory(defaults: defaults)
        func pending() -> SetupFlow? { history.launch(installed: true, needsSetup: false, lostAccess: false) }
        try require(history.launch(installed: true, needsSetup: true, lostAccess: true) == .full, "First run skipped setup")
        try require(history.launch(installed: true, needsSetup: false, lostAccess: true) == .permissions, "Updates hid permission repair")
        try require(history.launch(installed: false, needsSetup: false, lostAccess: false) == nil, "Prompt outside Applications")
        try require(pending() == .updates([.files]), "Upgrade should show only Files")
        for key in [FileRouting.enabledKey, FileRouting.buttonKey, FileRouting.expandKey, FileRouting.extensionsKey] {
            defaults.set(false, forKey: key)
            try require(pending() == nil, "Prompted despite saved Files choice")
            defaults.removeObject(forKey: key)
        }
        let previousReads = reads
        var finished = false
        let view = TaskbarSetup(catalog: AppCatalog(defaults: defaults), history: SetupHistory(defaults: defaults),
                                access: WindowAccessSettings(store: store), dock: reopened, login: login, installed: true) { finished = true }
        let panel = NSWindow(contentViewController: NSHostingController(rootView: view.defaultAppStorage(defaults)))
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.makeKeyAndOrderFront(nil)
        for step in 1...SetupStep.allCases.count {
            try await Task.sleep(for: .milliseconds(200))
            try require(!finished && login.needsSetup, "Setup finished early at step \(step)")
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                keyCode: 36) else { throw Failure("Missing setup Return event") }
            panel.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(200))
        try require(finished && login.status == .enabled && !login.needsSetup, "Setup did not finish")
        try require(reads == previousReads && live == initial, "Wizard touched Dock without consent")
        try require(pending() == nil, "Full setup repeated the Files step")
        defaults.removeObject(forKey: "reviewedSetupFeatures")
        finished = false
        let repair = TaskbarSetup(catalog: AppCatalog(defaults: defaults), history: SetupHistory(defaults: defaults),
                                access: WindowAccessSettings(store: store), dock: reopened, login: login,
                                  installed: true, flow: .permissions) { finished = true }
        panel.contentViewController = NSHostingController(rootView: repair.defaultAppStorage(defaults))
        try await Task.sleep(for: .milliseconds(200))
        panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        try await Task.sleep(for: .milliseconds(200))
        try require(finished && login.status == .enabled && reads == previousReads, "Permission repair changed setup")
        guard let flow = pending() else { throw Failure("Permission repair consumed new features") }
        finished = false
        let catalog = AppCatalog(defaults: defaults)
        let upgrade = TaskbarSetup(catalog: catalog, history: history, access: EmptyView(), dock: reopened,
                                   login: login, installed: true, flow: flow) { finished = true }
        panel.contentViewController = NSHostingController(rootView: upgrade.defaultAppStorage(defaults))
        try await Task.sleep(for: .milliseconds(200))
        try require(pending() == nil && defaults.object(forKey: FileRouting.enabledKey) == nil, "Review must preserve defaults")
        panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        try await Task.sleep(for: .milliseconds(200))
        try require(finished && login.status == .enabled && reads == previousReads, "Update changed login or Dock")
        let fixture = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".app")
        try FileManager.default.createDirectory(at: fixture.appending(path: "Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": FilesLauncher.identifier],
                                                      format: .xml, options: 0)
        try info.write(to: fixture.appending(path: "Contents/Info.plist"))
        let shortcut = ShelfApp(url: fixture)
        try require(shortcut.id == FilesLauncher.identifier, "Invalid Files fixture")
        catalog.togglePin(shortcut)
        catalog.toggleQuickAccess(shortcut)
        catalog.filesEnabled = false
        try require(!catalog.apps.contains(shortcut) && !catalog.pinnedApps.contains(shortcut)
                    && !catalog.quickAccessApps.contains(shortcut), "Disabled shortcut still visible")
        try require(!AppCatalog(defaults: defaults).filesEnabled, "Disabled Files did not survive relaunch")
        catalog.filesEnabled = true
        try require(catalog.pinnedApps.contains(shortcut) && catalog.quickAccessApps.contains(shortcut),
                    "Files shortcuts not restored")
        try require(AppCatalog(defaults: defaults).filesEnabled, "Files did not re-enable")
        await reopened.perform(.visibility(.hidden))
        try require(live.visibility == .hidden && live.autoHide && live.noBouncing == true, "Always Hidden did not enable auto-hide")
        await reopened.perform(.edge(.right))
        try require(live.visibility == .hidden, "Moving the Dock lost Always Hidden")
        await controller().perform(.restore)
        try require(live == initial, "Restore did not remove the temporary delay")
        defaults.set(Data(#"{"edge":"bottom","autoHide":false}"#.utf8), forKey: "originalDockPreferences")
        live.revealDelay = 0.35
        await controller().perform(.visibility(.hidden))
        await controller().perform(.visibility(.automatic))
        try require(live.revealDelay == 0.35 && live.autoHide, "Custom delay lost on mode change")
        await controller().perform(.visibility(.hidden))
        await controller().perform(.restore)
        try require(live.revealDelay == 0.35 && !live.autoHide, "Legacy restore lost custom delay")
        await controller().perform(.visibility(.hidden))
        live.revealDelay = 0.6
        await controller().perform(.edge(.right))
        await controller().perform(.restore)
        try require(live.noBouncing == initial.noBouncing, "Edge change discarded the Dock bounce backup")
        try require(live.revealDelay == 0.6, "Restore overwrote a newer external delay")

        for flag: Bool? in [nil, false, true] {
            live.noBouncing = flag
            await controller().perform(.visibility(.hidden))
            try require(live.noBouncing == true, "Dock bouncing still enabled")
            await controller().perform(.visibility(.automatic))
            try require(live.noBouncing == flag, "Original bounce preference lost")
            await controller().perform(.restore)
        }
        live = initial
        defaults.set(try JSONEncoder().encode(initial), forKey: "originalDockPreferences")
        defaults.set(Data("null".utf8), forKey: "dockDelayBeforeAlwaysHidden")
        live.autoHide = true
        live.revealDelay = DockPreferences.hiddenDelay
        var migrations = 0
        func migrate() {
            controller().migrateAlwaysHidden(read: { (live.visibility == .hidden, live.noBouncing) }, enable: {
                migrations += 1
                live.noBouncing = true
            })
        }
        let unavailable = controller()
        unavailable.migrateAlwaysHidden(read: { (true, nil) }, enable: { throw CocoaError(.fileWriteUnknown) })
        try require(unavailable.error != nil, "Failed migration was not reported")
        migrate()
        try require(live.noBouncing == true && migrations == 1, "Existing 0.6.1 setting was not upgraded")
        live.noBouncing = false
        migrate()
        try require(live.noBouncing == false && migrations == 1, "Migration overrode a later user change")
        live.noBouncing = true
        await controller().perform(.restore)
        try require(live == initial, "Upgraded Dock preferences did not restore")
        await controller().perform(.visibility(.hidden))
        live.noBouncing = false
        await controller().perform(.restore)
        try require(live.noBouncing == false, "Overwrote an external bounce preference")

        for (owned, active, suppressed) in [(false, true, false), (true, false, false), (true, true, true)] {
            defaults.removeObject(forKey: "didMigrateAlwaysHiddenBouncing")
            defaults.set(try JSONEncoder().encode(initial), forKey: "originalDockPreferences")
            if owned { defaults.set(Data("null".utf8), forKey: "dockDelayBeforeAlwaysHidden") }
            else { defaults.removeObject(forKey: "dockDelayBeforeAlwaysHidden") }
            controller().migrateAlwaysHidden(read: { (active, suppressed) }, enable: { migrations += 1 })
            try require(migrations == 1, "Migrated an unrelated or already configured Dock")
        }
        print("Setup: verified first run, feature onboarding, permission repair, Files shortcuts, login and Dock restore.")
    }

    // Exercise the filter without installing a tap or posting system events.
    private func checkSlotFilter() async throws {
        let display = ShelfDisplay(id: 1, bounds: .zero, isPrimary: true)
        let windows = (1...12).map { id in
            ShelfWindow(id: UInt64(id), pid: getpid(), appName: "Sample", title: "Test", frame: nil,
                        displayID: 1, isMinimized: false, isFocused: false)
        }
        let slots = WindowSlots(windows: windows, displays: [display])
        var focused: [Int] = []
        let filter = SlotFilter(slots: slots) { _, action in
            if case .focus(let target) = action { focused.append(target.number) }
        }
        let passed = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let worker = SlotFilter.Worker(owner: filter)
                func send(_ type: CGEventType, _ code: Int = 0, repeatKey: Bool = false, flags: CGEventFlags = .maskCommand) -> Bool {
                    let event = CGEvent(source: nil)!
                    if type == .keyDown || type == .keyUp || type == .flagsChanged { event.type = type }
                    event.flags = flags
                    event.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
                    event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
                    return worker.consume(type, event)
                }
                let arrows = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].allSatisfy { key in
                    !send(.keyDown, key, flags: .maskControl) &&
                    !send(.keyDown, key, repeatKey: true, flags: .maskControl) &&
                    !send(.keyUp, key, flags: .maskControl)
                }
                let success = arrows && !send(.flagsChanged, kVK_Command)
                    && send(.keyDown, kVK_ANSI_1) && send(.keyDown, kVK_ANSI_1, repeatKey: true)
                    && send(.keyUp, kVK_ANSI_1) && send(.keyDown, kVK_ANSI_2) && send(.keyUp, kVK_ANSI_2)
                    && !send(.leftMouseDown) && send(.keyDown, kVK_ANSI_1) && send(.keyUp, kVK_ANSI_1)
                    && !send(.scrollWheel) && send(.keyDown, kVK_ANSI_2) && send(.keyUp, kVK_ANSI_2)
                    && !send(.keyDown, kVK_ANSI_C) && !send(.keyUp, kVK_ANSI_C)
                filter.update(WindowSlots(windows: [], displays: []))
                let empty = !send(.keyDown, kVK_ANSI_1)
                filter.update(slots)
                let disabled = !send(.tapDisabledByTimeout) && !send(.keyDown, kVK_ANSI_1)
                DispatchQueue.main.async { continuation.resume(returning: success && empty && disabled) }
            }
        }
        filter.stop()
        try require(passed && focused == [1, 12, 1, 2], "Incorrect input routing or filter timeout recovery.")
    }

    private func checkWindowActions() async throws {
        // Self-directed AX calls run AppKit synchronously on the caller's thread.
        let queue = DispatchQueue(label: "io.taskbar.test.window-actions", target: .main)
        let actions = WindowStore(actions: queue)
        func make(_ title: String) -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 220, y: 220, width: 260, height: 120),
                                  styleMask: [.titled, .miniaturizable, .closable, .resizable], backing: .buffered, defer: false)
            window.title = title
            window.isReleasedWhenClosed = false
            window.makeKeyAndOrderFront(nil)
            return window
        }
        let other = make("Sibling")
        let target = make("Target")
        defer {
            actions.stop()
            target.close()
            other.close()
        }
        NSApp.activate(ignoringOtherApps: true)
        let deadline = ContinuousClock.now + .seconds(2)
        while !target.isKeyWindow && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        func snapshot() throws -> ShelfWindow {
            guard let item = actions.scanTestWindows().first(where: { $0.title == target.title }), item.isFocused else {
                throw Failure("Target window did not start focused")
            }
            return item
        }

        let stale = try snapshot()
        other.makeKeyAndOrderFront(nil)
        let pending = RestoreProgress()
        func withBacklog(_ request: () -> Void) async throws {
            queue.suspend()
            defer { queue.resume() }
            request()
            try await Task.sleep(for: .milliseconds(1250))
        }
        try await withBacklog { actions.raise(stale) }
        try await Task.sleep(for: .milliseconds(320))
        try require(pending.hasNoNewInput, "New input interrupted the queued window switch")
        try require(!pending.mayRefocus && target.isKeyWindow, "Retry deadline swallowed the initial switch")

        let shown = ShelfWindow(id: stale.id, pid: stale.pid, appName: stale.appName, title: stale.title,
                                frame: stale.frame, displayID: 1, isMinimized: false, isFocused: true)
        actions.setTestWindows([shown])
        let defaults = UserDefaults(suiteName: panelSuite)!
        defaults.set(["windows"], forKey: "barOrder")
        let shelf = ShelfView(agenda: CalendarAgenda(defaults: defaults), files: controller.files,
                              store: actions, catalog: catalog, extensions: ExtensionStore(defaults: defaults),
                              shortcuts: controller.shortcuts, displayID: 1, openSettings: {}, show: { _ in },
                              dismissPopup: {}, hoverWindow: { _, _ in }, toggleWindow: { window, click in
            actions.toggle(window, click: click) { _ in try? await Task.sleep(for: .milliseconds(250)) }
        }, toggleDesktop: {}, launchShortcut: { _ in })
        let panel = NSPanel(contentRect: NSRect(x: 220, y: 170, width: 400, height: 28),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: shelf.modifier(ShelfSurface()).defaultAppStorage(defaults))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func clickTarget() async throws {
            let start = ProcessInfo.processInfo.systemUptime
            try await click(panel, fromRight: 350, y: 14)
            try await Task.sleep(for: .milliseconds(450))
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            for event in [CGEventType.leftMouseDown, .rightMouseDown, .keyDown] {
                if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: event) < elapsed {
                    throw Failure("New input interrupted the synthetic click. Run the desktop checks while idle.")
                }
            }
            try require(NSApp.isActive, "Click fixture lost application focus")
        }
        // Keep the same stale button throughout all three clicks.
        other.makeKeyAndOrderFront(nil)
        try await clickTarget()
        try require(target.isKeyWindow, "Stale focus swallowed a switch")
        try await clickTarget()
        try require(target.isMiniaturized, "Preview timeout did not minimize exactly once")
        try await clickTarget()
        try require(target.isKeyWindow && !target.isMiniaturized, "Stale focus swallowed a restore")
        panel.orderOut(nil)
        panel.contentView = nil

        let first = try snapshot()
        other.makeKeyAndOrderFront(nil)
        actions.raise(first)
        try await Task.sleep(for: .milliseconds(45))
        try require(target.isKeyWindow, "Explicit raise did not focus the target")
        other.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(260))
        try require(target.isKeyWindow, "Sibling displaced the target after a successful raise")

        let next = try snapshot()
        other.makeKeyAndOrderFront(nil)
        actions.raise(next)
        try await Task.sleep(for: .milliseconds(45))
        guard let sibling = actions.scanTestWindows().first(where: { $0.title == other.title }) else {
            throw Failure("Missing sibling window")
        }
        actions.raise(sibling)
        try await Task.sleep(for: .milliseconds(300))
        try require(other.isKeyWindow && !target.isMiniaturized, "Earlier focus repair overrode a newer selection")
        actions.raise(next)
        try await Task.sleep(for: .milliseconds(45))
        target.close()
        try await Task.sleep(for: .milliseconds(260))
        try require(!target.isVisible && other.isKeyWindow, "Focus repair reopened a closed window")
        // Use the fixture's own frame as a display so the installed Taskbar won't fit it.
        guard let frame = actions.scanTestWindows().first(where: { $0.title == other.title })?.frame else {
            throw Failure("No display frame for zoom check")
        }
        let original = other.frame
        actions.setDisplays([ShelfDisplay(id: 1, bounds: frame, isPrimary: true)], layout: BarLayout(defaults: .standard))
        func waitForFit() async throws -> NSRect {
            let deadline = ContinuousClock.now + .seconds(1)
            while other.frame == original && ContinuousClock.now < deadline {
                try require(other.isKeyWindow, "Zoom fixture lost keyboard focus")
                _ = actions.scanTestWindows()
                try await Task.sleep(for: .milliseconds(30))
            }
            return other.frame
        }
        let fitted = try await waitForFit()
        try require(fitted.height < original.height, "Initial fit failed")
        try await Task.sleep(for: .milliseconds(320))
        other.setFrame(original, display: true)
        let corrected = try await waitForFit()
        try require(corrected == fitted, "A late zoom overwrite remained latched")

        var playerActions: [String] = []
        func clickPlayer() {
            actions.togglePlayer(.current, toggle: { _, click in
                playerActions.append(click.mayRetry ? "fresh" : "toggle")
            }, reopen: { _ in playerActions.append("reopen") })
        }
        try await withBacklog { clickPlayer() }
        try await Task.sleep(for: .milliseconds(150))
        try require(playerActions == ["toggle"], "Live player window was reopened")
        other.close()
        clickPlayer()
        try await Task.sleep(for: .milliseconds(150))
        try require(playerActions == ["toggle", "reopen"], "Stale player window swallowed a reopen: \(playerActions)")
        print("Windows: verified stale focus, preview timeout, restore, displaced focus, newer selection, zoom and player close.")
    }

    private func run() async throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: panelSuite) }
        if CommandLine.arguments.contains("--window-actions") {
            try await checkWindowActions()
            return
        }
        try checkLoginItem()
        try await checkTrayLogos()
        try checkMediaLayout()
        try checkFieldPaste()
        try await checkSpotifyCallback()
        try await checkPlayerClicks()
        try await checkQuickLookTeardown()
        try await checkPreviewClicks()
        try await checkExtensionPanel()
        try await checkCalendar()
        try await checkMeetingPanel()
        try await checkFullScreenBar()
        try await checkSetup()
        try checkLauncherTap()
        try await checkSlotFilter()
        try await checkNumberReveal()
        try checkPalette()
        let displayIDs = NSScreen.screens.compactMap(Self.displayID)
        try require(!displayIDs.isEmpty, "AppKit sees no displays.")
        for icon in LauncherIcon.allCases {
            try require(NSImage(systemSymbolName: icon.rawValue, accessibilityDescription: nil) != nil, "Missing icon \(icon)")
        }
        try await checkButtonEdges(layout: BarLayout())
        try await checkButtonEdges(layout: BarLayout(), margin: 0, rounded: false)
        try await checkButtonEdges(layout: BarLayout(position: .top), margin: 0, rounded: false)
        try await checkButtonEdges(layout: BarLayout(), margin: 1)
        try await checkButtonEdges(layout: BarLayout(), margin: 4)
        try await checkButtonEdges(layout: BarLayout(height: 38), margin: 6)
        try await checkButtonEdges(layout: BarLayout(position: .top), margin: 6)
        try await checkButtonEdges(layout: BarLayout(position: .top, height: 46), margin: 5)
        try await checkButtonEdges(layout: BarLayout(position: .top, height: 60))
        let shortcut = ShelfApp(url: URL(fileURLWithPath: "/tmp/Quick Access Fixture.app"))
        catalog.toggleQuickAccess(shortcut)
        controller.update()
        // Allow both hosting views to finish their first layout, including any
        // backing-scale change on a secondary display, before checking limits.
        try await Task.sleep(for: .milliseconds(150))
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
            let desktop = WindowSpaces.current().desktop(on: display)
            for panel in [bar, background] {
                if let desktop {
                    try require(panel.collectionBehavior.contains(.transient)
                                && !panel.collectionBehavior.contains(.canJoinAllSpaces)
                                && WindowSpaces.spaces(for: CGWindowID(panel.windowNumber)) == [desktop],
                                "Panel on display \(display) does not belong to just its desktop.")
                } else {
                    try require(panel.collectionBehavior.contains(.canJoinAllSpaces), "Missing shared fallback panel.")
                }
                try require(panel.minSize == panel.frame.size && panel.maxSize == panel.frame.size,
                            "Display \(display) panel \(panel.frame) has limits \(panel.minSize) to \(panel.maxSize).")
            }
            try await checkBarMenu(bar, shortcut: shortcut, hasOtherDisplays: displayIDs.count > 1)
            let original = bar.frame
            var resized = original
            resized.size.width -= 254
            bar.setFrame(resized, display: true)
            try await Task.sleep(for: .milliseconds(50))
            try require(bar.frame == original, "The controls left a gap after Show Desktop.")
            if display == CGMainDisplayID() {
                guard let host = bar.contentView else { throw Failure("No Taskbar controls.") }
                try checkDesktopEdge(host)
            }
            let solid = BarMaterial.read() == .solid
            try require(bar.isOpaque == solid && background.isOpaque == solid, "Wrong initial background mode.")

            for kind in [ShelfPopup.drawer, .calendar, .files, .sound] {
                controller.showPopup(kind, on: display)
                let popups = NSApp.windows.filter { $0.isVisible && $0.level == .popUpMenu }
                try require(popups.count == 1, "Expected one \(kind) popup on display \(display). Found \(popups.count).")
                guard let popup = popups.first else { throw Failure("Couldn’t open \(kind).") }
                try require(popup.screen.flatMap(Self.displayID) == display, "\(kind) opened on the wrong display.")
                try require(screen.visibleFrame.contains(popup.frame), "\(kind) is outside the visible frame.")
                try require(abs(popup.frame.minY - background.frame.maxY) < 0.5 && !popup.hasShadow,
                            "\(kind) must meet the visible shelf without casting a shadow over it.")
                let expectedEdge = kind == .drawer ? bar.frame.minX : bar.frame.maxX
                let actualEdge = kind == .drawer ? popup.frame.minX : popup.frame.maxX
                try require(abs(expectedEdge - actualEdge) <= 1, "\(kind) is aligned to the wrong edge.")
                controller.showPopup(kind, on: display)
            }
        }

        let desktop = BarOptions().desktop
        let savedPlacement = desktop.location
        defer { desktop.location = savedPlacement }
        for choice in [ControlPlacement.Location.all, .other, .hidden, .main] {
            desktop.location = choice
            try await Task.sleep(for: .milliseconds(150))
            for bar in bars {
                guard let host = bar.contentView else { throw Failure("Missing controls.") }
                let main = bar.screen.flatMap(Self.displayID) == CGMainDisplayID()
                if choice == .all || choice == (main ? .main : .other) {
                    try checkDesktopEdge(host)
                } else {
                    let corner = NSPoint(x: host.bounds.width - 1, y: 1)
                    try require(host.hitTest(corner)?.accessibilityIdentifier() != "ShowDesktop",
                                "Hidden desktop button still intercepts clicks.")
                }
            }
        }
        try await checkBarLayout(bars)
        let savedMaterial = UserDefaults.standard.object(forKey: BarMaterial.key)
        defer { UserDefaults.standard.set(savedMaterial, forKey: BarMaterial.key) }
        let legacy = UserDefaults(suiteName: panelSuite)!
        legacy.set(true, forKey: "taskbarGlass")
        try require(BarMaterial.read(from: legacy) == .glass, "Legacy Glass selection lost.")
        for material in [BarMaterial.glass, .transparent, .solid] {
            UserDefaults.standard.set(material.rawValue, forKey: BarMaterial.key)
            try await Task.sleep(for: .milliseconds(150))
            for bar in bars {
                guard let back = bar.parent else { throw Failure("Lost the backdrop after changing style.") }
                let solid = material == .solid
                try require(bar.isOpaque == solid && back.isOpaque == solid, "Material did not update both panels.")
                try require(back.hasShadow == (material != .transparent), "Stale shadow after changing material.")
                try require(back.ignoresMouseEvents && !bar.ignoresMouseEvents && bar.frame.height == 28 &&
                            back.frame.height == 32, "Material changed the pointer area.")
            }
        }
        for _ in 0..<40 where catalog.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!catalog.isLoading && !catalog.apps.isEmpty, "The drawer did not load any applications.")
        if let host = bars.first(where: { $0.screen.flatMap(Self.displayID) == CGMainDisplayID() })?.contentView {
            try await checkCrowdedTray(host)
        }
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
        let key = "showClock"
        let placement = ControlPlacement(key, store: defaults)
        try require(placement.location == .main, "Fresh controls should appear only on the main display.")
        defaults.set(false, forKey: key)
        try require(ControlPlacement(key, store: defaults).location == .hidden, "Lost legacy hidden preference.")
        for (choice, main, other) in [(ControlPlacement.Location.all, true, true), (.other, false, true),
                                      (.hidden, false, false), (.main, true, false)] {
            placement.location = choice
            let saved = ControlPlacement(key, store: defaults)
            try require(saved.location == choice && saved.shows(onMain: true) == main &&
                        saved.shows(onMain: false) == other, "Incorrect display placement for \(choice).")
            try require(ControlPlacement("showSound", store: defaults).location == .main, "Changed another control.")
        }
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
        try checkPresentation(defaults: defaults)
        try checkSpaces()
        try checkDesktopRestore()
        try await checkDrawerKeys(defaults: defaults)
        try await checkFileKeys()

        try require(!catalog.isLoading, "Previous app scan is still running.")
        controller.showSettings(on: displayIDs[0])
        try require(!catalog.isLoading, "Opening Appearance started a full app scan.")
        let settings = NSApp.windows.filter { $0.title == "Taskbar Settings" && $0.isVisible }
        try require(settings.count == 1, "Expected a single Settings window.")
        func settingsTabs(in view: NSView) -> NSSegmentedControl? {
            if let tabs = view as? NSSegmentedControl, tabs.segmentCount == 8 { return tabs }
            return view.subviews.lazy.compactMap { settingsTabs(in: $0) }.first
        }
        guard let window = settings.first, let content = window.contentView, let tabs = settingsTabs(in: content) else {
            throw Failure("Settings tabs missing")
        }
        // The hosting controller lays out AppKit controls on the next run loop.
        try await Task.sleep(for: .milliseconds(150))
        try require(window.isKeyWindow, "Settings did not take focus on first open")
        for id in displayIDs.reversed() {
            controller.showSettings(on: id)
            // AppKit reports the screen change and key-window transition separately.
            let deadline = ContinuousClock.now + .seconds(1)
            while (window.screen.flatMap(Self.displayID) != id || !window.isKeyWindow) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(window.screen.flatMap(Self.displayID) == id, "Settings did not follow the requesting display")
            try require(window.isKeyWindow, "Settings lost keyboard focus when switching displays")
        }
        try require(NSApp.windows.filter { $0.title == "Taskbar Settings" }.count == 1, "Duplicate Settings windows")
        window.setFrameOrigin(CGPoint(x: window.frame.minX + 10, y: window.frame.minY))
        let position = window.frame.origin
        window.close()
        controller.showSettings(on: displayIDs[0])
        try await Task.sleep(for: .milliseconds(200))
        try require(window.isKeyWindow && window.frame.origin == position, "Settings lost focus or position on reopen")
        if let bounds = window.screen?.visibleFrame, bounds.width >= window.frame.width {
            window.setFrameOrigin(CGPoint(x: bounds.maxX - 10, y: position.y))
            controller.showSettings(on: displayIDs[0])
            try require(window.frame.maxX <= bounds.maxX && window.frame.minX >= bounds.minX,
                        "Reopening Settings left it offscreen")
        }
        content.layoutSubtreeIfNeeded()
        let frame = tabs.convert(tabs.bounds, to: content)
        try require(!frame.isEmpty && content.bounds.contains(frame), "Settings tabs \(frame) clipped by \(content.bounds)")
        tabs.selectedSegment = 5
        try require(tabs.sendAction(tabs.action, to: tabs.target), "Calendar tab action failed")
        try await Task.sleep(for: .milliseconds(100))
        try require(tabs.selectedSegment == 5, "Calendar tab selection lost")
        catalog.isPresenting = true
        try require(settings.first?.isVisible == false, "Settings could expose the full app list when starting a presentation.")
        controller.toggleLauncher()
        try require(NSApp.windows.contains { $0.isVisible && $0.level == .popUpMenu }, "Missing presentation launcher.")
        catalog.isPresenting = false
        try require(!NSApp.windows.contains { $0.isVisible && $0.level == .popUpMenu }, "Launcher survived a mode change.")
        controller.showSettings()
        try require(settings.first?.isVisible == true, "Settings did not reopen.")
        let fakePrimary = CGMainDisplayID() &+ 123
        store.setDisplays([ShelfDisplay(id: fakePrimary, bounds: .zero, isPrimary: true)], layout: BarLayout())
        controller.showPopup(.drawer, on: CGMainDisplayID())
        try require(!NSApp.windows.contains { $0.isVisible && $0.level == .popUpMenu }, "Disconnected display opened the drawer.")

        let backgrounds = bars.compactMap(\.parent)
        controller.update()
        try require(store.primaryDisplayID == CGMainDisplayID(), "Main display did not recover.")
        try require(bars.allSatisfy { $0.isVisible && $0.parent?.isVisible == true },
                    "A display refresh detached the shelf controls.")
        controller.close()
        try require((bars + backgrounds).allSatisfy { !$0.isVisible }, "A shelf panel survived shutdown.")

        print("Desktop: verified \(bars.count) bars, display-local popups, settings, app modes and independent pins.")
        print("Desktop runner trusted for Accessibility: \(AXIsProcessTrusted())")
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func checkPresentation(defaults: UserDefaults) throws {
        defaults.set([], forKey: "pinnedApplicationIDs")
        defaults.set([], forKey: "quickAccessApplicationIDs")
        let apps = AppCatalog(defaults: defaults)
        let editor = ShelfApp(url: URL(fileURLWithPath: "/tmp/Editor.app"))
        let browser = ShelfApp(url: URL(fileURLWithPath: "/tmp/Browser.app"))
        let chat = ShelfApp(url: URL(fileURLWithPath: "/tmp/Chat.app"))
        let music = ShelfApp(url: URL(fileURLWithPath: "/tmp/Music.app"))
        apps.togglePin(chat)
        apps.toggleQuickAccess(chat)
        apps.togglePin(browser)
        apps.toggleQuickAccess(browser)
        apps.setMode(.icon, for: music)
        apps.setMode(.windows, for: editor)
        let pins = apps.pinnedApps.map(\.id)
        let quick = apps.quickAccessApps.map(\.id)
        try require(!apps.isPresenting && apps.visibility.showsWindows(for: nil), "Presentation changed normal defaults.")
        apps.isPresenting = true
        try require(apps.needsPresentationApps && apps.pinnedApps.isEmpty && apps.quickAccessApps.isEmpty &&
                    apps.unpinnedApps.isEmpty && !apps.visibility.showsWindows(for: nil), "Empty selection exposed apps.")
        apps.setPresented(true, for: editor)
        apps.setPresented(true, for: browser)
        try require(!apps.needsPresentationApps && apps.pinnedApps.map(\.id) == [browser.id] &&
                    apps.quickAccessApps.map(\.id) == [browser.id] && apps.unpinnedApps.map(\.id) == [editor.id],
                    "Presentation leaked an app or lost a selected launcher result.")
        let reopened = AppCatalog(defaults: defaults)
        try require(reopened.isPresenting && reopened.visibility.showsWindows(for: editor.id) &&
                    !reopened.visibility.showsWindows(for: chat.id) && !reopened.visibility.showsWindows(for: "new.app"),
                    "Presentation did not persist or exposed a new app.")
        apps.setMode(.excluded, for: browser)
        try require(!apps.visibility.includes(browser.id) && apps.pinnedApps.isEmpty && apps.quickAccessApps.isEmpty,
                    "Presentation overrode exclusion.")
        apps.setPresented(true, for: music)
        try require(apps.pinnedApps.map(\.id) == [music.id] && !apps.visibility.showsWindows(for: music.id),
                    "Presentation changed icon-only behavior.")
        apps.setMode(.windows, for: browser)
        apps.setPresented(false, for: browser)
        try require(!apps.visibility.includes(browser.id), "Removed app remained visible.")
        apps.isPresenting = false
        try require(apps.pinnedApps.map(\.id) == pins && apps.quickAccessApps.map(\.id) == quick &&
                    apps.unpinnedApps.map(\.id) == [editor.id] && apps.visibility.showsWindows(for: chat.id),
                    "Normal layout was not restored.")
        try require(!AppCatalog(defaults: defaults).isPresenting, "Presentation restarted after being disabled.")
        print("Presentation: verified opt-in, persistence, app rules, pins, search and restoration.")
    }

    private func checkCrowdedTray(_ host: NSView) async throws {
        let count = Int(host.bounds.width / 30) + 10
        let samples = (0..<count).map { ShelfApp(url: URL(fileURLWithPath: "/tmp/TrayQA-\($0).app")) }
        func scrolls(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap { scrolls($0) }
        }
        let extra = max(0, Int(host.bounds.width / 2 / 33) - catalog.pinnedApps.count)
        for sample in samples.prefix(extra) { catalog.togglePin(sample) }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        if host.bounds.width >= 800 {
            try require(!scrolls(host).contains { ($0.documentView?.bounds.width ?? 0) > $0.bounds.width + 1 },
                        "Pins taking half the bar should fit without scrolling.")
        }
        for sample in samples.dropFirst(extra) { catalog.togglePin(sample) }
        try require(catalog.pinnedApps.count >= count, "Overflow fixture failed to fill the tray.")
        var overflow: NSScrollView?
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            overflow = scrolls(host).first { ($0.documentView?.bounds.width ?? 0) > host.bounds.width }
            if overflow != nil { break }
        }
        guard let overflow, let document = overflow.documentView else {
            let widths = scrolls(host).compactMap { $0.documentView?.bounds.width }
            throw Failure("No scrollable overflow tray. Host width \(host.bounds.width), scroll widths \(widths).")
        }
        try checkDesktopEdge(host)
        try require(overflow.bounds.width > 30 && overflow.bounds.width <= host.bounds.width - TaskStripLayout.minimumWidth,
                    "Overflow tray consumed the window strip.")
        document.scrollToVisible(CGRect(x: document.bounds.maxX - 1, y: 0, width: 1, height: 1))
        try await Task.sleep(for: .milliseconds(100))
        try require(document.visibleRect.maxX >= document.bounds.maxX - 1, "Last tray control unreachable.")
        for sample in samples { catalog.togglePin(sample) }
        try await Task.sleep(for: .milliseconds(150))
        try checkDesktopEdge(host)
        print("Tray: verified a half-width tray, overflow, last control and desktop edge with \(count) additional pins.")
    }

    private func checkBarMenu(_ bar: NSWindow, shortcut: ShelfApp, hasOtherDisplays: Bool) async throws {
        let launcher = BarOptions().launcher
        let saved = launcher.location
        defer { launcher.location = saved }
        let point = NSPoint(x: bar.frame.width / 2, y: bar.frame.height / 2)
        func menuTitles() async throws -> [String] {
            try await Task.sleep(for: .milliseconds(100))
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bar.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                let menu = bar.contentView?.hitTest(point)?.menu(for: event)
            else { throw Failure("No taskbar context menu.") }
            menu.update()
            return menu.items.map(\.title)
        }
        for placement in ControlPlacement.Location.allCases {
            launcher.location = placement
            let titles = try await menuTitles()
            try require(titles.contains("Restart Taskbar"), "Missing Restart Taskbar for \(placement).")
            try require(titles.contains(shortcut.name), "Missing Quick Access with launcher on \(placement).")
            let expected = placement == .main || placement == .all || (placement == .other && hasOtherDisplays)
            try require(titles.contains("Applications…") == expected, "Wrong Applications menu for \(placement).")
        }
        catalog.setMode(.excluded, for: shortcut)
        let excluded = try await menuTitles()
        try require(!excluded.contains(shortcut.name), "Excluded app leaked into Quick Access.")
        catalog.setMode(.windows, for: shortcut)
        catalog.isPresenting = true
        let hidden = try await menuTitles()
        try require(hidden.contains("Restart Taskbar"), "Missing restart in Presentation Mode.")
        try require(!hidden.contains(shortcut.name), "Unselected app leaked into Presentation Mode.")
        catalog.setPresented(true, for: shortcut)
        let visible = try await menuTitles()
        try require(visible.contains(shortcut.name), "Presentation app missing from Quick Access.")
        catalog.isPresenting = false
        catalog.setPresented(false, for: shortcut)
    }

    private func checkBarLayout(_ bars: [NSWindow]) async throws {
        let defaults = UserDefaults.standard
        let keys = [BarLayout.positionKey, BarLayout.heightKey, LauncherIcon.key]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        for layout in [BarLayout(position: .top, height: 46), BarLayout(height: 60), BarLayout()] {
            defaults.set(layout.position.rawValue, forKey: BarLayout.positionKey)
            defaults.set(Int(layout.height), forKey: BarLayout.heightKey)
            defaults.set(LauncherIcon.apps.rawValue, forKey: LauncherIcon.key)
            try await Task.sleep(for: .milliseconds(250))
            try require(BarLayout(defaults: defaults) == layout, "Layout did not persist")
            for bar in bars {
                guard let screen = bar.screen, let id = Self.displayID(screen), let back = bar.parent else {
                    throw Failure("Bar lost its screen")
                }
                let expected = layout.frame(in: screen.visibleFrame)
                try require(back.frame == expected && bar.frame == layout.controls(in: expected),
                            "Layout mismatch \(layout) \(bar.frame) \(back.frame)")
                if id == CGMainDisplayID(), let host = bar.contentView { try checkDesktopEdge(host) }
                for kind in [ShelfPopup.drawer, .calendar, .files, .sound] {
                    controller.showPopup(kind, on: id)
                    guard let popup = NSApp.windows.first(where: { $0.isVisible && $0.level == .popUpMenu }) else {
                        throw Failure("Missing popup")
                    }
                    let gap = layout.position == .top ? expected.minY - popup.frame.maxY : popup.frame.minY - expected.maxY
                    try require(abs(gap) <= 0.5, "Incorrect popup attachment for \(kind)")
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        guard let event = NSEvent.mouseEvent(with: type,
                            location: NSPoint(x: bar.frame.width / 2, y: bar.frame.height / 2),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: bar.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                        else { throw Failure("No blank bar click") }
                        bar.sendEvent(event)
                    }
                    if kind == .files {
                        try require(popup.isVisible, "Blank bar click closed Files")
                        controller.showPopup(.files, on: id)
                    }
                    try require(!popup.isVisible, "Failed to dismiss \(kind)")
                }
                if id == CGMainDisplayID(), layout.height == BarLayout().height {
                    func clickControl(_ x: CGFloat) async throws {
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            guard let event = NSEvent.mouseEvent(with: type,
                                location: NSPoint(x: x, y: bar.frame.height / 2),
                                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: bar.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                            else { throw Failure("No control click") }
                            bar.sendEvent(event)
                        }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    controller.showPopup(.drawer, on: id)
                    try await clickControl(bar.frame.width - 42)
                    try require(NSApp.windows.contains { $0.isVisible && $0.level == .popUpMenu &&
                        $0.frame.width == ShelfPopup.calendar.size.width }, "Switching from launcher to clock failed")
                    try await clickControl(bar.frame.width - 42)
                    try require(!NSApp.windows.contains { $0.isVisible && $0.level == .popUpMenu },
                                "Second clock click reopened the calendar")
                }
            }
        }
        print("Verified top and bottom placement, resizing, popup attachment and Show Desktop.")
    }

    private func checkButtonEdges(layout: BarLayout, margin: Int = ShelfMetrics.defaultMargin, rounded: Bool = true) async throws {
        let suite = "io.taskbar.edge-check.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        defaults.set(layout.position.rawValue, forKey: BarLayout.positionKey)
        defaults.set(margin, forKey: ShelfMetrics.marginKey)
        defaults.set(rounded, forKey: ShelfMetrics.roundedKey)
        if layout.position == .top {
            defaults.set(BarMaterial.transparent.rawValue, forKey: BarMaterial.key)
            defaults.set(0.0, forKey: BarMaterial.opacityKey)
        }
        let id = "local.counter.js"
        try ExtensionResources.read("starter.js").write(to: folder.appending(path: "counter.js"), atomically: true, encoding: .utf8)
        defaults.set(["launcher", "pins", "sound", "clock", id, "files", "windows"], forKey: "barOrder")
        defaults.set(true, forKey: "extension.enabled." + id)
        defaults.set(true, forKey: "extension.displays." + id)
        defaults.set([], forKey: "pinnedApplicationIDs")
        let apps = AppCatalog(defaults: defaults)
        let pin = ShelfApp(url: folder.appending(path: "Fixture.app"))
        apps.togglePin(pin)
        let extensions = ExtensionStore(directory: folder, defaults: defaults)
        extensions.start()
        defer { extensions.stop() }
        var clicks = 0
        func checkCount() async throws {
            let expected = "Count \(clicks)"
            for _ in 0..<100 {
                if extensions.plugins[id]?.item?.text == expected { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw Failure("Expected extension to show \(expected).")
        }
        try await checkCount()
        for key in ["showLauncher", "showPins", "showSound", "showClock", "showFiles"] {
            ControlPlacement(key, store: defaults).location = .all
        }
        for screen in NSScreen.screens {
            guard let display = Self.displayID(screen) else { throw Failure("Missing screen ID.") }
            let fixtures = WindowStore()
            fixtures.setTestWindows([1, 2].map { id in
                ShelfWindow(id: id, pid: getpid(), appName: "Fixture", title: "Test", frame: nil,
                            displayID: display, isMinimized: id == 2, isFocused: id == 1, isFullScreen: id == 1)
            }, applicationIDs: [getpid(): "unpin.fixture"])
            apps.setTestBadges(["unpin.fixture", pin.id, "unrelated"], for: fixtures)
            try require(apps.dockBadges == [pin.id, "unpin.fixture"], "Wrong tray and unpinned window badges.")
            var hits: [UInt64] = []
            var popups: [ShelfPopup] = []
            var pins: [String] = []
            let shelf = ShelfView(agenda: CalendarAgenda(defaults: defaults), files: controller.files, store: fixtures, catalog: apps, extensions: extensions,
                                  shortcuts: controller.shortcuts, displayID: display, openSettings: {},
                                  show: { popups.append($0) }, dismissPopup: {}, hoverWindow: { _, _ in },
                                  toggleWindow: { window, _ in hits.append(window.id) }, toggleDesktop: {},
                                  launchShortcut: { pins.append($0.id) })
            let frame = layout.controls(in: layout.frame(in: screen.visibleFrame))
            let scale = frame.height / 28
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            defer {
                panel.orderOut(nil)
                panel.contentView = nil
            }
            let host = NSHostingView(rootView: shelf.modifier(ShelfSurface()).defaultAppStorage(defaults))
            host.sizingOptions = []
            panel.contentView = host
            panel.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(150))
            // The highlight can extend beyond the interactive panel. Verify the
            // passive layer receives the focused button at the physical pixel inset.
            let inset = CGFloat(margin) / screen.backingScaleFactor
            let inner = CGFloat(margin + 2) / screen.backingScaleFactor
            if inner < BarLayout.border {
                let edgeY = layout.position == .bottom ? 0 : frame.height
                try require(shelf.edge.pieces.contains { piece in
                    (rounded ? piece.radius > 0 : piece.radius == 0) &&
                    piece.frame.contains(CGPoint(x: 335 * scale, y: layout.height / 2)) &&
                    piece.frame.minY == (layout.position == .bottom ? inner : inset) &&
                    piece.frame.maxY == layout.height - (layout.position == .bottom ? inset : inner) &&
                    piece.clip.minY == edgeY && piece.clip.height == BarLayout.border
                }, "Missing or uneven selected button on the resize strip.")
            }
            let pixel = 0.5 / screen.backingScaleFactor
            for y in [frame.height / 2, layout.position == .top ? frame.height - pixel : pixel] {
                hits.removeAll()
                popups.removeAll()
                pins.removeAll()
                let stride = TaskStripLayout.maximumWidth + TaskStripLayout.spacing
                // Centers of launcher, pin, sound, clock, counter, files and two window buttons.
                for x in [CGFloat(26), 62, 96, 144, 205, 244, 335, 335 + stride] {
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x * scale, y: y),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                            clickCount: 1, pressure: 1) else { throw Failure("Missing mouse event.") }
                        panel.sendEvent(event)
                    }
                }
                try await Task.sleep(for: .milliseconds(50))
                try require(popups == [.drawer, .sound, .calendar, .files], "Popup clicks at y=\(y) reached \(popups).")
                try require(pins == [pin.id], "Pin missed at y=\(y).")
                clicks += 1
                try await checkCount()
                try require(hits == [1, 2], "Window clicks at y=\(y) on display \(display) reached \(hits).")
            }
            apps.setTestBadges([], for: fixtures)
            try require(apps.dockBadges.isEmpty, "A cleared badge stayed visible.")
            apps.setTestBadges(["unpin.fixture", pin.id], for: fixtures)
            apps.isPresenting = true
            apps.setTestBadges(["unpin.fixture", pin.id], for: fixtures)
            try require(apps.dockBadges.isEmpty, "A late Dock read leaked badges into Presentation Mode.")
            apps.isPresenting = false
        }
        print("Launcher, pin, sound, clock, extension, files and windows: verified center and last pixel on \(NSScreen.screens.count) displays.")
    }

    private func checkDesktopEdge(_ host: NSView) throws {
        func button(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.accessibilityIdentifier() == "ShowDesktop" {
                return button
            }
            return view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        guard let control = button(in: host) else { throw Failure("No native Show Desktop control.") }
        let frame = control.convert(control.bounds, to: nil)
        try require(frame.maxX == host.bounds.width && frame.minY == 0 && frame.height == host.bounds.height,
                    "Desktop button missed the bottom-right corner: \(frame).")
        try require(!control.mouseDownCanMoveWindow && control.acceptsFirstMouse(for: nil),
                    "The desktop button can drag the panel or lose the first click.")
        let corner = NSPoint(x: host.bounds.width - 1, y: 1)
        try require(host.hitTest(corner) === control && control.target === control && control.action != nil,
                    "The lower-right corner does not reach the desktop button action.")
    }

    private func checkFullScreenBar() async throws {
        let suite = "io.taskbar.fullscreen-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var layout = BarLayout(defaults: defaults)
        try require(layout.fullScreen == .autoHide && layout.revealDelay == 200 && layout.animateFullScreen, "Full-screen defaults")
        defaults.set(FullScreenMode.hidden.rawValue, forKey: FullScreenMode.key)
        defaults.set(0, forKey: FullScreenMode.delayKey)
        defaults.set(false, forKey: FullScreenMode.animationKey)
        let hidden = BarLayout(defaults: defaults)
        try require(!hidden.animateFullScreen, "Explicit fade opt-out lost")
        try require(hidden.fullScreen == .hidden && hidden.revealDelay == 0, "Hidden mode or zero delay lost")
        let bounds = NSScreen.screens[0].frame
        let edge = CGPoint(x: bounds.midX, y: bounds.minY + 1)
        let outside = CGPoint(x: bounds.midX, y: bounds.midY)
        let frame = layout.overlayFrame(in: bounds, topInset: 30)
        try require(frame.minY == bounds.minY && layout.atRevealEdge(edge, in: bounds)
                    && !layout.atRevealEdge(CGPoint(x: bounds.maxX + 1, y: edge.y), in: bounds), "Wrong display edge")
        let panel = ShelfPanel(contentRect: frame, layout: layout, shared: false, overlay: true)
        defer { panel.hideBar() }
        var point = edge
        panel.pointer = { point }
        panel.configureReveal(in: bounds)
        try await Task.sleep(for: .milliseconds(80))
        try require(!panel.isVisible, "Revealed before the delay")
        point = outside
        panel.checkEdge()
        try await Task.sleep(for: .milliseconds(330))
        try require(!panel.isVisible, "Leaving the edge did not cancel reveal")
        point = edge
        panel.checkEdge()
        try await Task.sleep(for: .milliseconds(390))
        try require(panel.isVisible && panel.childWindows?.first?.isVisible == true, "Missing full-screen controls")
        point = outside
        panel.holdOpen = { true }
        try await Task.sleep(for: .milliseconds(400))
        try require(panel.isVisible, "Popup lost the bar")
        panel.holdOpen = nil
        try await Task.sleep(for: .milliseconds(400))
        try require(!panel.isVisible, "Bar did not hide")
        defaults.set(true, forKey: FullScreenMode.animationKey)
        var top = BarLayout(position: .top)
        top.animateFullScreen = BarLayout(defaults: defaults).animateFullScreen
        try require(top.animateFullScreen, "Animation preference lost")
        top.revealDelay = 0
        let topFrame = top.overlayFrame(in: bounds, topInset: 30)
        panel.layout(in: topFrame, using: top)
        point = CGPoint(x: bounds.midX, y: bounds.maxY)
        panel.configureReveal(in: bounds)
        try require(panel.isVisible && topFrame.maxY == bounds.maxY - 30, "Top edge reveal")
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        try require(panel.alphaValue == (reduced ? 1 : 0), "Unexpected initial opacity")
        try await Task.sleep(for: .milliseconds(210))
        try require(panel.alphaValue == 1 && panel.childWindows?.first?.alphaValue == 1, "Incomplete fade in")
        point = outside
        try await Task.sleep(for: .milliseconds(400))
        try require(!panel.isVisible, "Animated bar stayed visible")
        point = CGPoint(x: bounds.midX, y: bounds.maxY)
        panel.checkEdge()
        panel.hideBar()
        try await Task.sleep(for: .milliseconds(190))
        try require(!panel.isVisible && panel.alphaValue == 1, "Fade survived panel removal")
        layout.animateFullScreen = true
        layout.fullScreen = .visible
        panel.layout(in: frame, using: layout)
        point = outside
        panel.configureReveal(in: bounds)
        try await Task.sleep(for: .milliseconds(400))
        try require(panel.isVisible, "Always visible mode hid")
        print("Full screen: verified defaults, delay, edge cancellation, repeat reveal, popup retention and visibility.")
    }

    private func checkSpaces() throws {
        struct Key: WindowIdentifier {
            var number: CGWindowID? = nil
            let pid: pid_t = 101
            let name: String
        }
        let first = WindowSpaces(active: [1, 3], known: [1, 2, 3], byDisplay: [10: 1, 11: 3])
        let second = WindowSpaces(active: [2, 3], known: [1, 2, 3], byDisplay: [10: 2, 11: 3])
        try require(first.desktop(on: 10) == 1 && second.desktop(on: 10) == 2 && second.desktop(on: 11) == 3,
                    "Panel did not follow its own display")
        var moved = second
        moved.knownByDisplay = [10: [2], 11: [1, 3]]
        try require(!moved.keepsPanel(space: 1, on: 10) && moved.keepsPanel(space: 1, on: 11),
                    "A moved desktop left its old display panel behind")
        moved.fullScreen = [2]
        try require(moved.owner(of: [2], includeFullScreen: true) == 2
                    && moved.owner(of: [1], includeFullScreen: true) == nil
                    && moved.owner(of: [2, 3], display: 11, includeFullScreen: true) == 3,
                    "Full-screen window leaked across Spaces")
        try require(moved.owner(of: [2]) == nil && moved.owner(of: [3]) == 3 && !moved.keepsPanel(space: 2, on: 10),
                    "Full-screen Space contributed invisible shortcuts or a floating bar")
        let linked = WindowSpaces(active: [1], known: [1, 2])
        try require(linked.desktop(on: 10) == 1 && linked.desktop(on: 11) == 1, "Linked displays lost a panel")
        try require(WindowSpaces.fallback.desktop(on: 10) == nil && WindowSpaces.unavailable.desktop(on: 10) == nil,
                    "Unavailable mapping pinned a panel to one desktop")
        try require(first.owner(of: [2]) == nil && second.owner(of: [2]) == 2, "Inactive desktop leaked")
        try require(second.owner(of: [2, 3], display: 11) == 3, "All-desktops window routed to wrong display")
        try require(first.owner(of: []) == nil && WindowSpaces.fallback.owner(of: []) == 0, "Invalid Space fallback")
        let displays = [ShelfDisplay(id: 10, bounds: CGRect(x: 0, y: 0, width: 900, height: 600), isPrimary: true),
                        ShelfDisplay(id: 11, bounds: CGRect(x: 900, y: 0, width: 900, height: 600), isPrimary: false)]
        var inventory = SpaceInventory<Key>()
        func scan(_ spaces: WindowSpaces, _ time: Double) -> [ShelfWindow] {
            let windows = [("A", 1), ("B", 1), ("C", 2), ("D", 3)].compactMap { name, id -> WindowSnapshot<Key>? in
                guard let space = spaces.owner(of: [UInt64(id)]) else { return nil }
                return WindowSnapshot(identity: Key(name: name), title: name, frame: displays[id == 3 ? 1 : 0].bounds,
                                      isMinimized: name == "B", isFocused: false, space: space)
            }
            inventory.reconcile(windows, spaces: spaces, unreachable: [], at: time, running: [101])
            return inventory.windows(names: [101: "QA"], displays: displays).filter(\.isConfirmed)
        }
        try require(scan(first, 0).isEmpty, "Startup skipped transient window filtering")
        let before = scan(first, 2)
        try require(before.map(\.title) == ["A", "B", "D"], "Missing minimized or secondary window")
        inventory.move(before[1].id, relativeTo: before[0].id, after: false)
        var shared = inventory
        let full = WindowSpaces(active: [4, 3], known: [1, 2, 3, 4], byDisplay: [10: 4, 11: 3],
                                fullScreen: [4], knownByDisplay: [10: [1, 2, 4], 11: [3]])
            .linkingFullScreen(from: first)
        try require(full.buttonSpaces == [1, 3, 4] && full.owner(of: [1]) == nil,
                    "Full screen should share buttons but not Show Desktop")
        let suite = "io.taskbar.origin-check." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var transition = full
        transition.fullScreenWindows = [22: 4]
        transition.uuids = [1: "desktop", 2: "other", 4: "fullscreen"]
        try require(transition.linkedSpace(for: 22, memberships: [], previous: 1) == 4
                    && transition.linkedSpace(for: 22, memberships: [], previous: 2) == nil
                    && transition.linkedSpace(for: 23, memberships: [], previous: 1) == nil,
                    "Transition lost a button or retained an unrelated window")
        preferences.set(transition.savedOrigins, forKey: WindowSpaces.originsKey)
        let relaunched = WindowSpaces(active: full.active, known: full.known, byDisplay: full.byDisplay,
                                     fullScreen: [4], knownByDisplay: full.knownByDisplay, uuids: transition.uuids)
        try require(relaunched.linkingFullScreen(from: .unavailable, defaults: preferences).barID(4) == 1,
                    "Taskbar forgot the source desktop after restarting")
        var recycled = relaunched
        recycled.uuids[4] = "different"
        try require(recycled.linkingFullScreen(from: .unavailable, defaults: preferences).barID(4) == 4,
                    "A recycled Space ID inherited an unrelated taskbar")
        let fromOther = WindowSpaces(active: second.active, known: full.known, byDisplay: second.byDisplay,
                                     fullScreen: [4], knownByDisplay: full.knownByDisplay, uuids: transition.uuids)
            .linkingFullScreen(from: transition)
        try require(recycled.linkingFullScreen(from: fromOther).barID(4) == 2,
                    "Recycled live full-screen ID reused its previous desktop")
        var newSource = relaunched
        newSource.uuids[1] = "different-desktop"
        try require(newSource.linkingFullScreen(from: fromOther).barID(4) == 4,
                    "Recycled desktop inherited a full-screen window")
        let unlinked = WindowSpaces(active: full.active, known: full.known, byDisplay: full.byDisplay,
                                    fullScreen: [4], knownByDisplay: full.knownByDisplay)
        var interrupted = inventory
        interrupted.suspend()
        try require(interrupted.resolve(unlinked, after: .unavailable).barID(4) == 1,
                    "A failed Space read lost the origin")
        shared.activate(full, validated: [:])
        let combined = before.map { window in
            WindowSnapshot(identity: Key(name: window.title), title: window.title, frame: window.frame,
                           isMinimized: window.isMinimized, isFocused: window.title == "A",
                           space: window.title == "A" ? 4 : window.title == "B" ? 1 : 3,
                           isFullScreen: window.title == "A")
        }
        shared.reconcile(combined, spaces: full, unreachable: [], at: 3, running: [101])
        let inFull = shared.windows(names: [:], displays: displays)
        try require(inFull.map(\.id) == [before[1].id, before[0].id, before[2].id] && inFull[1].isFullScreen,
                    "Entering full screen changed identity, order or display")
        var exiting = shared
        exiting.activate(first, validated: [:])
        let retained = exiting.linkedWindows(in: first, excluding: [])
        try require(retained.count == 2 && retained.contains { $0.identity.name == "B" && $0.minimized },
                    "Early notification dropped the outgoing desktop or its minimized state")
        try require(exiting.linkedWindows(in: first, excluding: [101]).isEmpty,
                    "Linked windows bypassed the AX timeout")
        func leaving(on desktop: WindowSpaces.ID) -> WindowSpaces {
            WindowSpaces(active: [desktop, 3], known: full.known, byDisplay: [10: desktop, 11: 3],
                         fullScreen: [4], knownByDisplay: full.knownByDisplay).linkingFullScreen(from: full)
        }
        let source = leaving(on: 1)
        let unrelated = leaving(on: 2)
        try require(full.owner(of: [1], includeFullScreen: true) == 1
                    && source.owner(of: [4], includeFullScreen: true) == 4
                    && source.owner(of: [4]) == nil && unrelated.owner(of: [4], includeFullScreen: true) == nil,
                    "Window scan mixed up a linked window, Show Desktop or another desktop")
        try require(source.buttonSpaces == full.buttonSpaces && unrelated.buttonSpaces == [2, 3]
                    && full.linkingFullScreen(from: unrelated).barID(4) == 1, "Full-screen window changed desktop")
        shared.reconcile(combined, spaces: source, unreachable: [], at: 4, running: [101])
        try require(shared.windows(names: [:], displays: displays).map(\.id) == inFull.map(\.id),
                    "Returning to the original desktop reordered buttons")
        try require(first.linkingFullScreen(from: source).origins.isEmpty, "Closed full-screen Space survived")
        inventory.activate(second, validated: [:])
        try require(inventory.windows(names: [:], displays: displays).map(\.title) == ["D"],
                    "Switch kept stale windows or blanked the unaffected display")
        try require(scan(second, 4).map(\.title) == ["C", "D"], "First visit waited for a confirmation scan")
        let away = scan(second, 10)
        let savedButtons = inventory.savedWindows(on: 1, names: [101: "QA"], displays: displays)
        try require(savedButtons.map(\.id) == [before[1].id, before[0].id] && savedButtons[0].isMinimized,
                    "Inactive panel lost its window order or minimized state")
        try require(inventory.contains(Key(name: "A")), "Lost fitted window on inactive desktop")
        try require(inventory.identity(for: before[0].id) == nil, "Rendering an inactive bar activated its windows")
        var removed = inventory
        removed.reconcile([], spaces: WindowSpaces(active: [2, 3], known: [2, 3]),
                          unreachable: [], at: 11, running: [101])
        try require(removed.savedWindows(on: 1, names: [:], displays: displays).isEmpty,
                    "Removed desktop kept its buttons")
        try require(away.map(\.title) == ["C", "D"] && away.last?.id == before.last?.id, "Other display changed")
        try require(inventory.pendingPreviewIDs.contains(before[1].id), "Inactive thumbnail lost")
        var scanFirst = inventory
        scanFirst.reconcile([], spaces: first, unreachable: [101], at: 11, running: [101])
        try require(scanFirst.windows(names: [:], displays: displays).map(\.title) == ["D"],
                    "An AX timeout revived unverified windows from an inactive desktop")
        let cached = inventory.validatedCache(for: first) { _, space in space == 1 }
        inventory.activate(first, validated: cached)
        let immediate = inventory.windows(names: [:], displays: displays)
        try require(immediate.map(\.id) == [before[1].id, before[0].id, before[2].id],
                    "Cached buttons did not return before AX scan")
        var rapid = inventory
        let next = rapid.validatedCache(for: second) { _, _ in true }
        rapid.activate(second, validated: next)
        let live = rapid.validatedCache(for: first) { key, _ in key.name != "B" }
        rapid.activate(first, validated: live)
        try require(rapid.windows(names: [:], displays: displays).map(\.title) == ["A", "D"]
                    && rapid.identity(for: before[1].id) == nil, "Closed window came back during rapid switch")
        rapid.suspend()
        try require(rapid.windows(names: [:], displays: displays).isEmpty, "Published a stale desktop")
        let returned = scan(first, 60)
        try require(returned.map(\.id) == [before[1].id, before[0].id, before[2].id], "Space lost drag order")
        let slots = WindowSlots(windows: returned, displays: displays)
        try require(slots.target(1) == before[1].id && slots.number(for: away[0].id) == nil, "Inactive slot leaked")
        var saved: [UInt64: DesktopRestore<Int>] = [:]
        saved[1, default: DesktopRestore()].record(10, appID: nil)
        let normal = AppVisibility()
        try require(!second.hasTargets(saved, in: normal), "Off-Space undo selected")
        saved[2, default: DesktopRestore()].record(20, appID: nil)
        saved[3, default: DesktopRestore()].record(30, appID: nil)
        var restored: [Int] = []
        second.restore(&saved, in: normal) { window, _, _ in restored.append(window); return false }
        try require(restored.sorted() == [20, 30] && first.hasTargets(saved, in: normal), "Cross-Space restore")
        first.restore(&saved, in: normal) { window, _, _ in restored.append(window); return false }
        try require(restored.last == 10, "Returning to the original Space lost undo")
        print("Spaces: verified display-local order, minimized windows, slots and independent restore.")
    }

    private func checkDesktopRestore() throws {
        let first = NativeWindow(pid: 40, number: 7)
        let second = NativeWindow(pid: 41, number: 8)
        let unrelated = NativeWindow(pid: 42, number: 8)
        var fast = DesktopReadiness(expected: [first, second], waitsForDock: false)
        try require(!fast.ready([first, unrelated]), "Unhide accepted a partial batch.")
        try require(fast.ready([second, unrelated, first]), "Unhide waited past the first complete frame.")

        var readiness = DesktopReadiness(expected: [first, second], waitsForDock: true)
        try require(!readiness.ready([first, unrelated]), "Wrong owner satisfied restore.")
        try require(!readiness.ready([first, second]), "Accepted the first complete frame.")
        try require(!readiness.ready([first]), "Missing window did not reset readiness.")
        try require(!readiness.ready([first, second]), "Reappearing window skipped stabilization.")
        try require(!readiness.ready([second, first]), "Accepted a changing stack.")
        try require(readiness.ready([second, unrelated, first]), "Unrelated window blocked a stable restore.")

        let frame = CGRect(x: 0, y: 30, width: 900, height: 640)
        let stack = [frame, frame]
        try require(WindowStore.canShowDesktop(frame, open: stack, visible: stack), "Skipped visible stacked windows.")
        try require(!WindowStore.canShowDesktop(frame, open: stack, visible: [frame]), "Ambiguous Space membership.")
        try require(!WindowStore.canShowDesktop(frame, open: [frame, frame.offsetBy(dx: 4, dy: 0)],
            visible: [frame.offsetBy(dx: 2, dy: 0)]), "One visible window matched two targets.")
        let normal = AppVisibility(modes: ["slides": .icon, "chat": .excluded])
        var partial = DesktopRestore<Int>()
        partial.record(1, appID: "editor", action: .hideApplication, focused: true, rank: 0)
        partial.record(2, appID: "browser", rank: 1)
        partial.confirm(in: normal) { window, _ in window == 2 }
        try require(partial.restoredFocus == nil && partial.restoredRanks == [2: 1] && partial.hasTargets(in: normal),
                    "A partial restore confirmed an unseen window.")
        partial.confirm(in: normal) { window, _ in window == 1 }
        try require(partial.restoredFocus == 1 && !partial.hasTargets(in: normal), "Confirmed focus remained pending.")

        var interrupted = DesktopRestore<Int>()
        interrupted.record(1, appID: "editor", action: .hideApplication, focused: true, rank: 0)
        interrupted.record(2, appID: "browser")
        interrupted.submitted(1)
        interrupted.forgetStack()
        try require(interrupted.restoredFocus == nil && interrupted.restoredRanks.isEmpty, "Interrupted restore stole focus.")
        try require(!interrupted.cancelIfChanged(open: [1]), "Interrupted restore lost deferred targets.")
        var outstanding: [Int] = []
        interrupted.restore(in: normal) { window, _ in outstanding.append(window); return false }
        try require(outstanding == [2], "Interrupted restore repeated a confirmed request or skipped a pending one.")

        let displays = WindowSpaces(active: [1, 2], known: [1, 2])
        for focusedSpace: UInt64 in [1, 2] {
            var stacks: [UInt64: DesktopRestore<Int>] = [:]
            let secondary = 3 - focusedSpace
            stacks[focusedSpace, default: DesktopRestore()].record(1, appID: "editor", focused: true, rank: 0)
            stacks[secondary, default: DesktopRestore()].record(2, appID: "browser", rank: 1)
            stacks[focusedSpace]?.record(3, appID: "terminal", rank: 2)
            stacks[secondary]?.record(4, appID: "editor", rank: 3)
            stacks[secondary]?.record(5, appID: "files", rank: 4)
            var order: [Int] = []
            displays.restore(&stacks, in: normal) { window, _, _ in
                order.append(window)
                return false
            }
            try require(order == [5, 4, 2, 3, 1], "Lost stacking order or restored the focused display first.")
            try require(stacks[secondary]?.restoredRanks == [2: 1, 4: 3, 5: 4], "Lost secondary display ranks.")
        }

        var mixed = DesktopRestore<Int>()
        mixed.beginShowDesktop(open: [1, 2], minimized: [3]) { _ in "editor" }
        mixed.record(1, appID: "editor", action: .hideApplication, focused: true)
        mixed.record(2, appID: "chat")
        var actions: [Int: DesktopAction] = [:]
        mixed.restore(in: normal) { id, action in
            actions[id] = action
            return id == 1
        }
        try require(actions == [1: .hideApplication, 2: .minimizeWindow], "Restore used the wrong action.")
        try require(mixed.restoredFocus == nil, "Focused a window before its restore succeeded.")
        actions.removeAll()
        mixed.restore(in: normal) { id, action in actions[id] = action; return false }
        try require(actions == [1: .hideApplication], "Retry lost the hidden application.")

        try require(mixed.restoredFocus == 1, "Restore lost focus during a retry.")
        mixed.finishRestore(in: normal)
        try require(mixed.restoredFocus == nil, "A later batch could reuse stale focus.")

        var focus = DesktopRestore<Int>()
        focus.record(10, appID: "editor", focused: true)
        focus.record(11, appID: "editor")
        focus.restore(in: normal) { _, _ in false }
        try require(focus.restoredFocus == 10, "The last restored window stole focus.")
        focus.beginShowDesktop(open: [10, 11], minimized: []) { _ in "editor" }
        focus.record(11, appID: "editor", focused: true)
        focus.record(10, appID: "slides")
        var slidesOnly = normal
        slidesOnly.isPresenting = true
        slidesOnly.presentationIDs = ["slides"]
        focus.restore(in: slidesOnly) { _, _ in false }
        try require(focus.restoredFocus == nil, "Presentation Mode focused a deferred app.")

        var hidden = DesktopRestore<Int>()
        hidden.beginShowDesktop(open: [], minimized: [], hidden: [4]) { _ in "slides" }
        try require(!hidden.hasTargets(in: normal), "Ordinary restore unhid an earlier minimized app.")
        var restoredHidden = false
        hidden.restore(in: slidesOnly) { id, action in
            restoredHidden = id == 4 && action == .hideApplication
            return false
        }
        try require(restoredHidden, "Presentation restore missed an earlier fast minimize.")
        var progress = RestoreProgress()
        var stalled = DesktopRestore<Int>()
        for id in 1...12 { stalled.record(id, appID: "editor") }
        var waits = 0
        stalled.restore(in: normal) { _, _ in
            if progress.canContact(40) {
                waits += 1
                progress.timedOut(40)
            }
            return true
        }
        try require(waits == 1 && progress.canContact(41) && stalled.hasTargets(in: normal)
                    && !stalled.hasTargets(in: normal, matching: { _ in progress.canContact(40) }),
                    "A stalled application held up other windows or lost pending retries.")

        var batch = DesktopRestore<Int>()
        var attempts: [Int: Int] = [:]
        for id in 1...12 { batch.record(id, appID: "editor") }
        for _ in 0..<4 {
            batch.restore(in: normal) { id, _ in
                attempts[id, default: 0] += 1
                return id > 10 && attempts[id]! < 4
            }
        }
        try require(!batch.hasTargets(in: normal) && (1...12).allSatisfy { attempts[$0] == ($0 > 10 ? 4 : 1) },
                    "Late restores repeated completed windows or lost pending windows.")
        var presenting = normal
        presenting.isPresenting = true
        var desktop = DesktopRestore<Int>()
        desktop.record(1, appID: "editor")
        desktop.record(2, appID: "chat")
        desktop.record(3, appID: "slides")
        desktop.record(4, appID: nil)
        desktop.record(5, appID: "editor")
        try require(desktop.hasTargets(in: normal) && !desktop.hasTargets(in: presenting),
                    "Empty presentation should leave all windows minimized.")
        presenting.presentationIDs = ["editor", "chat", "slides"]
        var restored: [Int] = []
        desktop.restore(in: presenting) { id, _ in
            restored.append(id)
            return id == 5
        }
        try require(restored == [1, 3, 5] && desktop.hasTargets(in: presenting),
                    "Restore ignored app rules or dropped a failed window.")
        restored.removeAll()
        desktop.restore(in: presenting) { id, _ in restored.append(id); return false }
        try require(restored == [5] && !desktop.hasTargets(in: presenting) && desktop.hasTargets(in: normal),
                    "Deferred windows blocked the next Show Desktop.")
        desktop.record(1, appID: "editor")
        desktop.record(2, appID: "chat")
        desktop.record(7, appID: "quit")
        desktop.discardQuitApps { $0 != 7 }
        presenting.presentationIDs = ["slides"]
        try require(!desktop.hasTargets(in: presenting), "Restore used an outdated app selection.")
        restored.removeAll()
        desktop.restore(in: normal) { id, _ in restored.append(id); return false }
        try require(restored.sorted() == [1, 2, 4] && !desktop.hasTargets(in: normal),
                    "Normal mode lost or duplicated a deferred window.")

        let apps = [1: "terminal", 2: "terminal", 3: "chat", 4: "music", 5: "other"]
        presenting.presentationIDs = ["terminal", "chat"]
        desktop.beginShowDesktop(open: [5], minimized: [1, 2, 3, 4, 6]) { apps[$0] }
        try require(!desktop.hasTargets(in: normal), "Normal mode adopted previously minimized windows.")
        desktop.record(5, appID: apps[5])
        try require(desktop.hasTargets(in: presenting), "Switching modes left the restore button inactive.")
        var normalOnly = desktop
        desktop.restore(in: normal) { _, _ in true }
        try require(desktop.hasTargets(in: presenting), "A canceled normal restore lost presentation windows.")
        restored.removeAll()
        desktop.restore(in: presenting) { id, _ in restored.append(id); return false }
        desktop.finishRestore(in: presenting)
        try require(restored == [1, 2] && !desktop.hasTargets(in: presenting),
                    "Presentation restore missed minimized windows or exposed another app.")
        let cancelled = desktop.cancelIfChanged(open: [1, 2])
        try require(!cancelled && desktop.hasTargets(in: normal), "Taskbar canceled its own presentation restore.")
        var deferred = desktop
        deferred.cancelIfChanged(open: [1, 2, 8])
        try require(!deferred.hasTargets(in: normal), "Manual changes kept a deferred normal restore.")
        desktop.beginShowDesktop(open: [1, 2], minimized: [3, 4, 5]) { apps[$0] }
        desktop.record(1, appID: apps[1])
        restored.removeAll()
        desktop.restore(in: normal) { id, _ in restored.append(id); return false }
        try require(restored.sorted() == [1, 5], "A second cycle lost deferred windows or restored unrelated apps.")
        restored.removeAll()
        normalOnly.restore(in: normal) { id, _ in restored.append(id); return false }
        normalOnly.finishRestore(in: normal)
        try require(restored == [5] && !normalOnly.hasTargets(in: presenting),
                    "Normal restore kept stale presentation windows.")

        var undo = DesktopRestore<Int>()
        undo.beginShowDesktop(open: [1, 2, 7], minimized: [4]) { apps[$0] }
        undo.record(1, appID: apps[1])
        undo.record(2, appID: apps[2])
        let untouched = undo.cancelIfChanged(open: [7])
        try require(!untouched && undo.hasTargets(in: normal), "An unchanged window canceled undo.")
        let uncertain = undo.cancelIfChanged(open: [])
        try require(!uncertain && undo.hasTargets(in: normal), "An unavailable window state canceled undo.")
        var newWindow = undo
        let opened = newWindow.cancelIfChanged(open: [7, 8])
        try require(opened && !newWindow.hasTargets(in: normal), "Opening a new window kept undo active.")
        let reopened = undo.cancelIfChanged(open: [1, 7])
        try require(reopened && !undo.hasTargets(in: normal) && !undo.hasTargets(in: presenting),
                    "Manually restoring one window kept the old restore list.")
        undo.beginShowDesktop(open: [1, 7], minimized: [2, 4]) { apps[$0] }
        undo.record(1, appID: apps[1])
        restored.removeAll()
        undo.restore(in: normal) { id, _ in restored.append(id); return false }
        try require(restored == [1], "A fresh Show Desktop brought back previously minimized windows.")
        print("Show Desktop: verified one-step undo, manual reset, selective restore, retries and repeated cycles.")
    }

    private func checkFileKeys() async throws {
        let folder = controller.files.downloads
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Sample".utf8).write(to: folder.appending(path: "Sample.txt"))
        controller.files.select(.downloads)
        controller.showPopup(.files, on: CGMainDisplayID())
        guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.level == .popUpMenu }),
              let host = panel.contentView else { throw Failure("No Files panel") }
        defer { if panel.isVisible { controller.showPopup(.files, on: CGMainDisplayID()) } }
        func hasPreview(_ view: NSView) -> Bool {
            view is QLPreviewView || view.subviews.contains(where: hasPreview)
        }
        func press(_ text: String, _ code: Int, _ flags: NSEvent.ModifierFlags = []) async throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code))
            else { throw Failure("Could not create file browser key event") }
            panel.sendEvent(event)
            try await Task.sleep(for: .milliseconds(150))
        }
        try await Task.sleep(for: .milliseconds(350))
        let toolbarY = panel.frame.height - 27
        try await click(panel, fromRight: panel.frame.width - 60, y: panel.frame.height - 24)
        try require(controller.files.page == .recent, "Recent sidebar shortcut did not navigate")
        let backX: CGFloat = 178
        try await click(panel, fromRight: panel.frame.width - backX, y: toolbarY)
        try require(controller.files.page == .downloads, "Back did not restore Downloads")
        try await click(panel, fromRight: panel.frame.width - (backX + 25), y: toolbarY)
        try require(controller.files.page == .recent, "Forward did not restore Recent")
        try await press("[", kVK_ANSI_LeftBracket, .command)
        try require(controller.files.page == .downloads, "Command-[ did not go back")
        let nested = try await FileBrowser.create("Nested", in: folder, folder: true)
        controller.files.select(.folder(nested))
        try await Task.sleep(for: .milliseconds(150))
        try await click(panel, fromRight: panel.frame.width - (backX + 50), y: toolbarY)
        try require(controller.files.page == .downloads, "Parent folder did not return to Downloads")
        try FileManager.default.removeItem(at: nested)
        try await Task.sleep(for: .milliseconds(450))
        try await click(panel, fromRight: 120, y: panel.frame.height - 66)
        try require(controller.files.sort?.column == .modified, "Modified column did not sort Files")
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        try require(panel.isVisible, "Files dismissed on focus loss")
        try await press(" ", kVK_Space)
        try require(hasPreview(host), "Space did not open Quick Look")
        try await press(" ", kVK_Space)
        try require(!hasPreview(host), "Space did not close Quick Look")
        try await press("f", kVK_ANSI_F, .command)
        try require(panel.firstResponder is NSTextView, "Files did not focus the filter")
        try await press("l", kVK_ANSI_L, .command)
        try require((panel.firstResponder as? NSTextView)?.string.hasPrefix("/") == true, "Missing folder path")
        try await press(" ", kVK_Space)
        try require((panel.firstResponder as? NSTextView)?.string.contains(" ") == true && !hasPreview(host),
                    "Files did not accept spaces in the path field")
        try await click(panel, fromRight: 22, y: toolbarY)
        try require(!panel.isVisible, "Close Files arrow did not close the panel")
        print("Files: verified sidebar, history, sorting, Quick Look, search, path editing and explicit close.")
    }

    private func checkDrawerKeys(defaults: UserDefaults) async throws {
        defaults.set([], forKey: "pinnedApplicationIDs")
        defaults.set([], forKey: "quickAccessApplicationIDs")
        let fixtures = AppCatalog(defaults: defaults)
        for name in ["Other", "Ab1", "Ab2", "Ab3"] {
            fixtures.togglePin(ShelfApp(url: URL(fileURLWithPath: "/tmp/\(name).app")))
        }
        var launches: [String] = []
        func openDrawer() async throws -> NSWindow {
            controller.toggleLauncher()
            guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.level == .popUpMenu }) else {
                throw Failure("No drawer for keyboard test.")
            }
            try await Task.sleep(for: .milliseconds(150))
            try require(panel.firstResponder is NSTextView, "The launcher did not focus the search field.")
            panel.contentView = NSHostingView(rootView: DrawerView(catalog: fixtures) { launches.append($0.name) })
            try await Task.sleep(for: .milliseconds(150))
            try require(panel.firstResponder is NSTextView, "Search did not take keyboard focus.")
            return panel
        }
        var panel = try await openDrawer()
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
        try require(launches == ["Ab2"], "Unexpected drawer launches: \(launches)")
        // The nonactivating panel can already have closed on focus loss.
        if panel.isVisible { controller.toggleLauncher() }
        panel = try await openDrawer()
        try await key("a", kVK_ANSI_A)
        try await key("\u{f701}", kVK_DownArrow)
        try await key("b", kVK_ANSI_B)
        try await key("\r", kVK_Return)
        try require(launches == ["Ab2", "Ab1"], "Unexpected drawer launches: \(launches)")
        // The nonactivating panel can already have closed on focus loss.
        if panel.isVisible { controller.toggleLauncher() }
        panel = try await openDrawer()
        try await key("z", kVK_ANSI_Z)
        try await key("\r", kVK_Return)
        try require(launches == ["Ab2", "Ab1"], "Unexpected drawer launches: \(launches)")
        fixtures.setPresented(true, for: ShelfApp(url: URL(fileURLWithPath: "/tmp/Ab3.app")))
        fixtures.isPresenting = true
        try await key("\u{7f}", kVK_Delete)
        try await key("\r", kVK_Return)
        try require(launches.last == "Ab3", "The launcher selected a hidden application while presenting.")
        try await key("\u{1b}", kVK_Escape)
        try require(!panel.isVisible, "Escape did not dismiss search.")
        print("Drawer: verified focus, search, Down, Up, Return, refiltering, empty results and Escape.")
    }

    private func checkPalette() throws {
        try require(TaskbarTheme.allCases.first == .graphite && TaskbarTheme.graphite.palette(custom: .slate) == .graphite,
                    "Graphite must be the first preset and default palette")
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
        _ = tap.receive(keyCode: kVK_Command, flags: .command, at: 0)
        _ = tap.receive(keyCode: kVK_Command, flags: [], at: 0.25, holdThreshold: 0.18)
        _ = tap.receive(keyCode: kVK_Command, flags: .command, at: 0.3)
        try require(!tap.receive(keyCode: kVK_Command, flags: [], at: 0.35), "Delayed hold counted as a tap.")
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

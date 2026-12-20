import AppKit
import Combine
import OSLog
import SwiftUI

#if !arch(arm64)
#error("Taskbar requires Apple Silicon.")
#endif

#if !TASKBAR_DESKTOP_CHECK && !TASKBAR_SETUP_PREVIEW
@main
#endif
@MainActor
enum TaskbarApp {
    static func main() {
        if CommandLine.arguments.dropFirst() == ["--mcp"] {
            ExtensionMCP.run()
            return
        }
        if CommandLine.arguments.dropFirst() == ["--extension-guide"] {
            do { print(try ExtensionGuide.text()) }
            catch {
                FileHandle.standardError.write(Data("Cannot read the Taskbar extension guide. \(error.localizedDescription)\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        if CommandLine.arguments.dropFirst() == ["--extension-worker"] {
            ExtensionWorker.main()
            return
        }
        if CommandLine.arguments.dropFirst() == ["--claude-statusline"] {
            umask(0o077)
            ExtensionHook.run("builtin.claude")
            return
        }
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--extension-hook" {
            umask(0o077)
            ExtensionHook.run(CommandLine.arguments[2])
            return
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = WindowStore()
    private let catalog = AppCatalog()
    private lazy var panels = ScreenPanels(store: store, catalog: catalog)
    private var screenSubscription: AnyCancellable?
    private var shortcutSubscription: AnyCancellable?
    private var launcherHintSubscription: AnyCancellable?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await AppRestart.waitForPreviousCopy()
            start()
        }
    }

    private func start() {
        panels.dock.migrateAlwaysHidden()
        store.start()
        AudioMixer.shared.start()
        catalog.startBadgeUpdates(for: store)
        panels.update()
        panels.extensions.start()
        panels.updates.startIfNeeded()
        screenSubscription = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.panels.update() }

        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: "Taskbar")
        let menu = NSMenu()
        let launcher = NSMenuItem(title: "Applications…", action: #selector(openLauncher), keyEquivalent: "")
        launcher.target = self
        let preferences = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: RunLoop.main)
            .map { _ in ShortcutPreferences() }
            .prepend(ShortcutPreferences())
            .removeDuplicates()
        launcherHintSubscription = panels.shortcuts.$launcherHint.assign(to: \.toolTip, on: launcher)
        shortcutSubscription = store.$isTrusted.removeDuplicates().combineLatest(preferences).sink { [weak self] trusted, preferences in
            self?.panels.shortcuts.configure(trusted: trusted, preferences: preferences)
        }
        menu.addItem(launcher)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let updates = NSMenuItem(title: panels.updates.available ? "Check for Updates…" : "GitHub Releases…",
                                action: #selector(checkForUpdates), keyEquivalent: "")
        updates.target = self
        menu.addItem(updates)
        let access = NSMenuItem(title: "Window Access…", action: #selector(openWindowAccess), keyEquivalent: "")
        access.target = self
        menu.addItem(access)
        menu.addItem(.separator())
        let restart = NSMenuItem(title: "Restart Taskbar", action: #selector(restartTaskbar), keyEquivalent: "")
        restart.target = self
        menu.addItem(restart)
        let quit = NSMenuItem(title: "Quit Taskbar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        statusItem.menu = menu
        self.statusItem = statusItem
        let lost = panels.recordPermissions(atLaunch: true)
        if LoginItem.installed(at: Bundle.main.bundleURL), LoginItem.shared.needsSetup {
            panels.showSetup()
        } else if lost {
            panels.showSetup(permissionsOnly: true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        panels.recordPermissions(atLaunch: false)
        shortcutSubscription = nil
        launcherHintSubscription = nil
        screenSubscription = nil
        store.stop()
        AudioMixer.shared.stop()
        catalog.stopBadgeUpdates()
        panels.extensions.stop()
        panels.close()
    }

    @objc private func openWindowAccess() {
        store.openAccessibilitySettings()
    }

    @objc private func restartTaskbar() { AppRestart.restart() }
    @objc private func openLauncher() { panels.toggleLauncher() }
    @objc private func checkForUpdates() { panels.updates.check() }
    @objc private func openSettings() { panels.showSettings() }
}

@MainActor
final class ScreenPanels: NSObject, NSWindowDelegate {
    private static let screenNumber = NSDeviceDescriptionKey("NSScreenNumber")
    private let store: WindowStore
    private let catalog: AppCatalog
    private let previews: WindowPreviews
    private let agenda: CalendarAgenda
    private let navigation = SettingsNavigation()
    let extensions: ExtensionStore
    private var extensionWindows: AnyCancellable?
    let updates = AppUpdates()
    lazy var shortcuts = TaskbarShortcuts(store: store, open: { [weak self] in
        self?.toggleLauncher()
    }, focus: { [weak self] window in
        self?.closePopup()
        self?.previews.dismiss()
        self?.store.raise(window)
    })
    private struct PanelKey: Hashable {
        let display: CGDirectDisplayID
        let space: WindowSpaces.ID?
    }
    private var panels: [PanelKey: ShelfPanel] = [:]
    private var panelSpaces = WindowSpaces.unavailable
    private var edgeMonitor: Any?
    private var localEdgeMonitor: Any?
    private var spaceSubscription: AnyCancellable?
    private var layoutSubscription: AnyCancellable?
    private var modeSubscription: AnyCancellable?
    fileprivate let dock = DockController()
    let files: FileShelf
    private var setupWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var meetingPanel: MeetingPanel?
    private var openPopup: (id: UUID, kind: ShelfPopup, display: CGDirectDisplayID, panel: NSPanel)?

    init(store: WindowStore, catalog: AppCatalog, agenda: CalendarAgenda = CalendarAgenda(),
         files: FileShelf = FileShelf(), extensions: ExtensionStore = ExtensionStore()) {
        self.extensions = extensions
        self.files = files
        self.agenda = agenda
        self.store = store
        self.catalog = catalog
        previews = WindowPreviews(store: store)
        super.init()
        // Workspace events also cover users who haven't granted Accessibility.
        // The store catches switches missed by AppKit and Space removals.
        spaceSubscription = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .map { _ in () }
            .merge(with: store.$spaces.dropFirst().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                let current = WindowSpaces.current()
                if current != .unavailable && current != self.panelSpaces { self.updatePanels(current) }
            }
        let defaults = UserDefaults.standard
        layoutSubscription = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main)
            .map { _ in BarLayout(defaults: defaults) }
            .prepend(BarLayout(defaults: defaults))
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.update() }
        extensions.windowSnapshot = { [weak store] in
            let windows = (store?.windows ?? []).map { window -> [String: Any] in
                ["id": String(window.id), "title": window.title, "app": window.appName,
                 "minimized": window.isMinimized, "focused": window.isFocused, "pid": window.pid]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: windows) else { return "[]" }
            return String(decoding: data, as: UTF8.self)
        }
        extensions.activateWindow = { [weak store] id in
            if let window = store?.windows.first(where: { String($0.id) == id }) { store?.raise(window) }
        }
        extensionWindows = store.$windows.removeDuplicates().debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.extensions.emit("windows") }
        modeSubscription = catalog.$visibility.removeDuplicates().sink { [weak self] visibility in
            guard let self else { return }
            // Published emits before the catalog changes. Apply the incoming rules immediately.
            if visibility.isPresenting != self.catalog.isPresenting {
                self.closePopup()
                if visibility.isPresenting {
                    self.settingsWindow?.close()
                    self.setupWindow?.close()
                }
            }
            self.previews.dismiss()
            self.agenda.presenting = visibility.isPresenting
            self.store.setVisibility(visibility)
        }
        agenda.onAlertChange = { [weak self] in self?.updateMeetingPanel() }
        agenda.start()
    }

    func update() {
        let current = WindowSpaces.current()
        updatePanels(current == .unavailable ? panelSpaces : current)
    }

    private func updatePanels(_ spaces: WindowSpaces) {
        panelSpaces = spaces
        closePopup()
        previews.dismiss()
        let layout = BarLayout(defaults: .standard)
        let primary = CGMainDisplayID()
        let connected = NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, NSScreen)? in
            guard let number = screen.deviceDescription[Self.screenNumber] as? NSNumber else { return nil }
            return (number.uint32Value, screen)
        }
        let connectedIDs = Set(connected.map { $0.0 })
        for key in Array(panels.keys) {
            let keep: Bool
            if panels[key]?.overlay == true {
                keep = layout.fullScreen != .hidden && key.space == spaces.desktop(on: key.display)
                    && key.space.map(spaces.fullScreen.contains) == true
            } else {
                keep = spaces.keepsPanel(space: key.space, on: key.display)
            }
            if !connectedIDs.contains(key.display) || !keep {
                panels.removeValue(forKey: key)?.hideBar()
            }
        }

        for (id, screen) in connected {
            let space = spaces.desktop(on: id)
            let overlay = space.map(spaces.fullScreen.contains) == true
            if overlay && layout.fullScreen == .hidden { continue }
            let key = PanelKey(display: id, space: space)
            let frame = overlay
                ? layout.overlayFrame(in: screen.frame, topInset: max(screen.safeAreaInsets.top, NSStatusBar.system.thickness))
                : layout.frame(in: screen.visibleFrame)
            if let existing = panels[key] {
                existing.layout(in: frame, using: layout)
            } else {
                let panel = ShelfPanel(contentRect: frame, layout: layout, shared: space == nil, overlay: overlay)
                panel.controls.currentPopup = { [weak self] in self?.openPopup?.panel }
                let view = ShelfView(
                    edge: panel.edge, agenda: agenda, files: files, store: store,
                    catalog: catalog,
                    extensions: extensions,
                    shortcuts: shortcuts,
                    displayID: id, spaceID: space, fullScreenOverlay: overlay,
                    openSettings: { [weak self] in self?.showSettings(on: id) },
                    show: { [weak self] kind in self?.showPopup(kind, on: id) },
                    dismissPopup: { [weak self] in
                        self?.closePopup()
                        self?.previews.dismiss()
                    },
                    hoverWindow: { [weak self, weak panel] window, hovered in
                        guard let self, let panel else { return }
                        if hovered && self.openPopup == nil {
                            self.previews.show(window, icon: self.store.icon(for: window.pid), above: panel)
                        } else {
                            self.previews.leave(window.id)
                        }
                    },
                    toggleWindow: { [weak self] window in
                        guard let self else { return }
                        self.store.toggle(window) { [weak self] window in
                            guard let self else { return }
                            await self.previews.prepareToMinimize(window)
                        }
                    },
                    toggleDesktop: { [weak self] in
                        guard let self else { return }
                        self.store.toggleDesktop { [weak self] in
                            guard let self else { return }
                            await self.previews.prepareToShowDesktop()
                        }
                    },
                    launchShortcut: { [catalog] app in catalog.launch(app) {} }
                )
                let host = NSHostingView(rootView: view.modifier(ShelfSurface()))
                // Only display changes should resize the controls, never their contents.
                host.sizingOptions = []
                panel.install(host, in: panel.controls)
                panel.layout(in: frame, using: layout)
                panels[key] = panel
                panel.holdOpen = { [weak self, weak panel] in
                    guard let self else { return false }
                    return self.openPopup?.display == id || self.previews.isShowing(on: panel?.screen)
                }
                if !overlay { panel.showBar() }
            }
            if let panel = panels[key], overlay {
                panel.configureReveal(in: screen.frame)
            }
        }
        monitorEdges(layout.fullScreen == .autoHide && panels.values.contains { $0.overlay })
        store.setDisplays(connected.map { id, screen in
            let bounds = CGDisplayBounds(id)
            let usable = screen.visibleFrame
            let usableBounds = CGRect(
                x: bounds.minX + usable.minX - screen.frame.minX,
                y: bounds.minY + screen.frame.maxY - usable.maxY,
                width: usable.width,
                height: usable.height
            )
            return ShelfDisplay(id: id, bounds: bounds, usableBounds: usableBounds, isPrimary: id == primary)
        }, layout: layout)
        updateMeetingPanel()
    }

    // Observe movement only while a full-screen display needs edge activation.
    private func monitorEdges(_ enabled: Bool) {
        if enabled {
            if edgeMonitor == nil {
                edgeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                    self?.pointerMoved()
                }
                localEdgeMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                    self?.pointerMoved()
                    return event
                }
            }
        } else {
            if let edgeMonitor { NSEvent.removeMonitor(edgeMonitor) }
            if let localEdgeMonitor { NSEvent.removeMonitor(localEdgeMonitor) }
            edgeMonitor = nil
            localEdgeMonitor = nil
        }
    }

    private func pointerMoved() {
        for panel in panels.values where panel.overlay && !panel.isVisible {
            panel.checkEdge()
        }
    }

    private func updateMeetingPanel() {
        if case .meeting(let event)? = openPopup?.kind,
           agenda.nextMeeting != event || agenda.minutesUntilMeeting(at: Date()) == nil {
            closePopup()
            return
        }
        let primary = CGMainDisplayID()
        let ordinary = panels.keys.filter { panels[$0]?.overlay == false && $0.space == panelSpaces.desktop(on: $0.display) }
        let display = ordinary.first { $0.display == primary } ?? ordinary.first
        guard let alert = agenda.currentAlert, let display, let shelf = panels[display],
              let usable = shelf.screen?.visibleFrame else {
            meetingPanel?.orderOut(nil)
            meetingPanel = nil
            return
        }
        if meetingPanel?.alertID != alert.id {
            meetingPanel?.orderOut(nil)
            meetingPanel = MeetingPanel(alert: alert) { [weak agenda] in agenda?.dismissAlert(alert.id) }
        }
        let other = openPopup?.display == display.display ? openPopup?.panel.frame : nil
        meetingPanel?.attach(to: shelf.frame, in: usable, leading: extensions.leading.contains("clock"), avoiding: other)
    }

    func close() {
        spaceSubscription = nil
        layoutSubscription = nil
        agenda.onAlertChange = nil
        meetingPanel?.orderOut(nil)
        meetingPanel = nil
        agenda.stop()
        shortcuts.stop()
        closePopup()
        settingsWindow?.close()
        settingsWindow = nil
        setupWindow?.close()
        setupWindow = nil
        previews.dismiss()
        monitorEdges(false)
        panels.values.forEach { $0.hideBar() }
        panels.removeAll()
    }

    func showPopup(_ kind: ShelfPopup, on id: CGDirectDisplayID) {
        guard store.hasDisplay(id) else { return }
        previews.dismiss()
        let wasOpen = openPopup?.kind == kind && openPopup?.display == id
        closePopup()
        let key = PanelKey(display: id, space: panelSpaces.desktop(on: id))
        guard !wasOpen, let shelf = panels[key] else { return }
        if shelf.overlay { shelf.showBar() }
        guard let screen = shelf.screen else { return }

        var preferredSize = kind.size
        let content: AnyView
        let popupID = UUID()
        let dismiss: () -> Void = { [weak self] in
            guard let self, self.openPopup?.id == popupID else { return }
            self.closePopup()
        }
        switch kind {
        case .drawer:
            catalog.reload()
            content = AnyView(DrawerView(catalog: catalog) { [catalog] app in
                catalog.launch(app, onSuccess: dismiss)
            })
        case .calendar:
            if agenda.enabled && !catalog.isPresenting {
                agenda.refresh()
                if agenda.visible { preferredSize = CGSize(width: 350, height: 502) }
            }
            content = AnyView(CalendarPopup(catalog: catalog, agenda: agenda, settings: { [weak self] in
                self?.navigation.section = SettingsNavigation.calendar
                self?.showSettings(on: id)
            }, dismiss: dismiss))
        case .meeting(let event):
            guard agenda.nextMeeting == event, agenda.minutesUntilMeeting(at: Date()) != nil else { return }
            let prompt = MeetingPrompt(event: event, dismiss: { [weak agenda] in
                agenda?.handleUpcoming(event)
                dismiss()
            }, open: { NSWorkspace.shared.open($0) }, close: dismiss)
            preferredSize = NSHostingView(rootView: prompt.padding(14).frame(width: preferredSize.width)).fittingSize
            content = AnyView(prompt)
        case .plugin(let key):
            guard let plugin = extensions.plugins[key], plugin.enabled,
                  !catalog.isPresenting || plugin.present else { return }
            let panel = plugin.item?.panel
            preferredSize.width = max(180, panel?.width ?? (panel == nil ? 280 : 330))
            let usable = screen.visibleFrame
            let limit = min(usable.height - shelf.frame.height, max(80, panel?.height ?? 480))
            content = AnyView(ExtensionPanel(id: key, store: extensions, dismiss: dismiss) { [weak self, weak shelf] height in
                guard let self, let shelf, let current = self.openPopup, current.id == popupID else { return }
                var frame = current.panel.frame
                frame.size.height = min(limit, max(48, height + 28))
                frame.origin.y = BarLayout.popupY(for: shelf.frame, in: usable, height: frame.height)
                if frame != current.panel.frame {
                    current.panel.setFrame(frame, display: true)
                    self.updateMeetingPanel()
                }
            })
            extensions.setVisible(true, id: key)
        case .files:
            guard !catalog.isPresenting else { return }
            content = AnyView(FileShelfPopup(files: files, dismiss: dismiss))
        case .sound:
            content = AnyView(SoundPopup(catalog: catalog, dismiss: dismiss))
        }

        let usable = screen.visibleFrame
        let size = CGSize(width: min(preferredSize.width, usable.width), height: min(preferredSize.height, usable.height))
        let control = switch kind {
        case .drawer: "launcher"
        case .plugin(let key): key
        case .files: "files"
        case .sound: "sound"
        case .calendar, .meeting: "clock"
        }
        let x = extensions.leading.contains(control) ? shelf.frame.minX : shelf.frame.maxX - size.width
        let y = BarLayout.popupY(for: shelf.frame, in: usable, height: size.height)
        let frame = CGRect(x: max(usable.minX, x), y: max(usable.minY, y), width: size.width, height: size.height)
        let panel = ShelfPopupPanel(contentRect: frame, dismiss: dismiss)
        if shelf.overlay { panel.collectionBehavior = .taskbarOverlay }
        panel.delegate = self
        openPopup = (popupID, kind, id, panel)
        let contentView = PopupContentView(content: content, focus: panel.focus).padding(14)
        if case .plugin = kind {
            let host = NSHostingView(rootView: contentView.modifier(ShelfSurface(cornerRadius: 16)))
            host.sizingOptions = []
            panel.contentView = host
        } else {
            panel.contentView = NSHostingView(rootView: contentView
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .modifier(ShelfSurface(cornerRadius: 16)))
        }
        panel.makeKeyAndOrderFront(nil)
        updateMeetingPanel()
    }

    func toggleLauncher() {
        let primary = store.primaryDisplayID
        let key = PanelKey(display: primary, space: panelSpaces.desktop(on: primary))
        if panels[key] != nil {
            showPopup(.drawer, on: primary)
        } else if let other = panels.keys.first(where: { $0.space == panelSpaces.desktop(on: $0.display) }) {
            showPopup(.drawer, on: other.display)
        }
    }

    @discardableResult
    func recordPermissions(atLaunch: Bool) -> Bool {
        PermissionHistory(defaults: .standard).record(
            accessibility: AXIsProcessTrusted(), recording: BarOptions.previewsEnabled && CGPreflightScreenCaptureAccess(),
            previews: BarOptions.previewsEnabled, calendar: agenda.access == .fullAccess,
            events: agenda.enabled, atLaunch: atLaunch)
    }

    func showSetup(permissionsOnly: Bool = false) {
        closePopup()
        previews.dismiss()
        settingsWindow?.close()
        if setupWindow == nil {
            let setup = TaskbarSetup(access: WindowAccessSettings(store: store, agenda: agenda), dock: dock,
                                     permissionsOnly: permissionsOnly) { [weak self] in
                self?.setupWindow?.close()
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: setup))
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.title = permissionsOnly ? "Taskbar Permissions" : "Set Up Taskbar"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            setupWindow = window
        }
        NSApp.activate()
        setupWindow?.deminiaturize(nil)
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === setupWindow {
            setupWindow = nil
        }
    }

    func showSettings(on display: CGDirectDisplayID? = nil) {
        // Report a blocked open even if the main queue never recovers.
        let watchdog = DispatchWorkItem {
            Logger(subsystem: "io.taskbar.app", category: "Settings")
                .warning("Settings took more than two seconds to return to the main queue")
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: watchdog)
        defer { DispatchQueue.main.async { watchdog.cancel() } }
        closePopup()
        previews.dismiss()
        let firstOpen = settingsWindow == nil
        if firstOpen {
            let settings = TaskbarSettings(navigation: navigation, agenda: agenda, catalog: catalog, store: store, shortcuts: shortcuts, updates: updates,
                                           extensions: extensions, dock: dock,
                                           showSetup: { [weak self] in self?.showSetup() })
            let window = NSWindow(contentViewController: NSHostingController(rootView: settings))
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.title = "Taskbar Settings"
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]
            settingsWindow = window
        }
        guard let window = settingsWindow else { return }
        let screens = NSScreen.screens
        let target = display.flatMap { id in
            screens.first { ($0.deviceDescription[Self.screenNumber] as? NSNumber)?.uint32Value == id }
        } ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if window.isMiniaturized { window.deminiaturize(nil) }
        if let target {
            let bounds = target.visibleFrame
            let frame = window.frame
            var origin = frame.origin
            if firstOpen || window.screen != target {
                origin = NSPoint(x: round(bounds.midX - frame.width / 2), y: round(bounds.midY - frame.height / 2))
            }
            // Keep the title bar reachable after a resolution or Dock change.
            origin.x = max(bounds.minX, min(origin.x, bounds.maxX - frame.width))
            origin.y = min(bounds.maxY - frame.height, max(bounds.minY, origin.y))
            if origin != frame.origin { window.setFrameOrigin(origin) }
        }
        // A nonactivating bar can leave another app active even after activate().
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closePopup() {
        let panel = openPopup?.panel
        let kind = openPopup?.kind
        openPopup = nil
        if case .plugin(let key) = kind { extensions.setVisible(false, id: key) }
        panel?.delegate = nil
        panel?.orderOut(nil)
        if panel != nil { updateMeetingPanel() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === openPopup?.panel else { return }
        closePopup()
    }
}

// Nonactivating controls don't make the popup resign key. Let the clicked
// button handle toggling first, then dismiss only the popup we started with.
private final class ShelfControlsPanel: NSPanel {
    var currentPopup: (() -> NSPanel?)?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseUp:
            let previous = currentPopup?()
            super.sendEvent(event)
            if let previous, previous === currentPopup?() { previous.cancelOperation(nil) }
        case .rightMouseDown, .otherMouseDown:
            currentPopup?()?.cancelOperation(nil)
            super.sendEvent(event)
        default:
            super.sendEvent(event)
        }
    }
}

extension NSWindow.CollectionBehavior {
    static let taskbarOverlay: Self = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
}

@MainActor
final class ShelfPanel: NSPanel, NSWindowDelegate {
    let edge = ShelfEdge()
    fileprivate let controls: ShelfControlsPanel
    private var materialObserver: AnyCancellable?

    private var barLayout: BarLayout

    let overlay: Bool
    var holdOpen: (() -> Bool)?
    var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    private var displayFrame = CGRect.zero
    private var reveal: Timer?
    private var dismissal: Timer?
    private var fade: Timer?

    private var animates: Bool {
        overlay && barLayout.fullScreen == .autoHide && barLayout.animateFullScreen
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var shouldStayOpen: Bool {
        let point = pointer()
        let region = barLayout.position == .top
            ? CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: displayFrame.maxY - frame.minY + 1)
            : frame
        return region.contains(point) || NSEvent.pressedMouseButtons != 0 || holdOpen?() == true
    }

    private func setOpacity(_ value: CGFloat) {
        alphaValue = value
        controls.alphaValue = value
    }

    private func fadeBar(to target: CGFloat) {
        fade?.invalidate()
        let start = alphaValue
        let began = ProcessInfo.processInfo.systemUptime
        let duration = (target == 0 ? 0.10 : 0.14) * abs(target - start)
        guard duration > 0 else {
            if target == 0 { hideBar() }
            return
        }
        let animation = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                if target == 0 && self.shouldStayOpen {
                    self.fadeBar(to: 1)
                    return
                }
                let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / duration)
                self.setOpacity(start + (target - start) * t * t * (3 - 2 * t))
                if t >= 1 {
                    self.fade?.invalidate()
                    self.fade = nil
                    if target == 0 { self.hideBar() }
                }
            }
        }
        fade = animation
        RunLoop.main.add(animation, forMode: .common)
    }

    func configureReveal(in screen: CGRect) {
        displayFrame = screen
        reveal?.invalidate()
        reveal = nil
        if barLayout.fullScreen == .visible || isVisible { showBar() }
        else { checkEdge() }
    }

    func checkEdge() {
        guard barLayout.atRevealEdge(pointer(), in: displayFrame) else {
            reveal?.invalidate()
            reveal = nil
            return
        }
        guard reveal == nil else { return }
        if barLayout.revealDelay == 0 { showBar(); return }
        reveal = Timer.scheduledTimer(withTimeInterval: barLayout.revealDelay / 1000, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reveal = nil
                if self.barLayout.atRevealEdge(self.pointer(), in: self.displayFrame) { self.showBar() }
            }
        }
    }

    func showBar() {
        reveal?.invalidate()
        reveal = nil
        fade?.invalidate()
        fade = nil
        if !isVisible {
            if animates { setOpacity(0) }
            orderFrontRegardless()
            addChildWindow(controls, ordered: .above)
        }
        if animates { fadeBar(to: 1) }
        else { setOpacity(1) }
        dismissal?.invalidate()
        guard overlay, barLayout.fullScreen == .autoHide else { return }
        // Default run-loop mode suspends this check during native menu tracking.
        dismissal = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                guard !self.shouldStayOpen else { return }
                if self.animates { self.fadeBar(to: 0) }
                else { self.hideBar() }
            }
        }
    }

    func hideBar() {
        fade?.invalidate()
        fade = nil
        reveal?.invalidate()
        reveal = nil
        dismissal?.invalidate()
        dismissal = nil
        if controls.parent === self { removeChildWindow(controls) }
        controls.orderOut(nil)
        orderOut(nil)
        setOpacity(1)
    }

    init(contentRect frame: CGRect, layout: BarLayout, shared: Bool, overlay: Bool) {
        self.overlay = overlay
        barLayout = layout
        let style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        controls = ShelfControlsPanel(contentRect: barLayout.controls(in: frame), styleMask: style, backing: .buffered, defer: false)
        super.init(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        for panel in [self, controls] {
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.isMovable = false
            panel.level = overlay ? .statusBar : .floating
            panel.collectionBehavior = overlay ? .taskbarOverlay : shared
                ? [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
                : [.transient, .ignoresCycle, .fullScreenNone]
        }
        let defaults = UserDefaults.standard
        materialObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main)
            .map { _ in BarMaterial.read(from: defaults) }
            .prepend(BarMaterial.read(from: defaults))
            .removeDuplicates()
            .sink { [weak self] material in
                guard let self else { return }
                self.hasShadow = material != .transparent
                for panel in [self, self.controls] {
                    panel.isOpaque = material == .solid
                    panel.backgroundColor = material == .solid ? NSColor(ShelfPalette.graphite.background) : .clear
                }
            }
        ignoresMouseEvents = true
        let backdrop = NSHostingView(rootView: BarBackdrop(edge: edge))
        backdrop.sizingOptions = []
        install(backdrop, in: self)
        setAccessibilityElement(false)
        controls.hasShadow = false
        controls.delegate = self
        controls.acceptsMouseMovedEvents = true
        controls.setAccessibilityLabel("Taskbar")
    }

    // A root NSHostingView resets window limits when the backing scale changes.
    // Keep AppKit in charge of the panel size on mixed-scale displays.
    func install(_ host: NSView, in panel: NSPanel) {
        guard let container = panel.contentView else { return }
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
    }

    func windowDidResize(_ notification: Notification) {
        let expected = barLayout.controls(in: frame)
        guard controls.frame != expected else { return }
        controls.setFrame(expected, display: true)
    }

    func layout(in frame: CGRect, using layout: BarLayout) {
        barLayout = layout
        for (panel, bounds) in [(self, frame), (controls, barLayout.controls(in: frame))] {
            panel.minSize = bounds.size
            panel.maxSize = bounds.size
            panel.setFrame(bounds, display: true)
        }
    }
}

// AppKit can assign focus to the first button when a popup opens by mouse.
// Keep navigation working, but draw the ring only for keyboard navigation.
@MainActor @Observable private final class PopupFocus {
    var keyboard = false
}

private struct PopupContentView: View {
    let content: AnyView
    let focus: PopupFocus

    var body: some View {
        content.focusEffectDisabled(!focus.keyboard)
    }
}

@MainActor
private final class ShelfPopupPanel: NSPanel {
    let focus = PopupFocus()

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown where event.charactersIgnoringModifiers == "\t" || event.charactersIgnoringModifiers == "\u{19}":
            focus.keyboard = true
        case .leftMouseDown, .rightMouseDown:
            focus.keyboard = false
        default: break
        }
        super.sendEvent(event)
    }

    private let dismiss: () -> Void

    init(contentRect: CGRect, dismiss: @escaping () -> Void) {
        self.dismiss = dismiss
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .ignoresCycle, .fullScreenNone]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { dismiss() }
}

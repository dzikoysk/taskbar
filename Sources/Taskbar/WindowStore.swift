import AppKit
import ApplicationServices
import Combine
import OSLog
import Synchronization

private let windowLog = Logger(subsystem: "io.taskbar.app", category: "Windows")
private let windowTitleChanged = Notification.Name("io.taskbar.windowTitleChanged")
private let windowGeometryChanged = Notification.Name("io.taskbar.windowGeometryChanged")
private let windowActivity = Notification.Name("io.taskbar.windowActivity")

private struct WindowIdentity: WindowIdentifier, Sendable {
    let pid: pid_t
    // The SDK imports the opaque AX handle without Sendable. Keep the handle
    // immutable and serialize preview reads and actions on the same queue.
    nonisolated(unsafe) let element: AXUIElement
    var number: CGWindowID?
    var space: WindowSpaces.ID = 0

    static func == (left: Self, right: Self) -> Bool {
        left.pid == right.pid && CFEqual(left.element, right.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(CFHash(element))
    }
}

private struct AppDirectory: Sendable {
    let names: [pid_t: String]
    let ids: [pid_t: String]
    let order: [pid_t]
    let timestamp = ProcessInfo.processInfo.systemUptime
}

private struct AppSnapshot {
    let pid: pid_t
    let isFrontmost: Bool
}

private struct ScanResult {
    var windows: [WindowSnapshot<WindowIdentity>] = []
    let spaces: WindowSpaces
    var confirmedOpen: [WindowSpaces.ID: Set<WindowIdentity>] = [:]
    var unreachable: Set<pid_t> = []
    var surviving: Set<NativeWindow> = []
}

private struct WindowFit: Equatable, Sendable {
    let identity: WindowIdentity
    let frame: CGRect
    let target: CGRect
    let layout: BarLayout
}

@MainActor
final class WindowStore: ObservableObject {
    // Capture previews immediately, even when a window minimizes before its button appears.
    @Published private(set) var windows: [ShelfWindow] = []
    private var representedPlayers: [UUID: String] = [:]
    @Published private var replacedWindows = Set<UInt64>()
    var taskWindows: [ShelfWindow] { windows.filter { $0.isConfirmed && !replacedWindows.contains($0.id) } }

    func setPlayer(_ bundle: String?, panel: UUID) {
        guard representedPlayers[panel] != bundle else { return }
        representedPlayers[panel] = bundle
        updateButtons(windows)
    }

    func togglePlayer(_ app: NSRunningApplication, toggle: @escaping @MainActor (ShelfWindow) -> Void,
                      reopen: @escaping @MainActor (ShelfApp) -> Void) {
        beginWindowAction()
        let pid = app.processIdentifier
        let matches = windows.filter { $0.pid == pid && $0.onActiveSpace }
        guard let window = matches.first(where: \.isFocused) ?? matches.first(where: { !$0.isMinimized }) ?? matches.first else {
            if let url = app.bundleURL { reopen(ShelfApp(url: url)) }
            else { app.unhide(); app.activate() }
            return
        }
        // A red-button close can beat the next inventory scan. Hidden apps can also report an empty AX list.
        guard matches.count == 1, window.nativeWindow != nil, !app.isHidden, let url = app.bundleURL else {
            toggle(window)
            return
        }
        let generation = actionGeneration.load(ordering: .relaxed)
        let click = RestoreProgress()
        actions.async { [weak self] in
            let live: [AXUIElement]? = Self.attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute)
            let closed = live?.isEmpty == true
            Task { @MainActor in
                guard let self, self.actionGeneration.load(ordering: .relaxed) == generation,
                      !app.isTerminated, click.mayRefocus else { return }
                if closed && !app.isHidden { reopen(ShelfApp(url: url)) }
                else { toggle(window) }
            }
        }
    }

    @Published private var showsAllDisplays = false
    private var sharedOrder = SharedWindowOrder()
    private var sharedButtons: [ShelfWindow] = []
    @Published private(set) var slots = WindowSlots(windows: [], displays: [])
    @Published private(set) var primaryDisplayID = CGMainDisplayID()
    @Published private(set) var isTrusted = AXIsProcessTrusted()
    @Published private(set) var actionError: String?
    @Published private(set) var isDesktopShown = false
    @Published private(set) var changingDesktop = false

    #if TASKBAR_DESKTOP_CHECK
    func setTestWindows(_ fixtures: [ShelfWindow], applicationIDs: [pid_t: String] = [:]) {
        appIDs = applicationIDs
        isTrusted = true
        windows = fixtures
    }

    func scanTestWindows() -> [ShelfWindow] {
        let scan = Self.scan([AppSnapshot(pid: getpid(), isFrontmost: NSApp.isActive)], displays: [])
        spaces = scan.spaces
        inventory.reconcile(scan.windows, spaces: spaces, unreachable: [], at: 0, running: [getpid()])
        windows = inventory.windows(names: [getpid(): "Test"], displays: displays)
        if !displays.isEmpty {
            isTrusted = true
            fitFocusedWindow(scan.windows)
        }
        return windows
    }
    #endif

    private let spaceReader = DispatchQueue(label: "io.taskbar.spaces", qos: .userInitiated)
    private var spaceProbe: UInt64 = 0
    private var pendingSpaceChange = false
    private let scanner = DispatchQueue(label: "io.taskbar.window-scan", qos: .userInitiated)
    private let actions: DispatchQueue

    init(actions: DispatchQueue = DispatchQueue(label: "io.taskbar.window-actions", qos: .userInitiated)) {
        self.actions = actions
    }

    @Published private(set) var visualsPaused = false
    private var screensAsleep = false
    private var sessionInactive = false
    private var workspaceSubscriptions: Set<AnyCancellable> = []
    private var refreshTimer: Timer?
    private var polling = WindowPolling()
    private var activityObservers: [pid_t: AXObserver] = [:]
    private var subscribedApps: Set<pid_t> = []
    private let registrations = DispatchQueue(label: "io.taskbar.windowSubscriptions", qos: .utility)
    private var directory: AppDirectory?
    private var directoryVersion = 0
    private var frameReads: Set<WindowIdentity> = []
    private var titleReads: Set<WindowIdentity> = []
    private var scanning = false
    private var desktopGeneration: UInt64 = 0
    private var readingPreview = false
    private var shouldRescan = false
    private var inventory = SpaceInventory<WindowIdentity>()
    private var appNames: [pid_t: String] = [:]
    private var appIDs: [pid_t: String] = [:]
    private var visibility = AppVisibility()
    private var icons: [pid_t: NSImage] = [:]
    private var displays: [ShelfDisplay] = []
    private var layout = BarLayout()
    // Remember the unmodified frame only while a window still matches our adjustment.
    private var fitted: [WindowIdentity: (original: CGRect, target: CGRect)] = [:]
    private var lastWindowFit: WindowFit?
    private nonisolated let actionGeneration = Atomic<UInt64>(0)
    private var pendingToggle: Task<Void, Never>?
    private var minimizeTimeout: Task<Void, Never>?
    private typealias Restores = [WindowSpaces.ID: DesktopRestore<WindowIdentity>]
    private var desktopWindows: Restores = [:]
    private var fastHidden = [pid_t: WindowIdentity]()
    @Published private(set) var spaces = WindowSpaces.unavailable {
        didSet {
            guard !spaces.active.isEmpty, spaces != .fallback else { return }
            let pairs = spaces.savedOrigins
            if pairs != oldValue.savedOrigins { UserDefaults.standard.set(pairs, forKey: WindowSpaces.originsKey) }
        }
    }
    private var hasRestore: Bool {
        spaces.hasTargets(desktopWindows, in: visibility)
    }
    private var pendingDesktopToggle: (() async -> Void)?
    private nonisolated let restoreCancelled = Atomic<Bool>(false)

    func start() {
        _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.35)
        let defaults = UserDefaults.standard
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: RunLoop.main)
            .map { _ in defaults.bool(forKey: SharedWindowOrder.key) }
            .prepend(defaults.bool(forKey: SharedWindowOrder.key))
            .sink { [weak self] enabled in
                guard let self, self.showsAllDisplays != enabled else { return }
                self.showsAllDisplays = enabled
                self.publishWindows()
            }
            .store(in: &workspaceSubscriptions)
        NotificationCenter.default.publisher(for: windowTitleChanged)
            .compactMap { $0.object as? WindowIdentity }
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.refreshTitle($0) }
            .store(in: &workspaceSubscriptions)
        // Some apps silently change titles. Fast scans already cover the focused window.
        Timer.publish(every: WindowPolling.activeInterval, tolerance: 0.025, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self, !self.scanning, let interval = self.refreshTimer?.timeInterval, interval > WindowPolling.activeInterval,
                      let focused = self.windows.first(where: { $0.isFocused }),
                      let identity = self.inventory.identity(for: focused.id) else { return }
                self.refreshTitle(identity)
            }
            .store(in: &workspaceSubscriptions)
        let geometry = NotificationCenter.default.publisher(for: windowGeometryChanged)
            .compactMap { $0.object as? WindowIdentity }
            .receive(on: RunLoop.main)
        geometry.throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.refreshFrame($0) }
            .store(in: &workspaceSubscriptions)
        // Recheck Space membership and window fitting once the drag settles.
        geometry.debounce(for: .milliseconds(160), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &workspaceSubscriptions)
        NotificationCenter.default.publisher(for: windowActivity)
            .filter { [weak self] notification in
                // Destruction also fires for controls. Only tracked windows need a scan.
                guard let identity = notification.object as? WindowIdentity else { return true }
                return self?.inventory.id(for: identity) != nil
            }
            .throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.handleActivity() }
            .store(in: &workspaceSubscriptions)
        NSWorkspace.shared.publisher(for: \.runningApplications, options: [.new])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.invalidateDirectory() }
            .store(in: &workspaceSubscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.publisher(for: name).receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.workspaceChanged(name) }
                .store(in: &workspaceSubscriptions)
        }
        for name in [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification
        ] {
            workspace.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    if name == NSWorkspace.didUnhideApplicationNotification || name == NSWorkspace.didTerminateApplicationNotification,
                       let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                        self?.fastHidden[app.processIdentifier] = nil
                    }
                    if name == NSWorkspace.didActivateApplicationNotification {
                        self?.checkSpaces()
                    } else if name == NSWorkspace.didLaunchApplicationNotification ||
                                name == NSWorkspace.didTerminateApplicationNotification {
                        self?.invalidateDirectory()
                    }
                    self?.handleActivity()
                }
                .store(in: &workspaceSubscriptions)
        }
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkSpaces(notification: true) }
            .store(in: &workspaceSubscriptions)
        handleActivity()
    }

    // A slow AX client can hold the scanner for several round trips. Switch
    // using only WindowServer IDs, then let AX refresh titles, focus and frames.
    private func checkSpaces(notification: Bool = false) {
        guard isTrusted, !visualsPaused else { return }
        if notification { pendingSpaceChange = true }
        spaceProbe &+= 1
        let probe = spaceProbe
        spaceReader.async { [weak self, inventory, spaces] in
            let current = inventory.resolve(.current(), after: spaces)
            let valid = inventory.validatedCache(for: current) { key, space in
                guard let id = key.number else { return false }
                return WindowSpaces.spaces(for: id).contains { current.barID($0) == space }
            }
            Task { @MainActor in
                guard let self, self.spaceProbe == probe, self.isTrusted,
                      self.refreshTimer != nil else { return }
                let changed = self.pendingSpaceChange
                self.pendingSpaceChange = false
                guard self.spaces == spaces else {
                    if changed { self.checkSpaces(notification: true) }
                    return
                }
                if !current.active.isEmpty && current.active != spaces.active {
                    self.invalidateDesktop()
                    self.spaces = current
                    self.inventory.activate(current, validated: valid)
                    self.isDesktopShown = self.hasRestore
                    self.publishWindows()
                } else if changed && (current == .fallback || current == .unavailable) {
                    self.invalidateDesktop()
                    self.spaces = .unavailable
                    self.inventory.suspend()
                    self.isDesktopShown = false
                    self.publishWindows()
                } else if !changed { return }
                self.handleActivity()
            }
        }
    }

    private func invalidateDesktop() {
        cancelPendingToggle()
        desktopGeneration &+= 1
        pendingDesktopToggle = nil
        restoreCancelled.store(true, ordering: .relaxed)
        desktopWindows[0] = nil
    }

    private func workspaceChanged(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.screensDidSleepNotification: screensAsleep = true
        case NSWorkspace.screensDidWakeNotification: screensAsleep = false
        case NSWorkspace.sessionDidResignActiveNotification: sessionInactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification: sessionInactive = false
        default: return
        }
        let paused = screensAsleep || sessionInactive
        guard paused != visualsPaused else { return }
        visualsPaused = paused
        if !paused {
            invalidateDirectory()
            checkSpaces(notification: true)
            handleActivity()
        }
    }

    private func invalidateDirectory() {
        directory = nil
        directoryVersion &+= 1
    }

    private func handleActivity() {
        updatePolling(activity: true)
        refresh()
    }

    private func updatePolling(activity: Bool) {
        let interval = polling.interval(at: ProcessInfo.processInfo.systemUptime, activity: activity,
                                        subscribed: isTrusted && subscribedApps.count == activityObservers.count)
        guard refreshTimer?.timeInterval != interval else { return }
        refreshTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.refreshTimer != nil else { return }
                self.updatePolling(activity: false)
                if !self.scanning && !self.visualsPaused { self.refresh() }
            }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func stop() {
        lastWindowFit = nil
        cancelPendingToggle()
        observeWindowActivity(in: [])
        refreshTimer?.invalidate()
        refreshTimer = nil
        workspaceSubscriptions.removeAll()
        invalidateDirectory()
    }

    var hasOtherDisplays: Bool { displays.count > 1 }

    func hasDisplay(_ id: CGDirectDisplayID) -> Bool {
        displays.contains { $0.id == id }
    }

    func setDisplays(_ displays: [ShelfDisplay], layout: BarLayout) {
        self.displays = displays
        primaryDisplayID = displays.first(where: \.isPrimary)?.id ?? displays.first?.id ?? CGMainDisplayID()
        self.layout = layout
        publishWindows()
        refresh()
    }

    func setVisibility(_ visibility: AppVisibility) {
        cancelPendingToggle()
        if changingDesktop { restoreCancelled.store(true, ordering: .relaxed) }
        self.visibility = visibility
        isDesktopShown = hasRestore
        publishWindows()
    }

    func openAccessibilitySettings() {
        if !AXIsProcessTrusted() {
            // The SDK exposes kAXTrustedCheckOptionPrompt as a mutable global.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refresh()
    }

    func applicationID(for window: ShelfWindow) -> String? { appIDs[window.pid] }

    func icon(for pid: pid_t) -> NSImage {
        if let icon = icons[pid] { return icon }
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
            ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
            ?? NSImage()
        icons[pid] = icon
        return icon
    }

    func toggle(_ window: ShelfWindow, rememberPreview: @escaping (ShelfWindow) async -> Void) {
        beginWindowAction()
        if let key = inventory.identity(for: window.id), spaces.fullScreen.contains(key.space) {
            raise(window)
            return
        }
        guard window.isFocused else {
            act(on: window, toggleMinimize: true)
            return
        }
        let click = RestoreProgress()
        pendingToggle = Task { [weak self] in
            await rememberPreview(window)
            guard !Task.isCancelled else { return }
            self?.finishPreparingToMinimize(window, click: click)
        }
        minimizeTimeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            self?.finishPreparingToMinimize(window, click: click)
        }
    }

    private func beginWindowAction() {
        if changingDesktop { invalidateDesktop() }
        else { cancelPendingToggle() }
    }

    private func cancelPendingToggle() {
        actionGeneration.wrappingAdd(1, ordering: .relaxed)
        pendingToggle?.cancel()
        pendingToggle = nil
        minimizeTimeout?.cancel()
        minimizeTimeout = nil
    }

    private func finishPreparingToMinimize(_ window: ShelfWindow, click: RestoreProgress) {
        cancelPendingToggle()
        // A preview can outlive the focus snapshot. Honor the click unless the user moved on.
        guard click.mayRefocus else { return }
        act(on: window, toggleMinimize: true, click: click)
    }

    @concurrent static func activateRemoteWindow(of shortcut: ShelfApp) async -> Bool {
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: shortcut.id)
        guard !Task.isCancelled, instances.count == 1, let running = instances.first,
              running.activationPolicy == .regular,
              running.bundleURL?.resolvingSymlinksInPath().path == shortcut.url.resolvingSymlinksInPath().path
        else { return false }
        let spaces = WindowSpaces.current()
        guard !spaces.known.isSubset(of: spaces.active),
              let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], 0) as? [[String: Any]]
        else { return false }

        // An app’s Accessibility list can omit windows on other Spaces.
        let candidates = rows.compactMap { row -> (CGWindowID, Set<WindowSpaces.ID>)? in
            guard row[kCGWindowOwnerPID as String] as? pid_t == running.processIdentifier,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let id = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return (id, WindowSpaces.spaces(for: id))
        }
        guard let id = spaces.remoteTarget(candidates) else { return false }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        let windows: [AXUIElement]? = attribute(app, kAXWindowsAttribute)
        let target = windows?.first { WindowSpaces.windowID($0) == id }
        guard !Task.isCancelled, !running.isTerminated else { return false }
        if running.isHidden { _ = running.unhide() }
        if let target {
            _ = AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        _ = running.activate()
        if let target { _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString) }

        // Wait only on an explicit launch. Fall back to the usual launch if macOS stays put.
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return false }
            let active = WindowSpaces.current().active
            guard active != spaces.active, running.isActive else { continue }
            if candidates.contains(where: { !active.isDisjoint(with: $0.1) }),
               visibleWindows().contains(where: { $0.pid == running.processIdentifier }) { return true }
        }
        return false
    }

    func raise(_ window: ShelfWindow) {
        beginWindowAction()
        act(on: window, toggleMinimize: false)
    }

    func quit(_ window: ShelfWindow) {
        beginWindowAction()
        guard hasWindow(window.id), let identity = inventory.identity(for: window.id),
              let application = NSRunningApplication(processIdentifier: identity.pid),
              !application.isTerminated else { return }
        actionError = nil
        finishAction(application.terminate(), error: "Couldn’t quit the application.")
    }

    func dismissActionError() { actionError = nil }

    func toggleDesktop(preparePreviews: @escaping () async -> Void) {
        guard isTrusted else { return }
        if changingDesktop || spaces.active.isEmpty {
            // Two additional presses cancel each other while AX is busy.
            pendingDesktopToggle = pendingDesktopToggle == nil ? preparePreviews : nil
            return
        }
        cancelPendingToggle()
        changingDesktop = true
        desktopGeneration &+= 1
        restoreCancelled.store(false, ordering: .relaxed)
        if isDesktopShown {
            changeDesktop(restoring: true)
        } else {
            Task { [weak self] in
                await preparePreviews()
                self?.changeDesktop(restoring: false)
            }
        }
    }

    private func changeDesktop(restoring: Bool) {
        guard isTrusted else { changingDesktop = false; pendingDesktopToggle = nil; return }
        let progress = RestoreProgress()
        let savedWindows = desktopWindows
        actions.async { [weak self, visibility, spaces, displays, fastHidden] in
            var remaining = savedWindows
            // A manual restore can beat the next background scan.
            let apps = Self.runningApps()
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let scan = Self.scan(apps.map {
                AppSnapshot(pid: $0.processIdentifier, isFrontmost: $0.processIdentifier == frontPID)
            }, displays: displays)
            guard scan.spaces.active == spaces.active, self?.restoreCancelled.load(ordering: .relaxed) == false else {
                self?.completeDesktop(remaining, spaces: spaces, restoring: false)
                return
            }
            for space in spaces.active {
                remaining[space]?.cancelIfChanged(open: scan.confirmedOpen[space] ?? [])
            }
            if restoring && spaces.hasTargets(remaining, in: visibility) {
                var attempt = progress
                for pid in scan.unreachable { attempt.timedOut(pid) }
                self?.restoreDesktop(remaining, spaces: spaces, displays: displays, visibility: visibility,
                                     retries: 4, progress: attempt)
                return
            }
            let focused = scan.windows.first(where: \.isFocused)?.identity
            var uncertain: [(WindowIdentity, String?, WindowSpaces.ID, DesktopAction, Int?)] = []
            var waitForDock = false
            let stack = Self.visibleWindows()
            let frames = Dictionary(grouping: stack, by: \.pid).mapValues { $0.map(\.frame) }
            let ranks = Dictionary(stack.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: min)
            func rank(_ window: WindowIdentity) -> Int? { window.number.flatMap { ranks[$0] } }
            let ids = Self.applicationIDs(apps)
            let open = scan.windows.filter { !$0.isMinimized }
            for space in spaces.active {
                let local = scan.windows.filter { $0.space == space }
                let minimized = local.filter(\.isMinimized).map(\.identity)
                let visible = local.filter { !$0.isMinimized }.map(\.identity)
                let hidden = fastHidden.values.filter {
                    $0.space == space && NSRunningApplication(processIdentifier: $0.pid)?.isHidden == true
                }
                remaining[space, default: DesktopRestore()].beginShowDesktop(
                    open: Set(visible), minimized: minimized, hidden: hidden
                ) { ids[$0.pid] }
            }
            let targets = Dictionary(grouping: open, by: { $0.identity.pid })
            let openFrames = targets.mapValues { $0.compactMap(\.frame) }
            let fast = UserDefaults.standard.bool(forKey: FastMinimize.key)
            let rows = fast ? Self.allWindowRows() : nil
            // Hide background windows first so the foreground app doesn't
            // hand focus to each successive window as the desktop clears.
            let ordered = open.sorted { left, right in
                if left.isFocused != right.isFocused { return right.isFocused }
                return (rank(left.identity) ?? .max) > (rank(right.identity) ?? .max)
            }
            for window in ordered {
                let identity = window.identity
                let pid = identity.pid
                guard let bounds = window.frame, let onScreen = frames[pid],
                      Self.canShowDesktop(bounds, open: openFrames[pid] ?? [], visible: onScreen),
                      let (action, result) = self?.performDesktopAction(
                          identity, spaces: spaces, rows: targets[pid]?.count == 1 ? rows : nil
                      ) else { continue }
                if action == .minimizeWindow { waitForDock = true }
                switch result {
                case .success:
                    remaining[window.space]?.record(identity, appID: ids[pid], action: action,
                                                    focused: window.isFocused, rank: rank(identity))
                case .cannotComplete:
                    uncertain.append((identity, ids[pid], window.space, action, rank(identity)))
                default:
                    break
                }
            }
            // Only native animations and timed-out AX calls need a settling period.
            let delay = waitForDock || !uncertain.isEmpty ? DesktopReadiness.dockDelayMilliseconds : 0
            self?.actions.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self, remaining, uncertain] in
                guard let self else { return }
                var finished = remaining
                for (identity, appID, space, action, rank) in uncertain {
                    let changed = action == .hideApplication
                        ? NSRunningApplication(processIdentifier: identity.pid)?.isHidden == true
                        : Self.attribute(identity.element, kAXMinimizedAttribute) == true
                    if changed {
                        finished[space]?.record(identity, appID: appID, action: action, focused: identity == focused, rank: rank)
                    }
                }
                self.completeDesktop(finished, spaces: spaces, restoring: false)
            }
        }
    }

    nonisolated private func performDesktopAction(
        _ window: WindowIdentity, spaces: WindowSpaces, rows: [[String: Any]]?
    ) -> (DesktopAction, AXError)? {
        func stillOpen() -> Bool {
            Self.attribute(window.element, kAXMinimizedAttribute) == false &&
                Self.isCurrent(window, space: window.space) && !restoreCancelled.load(ordering: .relaxed)
        }

        guard !restoreCancelled.load(ordering: .relaxed) else { return nil }
        if let rows {
            let app = AXUIElementCreateApplication(window.pid)
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(window.element, kAXMinimizedAttribute as CFString, &settable) == .success,
               settable.boolValue, Self.canHideApplication(window, app: app, spaces: spaces, rows: rows) {
                guard stillOpen(), let running = NSRunningApplication(processIdentifier: window.pid),
                      !running.isHidden else { return nil }
                let status = Self.hideApplication(app)
                if status == .success || running.isHidden { return (.hideApplication, .success) }
                // A timed-out hide may still complete. Only minimize after the app confirms it is visible.
                if status == .cannotComplete, Self.attribute(app, kAXHiddenAttribute) != false {
                    return (.hideApplication, status)
                }
            }
        }
        guard stillOpen() else { return nil }
        return (.minimizeWindow, AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue))
    }

    nonisolated private func restoreDesktop(_ saved: Restores, spaces: WindowSpaces, displays: [ShelfDisplay],
                                             visibility: AppVisibility, retries: Int, progress: RestoreProgress) {
        var progress = progress
        var remaining = saved
        var requests: [(window: WindowIdentity, application: NSRunningApplication?)] = []
        var expected = Set<NativeWindow>()
        // Preserve the saved back-to-front order across both kinds of restore.
        // Leave numbered targets pending until WindowServer reports them on screen.
        spaces.restore(&remaining, in: visibility) { window, space, action in
            guard !restoreCancelled.load(ordering: .relaxed), progress.canContact(window.pid) else { return true }
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(window.element, kAXMinimizedAttribute as CFString, &value)
            if result == .cannotComplete {
                progress.timedOut(window.pid)
                return NSRunningApplication(processIdentifier: window.pid)?.isTerminated == false
            }
            guard result == .success else { return false }
            if let id = window.nativeWindow {
                guard let current = WindowSpaces.windowID(window.element) else { return true }
                guard current == id.number else { return false }
                guard spaces == .fallback || WindowSpaces.spaces(for: current).contains(space) else { return true }
                expected.insert(id)
            } else if spaces != .fallback { return true }

            switch action {
            case .hideApplication:
                guard let app = NSRunningApplication(processIdentifier: window.pid), window.number != nil else { return false }
                if app.isHidden { requests.append((window, app)) }
            case .minimizeWindow:
                guard value as? Bool == true else { return window.nativeWindow != nil }
                requests.append((window, nil))
            }
            return true
        }

        guard !restoreCancelled.load(ordering: .relaxed), WindowSpaces.current().active == spaces.active else {
            completeDesktop(remaining, spaces: spaces, restoring: false)
            return
        }
        var needsDockDelay = false
        var completed = Set<WindowIdentity>()
        for (window, app) in requests {
            guard !restoreCancelled.load(ordering: .relaxed) else { break }
            guard progress.canContact(window.pid) else { continue }
            if let app {
                guard !app.isTerminated else { continue }
                _ = app.unhide()
            } else {
                let result = AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                if result == .cannotComplete { progress.timedOut(window.pid) }
                if window.nativeWindow == nil {
                    needsDockDelay = true
                    if result == .success { completed.insert(window) }
                }
            }
            remaining[window.space]?.submitted(window)
        }

        let waitsForDock = requests.contains { $0.application == nil }
        let readiness = DesktopReadiness(expected: expected, waitsForDock: waitsForDock)
        // Without a window number there is no visibility signal to wait for.
        if needsDockDelay {
            for space in spaces.active {
                remaining[space]?.confirm(in: visibility) { window, _ in completed.contains(window) }
            }
            let delay = DispatchTimeInterval.milliseconds(DesktopReadiness.dockDelayMilliseconds)
            actions.asyncAfter(deadline: .now() + delay) { [weak self, remaining, progress] in
                self?.awaitDesktop(remaining, spaces: spaces, displays: displays, visibility: visibility,
                                   retries: retries, progress: progress, readiness: readiness)
            }
        } else {
            awaitDesktop(remaining, spaces: spaces, displays: displays, visibility: visibility,
                         retries: retries, progress: progress, readiness: readiness)
        }
    }

    nonisolated private func awaitDesktop(_ saved: Restores, spaces: WindowSpaces, displays: [ShelfDisplay],
                                         visibility: AppVisibility, retries: Int, progress: RestoreProgress, readiness: DesktopReadiness) {
        guard !restoreCancelled.load(ordering: .relaxed) else {
            completeDesktop(saved, spaces: spaces, restoring: false)
            return
        }
        var state = readiness
        let rows = Self.visibleWindows()
        let visible = rows.map { NativeWindow(pid: $0.pid, number: $0.id) }
        if !state.ready(visible), .now < state.deadline {
            actions.asyncAfter(deadline: .now() + state.sampleInterval) { [weak self, state] in
                self?.awaitDesktop(saved, spaces: spaces, displays: displays, visibility: visibility,
                                   retries: retries, progress: progress, readiness: state)
            }
            return
        }

        guard WindowSpaces.current().active == spaces.active else {
            completeDesktop(saved, spaces: spaces, restoring: false)
            return
        }
        let confirmed = readiness.expected.intersection(visible)
        var remaining = saved
        for space in spaces.active {
            remaining[space]?.confirm(in: visibility) { window, _ in
                window.nativeWindow.map(confirmed.contains) ?? false
            }
        }
        if retries > 0 && progress.mayRetry && spaces.active.contains(where: {
            remaining[$0]?.hasTargets(in: visibility, matching: { progress.canContact($0.pid) }) == true
        }) {
            actions.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self, remaining] in
                self?.restoreDesktop(remaining, spaces: spaces, displays: displays, visibility: visibility,
                                     retries: retries - 1, progress: progress)
            }
            return
        }
        let batches = spaces.active.sorted().compactMap { remaining[$0] }
        let focused = batches.compactMap(\.restoredFocus).first
        if displays.count > 1 && progress.mayRefocus {
            restoreOtherDisplays(batches, focused: focused, displays: displays, rows: rows)
        }
        if let focused, progress.mayRefocus, progress.canContact(focused.pid), focused.nativeWindow.map(visible.contains) ?? true {
            restoreDesktopFocus(focused)
        }
        completeDesktop(remaining, spaces: spaces, restoring: true)
    }

    nonisolated private func completeDesktop(_ remaining: Restores, spaces: WindowSpaces, restoring: Bool) {
        Task { @MainActor [weak self, remaining] in
            guard let self else { return }
            self.desktopWindows = remaining
            if restoring && !self.restoreCancelled.load(ordering: .relaxed) {
                for space in spaces.active { self.desktopWindows[space]?.finishRestore(in: self.visibility) }
            }
            if self.restoreCancelled.load(ordering: .relaxed) {
                for space in spaces.active { self.desktopWindows[space]?.forgetStack() }
                self.desktopWindows[0] = nil
            }
            self.isDesktopShown = self.hasRestore
            self.changingDesktop = false
            self.refresh()
        }
    }

    // A slow app can finish out of order. Raise only a displaced front window
    // on each other display, without activating its application.
    nonisolated private func restoreOtherDisplays(
        _ batches: [DesktopRestore<WindowIdentity>], focused: WindowIdentity?, displays: [ShelfDisplay],
        rows: [(pid: pid_t, id: CGWindowID, frame: CGRect)]
    ) {
        let ranks = Dictionary(batches.flatMap(\.restoredRanks).compactMap { window, rank in
            window.nativeWindow.map { ($0, (window: window, rank: rank)) }
        }, uniquingKeysWith: { first, _ in first })
        guard ranks.count > 1 else { return }
        var stacks: [CGDirectDisplayID: [(window: WindowIdentity, rank: Int)]] = [:]
        for row in rows {
            guard let entry = ranks[NativeWindow(pid: row.pid, number: row.id)],
                  let display = DisplayLayout.display(for: row.frame, among: displays) else { continue }
            stacks[display, default: []].append(entry)
        }
        for stack in stacks.values {
            guard !stack.contains(where: { $0.window == focused }),
                  let top = stack.min(by: { $0.rank < $1.rank }), stack.first?.window != top.window,
                  Self.isCurrent(top.window, space: top.window.space),
                  !restoreCancelled.load(ordering: .relaxed) else { continue }
            _ = AXUIElementPerformAction(top.window.element, kAXRaiseAction as CFString)
        }
    }

    nonisolated private func restoreDesktopFocus(_ window: WindowIdentity) {
        guard !restoreCancelled.load(ordering: .relaxed),
              let app = NSRunningApplication(processIdentifier: window.pid), !app.isHidden,
              Self.attribute(window.element, kAXMinimizedAttribute) == false,
              window.number == nil || WindowSpaces.windowID(window.element) == window.number,
              Self.isCurrent(window, space: window.space), !restoreCancelled.load(ordering: .relaxed) else { return }
        if app.isActive, let current: AXUIElement = Self.attribute(AXUIElementCreateApplication(window.pid), kAXFocusedWindowAttribute),
           CFEqual(current, window.element) { return }
        guard !restoreCancelled.load(ordering: .relaxed) else { return }
        _ = Self.raiseWindow(window.element, in: app)
    }

    nonisolated private static func isCurrent(_ window: WindowIdentity, space: WindowSpaces.ID) -> Bool {
        let now = WindowSpaces.current()
        guard now.active.contains(space) else { return false }
        if now == .fallback { return true }
        guard let id = WindowSpaces.windowID(window.element) else { return false }
        return WindowSpaces.spaces(for: id).contains(space)
    }

    nonisolated private static func visibleWindows() -> [(pid: pid_t, id: CGWindowID, frame: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        var frames: [(pid_t, CGWindowID, CGRect)] = []
        for item in list as? [[String: Any]] ?? [] {
            guard item[kCGWindowLayer as String] as? Int == 0,
                  let pid = item[kCGWindowOwnerPID as String] as? pid_t,
                  let id = item[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { continue }
            frames.append((pid, id, frame))
        }
        return frames
    }

    nonisolated static func canShowDesktop(_ bounds: CGRect, open: [CGRect], visible: [CGRect]) -> Bool {
        let matches = visible.filter { PreviewWindowMatch.framesMatch($0, bounds) }
        guard !matches.isEmpty else { return false }
        // A visible frame can also match a window on another Space. Only
        // minimize an identical stack when every member is accounted for.
        let peers = open.filter { other in matches.contains { PreviewWindowMatch.framesMatch($0, other) } }
        return peers.count == 1 || (peers.count == matches.count && peers.allSatisfy { $0 == bounds })
    }

    func hasWindow(_ id: UInt64) -> Bool { windows.contains { $0.id == id } }

    var pendingPreviewIDs: Set<UInt64> { inventory.pendingPreviewIDs }

    func previewTarget(for id: UInt64) async -> ShelfWindow? {
        // Keep at most one preview read on the action queue, so switch and
        // close requests don't wait for an entire batch of background reads.
        while readingPreview && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(3)) }
        guard !Task.isCancelled, let item = windows.first(where: { $0.id == id }),
              let identity = inventory.identity(for: id) else { return nil }
        readingPreview = true
        defer { readingPreview = false }
        let target: ShelfWindow? = await withCheckedContinuation { continuation in
            actions.async {
                let element = identity.element
                let keys = [kAXMinimizedAttribute, kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
                var result: CFArray?
                let status = AXUIElementCopyMultipleAttributeValues(element, keys, [], &result)
                let minimized: Bool?
                let title: String?
                let bounds: CGRect?
                if status == .success, let values = result as? [AnyObject], values.count == 4 {
                    minimized = values[0] as? Bool
                    title = values[1] as? String
                    bounds = Self.frame(position: values[2], size: values[3])
                } else if status == .notImplemented || status == .attributeUnsupported {
                    minimized = Self.attribute(element, kAXMinimizedAttribute)
                    title = Self.attribute(element, kAXTitleAttribute)
                    bounds = Self.windowFrame(element)
                } else {
                    continuation.resume(returning: nil)
                    return
                }
                let hidden = NSRunningApplication(processIdentifier: identity.pid)?.isHidden == true
                guard (hidden || (minimized ?? item.isMinimized)) == item.isMinimized,
                      let frame = bounds ?? (item.isMinimized ? item.frame : nil) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: ShelfWindow(
                    id: item.id, pid: item.pid, appName: item.appName,
                    title: title.flatMap { $0.isEmpty ? nil : $0 } ?? item.appName, frame: frame,
                    displayID: item.displayID, isMinimized: item.isMinimized, isFocused: false,
                    captureID: WindowSpaces.windowID(element)
                ))
            }
        }
        guard !Task.isCancelled, inventory.identity(for: id) == identity, hasWindow(id) else { return nil }
        return target
    }

    func moveWindow(_ id: UInt64, by offset: Int, on display: CGDirectDisplayID) {
        let buttons = panelContent(display: display, space: nil).windows
        guard let from = buttons.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(from + offset, 0), buttons.count - 1)
        guard to != from else { return }
        if showsAllDisplays {
            sharedOrder.move(buttons[from], relativeTo: buttons[to], after: to > from)
        } else {
            inventory.move(id, relativeTo: buttons[to].id, after: to > from)
        }
        publishWindows()
    }

    func close(_ window: ShelfWindow) {
        beginWindowAction()
        guard hasWindow(window.id), let identity = inventory.identity(for: window.id) else { return }
        actionError = nil
        actions.async { [weak self, spaces] in
            let element = identity.element
            let button: AXUIElement? = Self.attribute(element, kAXCloseButtonAttribute)
            guard Self.isOnBar(identity, spaces: spaces) else { return }
            let result = button.map { AXUIElementPerformAction($0, kAXPressAction as CFString) }
            Task { @MainActor in
                self?.finishAction(result == .success, error: "Couldn’t close the window.")
            }
        }
    }

    private enum WindowActionResult {
        case refresh, hidden, minimizeFailed, raised(AXError, previousApp: pid_t?), restoreFailed
    }

    private func act(on window: ShelfWindow, toggleMinimize: Bool, click: RestoreProgress = RestoreProgress()) {
        guard hasWindow(window.id), let identity = inventory.identity(for: window.id) else { return }
        actionError = nil
        let generation = actionGeneration.load(ordering: .relaxed)
        actions.async { [weak self, spaces] in
            guard self?.actionGeneration.load(ordering: .relaxed) == generation else { return }
            let result = Self.performAction(on: identity, spaces: spaces, toggleMinimize: toggleMinimize, click: click)
            if case let .raised(status, previousApp) = result {
                self?.actions.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                    self?.checkRaise(identity, status: status, previousApp: previousApp, spaces: spaces,
                                     click: click, generation: generation)
                }
            }
            Task { @MainActor in
                guard let self else { return }
                if case .hidden = result { self.fastHidden[identity.pid] = identity }
                guard self.actionGeneration.load(ordering: .relaxed) == generation else { return }
                switch result {
                case .minimizeFailed: self.finishAction(false, error: "Couldn’t minimize the window.")
                case .restoreFailed: self.finishAction(false, error: "Couldn’t switch to the window.")
                default: self.refresh()
                }
            }
        }
    }

    // Activation can put a sibling back in front after AXRaise succeeds.
    nonisolated private func checkRaise(_ identity: WindowIdentity, status: AXError, previousApp: pid_t?,
                                       spaces: WindowSpaces,
                                       click: RestoreProgress, generation: UInt64) {
        func current() -> Bool { actionGeneration.load(ordering: .relaxed) == generation && click.mayRefocus }
        guard current(), let app = NSRunningApplication(processIdentifier: identity.pid),
              !app.isTerminated, !app.isHidden else { return }
        let focused: AXUIElement? = Self.attribute(AXUIElementCreateApplication(identity.pid), kAXFocusedWindowAttribute)
        if app.isActive, let focused, CFEqual(focused, identity.element) { return }
        var success = status == .success
        // Retry only while the original app or the target still owns focus.
        func canActivate() -> Bool {
            if app.isActive { return true }
            guard let previousApp else { return false }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier == previousApp
        }
        if success, canActivate(), spaces.active.contains(identity.space), let focused,
           Self.attribute(focused, kAXSubroleAttribute) == kAXStandardWindowSubrole,
           Self.attribute(identity.element, kAXMinimizedAttribute) == false,
           Self.isCurrent(identity, space: identity.space), canActivate(), current() {
            success = Self.raiseWindow(identity.element, in: app) == .success
        }
        let succeeded = success
        Task { @MainActor [weak self] in
            guard let self, self.actionGeneration.load(ordering: .relaxed) == generation else { return }
            self.finishAction(succeeded, error: "Couldn’t switch to the window.")
        }
    }

    // Explicit button actions can reach a linked Space. Bulk operations stay on the physical desktop.
    nonisolated private static func isOnBar(_ identity: WindowIdentity, spaces: WindowSpaces) -> Bool {
        if spaces.active.contains(identity.space) { return isCurrent(identity, space: identity.space) }
        let now = WindowSpaces.current().linkingFullScreen(from: spaces)
        guard now.active == spaces.active, now.buttonSpaces.contains(identity.space),
              let id = WindowSpaces.windowID(identity.element) else { return false }
        return WindowSpaces.spaces(for: id).contains(identity.space)
    }

    nonisolated private static func performAction(
        on identity: WindowIdentity, spaces: WindowSpaces, toggleMinimize: Bool, click: RestoreProgress
    ) -> WindowActionResult {
        guard let app = NSRunningApplication(processIdentifier: identity.pid), !app.isTerminated else { return .refresh }

        let element = identity.element
        let appElement = AXUIElementCreateApplication(identity.pid)
        let minimized: Bool? = attribute(element, kAXMinimizedAttribute)
        func isTargetFocused() -> Bool {
            guard app.isActive, !app.isHidden else { return false }
            let focused: AXUIElement? = attribute(appElement, kAXFocusedWindowAttribute)
            return focused.map { CFEqual($0, element) } == true
        }
        if spaces.active.contains(identity.space), minimized == false && isTargetFocused() {
            if toggleMinimize {
                var settable = DarwinBoolean(false)
                if AXUIElementIsAttributeSettable(element, kAXMinimizedAttribute as CFString, &settable) == .success,
                   settable.boolValue {
                    guard isCurrent(identity, space: identity.space) else { return .refresh }
                    if UserDefaults.standard.bool(forKey: FastMinimize.key),
                       let rows = allWindowRows(), canHideApplication(identity, app: appElement, spaces: spaces, rows: rows) {
                        guard isTargetFocused(), isCurrent(identity, space: identity.space) else { return .refresh }
                        let result = hideApplication(appElement)
                        if result == .success || app.isHidden { return .hidden }
                        guard isTargetFocused(), isCurrent(identity, space: identity.space) else { return .refresh }
                    }
                    return setMinimized(true, on: identity) ? .refresh : .minimizeFailed
                }
            }
            return .refresh
        }

        guard isOnBar(identity, spaces: spaces), click.mayRefocus else { return .refresh }
        let previousApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if app.isHidden { _ = app.unhide() }
        if minimized == true, !setMinimized(false, on: identity) { return .restoreFailed }
        return .raised(raiseWindow(element, in: app), previousApp: previousApp)
    }

    nonisolated private static func raiseWindow(_ element: AXUIElement, in app: NSRunningApplication) -> AXError {
        _ = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = app.activate()
        return AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    nonisolated private static func allWindowRows() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], 0) as? [[String: Any]]
    }

    nonisolated private static func hideApplication(_ app: AXUIElement) -> AXError {
        AXUIElementSetAttributeValue(app, kAXHiddenAttribute as CFString, kCFBooleanTrue)
    }

    nonisolated private static func canHideApplication(
        _ identity: WindowIdentity, app: AXUIElement, spaces: WindowSpaces, rows: [[String: Any]]
    ) -> Bool {
        guard spaces != .fallback, !spaces.fullScreen.contains(identity.space),
              let target = identity.number, WindowSpaces.windowID(identity.element) == target,
              attribute(identity.element, kAXSubroleAttribute) == kAXStandardWindowSubrole,
              let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute),
              windows.count == 1, CFEqual(windows[0], identity.element)
        else { return false }

        var ids = Set<CGWindowID>()
        for row in rows where row[kCGWindowOwnerPID as String] as? pid_t == identity.pid {
            guard let layer = row[kCGWindowLayer as String] as? Int else { return false }
            guard layer == 0 else { continue }
            guard let id = row[kCGWindowNumber as String] as? CGWindowID, id != 0 else { return false }
            if id != target && FastMinimize.isBackingWindow(
                onScreen: row[kCGWindowIsOnscreen as String] as? Bool == true,
                fullScreen: spaces.fullScreenWindows[id] != nil,
                memberships: WindowSpaces.membershipsIfAvailable(for: id)
            ) { continue }
            ids.insert(id)
        }
        return FastMinimize.canHide(target: target, accessibility: windows.map(WindowSpaces.windowID), desktopWindows: ids)
    }

    nonisolated private static func setMinimized(_ minimized: Bool, on identity: WindowIdentity) -> Bool {
        let value: CFBoolean = minimized ? kCFBooleanTrue : kCFBooleanFalse
        return AXUIElementSetAttributeValue(identity.element, kAXMinimizedAttribute as CFString, value) == .success
    }

    private func finishAction(_ succeeded: Bool, error: String) {
        if !succeeded {
            actionError = error
            windowLog.error("\(error, privacy: .private)")
        }
        refresh()
    }

    nonisolated private static func runningApps() -> [NSRunningApplication] {
        let thisPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != thisPID && !$0.isTerminated
        }
    }

    nonisolated private static func applicationIDs(_ apps: [NSRunningApplication]) -> [pid_t: String] {
        Dictionary(apps.compactMap { app -> (pid_t, String)? in
            guard let id = app.bundleIdentifier ?? app.bundleURL?.standardizedFileURL.path else { return nil }
            return (app.processIdentifier, id)
        }, uniquingKeysWith: { first, _ in first })
    }

    private func refreshFrame(_ key: WindowIdentity) {
        guard !visualsPaused, isTrusted, !changingDesktop, let id = inventory.id(for: key),
              frameReads.insert(key).inserted else { return }
        let generation = desktopGeneration
        scanner.async { [weak self] in
            let frame = Self.windowFrame(key.element)
            Task { @MainActor in
                guard let self else { return }
                self.frameReads.remove(key)
                guard self.refreshTimer != nil, self.isTrusted, !self.changingDesktop,
                      self.desktopGeneration == generation, let frame,
                      self.inventory.updateFrame(frame, for: key, id: id) else { return }
                self.publishWindows()
            }
        }
    }

    private func refreshTitle(_ identity: WindowIdentity) {
        // App-wide observers also receive events for controls inside the window.
        guard !visualsPaused, isTrusted, !changingDesktop, let id = inventory.id(for: identity), hasWindow(id),
              titleReads.insert(identity).inserted else { return }
        scanner.async { [weak self] in
            let title: String? = Self.attribute(identity.element, kAXTitleAttribute)
            Task { @MainActor in
                guard let self else { return }
                self.titleReads.remove(identity)
                guard self.refreshTimer != nil, self.isTrusted, !self.changingDesktop,
                      self.hasWindow(id), self.inventory.updateTitle(title, for: identity, id: id) else { return }
                self.publishWindows()
            }
        }
    }

    // Apps can support only some notifications. Polling covers the rest.
    private func observeWindowActivity(in pids: Set<pid_t>) {
        for pid in Set(activityObservers.keys).subtracting(pids) { removeObserver(pid) }
        for pid in pids where activityObservers[pid] == nil { addObserver(pid) }
    }

    private func removeObserver(_ pid: pid_t) {
        subscribedApps.remove(pid)
        if let observer = activityObservers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    private func addObserver(_ pid: pid_t) {
        var result: AXObserver?
        guard AXObserverCreate(pid, { _, element, event, _ in
            let geometry = event as String == kAXWindowMovedNotification || event as String == kAXWindowResizedNotification
            if geometry || event as String == kAXTitleChangedNotification || event as String == kAXUIElementDestroyedNotification {
                var owner: pid_t = 0
                guard AXUIElementGetPid(element, &owner) == .success else { return }
                let name = geometry ? windowGeometryChanged : (event as String == kAXTitleChangedNotification ? windowTitleChanged : windowActivity)
                NotificationCenter.default.post(name: name, object: WindowIdentity(pid: owner, element: element))
            } else {
                NotificationCenter.default.post(name: windowActivity, object: nil)
            }
        }, &result) == .success, let observer = result else { return }
        activityObservers[pid] = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        nonisolated(unsafe) let registration = observer
        // A slow app must not block scans or focused title reads during registration.
        registrations.async { [weak self] in
            let app = AXUIElementCreateApplication(pid)
            var complete = true
            for event in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
                          kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                          kAXWindowMovedNotification, kAXWindowResizedNotification,
                          kAXUIElementDestroyedNotification, kAXTitleChangedNotification] {
                let status = AXObserverAddNotification(registration, app, event as CFString, nil)
                if status == .cannotComplete {
                    Task { @MainActor in
                        guard self?.activityObservers[pid] === registration else { return }
                        self?.removeObserver(pid)
                    }
                    return
                }
                if status != .success { complete = false }
            }
            if complete {
                Task { @MainActor in
                    guard self?.activityObservers[pid] === registration else { return }
                    self?.subscribedApps.insert(pid)
                }
            }
        }
    }

    private func refresh() {
        guard refreshTimer != nil, !visualsPaused else { return }
        let trusted = AXIsProcessTrusted()
        if isTrusted != trusted { isTrusted = trusted }
        guard trusted else {
            observeWindowActivity(in: [])
            inventory.clear()
            sharedOrder = SharedWindowOrder()
            desktopWindows.removeAll()
            fastHidden.removeAll()
            pendingDesktopToggle = nil
            isDesktopShown = false
            fitted.removeAll()
            lastWindowFit = nil
            if !windows.isEmpty { publishWindows() }
            return
        }
        // Batch animations can leave AX lists incomplete longer than the
        // inventory's retention interval. Completion requests a fresh scan.
        guard !changingDesktop else { return }
        guard !scanning else {
            shouldRescan = true
            return
        }

        scanning = true
        let generation = desktopGeneration
        let version = directoryVersion
        scanner.async { [weak self, displays, spaces, inventory, directory] in
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let listing: AppDirectory
            if let directory, ProcessInfo.processInfo.systemUptime - directory.timestamp < WindowPolling.idleInterval,
               frontPID.map({ directory.names[$0] != nil }) ?? true {
                listing = directory
            } else {
                let apps = Self.runningApps()
                let names = Dictionary(apps.map {
                    ($0.processIdentifier, $0.localizedName ?? "Window")
                }, uniquingKeysWith: { first, _ in first })
                listing = AppDirectory(names: names, ids: Self.applicationIDs(apps), order: apps.map(\.processIdentifier))
            }
            let candidates = listing.order.map { AppSnapshot(pid: $0, isFrontmost: $0 == frontPID) }
            let result = Self.scan(candidates, displays: displays, taskbar: (spaces, inventory))
            let stillCurrent = result.spaces.active == WindowSpaces.current().active
            Task { @MainActor in
                guard let self else { return }
                self.scanning = false
                guard self.refreshTimer != nil else { return }
                if self.directoryVersion == version { self.directory = listing }
                if self.isTrusted && !self.changingDesktop && generation == self.desktopGeneration {
                    if stillCurrent {
                        self.appIDs = listing.ids
                        self.reconcile(result, names: listing.names)
                    } else {
                        self.checkSpaces(notification: true)
                    }
                }
                if self.shouldRescan {
                    self.shouldRescan = false
                    self.refresh()
                }
            }
        }
    }

    private func reconcile(_ result: ScanResult, names: [pid_t: String]) {
        guard !result.spaces.active.isEmpty else { return }
        if !spaces.active.isEmpty && spaces.active != result.spaces.active { invalidateDesktop() }
        if spaces != result.spaces { spaces = result.spaces }
        desktopWindows = desktopWindows.filter { spaces.known.contains($0.key) }
        if !shouldRescan {
            for space in spaces.active {
                desktopWindows[space]?.discardQuitApps { names[$0.pid] != nil }
                desktopWindows[space]?.cancelIfChanged(open: result.confirmedOpen[space] ?? [])
            }
            let canRestore = hasRestore
            if isDesktopShown != canRestore { isDesktopShown = canRestore }
        }
        let visibleApps = Set(names.keys.filter { isVisibleApp($0) })
        if refreshTimer != nil { observeWindowActivity(in: visibleApps) }
        inventory.reconcile(result.windows, spaces: spaces, unreachable: result.unreachable, at: ProcessInfo.processInfo.systemUptime,
                            running: visibleApps, surviving: result.surviving)
        appNames = names
        icons = icons.filter { names[$0.key] != nil }
        publishWindows()
        fitFocusedWindow(result.windows)
        if let queued = pendingDesktopToggle, !shouldRescan {
            pendingDesktopToggle = nil
            toggleDesktop(preparePreviews: queued)
        }
    }

    private func fitFocusedWindow(_ windows: [WindowSnapshot<WindowIdentity>]) {
        fitted = fitted.filter { inventory.contains($0.key) }
        guard BarOptions.fitEnabled, let focused = windows.first(where: { $0.isFocused && !$0.isMinimized }),
              !spaces.fullScreen.contains(focused.space), let frame = focused.frame,
              let displayID = DisplayLayout.display(for: frame, among: displays),
              let display = displays.first(where: { $0.id == displayID })
        else {
            lastWindowFit = nil
            return
        }

        let previous = fitted[focused.identity]
        let original = previous.flatMap { $0.target == frame ? $0.original : nil } ?? frame
        guard let target = DisplayLayout.fittedFrame(original, in: display.usableBounds, layout: layout) else {
            fitted[focused.identity] = nil
            lastWindowFit = nil
            return
        }
        guard target != frame else { lastWindowFit = nil; return }
        let fit = WindowFit(identity: focused.identity, frame: frame, target: target, layout: layout)
        guard fit != lastWindowFit else { return }
        lastWindowFit = fit
        fitted[focused.identity] = (original, target)
        applyFit(fit, retries: 2)
    }

    private func applyFit(_ fit: WindowFit, retries: Int) {
        actions.async { [weak self] in
            let result = Self.applyWindowFit(fit)
            guard result == .success || result == .cannotComplete || result == nil else { return }
            // Zoom can overwrite an accepted AX resize. Recheck off the main thread
            // after the animation, only while the same fit is still pending.
            Task { @MainActor in
                if result == nil || retries == 0 {
                    // A confirmed fit can be overwritten later. Let a timed-out app recover
                    // on a future scan, but don't loop if it continually rejects the size.
                    if result == .cannotComplete { try? await Task.sleep(for: .seconds(WindowPolling.idleInterval)) }
                    if result != .success, self?.lastWindowFit == fit { self?.lastWindowFit = nil }
                    return
                }
                try? await Task.sleep(for: .milliseconds(retries == 2 ? 220 : 450))
                guard let self, self.lastWindowFit == fit, self.layout == fit.layout,
                      self.isTrusted, !self.changingDesktop else { return }
                self.applyFit(fit, retries: retries - 1)
            }
        }
    }

    nonisolated private static func applyWindowFit(_ fit: WindowFit) -> AXError? {
        guard BarOptions.fitEnabled, fit.layout == BarLayout(defaults: .standard) else { return .attributeUnsupported }
        let window = fit.identity.element
        let app = AXUIElementCreateApplication(fit.identity.pid)
        let focused: AXUIElement? = attribute(app, kAXFocusedWindowAttribute)
        guard let focused, CFEqual(focused, window),
              NSRunningApplication(processIdentifier: fit.identity.pid)?.isActive == true else { return .cannotComplete }
        guard let frame = windowFrame(window) else { return .cannotComplete }
        // Never undo a manual resize or reapply an already successful adjustment.
        guard frame == fit.frame else { return nil }

        let subrole: String? = attribute(window, kAXSubroleAttribute)
        let fullscreen: Bool? = attribute(window, "AXFullScreen")
        guard subrole == kAXStandardWindowSubrole, fullscreen != true else { return .attributeUnsupported }
        func resize(_ size: CGSize) -> AXError {
            var size = size
            guard let value = AXValueCreate(.cgSize, &size) else { return .illegalArgument }
            return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
        // Shrink before moving down and move up before expanding.
        let shrinking = fit.target.height < fit.frame.height
        if shrinking {
            let result = resize(fit.target.size)
            guard result == .success else { return result }
        }
        if fit.target.origin != fit.frame.origin {
            var point = fit.target.origin
            guard let value = AXValueCreate(.cgPoint, &point) else { return .illegalArgument }
            let result = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            if result != .success {
                if shrinking { _ = resize(fit.frame.size) }
                return result
            }
        }
        return fit.target.height > fit.frame.height ? resize(fit.target.size) : .success
    }

    private func isVisibleApp(_ pid: pid_t) -> Bool {
        visibility.showsWindows(for: appIDs[pid])
    }

    func panelContent(display: CGDirectDisplayID, space: WindowSpaces.ID?) -> (windows: [ShelfWindow], slots: WindowSlots) {
        guard let space, spaces.desktop(on: display).map(spaces.barID) != spaces.barID(space) else {
            if showsAllDisplays { return (sharedButtons, slots) }
            return (taskWindows.filter { $0.displayID == display }, slots)
        }
        let saved = inventory.savedWindows(on: spaces.barID(space), names: appNames, displays: displays).filter {
            $0.isConfirmed && !replacedWindows.contains($0.id) && appNames[$0.pid] != nil && isVisibleApp($0.pid)
        }
        let combined = spaces.incomingWindows(on: display, activeWindows: taskWindows, saved: saved)
        if showsAllDisplays {
            var incoming = sharedOrder
            let buttons = incoming.arrange(combined, displays: displays)
            return (buttons, WindowSlots(ordered: buttons))
        }
        return (saved.filter { $0.displayID == display }, WindowSlots(windows: combined, displays: displays))
    }

    private func publishWindows() {
        let next = inventory.windows(names: appNames, displays: displays, onActiveSpace: { [spaces] key in
            spaces.origins.isEmpty || spaces.active.contains(key.space)
        }).filter { window in
            if layout.fullScreen == .hidden, let display = window.displayID,
               let active = spaces.desktop(on: display), spaces.fullScreen.contains(active) { return false }
            return isVisibleApp(window.pid)
        }
        updateButtons(next)
        guard windows != next else { return }
        // A changing song title or terminal clock should not keep the fast timer running.
        if refreshTimer != nil && !windows.elementsEqual(next, by: {
            $0.id == $1.id && $0.isMinimized == $1.isMinimized && $0.isFocused == $1.isFocused
        }) {
            updatePolling(activity: true)
        }
        windows = next
    }

    private func updateButtons(_ inventoryWindows: [ShelfWindow]) {
        var hidden = Set<UInt64>()
        for bundle in Set(representedPlayers.values) {
            guard appIDs.values.filter({ $0 == bundle }).count == 1 else { continue }
            let matches = inventoryWindows.filter { $0.isConfirmed && appIDs[$0.pid] == bundle }
            if matches.count == 1, let window = matches.first, window.onActiveSpace { hidden.insert(window.id) }
        }
        if replacedWindows != hidden { replacedWindows = hidden }
        let next = hidden.isEmpty ? inventoryWindows : inventoryWindows.filter { !hidden.contains($0.id) }
        let nextSlots: WindowSlots
        if showsAllDisplays {
            inventory.pruneSharedOrder(&sharedOrder)
            sharedButtons = sharedOrder.arrange(next, displays: displays)
            nextSlots = WindowSlots(ordered: sharedButtons)
        } else {
            sharedButtons = []
            nextSlots = WindowSlots(windows: next, displays: displays)
        }
        if slots != nextSlots { slots = nextSlots }
    }

    nonisolated private static func scan(_ apps: [AppSnapshot], displays: [ShelfDisplay],
                                         taskbar: (spaces: WindowSpaces, inventory: SpaceInventory<WindowIdentity>)? = nil) -> ScanResult {
        let current = WindowSpaces.current()
        // Show Desktop omits the taskbar inventory so it only acts on physically active desktops.
        var result = ScanResult(spaces: taskbar.map { $0.inventory.resolve(current, after: $0.spaces) } ?? current)
        let eligible = result.spaces.buttonSpaces
        var observed = [pid_t: Set<CGWindowID>]()
        var hidden = Set<pid_t>()
        for app in apps {
            let isHidden = NSRunningApplication(processIdentifier: app.pid)?.isHidden == true
            if isHidden {
                guard taskbar != nil else { continue }
                hidden.insert(app.pid)
            }
            let appElement = AXUIElementCreateApplication(app.pid)
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)
            if status == .cannotComplete {
                result.unreachable.insert(app.pid)
                continue
            }
            guard status == .success, let windows = value as? [AXUIElement] else { continue }
            let focused: AXUIElement? = app.isFrontmost ? attribute(appElement, kAXFocusedWindowAttribute) : nil
            for window in windows {
                let number = WindowSpaces.windowID(window)
                let memberships = number.map(WindowSpaces.spaces(for:)) ?? []
                if result.spaces != .fallback && eligible.isDisjoint(with: memberships) { continue }
                let role: String? = attribute(window, kAXRoleAttribute)
                let subrole: String? = attribute(window, kAXSubroleAttribute)
                if let number, role != nil { observed[app.pid, default: []].insert(number) }
                guard role == kAXWindowRole else { continue }
                if let subrole, subrole != kAXStandardWindowSubrole,
                   subrole != kAXDialogSubrole, subrole != kAXUnknownSubrole { continue }

                let frame = windowFrame(window)
                let display = memberships.count > 1 ? DisplayLayout.display(for: frame, among: displays) : nil
                guard let space = result.spaces.owner(of: memberships, display: display,
                                                      includeFullScreen: taskbar != nil) else { continue }
                let title: String? = attribute(window, kAXTitleAttribute)
                let minimized: Bool? = attribute(window, kAXMinimizedAttribute)
                let identity = WindowIdentity(pid: app.pid, element: window, number: number, space: space)
                // A failed AX read is not proof that the user restored a window.
                if !isHidden && minimized == false { result.confirmedOpen[space, default: []].insert(identity) }
                result.windows.append(WindowSnapshot(
                    identity: identity,
                    title: title.flatMap { $0.isEmpty ? nil : $0 },
                    frame: frame,
                    isMinimized: isHidden || (minimized ?? false),
                    isFocused: current.active.contains(space) && focused.map { CFEqual($0, window) } == true,
                    space: space, isFullScreen: current.fullScreen.contains(space)
                ))
            }
        }
        // Some apps remove their windows from AXWindows while hidden. Keep only
        // live handles still assigned to the same desktop so clicks can restore them.
        if let inventory = taskbar?.inventory, !hidden.isEmpty {
            let found = Set(result.windows.map(\.identity))
            for key in inventory.hiddenWindows(in: result.spaces, pids: hidden) where !found.contains(key) {
                guard let id = key.number, observed[key.pid]?.contains(id) != true,
                      WindowSpaces.windowID(key.element) == id, WindowSpaces.spaces(for: id).contains(key.space)
                else { continue }
                result.windows.append(WindowSnapshot(identity: key, title: nil, frame: nil, isMinimized: true,
                                                     isFocused: false, space: key.space))
            }
        }
        // AXWindows can omit every window on the inactive side of the pair.
        // Keep only known handles whose WindowServer membership still matches.
        if let inventory = taskbar?.inventory, !result.spaces.origins.isEmpty || !inventory.lastScan.origins.isEmpty {
            let found = Set(result.windows.map(\.identity))
            let linked = inventory.linkedWindows(in: result.spaces, excluding: result.unreachable)
            for (bar, cached, minimized) in linked where !found.contains(cached) {
                guard apps.contains(where: { $0.pid == cached.pid }), let number = cached.number,
                      observed[cached.pid]?.contains(number) != true,
                      WindowSpaces.windowID(cached.element) == number else { continue }
                let memberships = WindowSpaces.spaces(for: number)
                var owner = result.spaces.linkedSpace(for: number, memberships: memberships, previous: bar)
                // On exit fs_wid disappears before the desktop membership returns.
                if owner == nil, memberships.isEmpty, inventory.lastScan.fullScreen.contains(cached.space) {
                    owner = current.fullScreen.contains(cached.space) ? cached.space : bar
                }
                guard let space = owner, eligible.contains(space) else { continue }
                var key = cached
                key.space = space
                result.windows.append(WindowSnapshot(identity: key, title: nil, frame: nil,
                                                     isMinimized: minimized, isFocused: false,
                                                     space: space, isFullScreen: current.fullScreen.contains(space)))
            }
        }
        if let taskbar {
            let ordered = taskbar.inventory.orderedWindows(in: result.spaces)
            let absent = ordered.subtracting(result.windows.compactMap { $0.identity.nativeWindow })
            if !absent.isEmpty {
                result.surviving = survivingWindows(absent)
            }
        }
        return result
    }

    nonisolated private static func survivingWindows(_ absent: Set<NativeWindow>) -> Set<NativeWindow> {
        // Core Graphics expects raw window IDs in a CFArray without object callbacks.
        var ids = absent.map { UnsafeRawPointer(bitPattern: UInt($0.number)) }
        guard let query = CFArrayCreate(nil, &ids, ids.count, nil),
              let list = CGWindowListCreateDescriptionFromArray(query) as? [[String: Any]] else {
            return absent
        }
        var surviving = Set<NativeWindow>()
        for item in list {
            guard let pid = item[kCGWindowOwnerPID as String] as? pid_t,
                  let number = item[kCGWindowNumber as String] as? CGWindowID else { continue }
            let window = NativeWindow(pid: pid, number: number)
            if absent.contains(window) { surviving.insert(window) }
        }
        return surviving
    }

    nonisolated private static func attribute<Value>(_ element: AXUIElement, _ name: String) -> Value? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? Value
    }

    nonisolated private static func windowFrame(_ window: AXUIElement) -> CGRect? {
        let positionValue: AXValue? = attribute(window, kAXPositionAttribute)
        let sizeValue: AXValue? = attribute(window, kAXSizeAttribute)
        guard let positionValue, let sizeValue else { return nil }
        return frame(position: positionValue, size: sizeValue)
    }

    nonisolated private static func frame(position: AnyObject, size dimensions: AnyObject) -> CGRect? {
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID() else { return nil }
        let positionValue = position as! AXValue
        let sizeValue = dimensions as! AXValue
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }
}

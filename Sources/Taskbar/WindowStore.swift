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

private struct WindowFit: Equatable {
    let identity: WindowIdentity
    let frame: CGRect
    let target: CGRect
    let layout: BarLayout
}

struct DesktopRestore<Window: Hashable & Sendable>: Sendable {
    private struct Target: Sendable {
        let window: Window
        let appID: String?
        let presentationOnly: Bool

        func allowed(in visibility: AppVisibility) -> Bool {
            if visibility.isPresenting { return appID.map(visibility.includes) == true }
            return !presentationOnly
        }
    }

    private var saved: [Target] = []
    private var expectedOpen: Set<Window> = []

    mutating func beginShowDesktop(open: Set<Window>, minimized: [Window], appID: (Window) -> String?) {
        expectedOpen = open
        // Never downgrade a window deferred from an earlier Show Desktop.
        saved.removeAll { $0.presentationOnly }
        let deferred = Set(saved.map(\.window))
        for window in minimized where !deferred.contains(window) {
            guard let id = appID(window) else { continue }
            saved.append(Target(window: window, appID: id, presentationOnly: true))
        }
    }

    mutating func record(_ window: Window, appID: String?) {
        expectedOpen.remove(window)
        saved.removeAll { $0.window == window }
        saved.append(Target(window: window, appID: appID, presentationOnly: false))
    }

    @discardableResult
    mutating func cancelIfChanged(open: Set<Window>) -> Bool {
        guard !saved.isEmpty, !open.isSubset(of: expectedOpen) else { return false }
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

    func hasTargets(in visibility: AppVisibility) -> Bool {
        saved.contains { $0.allowed(in: visibility) }
    }

    mutating func restore(in visibility: AppVisibility, needsRetry: (Window) -> Bool) {
        saved.removeAll { target in
            guard target.allowed(in: visibility), !needsRetry(target.window) else { return false }
            expectedOpen.insert(target.window)
            return true
        }
    }

    mutating func finishRestore(in visibility: AppVisibility) {
        saved.removeAll { $0.presentationOnly && !$0.allowed(in: visibility) }
    }
}

extension WindowSpaces {
    func hasTargets<Key>(_ records: [ID: DesktopRestore<Key>], in visibility: AppVisibility) -> Bool {
        active.contains { records[$0]?.hasTargets(in: visibility) == true }
    }

    func restore<Key>(_ records: inout [ID: DesktopRestore<Key>], in visibility: AppVisibility,
                      needsRetry: (Key, ID) -> Bool) {
        for space in active {
            records[space]?.restore(in: visibility) { needsRetry($0, space) }
        }
    }
}

@MainActor
final class WindowStore: ObservableObject {
    // Capture previews immediately, even when a window minimizes before its button appears.
    @Published private(set) var windows: [ShelfWindow] = []
    var taskWindows: [ShelfWindow] { windows.filter(\.isConfirmed) }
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
    #endif

    private let spaceReader = DispatchQueue(label: "io.taskbar.spaces", qos: .userInitiated)
    private var spaceProbe: UInt64 = 0
    private var pendingSpaceChange = false
    private let scanner = DispatchQueue(label: "io.taskbar.window-scan", qos: .userInitiated)
    private let actions = DispatchQueue(label: "io.taskbar.window-actions", qos: .userInitiated)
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
    private var pendingToggle: Task<Void, Never>?
    private var minimizeTimeout: Task<Void, Never>?
    private typealias Restores = [WindowSpaces.ID: DesktopRestore<WindowIdentity>]
    private var desktopWindows: Restores = [:]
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
                .sink { [weak self] _ in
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
        cancelPendingToggle()
        if let key = inventory.identity(for: window.id), spaces.fullScreen.contains(key.space) {
            raise(window)
            return
        }
        guard window.isFocused, BarOptions.previewsEnabled, CGPreflightScreenCaptureAccess() else {
            act(on: window, toggleMinimize: true)
            return
        }
        pendingToggle = Task { [weak self] in
            await rememberPreview(window)
            guard !Task.isCancelled else { return }
            self?.finishPreparingToMinimize(window)
        }
        minimizeTimeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            self?.finishPreparingToMinimize(window)
        }
    }

    private func cancelPendingToggle() {
        pendingToggle?.cancel()
        pendingToggle = nil
        minimizeTimeout?.cancel()
        minimizeTimeout = nil
    }

    private func finishPreparingToMinimize(_ window: ShelfWindow) {
        cancelPendingToggle()
        act(on: window, toggleMinimize: true, requireFocus: true)
    }

    func raise(_ window: ShelfWindow) {
        cancelPendingToggle()
        act(on: window, toggleMinimize: false)
    }

    func quit(_ window: ShelfWindow) {
        cancelPendingToggle()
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
        let restoring = isDesktopShown
        if restoring {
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
        let savedWindows = desktopWindows
        actions.async { [weak self, visibility, spaces, displays] in
            var remaining = savedWindows
            var uncertain: [(WindowIdentity, String?, WindowSpaces.ID)] = []
            // A manual restore can beat the next background scan.
            let apps = Self.runningApps()
            let scan = Self.scan(apps.map { AppSnapshot(pid: $0.processIdentifier, isFrontmost: false) }, displays: displays)
            guard scan.spaces.active == spaces.active, self?.restoreCancelled.load(ordering: .relaxed) == false else {
                self?.finishDesktop(remaining, spaces: spaces, restoring: false, visibility: visibility, retries: 0)
                return
            }
            for space in spaces.active {
                remaining[space]?.cancelIfChanged(open: scan.confirmedOpen[space] ?? [])
            }
            let undo = restoring && spaces.hasTargets(remaining, in: visibility)
            if undo {
                spaces.restore(&remaining, in: visibility) { self?.needsDesktopRestore($0, space: $1) ?? true }
            } else {
                let frames = Self.visibleWindowFrames()
                let ids = Self.applicationIDs(apps)
                let open = scan.windows.filter { !$0.isMinimized }
                for space in spaces.active {
                    let local = scan.windows.filter { $0.space == space }
                    let minimized = local.filter(\.isMinimized).map(\.identity)
                    let visible = local.filter { !$0.isMinimized }.map(\.identity)
                    remaining[space, default: DesktopRestore()].beginShowDesktop(open: Set(visible), minimized: minimized) { ids[$0.pid] }
                }
                let targets = Dictionary(grouping: open, by: { $0.identity.pid })
                for (pid, windows) in targets {
                    let appID = ids[pid]
                    let openFrames = windows.compactMap(\.frame)
                    for window in windows {
                        let identity = window.identity
                        guard let bounds = window.frame, let onScreen = frames[pid],
                              Self.canShowDesktop(bounds, open: openFrames, visible: onScreen),
                              Self.attribute(identity.element, kAXMinimizedAttribute) == false,
                              self?.restoreCancelled.load(ordering: .relaxed) == false,
                              Self.isCurrent(identity, space: window.space) else { continue }
                        let result = AXUIElementSetAttributeValue(identity.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                        switch result {
                        case .success:
                            remaining[window.space]?.record(identity, appID: appID)
                        case .cannotComplete:
                            // An AX timeout can still leave a Dock animation in flight.
                            uncertain.append((identity, appID, window.space))
                        default:
                            break
                        }
                    }
                }
            }
            // Let the Dock settle before a queued press reads minimized state.
            self?.actions.asyncAfter(deadline: .now() + .milliseconds(350)) { [weak self, remaining, uncertain] in
                guard let self else { return }
                var finished = remaining
                for (identity, appID, space) in uncertain {
                    if Self.attribute(identity.element, kAXMinimizedAttribute) == true {
                        finished[space]?.record(identity, appID: appID)
                    }
                }
                self.finishDesktop(finished, spaces: spaces, restoring: undo, visibility: visibility, retries: 4)
            }
        }
    }

    // Large batches can time out while the target app animates earlier windows.
    // Retry only unresolved targets, yielding the action queue between passes.
    nonisolated private func finishDesktop(_ saved: Restores, spaces: WindowSpaces, restoring: Bool,
                                           visibility: AppVisibility, retries: Int) {
        var remaining = saved
        if restoring && !restoreCancelled.load(ordering: .relaxed) {
            spaces.restore(&remaining, in: visibility) { needsDesktopRestore($0, space: $1) }
            if retries > 0 && spaces.hasTargets(remaining, in: visibility) {
                actions.asyncAfter(deadline: .now() + .milliseconds(350)) { [weak self, remaining] in
                    self?.finishDesktop(remaining, spaces: spaces, restoring: true, visibility: visibility, retries: retries - 1)
                }
                return
            }
        }
        Task { @MainActor [weak self, remaining] in
            guard let self else { return }
            self.desktopWindows = remaining
            if restoring && !self.restoreCancelled.load(ordering: .relaxed) {
                for space in spaces.active { self.desktopWindows[space]?.finishRestore(in: self.visibility) }
            }
            if self.restoreCancelled.load(ordering: .relaxed) { self.desktopWindows[0] = nil }
            self.isDesktopShown = self.hasRestore
            self.changingDesktop = false
            self.refresh()
        }
    }

    nonisolated private static func isCurrent(_ window: WindowIdentity, space: WindowSpaces.ID) -> Bool {
        let now = WindowSpaces.current()
        guard now.active.contains(space) else { return false }
        if now == .fallback { return true }
        guard let id = WindowSpaces.windowID(window.element) else { return false }
        return WindowSpaces.spaces(for: id).contains(space)
    }

    nonisolated private func needsDesktopRestore(_ window: WindowIdentity, space: WindowSpaces.ID) -> Bool {
        guard !restoreCancelled.load(ordering: .relaxed) else { return true }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(window.element, kAXMinimizedAttribute as CFString, &value)
        if result == .cannotComplete { return NSRunningApplication(processIdentifier: window.pid)?.isTerminated == false }
        guard result == .success, value as? Bool == true else { return false }
        // The user can switch modes or uncheck this app during the AX read.
        guard !restoreCancelled.load(ordering: .relaxed) else { return true }
        guard Self.isCurrent(window, space: space) else { return true }
        return !Self.setMinimized(false, on: window)
    }

    nonisolated private static func visibleWindowFrames() -> [pid_t: [CGRect]] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        var frames: [pid_t: [CGRect]] = [:]
        for item in list as? [[String: Any]] ?? [] {
            guard item[kCGWindowLayer as String] as? Int == 0,
                  let pid = item[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { continue }
            frames[pid, default: []].append(frame)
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
                guard (minimized ?? item.isMinimized) == item.isMinimized,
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
        cancelPendingToggle()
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

    private func act(on window: ShelfWindow, toggleMinimize: Bool, requireFocus: Bool = false) {
        guard hasWindow(window.id), let identity = inventory.identity(for: window.id) else { return }
        actionError = nil
        actions.async { [weak self, spaces] in
            let result = Self.performAction(on: identity, spaces: spaces, toggleMinimize: toggleMinimize, requireFocus: requireFocus)
            Task { @MainActor in
                guard let result else {
                    self?.refresh()
                    return
                }
                let verb = result.minimized ? "minimize" : "switch to"
                self?.finishAction(result.succeeded, error: "Couldn’t \(verb) the window.")
            }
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
        on identity: WindowIdentity, spaces: WindowSpaces, toggleMinimize: Bool, requireFocus: Bool
    ) -> (succeeded: Bool, minimized: Bool)? {
        guard let app = NSRunningApplication(processIdentifier: identity.pid), !app.isTerminated else { return nil }

        let element = identity.element
        let appElement = AXUIElementCreateApplication(identity.pid)
        let minimized: Bool? = attribute(element, kAXMinimizedAttribute)
        func isTargetFocused() -> Bool {
            guard app.isActive else { return false }
            let focused: AXUIElement? = attribute(appElement, kAXFocusedWindowAttribute)
            return focused.map { CFEqual($0, element) } == true
        }
        if spaces.active.contains(identity.space), minimized == false && isTargetFocused() {
            if toggleMinimize {
                var settable = DarwinBoolean(false)
                if AXUIElementIsAttributeSettable(element, kAXMinimizedAttribute as CFString, &settable) == .success,
                   settable.boolValue {
                    guard isCurrent(identity, space: identity.space) else { return nil }
                    return (setMinimized(true, on: identity), true)
                }
            }
            return (true, false)
        }

        guard !requireFocus, isOnBar(identity, spaces: spaces) else { return nil }
        if app.isHidden { _ = app.unhide() }
        if minimized == true, !setMinimized(false, on: identity) { return (false, false) }
        _ = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = app.activate()
        let status = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        if status == .success { return (true, false) }
        // Some dialogs become the focused window on activation but don't implement AXRaise.
        if isTargetFocused() { return (true, false) }
        Thread.sleep(forTimeInterval: 0.15)
        return (isTargetFocused(), false)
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
        guard !visualsPaused else { return }
        let trusted = AXIsProcessTrusted()
        if isTrusted != trusted { isTrusted = trusted }
        guard trusted else {
            observeWindowActivity(in: [])
            inventory.clear()
            sharedOrder = SharedWindowOrder()
            desktopWindows.removeAll()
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
        actions.async { [weak self] in
            guard Self.applyWindowFit(fit) == .cannotComplete else { return }
            Task { @MainActor in
                if self?.lastWindowFit == fit { self?.lastWindowFit = nil }
            }
        }
    }

    nonisolated private static func applyWindowFit(_ fit: WindowFit) -> AXError {
        guard BarOptions.fitEnabled, fit.layout == BarLayout(defaults: .standard) else { return .attributeUnsupported }
        let window = fit.identity.element
        let app = AXUIElementCreateApplication(fit.identity.pid)
        let focused: AXUIElement? = attribute(app, kAXFocusedWindowAttribute)
        guard let focused, CFEqual(focused, window),
              NSRunningApplication(processIdentifier: fit.identity.pid)?.isActive == true,
              windowFrame(window) == fit.frame else { return .cannotComplete }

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
            $0.isConfirmed && appNames[$0.pid] != nil && isVisibleApp($0.pid)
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
        guard windows != next else { return }
        // A changing song title or terminal clock should not keep the fast timer running.
        if refreshTimer != nil && !windows.elementsEqual(next, by: {
            $0.id == $1.id && $0.isMinimized == $1.isMinimized && $0.isFocused == $1.isFocused
        }) {
            updatePolling(activity: true)
        }
        windows = next
    }

    nonisolated private static func scan(_ apps: [AppSnapshot], displays: [ShelfDisplay],
                                         taskbar: (spaces: WindowSpaces, inventory: SpaceInventory<WindowIdentity>)? = nil) -> ScanResult {
        let current = WindowSpaces.current()
        // Show Desktop omits the taskbar inventory so it only acts on physically active desktops.
        var result = ScanResult(spaces: taskbar.map { $0.inventory.resolve(current, after: $0.spaces) } ?? current)
        let eligible = result.spaces.buttonSpaces
        var observed = [pid_t: Set<CGWindowID>]()
        for app in apps {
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
                if minimized == false { result.confirmedOpen[space, default: []].insert(identity) }
                result.windows.append(WindowSnapshot(
                    identity: identity,
                    title: title.flatMap { $0.isEmpty ? nil : $0 },
                    frame: frame,
                    isMinimized: minimized ?? false,
                    isFocused: current.active.contains(space) && focused.map { CFEqual($0, window) } == true,
                    space: space, isFullScreen: current.fullScreen.contains(space)
                ))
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

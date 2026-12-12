import AppKit
import ApplicationServices
import Combine
import OSLog

private let windowLog = Logger(subsystem: "io.taskbar.app", category: "Windows")

private struct WindowIdentity: WindowIdentifier, Sendable {
    let pid: pid_t
    // The SDK imports the opaque AX handle without Sendable. Keep the handle
    // immutable and serialize preview reads and actions on the same queue.
    nonisolated(unsafe) let element: AXUIElement

    static func == (left: Self, right: Self) -> Bool {
        left.pid == right.pid && CFEqual(left.element, right.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(CFHash(element))
    }
}

private struct AppSnapshot {
    let pid: pid_t
    let isFrontmost: Bool
}

private struct ScanResult {
    var windows: [WindowSnapshot<WindowIdentity>] = []
    var unreachable: Set<pid_t> = []
}

private struct WindowFit: Equatable {
    let identity: WindowIdentity
    let frame: CGRect
    let size: CGSize
}

@MainActor
final class WindowStore: ObservableObject {
    @Published private(set) var windows: [ShelfWindow] = []
    @Published private(set) var slots = WindowSlots(windows: [], displays: [])
    @Published private(set) var primaryDisplayID = CGMainDisplayID()
    @Published private(set) var isTrusted = AXIsProcessTrusted()
    @Published private(set) var actionError: String?
    @Published private(set) var isDesktopShown = false
    @Published private(set) var changingDesktop = false

    private let scanner = DispatchQueue(label: "io.taskbar.window-scan", qos: .userInitiated)
    private let actions = DispatchQueue(label: "io.taskbar.window-actions", qos: .userInitiated)
    private var workspaceSubscriptions: Set<AnyCancellable> = []
    private var refreshTimer: Timer?
    private var scanning = false
    private var readingPreview = false
    private var shouldRescan = false
    private var inventory = WindowInventory<WindowIdentity>()
    private var appNames: [pid_t: String] = [:]
    private var appIDs: [pid_t: String] = [:]
    private var hiddenAppIDs: Set<String> = []
    private var icons: [pid_t: NSImage] = [:]
    private var displays: [ShelfDisplay] = []
    private var shelfHeight: CGFloat = 0
    private var lastWindowFit: WindowFit?
    private var pendingToggle: Task<Void, Never>?
    private var minimizeTimeout: Task<Void, Never>?
    private var desktopWindows: [WindowIdentity] = []

    func start() {
        _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.35)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification
        ] {
            workspace.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &workspaceSubscriptions)
        }
        let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        refresh()
    }

    func stop() {
        cancelPendingToggle()
        refreshTimer?.invalidate()
        refreshTimer = nil
        workspaceSubscriptions.removeAll()
    }

    func setDisplays(_ displays: [ShelfDisplay], shelfHeight: CGFloat) {
        self.displays = displays
        primaryDisplayID = displays.first(where: \.isPrimary)?.id ?? displays.first?.id ?? CGMainDisplayID()
        self.shelfHeight = shelfHeight
        publishWindows()
        refresh()
    }

    func setHiddenApps(_ ids: Set<String>) {
        cancelPendingToggle()
        hiddenAppIDs = ids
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
        guard isTrusted, !changingDesktop else { return }
        cancelPendingToggle()
        changingDesktop = true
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
        guard isTrusted else { changingDesktop = false; return }
        let savedWindows = desktopWindows
        actions.async { [weak self] in
            let remaining: [WindowIdentity]
            if restoring {
                remaining = savedWindows.filter { Self.needsDesktopRestore($0) }
            } else {
                let frames = Self.visibleWindowFrames()
                let apps = NSWorkspace.shared.runningApplications.compactMap { app -> AppSnapshot? in
                    guard app.activationPolicy == .regular, frames[app.processIdentifier] != nil else { return nil }
                    return AppSnapshot(pid: app.processIdentifier, isFrontmost: false)
                }
                let targets = Dictionary(grouping: Self.scan(apps).windows.filter { !$0.isMinimized }, by: { $0.identity.pid })
                remaining = targets.flatMap { pid, windows in
                    windows.compactMap { window in
                        let identity = window.identity
                        guard let bounds = window.frame, let onScreen = frames[pid],
                              onScreen.contains(where: { Self.sameFrame($0, bounds) }),
                              !windows.contains(where: { other in
                                  other.identity != identity && other.frame.map { Self.sameFrame($0, bounds) } == true
                              }),
                              Self.attribute(identity.element, kAXMinimizedAttribute) == false,
                              Self.setMinimized(true, on: identity) else { return nil }
                        return identity
                    }
                }
            }
            Task { @MainActor in
                guard let self else { return }
                self.changingDesktop = false
                self.desktopWindows = remaining
                self.isDesktopShown = !self.desktopWindows.isEmpty
                self.refresh()
            }
        }
    }

    nonisolated private static func needsDesktopRestore(_ window: WindowIdentity) -> Bool {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(window.element, kAXMinimizedAttribute as CFString, &value)
        if result == .cannotComplete { return NSRunningApplication(processIdentifier: window.pid)?.isTerminated == false }
        return result == .success && value as? Bool == true && !setMinimized(false, on: window)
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

    nonisolated private static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 &&
        abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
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
                    displayID: item.displayID, isMinimized: item.isMinimized, isFocused: false
                ))
            }
        }
        guard !Task.isCancelled, inventory.identity(for: id) == identity, hasWindow(id) else { return nil }
        return target
    }

    func moveWindow(_ id: UInt64, by offset: Int, on display: CGDirectDisplayID) {
        let windowIDs = windows.filter { $0.displayID == display }.map(\.id)
        guard let from = windowIDs.firstIndex(of: id) else { return }
        let to = min(max(from + offset, 0), windowIDs.count - 1)
        guard to != from else { return }
        inventory.move(id, relativeTo: windowIDs[to], after: to > from)
        publishWindows()
    }

    func close(_ window: ShelfWindow) {
        cancelPendingToggle()
        guard hasWindow(window.id), let identity = inventory.identity(for: window.id) else { return }
        actionError = nil
        actions.async { [weak self] in
            let element = identity.element
            let button: AXUIElement? = Self.attribute(element, kAXCloseButtonAttribute)
            let result = button.map { AXUIElementPerformAction($0, kAXPressAction as CFString) }
            Task { @MainActor in
                self?.finishAction(result == .success, error: "Couldn’t close the window.")
            }
        }
    }

    private func act(on window: ShelfWindow, toggleMinimize: Bool, requireFocus: Bool = false) {
        guard hasWindow(window.id), let identity = inventory.identity(for: window.id) else { return }
        actionError = nil
        actions.async { [weak self] in
            let result = Self.performAction(on: identity, toggleMinimize: toggleMinimize, requireFocus: requireFocus)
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

    nonisolated private static func performAction(
        on identity: WindowIdentity, toggleMinimize: Bool, requireFocus: Bool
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
        if minimized == false && isTargetFocused() {
            if toggleMinimize {
                var settable = DarwinBoolean(false)
                if AXUIElementIsAttributeSettable(element, kAXMinimizedAttribute as CFString, &settable) == .success,
                   settable.boolValue {
                    return (setMinimized(true, on: identity), true)
                }
            }
            return (true, false)
        }

        if requireFocus { return nil }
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

    private func refresh() {
        let trusted = AXIsProcessTrusted()
        if isTrusted != trusted { isTrusted = trusted }
        guard trusted else {
            inventory.clear()
            lastWindowFit = nil
            if !windows.isEmpty { publishWindows() }
            return
        }
        guard !scanning else {
            shouldRescan = true
            return
        }

        let workspace = NSWorkspace.shared
        let thisPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = workspace.frontmostApplication?.processIdentifier
        let apps = workspace.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != thisPID && !$0.isTerminated
        }
        let candidates = apps.map {
            AppSnapshot(pid: $0.processIdentifier, isFrontmost: $0.processIdentifier == frontPID)
        }
        let names = Dictionary(apps.map {
            ($0.processIdentifier, $0.localizedName ?? "Window")
        }, uniquingKeysWith: { first, _ in first })
        let ids = Dictionary(apps.compactMap { app -> (pid_t, String)? in
            guard let id = app.bundleIdentifier ?? app.bundleURL?.standardizedFileURL.path else { return nil }
            return (app.processIdentifier, id)
        }, uniquingKeysWith: { first, _ in first })

        scanning = true
        scanner.async { [weak self] in
            let result = Self.scan(candidates)
            Task { @MainActor in
                guard let self else { return }
                self.scanning = false
                if self.isTrusted {
                    self.appIDs = ids
                    self.reconcile(result, names: names)
                }
                if self.shouldRescan {
                    self.shouldRescan = false
                    self.refresh()
                }
            }
        }
    }

    private func reconcile(_ result: ScanResult, names: [pid_t: String]) {
        let visibleApps = names.keys.filter { isVisibleApp($0) }
        inventory.reconcile(result.windows, unreachable: result.unreachable, at: ProcessInfo.processInfo.systemUptime,
                            running: Set(visibleApps))
        appNames = names
        icons = icons.filter { names[$0.key] != nil }
        publishWindows()
        fitFocusedWindow(result.windows)
    }

    private func fitFocusedWindow(_ windows: [WindowSnapshot<WindowIdentity>]) {
        guard BarOptions.fitEnabled, let focused = windows.first(where: { $0.isFocused && !$0.isMinimized }),
              let frame = focused.frame,
              let displayID = DisplayLayout.display(for: frame, among: displays),
              let display = displays.first(where: { $0.id == displayID }),
              let size = DisplayLayout.sizeAboveShelf(frame, in: display.usableBounds, shelfHeight: shelfHeight)
        else {
            lastWindowFit = nil
            return
        }

        let fit = WindowFit(identity: focused.identity, frame: frame, size: size)
        guard fit != lastWindowFit else { return }
        lastWindowFit = fit
        actions.async { [weak self] in
            guard Self.applyWindowFit(fit) == .cannotComplete else { return }
            Task { @MainActor in
                if self?.lastWindowFit == fit { self?.lastWindowFit = nil }
            }
        }
    }

    nonisolated private static func applyWindowFit(_ fit: WindowFit) -> AXError {
        guard BarOptions.fitEnabled else { return .attributeUnsupported }
        let window = fit.identity.element
        let app = AXUIElementCreateApplication(fit.identity.pid)
        let focused: AXUIElement? = attribute(app, kAXFocusedWindowAttribute)
        guard let focused, CFEqual(focused, window),
              NSRunningApplication(processIdentifier: fit.identity.pid)?.isActive == true,
              windowFrame(window) == fit.frame else { return .cannotComplete }

        let subrole: String? = attribute(window, kAXSubroleAttribute)
        let fullscreen: Bool? = attribute(window, "AXFullScreen")
        guard subrole == kAXStandardWindowSubrole, fullscreen != true else { return .attributeUnsupported }
        var size = fit.size
        guard let value = AXValueCreate(.cgSize, &size) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }

    private func isVisibleApp(_ pid: pid_t) -> Bool {
        appIDs[pid].map { !hiddenAppIDs.contains($0) } ?? true
    }

    private func publishWindows() {
        let next = inventory.windows(names: appNames, displays: displays).filter { isVisibleApp($0.pid) }
        let nextSlots = WindowSlots(windows: next, displays: displays)
        if slots != nextSlots { slots = nextSlots }
        if windows != next { windows = next }
    }

    nonisolated private static func scan(_ apps: [AppSnapshot]) -> ScanResult {
        var result = ScanResult()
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
                let role: String? = attribute(window, kAXRoleAttribute)
                let subrole: String? = attribute(window, kAXSubroleAttribute)
                guard role == kAXWindowRole else { continue }
                if let subrole, subrole != kAXStandardWindowSubrole,
                   subrole != kAXDialogSubrole, subrole != kAXUnknownSubrole { continue }

                let title: String? = attribute(window, kAXTitleAttribute)
                let minimized: Bool? = attribute(window, kAXMinimizedAttribute)
                result.windows.append(WindowSnapshot(
                    identity: WindowIdentity(pid: app.pid, element: window),
                    title: title.flatMap { $0.isEmpty ? nil : $0 },
                    frame: windowFrame(window),
                    isMinimized: minimized ?? false,
                    isFocused: focused.map { CFEqual($0, window) } ?? false
                ))
            }
        }
        return result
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

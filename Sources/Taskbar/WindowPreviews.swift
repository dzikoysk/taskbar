import AppKit
import Combine
import ScreenCaptureKit
import SwiftUI

@MainActor
final class WindowPreviews {
    private var windowID: UInt64?
    private var pending: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?
    private var panel: NSPanel?
    private var menuObserver: AnyCancellable?
    private var windowObserver: AnyCancellable?
    private var preferenceObserver: AnyCancellable?
    private var retryTimer: AnyCancellable?
    private var warmup: Task<Void, Never>?
    private var attemptedAt: [UInt64: TimeInterval] = [:]
    private var cachedIDs: Set<UInt64> = []
    private var captures: [UInt64: Task<CGImage?, Never>] = [:]
    private let saved = NSCache<NSNumber, CGImage>()
    private var captureWasAllowed = false
    private var captureGeneration: UInt64 = 0
    private var panelShowsImage = false

    init(store: WindowStore) {
        saved.countLimit = 48
        saved.totalCostLimit = 32 * 1024 * 1024
        menuObserver = NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.dismiss() }
        preferenceObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: RunLoop.main)
            .map { _ in BarOptions.previewsEnabled }
            .removeDuplicates()
            .sink { [weak self] _ in _ = self?.checkCaptureAccess() }
        windowObserver = store.$windows.receive(on: RunLoop.main).sink { [weak self, weak store] _ in
            guard let self, let store else { return }
            if let id = self.windowID, !store.hasWindow(id) { self.dismiss() }
            self.warmMissingPreviews(store)
        }
        retryTimer = Timer.publish(every: 3, on: .main, in: .common).autoconnect().sink { [weak self, weak store] _ in
            if let store { self?.warmMissingPreviews(store) }
        }
    }

    private func warmMissingPreviews(_ store: WindowStore, retryImmediately: Bool = false) {
        guard checkCaptureAccess() else { return }
        let windows = store.windows
        let ids = Set(windows.map(\.id))
        let now = ProcessInfo.processInfo.systemUptime
        attemptedAt = attemptedAt.filter { ids.contains($0.key) }
        for id in cachedIDs.subtracting(ids) { saved.removeObject(forKey: NSNumber(value: id)) }
        cachedIDs.formIntersection(ids)
        guard warmup == nil else { return }
        let missing = windows.filter {
            !$0.isMinimized && $0.frame != nil && savedImage(for: $0.id) == nil &&
                (retryImmediately || (attemptedAt[$0.id].map { now - $0 >= 15 } ?? true))
        }
        guard !missing.isEmpty else { return }
        let batch = (missing.filter(\.isFocused) + missing.filter { !$0.isFocused }).prefix(12)
        warmup = Task { [weak self, weak store] in
            guard let self, let store else { return }
            defer { self.warmup = nil }
            for window in batch {
                guard !Task.isCancelled, self.checkCaptureAccess() else { break }
                guard store.hasWindow(window.id) else { continue }
                guard self.savedImage(for: window.id) == nil else { continue }
                guard self.captures[window.id] != nil || self.captures.count < 2 else { break }
                self.attemptedAt[window.id] = now
                await self.remember(window, store: store, onScreenOnly: true)
            }
        }
    }

    static func openCaptureSettings() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func show(_ window: ShelfWindow, icon: NSImage, above shelf: NSPanel, store: WindowStore) {
        _ = checkCaptureAccess()
        if windowID == window.id, panel != nil {
            dismissal?.cancel()
            return
        }
        dismiss()
        guard NSEvent.pressedMouseButtons == 0 else { return }
        windowID = window.id
        let anchor = NSEvent.mouseLocation.x
        pending = Task { [weak self, weak shelf] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let shelf, shelf.frame.contains(NSEvent.mouseLocation),
                  let hovered = store.windows.first(where: { $0.id == window.id }) else { return }
            let allowed = self?.checkCaptureAccess() == true
            var preview = allowed ? self?.savedImage(for: hovered.id) : nil
            var showingSavedPreview = preview != nil
            if allowed, !hovered.isMinimized {
                if let fresh = await self?.remember(hovered, store: store) {
                    preview = fresh
                    showingSavedPreview = false
                }
            }
            guard !Task.isCancelled, shelf.frame.contains(NSEvent.mouseLocation),
                  let latest = store.windows.first(where: { $0.id == hovered.id }) else { return }
            let stillAllowed = self?.checkCaptureAccess() == true
            if !stillAllowed {
                preview = nil
                showingSavedPreview = false
            }

            let detail: String
            if !BarOptions.previewsEnabled {
                detail = "Thumbnails are off in Taskbar Settings"
            } else if !stillAllowed {
                detail = "Right-click to enable window previews"
            } else if latest.isMinimized {
                detail = "Window minimized"
            } else {
                detail = "Preview unavailable for this window"
            }
            self?.present(latest, icon: icon, image: preview, showingSavedPreview: showingSavedPreview, detail: detail,
                          anchor: anchor, above: shelf, store: store)
        }
    }

    func prepareToMinimize(_ window: ShelfWindow, store: WindowStore) async {
        if checkCaptureAccess(), savedImage(for: window.id) == nil { await remember(window, store: store) }
    }

    func prepareToShowDesktop(_ store: WindowStore) async {
        guard checkCaptureAccess() else { return }
        let deadline = ContinuousClock.now + .milliseconds(650)
        await waitForWarmup(until: deadline)
        guard ContinuousClock.now < deadline, !Task.isCancelled else { return }
        warmMissingPreviews(store, retryImmediately: true)
        await waitForWarmup(until: deadline)
    }

    private func waitForWarmup(until deadline: ContinuousClock.Instant) async {
        while warmup != nil && ContinuousClock.now < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    @discardableResult
    private func remember(_ window: ShelfWindow, store: WindowStore, onScreenOnly: Bool = false) async -> CGImage? {
        let id = window.id
        guard !Task.isCancelled, checkCaptureAccess() else { return nil }
        if let existing = captures[id] { return await existing.value }
        guard captures.count < 2 else { return nil }
        let generation = captureGeneration
        let job = Task<CGImage?, Never> { [weak self, weak store] in
            guard let self else { return nil }
            defer { self.captures[id] = nil }
            guard let store, let target = await store.previewTarget(for: id),
                  let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
                  await store.previewTarget(for: id) == target,
                  let frame = target.frame, self.checkCaptureAccess(), generation == self.captureGeneration else { return nil }
            let peers = store.windows.filter { $0.id != id && $0.pid == target.pid && !$0.isMinimized }
            let overlapping = peers.filter { $0.frame.map { PreviewWindowMatch.framesMatch(frame, $0) } == true }
            guard !overlapping.contains(where: { $0.title == target.title }) else { return nil }
            let uniqueTitle = !peers.contains { $0.title == target.title }
            guard let image = await Self.capture(target, content: content, onScreenOnly: onScreenOnly,
                                                 allowsTitleBarDifference: uniqueTitle, requiresTitle: !overlapping.isEmpty),
                  store.hasWindow(id), self.checkCaptureAccess(), generation == self.captureGeneration else { return nil }
            self.saved.setObject(image, forKey: NSNumber(value: id), cost: image.bytesPerRow * image.height)
            self.cachedIDs.insert(id)
            return image
        }
        captures[id] = job
        return await job.value
    }

    private func savedImage(for id: UInt64) -> CGImage? {
        saved.object(forKey: NSNumber(value: id))
    }

    private func checkCaptureAccess() -> Bool {
        let allowed = BarOptions.previewsEnabled && CGPreflightScreenCaptureAccess()
        if captureWasAllowed && !allowed {
            warmup?.cancel()
            captures.values.forEach { $0.cancel() }
            captureGeneration &+= 1
            saved.removeAllObjects()
            attemptedAt.removeAll()
            cachedIDs.removeAll()
            if panelShowsImage { dismiss() }
        }
        captureWasAllowed = allowed
        return allowed
    }

    func leave(_ id: UInt64) {
        guard windowID == id else { return }
        guard panel != nil else { dismiss(); return }
        scheduleDismissal(for: id)
    }

    func dismiss() {
        self.windowID = nil
        pending?.cancel()
        pending = nil
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
        panelShowsImage = false
    }

    private func scheduleDismissal(for id: UInt64) {
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.windowID == id,
                  self.panel?.frame.contains(NSEvent.mouseLocation) != true else { return }
            self.dismiss()
        }
    }

    private func present(
        _ window: ShelfWindow, icon: NSImage, image: CGImage?, showingSavedPreview: Bool, detail: String,
        anchor: CGFloat, above shelf: NSPanel, store: WindowStore
    ) {
        guard let usable = shelf.screen?.visibleFrame else { return }
        let hasMedia = SpotifyControls.isAvailable(for: window.pid)
        let size = CGSize(width: min(268, usable.width), height: (image == nil ? 64 : 184) + (hasMedia ? 50 : 0))
        let left = min(max(anchor - size.width / 2, usable.minX), usable.maxX - size.width)
        let bottom = min(shelf.frame.maxY + 6, usable.maxY - size.height)
        let frame = CGRect(x: left, y: bottom, width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .ignoresCycle, .fullScreenNone]
        panel.setAccessibilityLabel("Window preview")
        let content = VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(nsImage: icon).resizable().frame(width: 17, height: 17)
                Text(window.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if showingSavedPreview {
                    Text("Last preview").font(.caption2).foregroundStyle(.secondary)
                }
                Button { [weak self] in
                    store.close(window)
                    self?.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(ShelfButtonStyle())
                .accessibilityLabel("Close Window")
                .help("Close \(window.title)")
            }
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if hasMedia { SpotifyControls(pid: window.pid) }
        }
        .padding(9)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .foregroundStyle(.white)
        .background { ShelfBackground(cornerRadius: 10) }
        .contentShape(.rect)
        .onHover { [weak self] over in
            guard self?.windowID == window.id else { return }
            if over { self?.dismissal?.cancel() }
            else { self?.scheduleDismissal(for: window.id) }
        }
        .environment(\.colorScheme, .dark)
        panel.contentView = PreviewContentView(rootView: content)
        self.panel = panel
        panelShowsImage = image != nil
        panel.orderFrontRegardless()
    }

    private static func capture(
        _ window: ShelfWindow, content: SCShareableContent, onScreenOnly: Bool,
        allowsTitleBarDifference: Bool, requiresTitle: Bool
    ) async -> CGImage? {
        let candidates = content.windows.compactMap { candidate -> PreviewWindowCandidate? in
            guard let owner = candidate.owningApplication, owner.processID == window.pid,
                  candidate.windowLayer == 0 || candidate.title == window.title else { return nil }
            return PreviewWindowCandidate(id: candidate.windowID, pid: owner.processID, title: candidate.title, frame: candidate.frame)
        }
        guard let id = PreviewWindowMatch.find(window, in: candidates, allowsTitleBarDifference: allowsTitleBarDifference,
                                              requiresTitle: requiresTitle),
              let source = content.windows.first(where: { $0.windowID == id }),
              !source.frame.isEmpty, !onScreenOnly || source.isOnScreen else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let configuration = SCStreamConfiguration()
        let scale = min(1.0, 512 / max(source.frame.width, source.frame.height))
        configuration.width = max(1, Int(source.frame.width * scale))
        configuration.height = max(1, Int(source.frame.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

private final class PreviewContentView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

import AppKit
import Combine
import ScreenCaptureKit
import SwiftUI

@MainActor
final class WindowPreviews {
    private var windowID: UInt64?
    private weak var sourcePanel: NSPanel?
    private var pending: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?
    private var panel: NSPanel?
    func isShowing(on screen: NSScreen?) -> Bool {
        panel?.isVisible == true && panel?.screen == screen
    }
    private var mediaObserver: AnyCancellable?
    private var menuObserver: AnyCancellable?
    private var windowObserver: AnyCancellable?
    private var preferenceObserver: AnyCancellable?
    private var retryTimer: AnyCancellable?
    private let store: WindowStore
    private let extensions: ExtensionStore
    private lazy var cache = PreviewCache { [weak self] window, previous in
        await self?.capture(window, previousID: previous)
    }
    @MainActor private final class WindowList {
        let content: SCShareableContent
        init(_ content: SCShareableContent) { self.content = content }
    }
    private var listing: Task<WindowList?, Never>?
    private var captureWasAllowed = false
    private var panelShowsImage = false

    init(store: WindowStore, extensions: ExtensionStore) {
        self.extensions = extensions
        self.store = store
        mediaObserver = extensions.$plugins
            .map { $0.compactMapValues(\.mediaTarget) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.dismiss() }
        menuObserver = NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.dismiss() }
        preferenceObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: RunLoop.main)
            .map { _ in BarOptions.previewsEnabled }
            .removeDuplicates()
            .sink { [weak self] _ in self?.warmMissingPreviews() }
        windowObserver = store.$windows.combineLatest(store.$visualsPaused)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self else { return }
                if let id = self.windowID, !self.store.hasWindow(id) { self.dismiss() }
                self.warmMissingPreviews()
            }
    }

    private func warmMissingPreviews() {
        guard !store.visualsPaused else {
            retryTimer = nil
            cache.pause()
            dismiss()
            return
        }
        let allowed = checkCaptureAccess()
        if allowed { cache.update(store.windows, retaining: store.pendingPreviewIDs) }
        guard BarOptions.previewsEnabled, !store.windows.isEmpty else {
            retryTimer = nil
            return
        }
        guard retryTimer == nil else { return }
        retryTimer = Timer.publish(every: 3, tolerance: 0.3, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self, self.checkCaptureAccess(), self.cache.needsRetry(self.store.windows) else { return }
            self.cache.update(self.store.windows, retaining: self.store.pendingPreviewIDs)
        }
    }

    static func openCaptureSettings() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func show(_ window: ShelfWindow, icon: NSImage, above shelf: NSPanel) {
        _ = checkCaptureAccess()
        if windowID == window.id, sourcePanel === shelf, panel != nil {
            dismissal?.cancel()
            return
        }
        dismiss()
        guard NSEvent.pressedMouseButtons == 0 else { return }
        windowID = window.id
        sourcePanel = shelf
        let anchor = NSEvent.mouseLocation.x
        pending = Task { [weak self, weak shelf] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, let shelf, shelf.frame.contains(NSEvent.mouseLocation),
                  let hovered = self.store.windows.first(where: { $0.id == window.id }) else { return }
            let allowed = self.checkCaptureAccess()
            let saved = allowed ? self.cache.frame(for: hovered.id) : nil
            var frame = saved
            if allowed && (!hovered.isMinimized || saved == nil) {
                self.present(hovered, icon: icon, image: saved?.image, showingSavedPreview: saved != nil,
                             detail: "Loading preview…", anchor: anchor, above: shelf)
                frame = await self.cache.request(hovered.id)
            }
            guard !Task.isCancelled, self.windowID == hovered.id,
                  let latest = self.store.windows.first(where: { $0.id == hovered.id }) else { return }
            let stillAllowed = self.checkCaptureAccess()
            guard !Task.isCancelled else { return }
            let preview = stillAllowed ? frame?.image : nil
            let showingSavedPreview = preview != nil && (latest.isMinimized || frame === saved)
            let detail: String
            if !BarOptions.previewsEnabled {
                detail = "Thumbnails are off in Taskbar Settings"
            } else if !stillAllowed {
                detail = "Right-click to enable window previews"
            } else if latest.isMinimized {
                detail = "Restore window to refresh preview"
            } else {
                detail = "Preview unavailable for this window"
            }
            self.present(latest, icon: icon, image: preview, showingSavedPreview: showingSavedPreview, detail: detail,
                          anchor: anchor, above: shelf, canRestore: latest.isMinimized && stillAllowed && preview == nil)
            if stillAllowed && preview == nil {
                // A later scan can recover a frame while the fallback panel is still open.
                self.cache.onFrame = { [weak self, weak shelf] id, recovered in
                    guard let self, let shelf, self.windowID == id, self.panel != nil,
                          let item = self.store.windows.first(where: { $0.id == id }), self.checkCaptureAccess() else { return }
                    self.cache.onFrame = nil
                    self.present(item, icon: icon, image: recovered.image, showingSavedPreview: item.isMinimized,
                                 detail: "", anchor: anchor, above: shelf)
                }
            }
        }
    }

    func prepareToMinimize(_ window: ShelfWindow) async {
        guard checkCaptureAccess(), cache.frame(for: window.id) == nil else { return }
        cache.update(store.windows, retaining: store.pendingPreviewIDs)
        _ = await cache.request(window.id)
    }

    func prepareToShowDesktop() async {
        guard checkCaptureAccess() else { return }
        let fast = UserDefaults.standard.bool(forKey: FastMinimize.key)
        await cache.prepareDesktop(store.windows, retaining: store.pendingPreviewIDs,
                                   fastMinimize: fast)
    }

    private func checkCaptureAccess() -> Bool {
        let allowed = store.isTrusted && BarOptions.previewsEnabled && CGPreflightScreenCaptureAccess()
        if captureWasAllowed && !allowed {
            listing?.cancel()
            listing = nil
            cache.clear()
            if panelShowsImage { dismiss() }
        }
        captureWasAllowed = allowed
        return allowed
    }

    func leave(_ id: UInt64, from shelf: NSPanel) {
        guard sourcePanel === shelf, windowID == id else { return }
        guard panel != nil else { dismiss(); return }
        scheduleDismissal(for: id)
    }

    func dismiss() {
        cache.onFrame = nil
        self.windowID = nil
        sourcePanel = nil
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
        anchor: CGFloat, above shelf: NSPanel, canRestore: Bool = false
    ) {
        guard let usable = shelf.screen?.visibleFrame else { return }
        let media = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier.flatMap { bundle in
            extensions.installed.compactMap(\.mediaTarget).first { $0.bundleID == bundle }
        }.map { MediaControls(destination: .desktop(window.pid, $0)) }
        let size = CGSize(width: min(268, usable.width), height: (image == nil ? 64 : 184) + (media == nil ? 0 : 50))
        let left = min(max(anchor - size.width / 2, usable.minX), usable.maxX - size.width)
        let bottom = BarLayout.popupY(for: shelf.frame, in: usable, height: size.height)
        let frame = CGRect(x: left, y: bottom, width: size.width, height: size.height)
        let panel = self.panel ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(frame, display: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        let overlay = shelf.collectionBehavior.contains(.canJoinAllApplications)
        panel.level = overlay ? .popUpMenu : .floating
        panel.collectionBehavior = overlay ? .taskbarOverlay : [.moveToActiveSpace, .ignoresCycle, .fullScreenNone]
        panel.setAccessibilityLabel("Window preview")
        let raiseWindow = { [weak self] in
            guard let self, self.windowID == window.id,
                  let latest = self.store.windows.first(where: { $0.id == window.id }) else { return }
            self.dismiss()
            self.store.raise(latest)
        }
        let content = WindowPreviewCard(title: window.title, icon: icon, image: image,
            showingSavedPreview: showingSavedPreview, detail: detail, canRestore: canRestore,
            media: media, raiseWindow: raiseWindow, closeWindow: { [weak self] in
                self?.store.close(window)
                self?.dismiss()
            })
        .padding(9)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(.rect)
        .onHover { [weak self, weak panel] over in
            guard self?.panel === panel, self?.windowID == window.id else { return }
            if over { self?.dismissal?.cancel() }
            else { self?.scheduleDismissal(for: window.id) }
        }
        .modifier(ShelfSurface(cornerRadius: 10))
        panel.contentView = PreviewContentView(rootView: content)
        self.panel = panel
        panelShowsImage = image != nil
        panel.orderFrontRegardless()
    }

    // Only batch requests that have already validated their AX target before
    // enumeration starts. Reusing an old list can swap two same-title windows.
    private func content() async -> SCShareableContent? {
        if let listing { return await listing.value?.content }
        let request = Task<WindowList?, Never> { [weak self] in
            try? await Task.sleep(for: .milliseconds(12))
            guard !Task.isCancelled else { return nil }
            self?.listing = nil
            guard let list = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            else { return nil }
            return WindowList(list)
        }
        listing = request
        return await request.value?.content
    }

    private func capture(_ window: ShelfWindow, previousID: CGWindowID?) async -> PreviewFrame? {
        guard !store.visualsPaused, checkCaptureAccess(), let target = await store.previewTarget(for: window.id),
              target.isMinimized == window.isMinimized, !Task.isCancelled,
              let content = await content(), !Task.isCancelled,
              await store.previewTarget(for: window.id) == target, !Task.isCancelled, checkCaptureAccess() else { return nil }
        let candidates = content.windows.compactMap { candidate -> PreviewWindowCandidate? in
            guard let owner = candidate.owningApplication, owner.processID == target.pid,
                  candidate.windowLayer == 0 || candidate.title == target.title else { return nil }
            return PreviewWindowCandidate(id: candidate.windowID, pid: owner.processID, title: candidate.title,
                                          frame: candidate.frame, isOnScreen: candidate.isOnScreen)
        }
        guard let id = target.captureID ?? PreviewWindowMatch.find(target, in: candidates, peers: store.windows, previousID: previousID),
              let source = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == target.pid }),
              !source.frame.isEmpty, source.isOnScreen || target.isMinimized || windowID == target.id else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let configuration = SCStreamConfiguration()
        let scale = min(1.0, 512 / max(source.frame.width, source.frame.height))
        configuration.width = max(1, Int(source.frame.width * scale))
        configuration.height = max(1, Int(source.frame.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
              !Task.isCancelled, store.hasWindow(window.id), checkCaptureAccess() else { return nil }
        return PreviewFrame(source: id, image: image)
    }
}

private final class PreviewContentView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct WindowPreviewCard: View {
    let title: String
    let icon: NSImage
    let image: CGImage?
    let showingSavedPreview: Bool
    let detail: String
    let canRestore: Bool
    let media: MediaControls?
    let raiseWindow: () -> Void
    let closeWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Button(action: raiseWindow) {
                    HStack(spacing: 7) {
                        Image(nsImage: icon).resizable().frame(width: 17, height: 17)
                        Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 0)
                        if showingSavedPreview {
                            Text("Last preview").font(.caption2).foregroundStyle(.secondary)
                        }
                    }.frame(height: 22).contentShape(.rect)
                }.buttonStyle(.plain)
                Button(action: closeWindow) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(ShelfButtonStyle())
                .accessibilityLabel("Close Window")
                .help("Close \(title)")
            }
            Button(action: raiseWindow) {
                Group {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Text(detail).font(.caption).foregroundStyle(canRestore ? Color.accentColor : .secondary)
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show \(title)")
            media
        }
    }
}

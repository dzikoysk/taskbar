import AppKit
import ApplicationServices
import Combine
import SwiftUI

enum AppDisplayMode: String, CaseIterable {
    case windows = "Show windows"
    case icon = "Always as icon"
    case excluded = "Exclude from taskbar"
}

struct AppVisibility: Equatable {
    var modes: [String: AppDisplayMode] = [:]
    var presentationIDs: Set<String> = []
    var isPresenting = false

    func includes(_ id: String) -> Bool {
        modes[id] != .excluded && (!isPresenting || presentationIDs.contains(id))
    }

    func showsWindows(for id: String?) -> Bool {
        guard let id else { return !isPresenting }
        return includes(id) && modes[id] != .icon
    }
}

struct ShelfApp: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let url: URL
    let bundleVersion: String?

    init(url: URL) {
        self.url = url.standardizedFileURL
        let bundle = Bundle(url: self.url)
        id = bundle?.bundleIdentifier ?? self.url.path
        bundleVersion = bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let displayName = FileManager.default.displayName(atPath: self.url.path)
        name = displayName.hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName
    }

    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }

    var menuIcon: NSImage {
        let image = icon.copy() as! NSImage
        image.size = NSSize(width: 16, height: 16)
        return image
    }
}

@MainActor
final class AppCatalog: ObservableObject {
    @Published private var installed: [ShelfApp] = []
    @Published var filesEnabled: Bool {
        didSet { defaults.set(filesEnabled, forKey: FileRouting.enabledKey) }
    }
    var apps: [ShelfApp] {
        filesEnabled ? installed : installed.filter { $0.id != FilesLauncher.identifier }
    }
    @Published private(set) var pinnedIDs: [String]
    @Published private(set) var quickAccessIDs: [String]
    @Published private(set) var visibility: AppVisibility
    @Published private(set) var isLoading = false
    @Published private(set) var launchError: String?
    @Published private(set) var transparentPins: [String: Bool]
    @Published private var trayOrder: [String]
    @Published private(set) var trayLogos: [String: Data]
    @Published private(set) var dockBadges: Set<String> = []

    private let defaults: UserDefaults
    private let pinKey = "pinnedApplicationIDs"
    private let quickAccessKey = "quickAccessApplicationIDs"
    private let modesKey = "applicationDisplayModes"
    private let presentationKey = "presentationMode"
    private let presentationAppsKey = "presentationApplicationIDs"
    private var launches: AnyCancellable?
    private var badgeTimer: AnyCancellable?
    private var readingBadges = false
    private weak var badgeWindows: WindowStore?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        filesEnabled = FileRouting(defaults).enabled
        transparentPins = defaults.dictionary(forKey: "transparentPins") as? [String: Bool] ?? [:]
        trayOrder = defaults.stringArray(forKey: "trayOrder") ?? []
        trayLogos = defaults.dictionary(forKey: "customTrayLogos") as? [String: Data] ?? [:]
        pinnedIDs = defaults.stringArray(forKey: pinKey) ?? ["com.apple.finder", "com.apple.systempreferences"]
        quickAccessIDs = defaults.stringArray(forKey: quickAccessKey) ??
            ["com.apple.ActivityMonitor", "com.apple.systempreferences", "com.apple.finder"]
        let saved = defaults.dictionary(forKey: modesKey) as? [String: String] ?? [:]
        visibility = AppVisibility(
            modes: saved.compactMapValues(AppDisplayMode.init(rawValue:)).filter { $0.value != .windows },
            presentationIDs: Set(defaults.stringArray(forKey: presentationAppsKey) ?? []),
            isPresenting: defaults.bool(forKey: presentationKey)
        )
        installed = customizedIDs.compactMap(Self.resolve)
        launches = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let url = app.bundleURL else { return }
                self.updateShortcut(for: ShelfApp(url: url))
            }
    }

    var modes: [String: AppDisplayMode] { visibility.modes }

    func setTrayLogo(_ png: Data?, for app: ShelfApp) {
        trayLogos[app.id] = png
        defaults.set(trayLogos, forKey: "customTrayLogos")
    }

    var customizedIDs: Set<String> {
        Set(pinnedIDs + quickAccessIDs).union(modes.keys).union(visibility.presentationIDs).union(trayLogos.keys).union(transparentPins.keys)
    }

    var isPresenting: Bool {
        get { visibility.isPresenting }
        set {
            visibility.isPresenting = newValue
            defaults.set(newValue, forKey: presentationKey)
            refreshBadges()
        }
    }

    var needsPresentationApps: Bool {
        isPresenting && !visibility.presentationIDs.contains(where: visibility.includes)
    }

    func setPresented(_ presented: Bool, for app: ShelfApp) {
        if presented {
            if !installed.contains(where: { $0.id == app.id }) { installed.append(app) }
            visibility.presentationIDs.insert(app.id)
        } else {
            visibility.presentationIDs.remove(app.id)
        }
        defaults.set(visibility.presentationIDs.sorted(), forKey: presentationAppsKey)
    }

    var unpinnedApps: [ShelfApp] {
        let shortcuts = Set(pinnedIDs + quickAccessIDs)
        return apps.filter { visibility.showsWindows(for: $0.id) && !shortcuts.contains($0.id) }
    }

    private func updateShortcut(for app: ShelfApp) {
        guard customizedIDs.contains(app.id) else { return }
        if let index = installed.firstIndex(where: { $0.id == app.id }) {
            if installed[index] != app { installed[index] = app }
        } else {
            installed.append(app)
        }
    }

    var pinnedApps: [ShelfApp] {
        let apps = self.apps
        let pins = pinnedIDs.filter(visibility.includes).compactMap { id in apps.first { $0.id == id } }
        let available = pins + apps.filter { modes[$0.id] == .icon && visibility.includes($0.id) && !pinnedIDs.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !trayOrder.isEmpty else { return available }
        let ordered = Set(trayOrder)
        return trayOrder.compactMap { id in available.first { $0.id == id } }
            + available.filter { !ordered.contains($0.id) }
    }

    func setTransparentPin(_ override: Bool?, for id: String) {
        transparentPins[id] = override
        defaults.set(transparentPins, forKey: "transparentPins")
    }

    func movePins(_ offsets: IndexSet, to target: Int) {
        var visible = pinnedApps.map(\.id)
        guard target <= visible.count, offsets.allSatisfy(visible.indices.contains) else { return }
        visible.move(fromOffsets: offsets, toOffset: target)
        // Keep hidden apps in their positions while editing a filtered tray.
        let shown = Set(visible)
        var reordered = visible.makeIterator()
        let existing = trayOrder.map { shown.contains($0) ? (reordered.next() ?? $0) : $0 }
        trayOrder = existing + Array(reordered)
        defaults.set(trayOrder, forKey: "trayOrder")
    }

    var quickAccessApps: [ShelfApp] {
        let apps = self.apps
        return quickAccessIDs.filter(visibility.includes).compactMap { id in apps.first { $0.id == id } }
    }

    func setMode(_ mode: AppDisplayMode, for app: ShelfApp) {
        if !installed.contains(where: { $0.id == app.id }) { installed.append(app) }
        visibility.modes[app.id] = mode == .windows ? nil : mode
        defaults.set(modes.mapValues(\.rawValue), forKey: modesKey)
        refreshBadges()
    }

    private static func resolve(_ id: String) -> ShelfApp? {
        if id.hasPrefix("/"), FileManager.default.fileExists(atPath: id) {
            return ShelfApp(url: URL(fileURLWithPath: id))
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map(ShelfApp.init)
    }

    func startBadgeUpdates(for store: WindowStore) {
        badgeWindows = store
        badgeTimer = store.$visualsPaused
            .map { paused -> AnyPublisher<Date, Never> in
                if paused { return Empty().eraseToAnyPublisher() }
                return Timer.publish(every: 2, tolerance: 0.2, on: .main, in: .common)
                    .autoconnect().prepend(Date()).eraseToAnyPublisher()
            }
            .switchToLatest()
            .sink { [weak self] _ in self?.refreshBadges() }
    }

    func stopBadgeUpdates() { badgeTimer = nil }

    private var windowAppIDs: Set<String> {
        guard let store = badgeWindows else { return [] }
        return Set(store.taskWindows.compactMap { store.applicationID(for: $0) })
    }

    #if TASKBAR_DESKTOP_CHECK
    func setTestBadges(_ ids: Set<String>, for store: WindowStore) {
        badgeWindows = store
        applyBadges(ids)
    }
    #endif

    private func applyBadges(_ read: Set<String>?) {
        guard !isPresenting else { return }
        let current = windowAppIDs.union(pinnedApps.map(\.id))
        let next = (read ?? dockBadges).intersection(current)
        if dockBadges != next { dockBadges = next }
    }

    private func refreshBadges() {
        if isPresenting {
            if !dockBadges.isEmpty { dockBadges = [] }
            return
        }
        guard !readingBadges else { return }
        let pins = pinnedApps
        let wanted = windowAppIDs.union(pins.map(\.id))
        guard !wanted.isEmpty, AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            if !dockBadges.isEmpty { dockBadges = [] }
            return
        }
        let pid = dock.processIdentifier
        let previous = dockBadges
        readingBadges = true
        Task { [weak self] in
            let read = await Task.detached(priority: .utility) {
                DockBadges.read(from: pid, for: wanted, pins: pins, previous: previous)
            }.value
            guard let self else { return }
            self.readingBadges = false
            self.applyBadges(read)
        }
    }

    func reload() {
        guard !isLoading else { return }
        isLoading = true
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleURL)
        Task {
            let scanned = await Task.detached(priority: .utility) { Self.scan(running: running) }.value
            var unique: [String: ShelfApp] = [:]
            let customized = customizedIDs
            let saved = installed.filter { customized.contains($0.id) }
            for app in scanned + saved where unique[app.id] == nil {
                unique[app.id] = app
            }
            let next = unique.values.sorted {
                let comparison = $0.name.localizedStandardCompare($1.name)
                return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
            }
            if installed != next { installed = next }
            isLoading = false
        }
    }

    func togglePin(_ app: ShelfApp) {
        if let index = pinnedIDs.firstIndex(of: app.id) {
            pinnedIDs.remove(at: index)
        } else {
            if !installed.contains(where: { $0.id == app.id }) { installed.append(app) }
            pinnedIDs.append(app.id)
        }
        defaults.set(pinnedIDs, forKey: pinKey)
    }

    func toggleQuickAccess(_ app: ShelfApp) {
        if let index = quickAccessIDs.firstIndex(of: app.id) {
            quickAccessIDs.remove(at: index)
        } else {
            if !installed.contains(where: { $0.id == app.id }) { installed.append(app) }
            quickAccessIDs.append(app.id)
        }
        defaults.set(quickAccessIDs, forKey: quickAccessKey)
    }

    func openFileBrowser(useFiles: Bool) {
        launchError = nil
        Task {
            do {
                try await FilesLauncher.openDirectory(.homeDirectory, useFiles: filesEnabled && useFiles)
            } catch {
                launchError = "Couldn’t open the Home folder."
            }
        }
    }

    func dismissLaunchError() { launchError = nil }

    private var launching = Set<String>()

    func launch(_ app: ShelfApp, onSuccess: @escaping () -> Void) {
        guard visibility.includes(app.id), filesEnabled || app.id != FilesLauncher.identifier else { return }
        launchError = nil
        guard launching.insert(app.id).inserted else { return }
        Task {
            defer { launching.remove(app.id) }
            do {
                let switched = await WindowStore.activateRemoteWindow(of: app)
                guard !Task.isCancelled, visibility.includes(app.id) else { return }
                if !switched {
                    if app.id == "com.apple.finder" {
                        try await FilesLauncher.openDirectory(.homeDirectory, useFiles: false)
                    } else {
                        _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
                    }
                }
                guard !Task.isCancelled else { return }
                onSuccess()
            } catch {
                if !Task.isCancelled, visibility.includes(app.id) { launchError = "Couldn’t launch the application." }
            }
        }
    }

    nonisolated private static func scan(running: [URL]) -> [ShelfApp] {
        let manager = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        ]
        let catalog = roots.flatMap { root -> [URL] in
            guard let entries = manager.enumerator(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { return [] }
            var applications: [URL] = []
            for case let url as URL in entries where url.pathExtension.lowercased() == "app" {
                if Bundle(url: url) != nil { applications.append(url) }
            }
            return applications
        }
        let bundled = FilesLauncher.application.map { [$0] } ?? []
        return (bundled + running + catalog)
            .filter { $0.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL }
            .map(ShelfApp.init)
    }
}

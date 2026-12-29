import SwiftUI
import Combine
import EventKit
import UserNotifications

struct InstalledExtension: Identifiable {
    let id: String
    let file: URL
    let source: String
    var enabled: Bool
    var allDisplays = false
    var present = false
    var manifest: ExtensionManifest?
    var item: ExtensionItem?
    var toolsRevision: UUID?
    var observed: Set<String> = []
    var log: [String] = []
    var error: String?
    var state: [String: String] = [:]
    var events: Set<String> = []
    var visible = false
    var requiredAccess: Set<String> {
        Set((manifest?.permissions ?? []).filter(ExtensionAccess.privileged))
    }
    var nextRun = Date.distantPast
    var name: String { manifest?.name ?? file.deletingPathExtension().lastPathComponent }
    var providesMedia: Bool { manifest?.permissions.contains("media:provide") == true }
    var hasBarControl: Bool {
        guard enabled, !providesMedia else { return false }
        if error != nil { return manifest != nil && !requiredAccess.contains("files:context") }
        guard let item else { return false }
        return !item.icon.isEmpty || !item.text.isEmpty || item.inline?.isEmpty == false
    }
    var mediaSession: MediaSession? {
        guard enabled, providesMedia, let track = item?.media else { return nil }
        return MediaSession(id: id, name: name, track: track, target: mediaTarget)
    }
    var mediaTarget: MediaTarget? { enabled ? manifest?.mediaTarget : nil }
    var builtIn: Bool { id.hasPrefix("builtin.") }
    var fileLabel: String { builtIn ? file.lastPathComponent : String(id.dropFirst("local.".count)) }
    var undeclared: Set<String> { observed.subtracting(manifest?.permissions ?? []) }
}

@MainActor
final class ExtensionStore: ObservableObject {
    // Keep old preference keys and placement when upgrading from native indicators.
    private static let legacyIndicators = [("builtin.codex", "showCodex"), ("builtin.claude", "showClaude")]
    static let defaultOrder = ["launcher", "windows", "media", "pins"] + legacyIndicators.map(\.0) + ["files", "sound", "clock"]
    static let nativeNames = ["launcher": "Applications", "windows": "Windows", "pins": "Pinned shortcuts",
                              "files": "Files", "media": "Media player", "sound": "Audio mixer", "clock": "Clock and calendar"]
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/taskbar/extensions")

    @Published private(set) var plugins: [String: InstalledExtension] = [:]
    @Published private(set) var order: [String]
    @Published var message: String?
    let directory: URL
    private let defaults: UserDefaults
    let closePanel = PassthroughSubject<String, Never>()
    var windowSnapshot: () -> String = { "[]" }
    var activateWindow: (String) -> Void = { _ in }
    private var shortcutMonitor: Any?
    private let mediaEvents = MediaEvents()
    private var calendarObserver: EKEventStore?
    private var started = false
    private var subscriptions = Set<AnyCancellable>()
    private var watches: [String: FileChanges] = [:]
    private let files = FileChanges()
    private var discovery: Task<Void, Never>?
    private var wakeup: AnyCancellable?
    private var rediscover = false
    private var removalRevision = 0
    private var jobs: [String: Task<Void, Never>] = [:]
    private lazy var browserChannel = BrowserChannel(host: true) { [weak self] in self?.handleBrowser($0) }
    private var browserContext: BrowserContext?
    private var browserRevision: UUID?
    private var subscribed = false
    private var waitingForTools = false
    private var lastContributions: [BrowserPlugin] = []
    private var lastTools: [BrowserPlugin] = []

    private var browserPlugins: [InstalledExtension] {
        installed.filter { $0.enabled && $0.requiredAccess.contains("files:context") }
    }

    private func syncBrowser() {
        guard started else { return }
        let plugins = browserPlugins
        if subscribed == plugins.isEmpty {
            subscribed = !plugins.isEmpty
            browserChannel.send(.subscribe(subscribed))
            if !subscribed { browserContext = nil; browserRevision = nil; lastTools = []; lastContributions = [] }
        }
        guard let revision = browserRevision else { return }
        var tools = plugins.compactMap { plugin -> BrowserPlugin? in
            guard plugin.toolsRevision == revision else { return nil }
            return plugin.item?.files.map { BrowserPlugin(id: plugin.id, name: plugin.name, tools: $0) }
        }
        if tools != lastContributions || (waitingForTools && plugins.allSatisfy({ $0.toolsRevision == revision })) {
            lastContributions = tools
            let initial = waitingForTools
            waitingForTools = false
            // Reserve room for the message envelope and JSON array delimiters.
            var remaining = BrowserChannel.maxBytes - 256
            tools = tools.filter { plugin in
                guard let size = try? JSONEncoder().encode(plugin).count, size < remaining else {
                    message = "Files output is too large to include " + plugin.name
                    return false
                }
                remaining -= size + 1
                return true
            }
            guard initial || tools != lastTools else { return }
            lastTools = tools
            browserChannel.send(.tools(revision, tools))
        }
    }

    private func handleBrowser(_ message: BrowserMessage?) {
        switch message {
        case .ready:
            browserChannel.send(.subscribe(subscribed))
            return
        case let .context(revision, context) where subscribed:
            browserContext = context
            browserRevision = revision
        case nil:
            browserContext = nil
            browserRevision = nil
        case let .action(revision, id, key, path):
            guard browserRevision == revision, let plugin = lastTools.first(where: { $0.id == id }),
                  (path == nil ? plugin.tools.buttons : plugin.tools.menu ?? []).contains(where: { $0.id == key }),
                  let data = try? JSONEncoder().encode(path) else { return }
            run(id, action: "ui:" + key, payload: String(decoding: data, as: UTF8.self), revision: revision)
            return
        default: return
        }
        lastTools = []
        lastContributions = []
        waitingForTools = true
        for plugin in browserPlugins {
            run(plugin.id, action: "event:browser")
        }
    }

    private struct Invocation: Equatable {
        let action: String
        let payload: String
        var revision: UUID?
    }
    private var pending: [String: ArraySlice<Invocation>] = [:]

    init(directory: URL = ExtensionStore.directory, defaults: UserDefaults = .standard) {
        self.directory = directory
        self.defaults = defaults
        let key = "extension.settings.builtin.spotify"
        var saved = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        for (old, field) in [("spotifyLikes", "likes"), ("spotifyAccentLikes", "accentLikes")] {
            if let value = defaults.object(forKey: old) as? Bool, saved[field] == nil {
                saved[field] = String(value)
                defaults.set(saved, forKey: key)
            }
        }
        order = defaults.stringArray(forKey: "barOrder") ?? Self.defaultOrder
        if !order.contains("files") {
            order.insert("files", at: order.firstIndex(of: "sound") ?? order.endIndex)
        }
        if !order.contains("media") {
            order.insert("media", at: order.firstIndex(of: "pins") ?? order.endIndex)
        }
    }

    var installed: [InstalledExtension] { order.compactMap { plugins[$0] } }
    var layoutControls: [String] {
        order.filter { Self.nativeNames[$0] != nil || plugins[$0]?.hasBarControl == true }
    }
    var mediaProviders: [InstalledExtension] { installed.filter { $0.enabled && $0.providesMedia } }
    var mediaSources: Set<String> { Set(mediaProviders.map(\.id)) }
    var leading: [String] { Array(order.prefix(while: { $0 != "windows" })) }
    var trailing: [String] { Array(order.drop(while: { $0 != "windows" }).dropFirst()) }

    func start() {
        guard !started else { return }
        started = true
        browserChannel.start()
        updateMediaObservers()
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, notification, event) in [
            (workspace, NSWorkspace.didActivateApplicationNotification, "apps"),
            (workspace, NSWorkspace.didLaunchApplicationNotification, "apps"),
            (workspace, NSWorkspace.didTerminateApplicationNotification, "apps"),
            (workspace, NSWorkspace.didWakeNotification, "wake"),
            (workspace, NSWorkspace.activeSpaceDidChangeNotification, "space"),
            (NotificationCenter.default, Notification.Name.EKEventStoreChanged, "calendar"),
            (NotificationCenter.default, Notification.Name.NSCalendarDayChanged, "day")
        ] {
            center.publisher(for: notification).receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.emit(event) }.store(in: &subscriptions)
        }
        discoverChanges()
    }

    func emit(_ event: String) {
        for plugin in installed where plugin.enabled && plugin.events.contains(event) {
            run(plugin.id, action: "event:" + event)
        }
    }

    private func updateMediaObservers() {
        guard started else { return }
        mediaEvents.sync(Array(plugins.values)) { [weak self] id, event, payload in
            guard let self, plugins[id]?.events.contains(event) == true else { return }
            run(id, action: "event:" + event, payload: payload)
        }
    }

    private func updateObservers() {
        updateMediaObservers()
        let events = Set(plugins.values.filter(\.enabled).flatMap(\.events))
        if events.contains("calendar") && EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            if calendarObserver == nil { calendarObserver = EKEventStore() }
        } else { calendarObserver = nil }
        if events.contains(where: { $0.hasPrefix("shortcut:") }) {
            if shortcutMonitor == nil {
                shortcutMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] key in
                    MainActor.assumeIsolated {
                        guard !key.isARepeat, let chord = Self.shortcut(key) else { return }
                        self?.emit("shortcut:" + chord)
                    }
                }
            }
        } else { removeShortcuts() }
    }

    private func removeShortcuts() {
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
    }

    static func shortcut(_ event: NSEvent) -> String? {
        let flags = event.modifierFlags
        guard flags.contains(.control) || flags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else { return nil }
        var modifiers: [String] = []
        if flags.contains(.control) { modifiers.append("ctrl") }
        if flags.contains(.option) { modifiers.append("alt") }
        if flags.contains(.shift) { modifiers.append("shift") }
        if flags.contains(.command) { modifiers.append("cmd") }
        return (modifiers + [key]).joined(separator: "+")
    }

    private func discoverChanges() {
        guard started else { return }
        guard discovery == nil else { rediscover = true; return }
        let revision = removalRevision
        discovery = Task { [weak self, directory] in
            let result = await Task.detached(priority: .utility) { Self.discover(directory) }.value
            guard !Task.isCancelled, let self else { return }
            discovery = nil
            if revision != removalRevision || rediscover {
                rediscover = false
                discoverChanges()
                return
            }
            var paths: Set<URL> = [directory]
            for script in result.scripts where script.id.hasPrefix("local.") {
                paths.insert(script.file)
                paths.insert(script.file.deletingLastPathComponent())
                paths.formUnion(script.dependencies)
            }
            // Close the gap between discovering a new path and subscribing to it.
            if files.watch(paths, changed: { [weak self] in self?.discoverChanges() }) {
                discoverChanges()
                return
            }
            update(result.scripts, localAvailable: result.localAvailable)
        }
    }

    func stop() {
        files.stop()
        discovery?.cancel()
        discovery = nil
        rediscover = false
        wakeup = nil
        started = false
        browserChannel.send(.subscribe(false))
        browserChannel.stop()
        subscribed = false
        browserRevision = nil
        browserContext = nil
        lastTools = []
        removeShortcuts()
        calendarObserver = nil
        subscriptions.removeAll()
        mediaEvents.stop()
        watches.values.forEach { $0.stop() }
        watches.removeAll()
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
        pending.removeAll()
    }

    private struct Script: Sendable {
        let id: String
        let file: URL
        let source: String
        let error: String?
        var dependencies: Set<URL> = []
    }

    private nonisolated static func discover(_ directory: URL) -> (scripts: [Script], localAvailable: Bool) {
        let local: [URL]?
        do {
            local = try FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
        } catch CocoaError.fileReadNoSuchFile {
            local = []
        } catch {
            local = nil
        }
        let bundled = (try? FileManager.default.contentsOfDirectory(at: ExtensionResources.directory,
            includingPropertiesForKeys: nil)) ?? []
        var files = bundled.filter { $0.pathExtension == "js" && !["starter.js", "runtime.js"].contains($0.lastPathComponent) }
            .sorted { $0.path < $1.path }.map { ("builtin." + $0.deletingPathExtension().lastPathComponent, $0) }
        for url in (local ?? []).sorted(by: { $0.path < $1.path }) {
            if url.pathExtension == "js" {
                files.append(("local." + url.lastPathComponent, url))
            } else if url.pathExtension == "taskbar",
                      let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      info.isDirectory == true, info.isSymbolicLink == false {
                files.append(("local." + url.lastPathComponent + "/index.js", url.appending(path: "index.js")))
            }
        }
        let scripts = files.map { id, file in
            var dependencies: Set<URL> = []
            do {
                let source = try ExtensionResources.source(file, id: id) { dependencies.insert($0) }
                return Script(id: id, file: file, source: source, error: nil, dependencies: dependencies)
            } catch {
                return Script(id: id, file: file, source: "", error: error.localizedDescription, dependencies: dependencies)
            }
        }
        return (scripts, local != nil)
    }

    private func cancel(_ id: String) {
        watches.removeValue(forKey: id)?.stop()
        jobs.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)
    }

    private func uninstall(_ id: String) {
        cancel(id)
        if plugins.removeValue(forKey: id)?.item?.published != nil { notifyConsumers(id) }
        updateObservers()
        defaults.removeObject(forKey: "extension.grants." + id)
        defaults.removeObject(forKey: enabledKey(id))
        defaults.removeObject(forKey: "extension.present." + id)
        defaults.removeObject(forKey: "extension.displays." + id)
    }

    struct Removal: Identifiable, Equatable {
        let id: String
        let target: URL
        fileprivate let fileNumber: UInt64
        var isProject: Bool { target.pathExtension == "taskbar" }
    }

    func removal(for id: String) throws -> Removal {
        guard let plugin = plugins[id], !plugin.builtIn else { throw ProjectError.unavailable }
        let project = plugin.fileLabel.hasSuffix("/index.js")
        let target = project ? plugin.file.deletingLastPathComponent() : plugin.file
        guard target.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              target.pathExtension == (project ? "taskbar" : "js") else { throw ProjectError.unavailable }
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
        guard attributes[.type] as? FileAttributeType == (project ? .typeDirectory : .typeRegular),
              let number = attributes[.systemFileNumber] as? UInt64 else { throw ProjectError.unavailable }
        return Removal(id: id, target: target, fileNumber: number)
    }

    func remove(_ item: Removal, moveToTrash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) throws {
        guard try removal(for: item.id) == item else { throw ProjectError.unavailable }
        try moveToTrash(item.target)
        removalRevision += 1
        uninstall(item.id)
        saveOrder(order.filter { $0 != item.id })
        schedule()
    }

    private func update(_ files: [Script], localAvailable: Bool) {
        var ids = Set(files.map(\.id))
        if !localAvailable { ids.formUnion(order.filter { $0.hasPrefix("local.") }) }
        for id in order where id.hasPrefix("local.") && !ids.contains(id) {
            uninstall(id)
        }
        // Keep the original local Git example and its repository trust settings in charge.
        let useBundledGit = localAvailable && !ids.contains("local.Git.taskbar/index.js")
        for file in files {
            let id = file.id
            let enabledByDefault = id == "builtin.spotify" || (id == "builtin.git" && useBundledGit)
            if let plugin = plugins[id], plugin.source == file.source, file.error == nil || file.error == plugin.error { continue }
            cancel(id)
            if plugins[id]?.item?.published != nil { notifyConsumers(id) }
            plugins[id] = InstalledExtension(id: id, file: file.file, source: file.source,
                enabled: (defaults.object(forKey: enabledKey(id)) as? Bool) ?? enabledByDefault,
                allDisplays: defaults.bool(forKey: "extension.displays." + id),
                present: defaults.bool(forKey: "extension.present." + id), error: file.error)
        }
        updateObservers()
        let available = Set(Self.nativeNames.keys).union(ids)
        var seen = Set<String>()
        var next = (order + Self.defaultOrder).filter { available.contains($0) && seen.insert($0).inserted }
        for file in files where seen.insert(file.id).inserted {
            next.insert(file.id, at: next.firstIndex(of: "sound") ?? next.endIndex)
        }
        saveOrder(next)
        schedule()
    }

    private func schedule() {
        syncBrowser()
        wakeup = nil
        for plugin in installed where jobs.count < ExtensionWorker.concurrency && jobs[plugin.id] == nil {
            if plugin.manifest == nil {
                if plugin.error == nil { run(plugin.id, action: "inspect") }
            } else if plugin.enabled && plugin.nextRun <= Date() {
                run(plugin.id, action: "render")
            }
        }
        // Each completing job schedules the next waiting extension.
        guard jobs.count < ExtensionWorker.concurrency, let due = installed.lazy.filter({
            $0.enabled && $0.manifest != nil && self.jobs[$0.id] == nil
        }).map(\.nextRun).min(), due != .distantFuture else { return }
        wakeup = Just(()).delay(for: .seconds(max(0.05, due.timeIntervalSinceNow)), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.schedule() }
    }

    private func enabledKey(_ id: String) -> String {
        Self.legacyIndicators.first { $0.0 == id }?.1 ?? "extension.enabled." + id
    }

    func setEnabled(_ enabled: Bool, id: String, approving: Set<String> = []) {
        guard var plugin = plugins[id] else { return }
        if enabled {
            guard plugin.manifest != nil, plugin.builtIn || plugin.requiredAccess == approving else { return }
            defaults.set(Array(plugin.requiredAccess), forKey: "extension.grants." + id)
        } else {
            defaults.removeObject(forKey: "extension.grants." + id)
        }
        defaults.set(enabled, forKey: enabledKey(id))
        cancel(id)
        plugin.enabled = enabled
        plugin.item = nil
        plugin.state = [:]
        plugin.events = []
        plugin.visible = false
        plugin.nextRun = .distantPast
        if enabled { plugin.error = nil }
        plugins[id] = plugin
        if !enabled { updateObservers(); notifyConsumers(id) }
        schedule()
    }

    func move(_ indices: IndexSet, to destination: Int) {
        var next = order
        next.move(fromOffsets: indices, toOffset: destination)
        saveOrder(next)
    }

    func setDisplays(_ value: Bool, id: String) {
        plugins[id]?.allDisplays = value
        defaults.set(value, forKey: "extension.displays." + id)
    }

    func setPresented(_ value: Bool, id: String) {
        guard plugins[id]?.builtIn == false else { return }
        plugins[id]?.present = value
        defaults.set(value, forKey: "extension.present." + id)
    }

    private func saveOrder(_ next: [String]) {
        guard order != next else { return }
        order = next
        syncBrowser()
        defaults.set(next, forKey: "barOrder")
    }

    func settings(_ id: String) -> [String: String] {
        defaults.dictionary(forKey: "extension.settings." + id) as? [String: String] ?? [:]
    }

    func setPlayerOption(_ value: Bool, key: String, id: String) {
        guard plugins[id]?.manifest?.playerFields.contains(key) == true else { return }
        var values = settings(id)
        values[key] = String(value)
        objectWillChange.send()
        defaults.set(values, forKey: "extension.settings." + id)
        refresh(id)
    }

    func saveSettings(_ settings: [String: String], id: String) async -> Bool {
        guard let manifest = plugins[id]?.manifest else { return false }
        var values: [String: String] = [:]
        do {
            for (key, value) in settings {
                guard let field = manifest.fields[key], !manifest.playerFields.contains(key) else { continue }
                if field.type == "secret" {
                    try await ExtensionSecrets.write(value, id: id, key: key)
                } else { values[key] = value }
            }
        } catch { message = error.localizedDescription; return false }
        guard manifest == plugins[id]?.manifest else { return false }
        let current = self.settings(id)
        for key in manifest.playerFields { values[key] = current[key] }
        defaults.set(values, forKey: "extension.settings." + id)
        resetSession(id)
        return true
    }

    func resetSession(_ id: String, preserving keys: [String] = []) {
        cancel(id)
        let retained = plugins[id]?.state.filter { keys.contains($0.key) } ?? [:]
        plugins[id]?.state = retained
        // A new subscription replays current audio activity into the cleared state.
        plugins[id]?.events = []
        updateObservers()
        refresh(id)
    }

    func refresh(_ id: String) {
        guard plugins[id] != nil else { return }
        requestRender(id)
        schedule()
    }

    private func requestRender(_ id: String) {
        if jobs[id] != nil {
            run(id, action: "render")
        } else {
            plugins[id]?.error = nil
            plugins[id]?.nextRun = .distantPast
        }
    }

    func setVisible(_ visible: Bool, id: String) {
        guard !visible || plugins[id]?.item?.panel != nil,
              plugins[id]?.visible != visible, plugins[id]?.enabled == true else { return }
        plugins[id]?.visible = visible
        run(id, action: visible ? "event:show" : "event:hide")
    }

    private var publications: [String: String] {
        var values: [String: String] = [:]
        for producer in installed where producer.enabled {
            let key = producer.builtIn ? String(producer.id.dropFirst(8)) : producer.id
            values[key] = producer.item?.published
        }
        return values
    }

    private func notifyConsumers(_ id: String) {
        let name = id.hasPrefix("builtin.") ? String(id.dropFirst(8)) : id
        for consumer in installed where consumer.enabled && consumer.id != id && (consumer.observed.contains("usage:" + name) || consumer.observed.contains("published:" + name)) {
            let earliest = Date().addingTimeInterval(1)
            if let due = plugins[consumer.id]?.nextRun, due > earliest {
                plugins[consumer.id]?.nextRun = earliest
            }
        }
    }

    func run(_ id: String, action: String, payload: String = "", revision: UUID? = nil) {
        guard revision == nil || revision == browserRevision else { return }
        guard let plugin = plugins[id], (plugin.enabled && plugin.manifest != nil) || action == "inspect" else { return }
        if jobs[id] != nil {
            let invocation = Invocation(action: action, payload: payload, revision: revision)
            if action.hasPrefix("event:notification:") {
                // A pause may omit the title. Preserve ordered changes, but bound bursts
                // from other processes without discarding pending user actions.
                if pending[id]?.last == invocation { return }
                if let queue = pending[id], queue.count >= 32,
                   let oldest = queue.firstIndex(where: { $0.action.hasPrefix("event:notification:") }) {
                    pending[id]?.remove(at: oldest)
                }
            } else if action.hasPrefix("event:audio:") {
                pending[id]?.removeAll { $0.action == action }
            } else if (action == "render" || action.hasPrefix("event:")) && pending[id]?.contains(invocation) == true {
                return
            }
            pending[id, default: []].append(invocation)
            return
        }
        let storageKey = "extension.storage." + id
        var request = ExtensionRequest(source: plugin.source, action: action)
        if action != "inspect" {
            request.id = id
            request.payload = payload
            request.visible = plugin.visible
            request.state = plugin.state
            request.grants = plugin.requiredAccess
            request.settings = settings(id).filter { plugin.manifest?.fields[$0.key]?.type != "secret" }
            if let manifest = plugin.manifest, let provider = manifest.oauth, let key = provider.enabledBy,
               !manifest.playerValue(key, settings: request.settings) {
                request.grants.remove(provider.permission)
            }
            for grant in request.grants where grant.hasPrefix("secret:") {
                let key = String(grant.dropFirst("secret:".count))
                if plugin.manifest?.allowsSecret(key, settings: request.settings) == false {
                    request.grants.remove(grant)
                }
            }
            if request.grants.contains("windows:read") { request.windows = windowSnapshot() }
            if request.grants.contains("files:context") {
                request.browser = browserContext
                request.filesAction = revision != nil
            }
            request.published = publications
            request.storage = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
        }
        let renderedRevision = browserRevision
        jobs[id] = Task { [weak self, request] in
            let reply = await Self.invoke(request, provider: plugin.manifest?.oauth)
            guard !Task.isCancelled, let self, var current = plugins[id] else { return }
            jobs[id] = nil
            current.error = reply.error
            current.log = Array((current.log + reply.log).suffix(20))
            current.observed.formUnion(reply.observed)
            if action == "inspect" {
                current.manifest = reply.manifest
                let approved = Set(defaults.stringArray(forKey: "extension.grants." + id) ?? [])
                if !current.builtIn && current.enabled && current.requiredAccess != approved {
                    current.enabled = false
                    defaults.set(false, forKey: enabledKey(id))
                    current.error = "Access changed. Review permissions and enable again."
                }
            } else {
                if !request.grants.contains("files:context") || renderedRevision == browserRevision {
                    current.item = reply.item
                    current.toolsRevision = renderedRevision
                }
                let seconds = current.manifest?.seconds ?? 60
                current.nextRun = Date().addingTimeInterval(TimeInterval(reply.error == nil ? seconds : max(60, seconds)))
                if let time = reply.item?.refreshAt, time.isFinite {
                    current.nextRun = min(current.nextRun, max(Date().addingTimeInterval(1), Date(timeIntervalSince1970: time / 1000)))
                }
                if reply.error == nil {
                    // A provider can publish between taking a snapshot and learning about this dependency.
                    let latest = publications
                    for access in reply.observed where access.hasPrefix("usage:") || access.hasPrefix("published:") {
                        let key = String(access.drop(while: { $0 != ":" }).dropFirst())
                        if latest[key] != request.published[key] {
                            current.nextRun = min(current.nextRun, Date().addingTimeInterval(1))
                        }
                    }
                    current.events = reply.events
                    current.state = reply.state
                    if reply.watches.isEmpty {
                        watches.removeValue(forKey: id)?.stop()
                    } else {
                        let watcher = watches[id] ?? FileChanges(background: true)
                        watches[id] = watcher
                        watcher.watch(reply.watches) { [weak self] in self?.run(id, action: "event:files") }
                    }
                    if request.storage != reply.storage { defaults.set(reply.storage, forKey: storageKey) }
                }
            }
            plugins[id] = current
            // Closing a panel can synchronously queue its hide event. It must see the latest action state.
            if reply.error == nil && action != "inspect" {
                for command in reply.commands {
                    if command.first == "showTerminal" {
                        if let revision, revision == browserRevision { browserChannel.send(.showTerminal(revision)) }
                    } else { perform(command, plugin: current) }
                }
                if let url = reply.openURL { NSWorkspace.shared.open(url) }
            }
            if plugin.events != current.events || current.events.contains("calendar") { updateObservers() }
            if current.item?.published != plugin.item?.published { notifyConsumers(id) }
            while let action = pending[id]?.popFirst() {
                if let revision = action.revision, revision != browserRevision { continue }
                if pending[id]?.isEmpty == true { pending[id] = nil }
                run(id, action: action.action, payload: action.payload, revision: action.revision)
                break
            }
            schedule()
        }
    }

    @concurrent private static func invoke(_ input: ExtensionRequest, provider: OAuthProvider?) async -> ExtensionReply {
        var request = input
        do {
            for capability in request.grants where capability.hasPrefix("secret:") {
                let key = String(capability.dropFirst("secret:".count))
                request.secrets[key] = try ExtensionSecrets.read(request.id, key)
            }
            if let provider, request.grants.contains(provider.permission) {
                let account = OAuthAccount(id: request.id, provider: provider)
                request.oauth = await OAuthAccounts.shared.access(account, includeToken: !request.action.hasPrefix("event:"))
            }
        } catch { return ExtensionReply(error: error.localizedDescription) }
        guard !Task.isCancelled else { return ExtensionReply() }
        return await ExtensionWorker.run(request)
    }

    private func perform(_ command: [String], plugin: InstalledExtension) {
        guard command.count >= 2 else { return }
        let value = command[1]
        switch command[0] {
        case "closePanel": closePanel.send(plugin.id)
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        case "activate": activateWindow(value)
        case "launch":
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: value) { NSWorkspace.shared.open(url) }
        case "openFile", "reveal":
            guard let (url, _) = try? ExtensionAccess(grants: plugin.requiredAccess).file(value) else { return }
            if command[0] == "reveal" { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else { NSWorkspace.shared.open(url) }
        case "notify":
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            let content = UNMutableNotificationContent()
            content.title = plugin.name + " · " + value
            content.body = command.last ?? ""
            let center = UNUserNotificationCenter.current()
            Task {
                if try await center.requestAuthorization(options: [.alert]) {
                    try await center.add(UNNotificationRequest(identifier: plugin.id, content: content, trigger: nil))
                }
            }
        default: break
        }
    }

    func openFolder(_ folder: URL? = nil) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = folder ?? directory
            let useFiles = FileRouting(defaults).extensionFoldersInFiles
            Task {
                do {
                    try await FilesLauncher.openDirectory(target, useFiles: useFiles)
                    message = nil
                } catch { message = error.localizedDescription }
            }
        } catch { message = error.localizedDescription }
    }

    func createProject(named input: String) throws -> URL {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ProjectError.invalidName
        }
        let folder = directory.appending(component: name + ".taskbar", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appending(component: "." + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            for resource in ["taskbar.d.ts", "README.md"] {
                try manager.copyItem(at: ExtensionResources.directory.appending(path: resource),
                                     to: staging.appending(path: resource))
            }
            let literal = String(decoding: try JSONEncoder().encode(name), as: UTF8.self)
            let source = try ExtensionResources.read("starter.js").replacingOccurrences(of: #""Counter""#, with: literal)
            try source.write(to: staging.appending(path: "index.js"), atomically: true, encoding: .utf8)
            try manager.moveItem(at: staging, to: folder)
        } catch {
            try? manager.removeItem(at: staging)
            if (error as? CocoaError)?.code == .fileWriteFileExists { throw ProjectError.nameTaken }
            throw error
        }
        let id = "local." + folder.lastPathComponent + "/index.js"
        defaults.removeObject(forKey: enabledKey(id))
        cancel(id)
        plugins[id] = nil
        discoverChanges()
        return folder
    }

    private enum ProjectError: LocalizedError {
        case invalidName, nameTaken, unavailable
        var errorDescription: String? {
            switch self {
            case .invalidName: "Choose a name without a leading dot, slash, colon or control character."
            case .nameTaken: "That project already exists. Choose a different name."
            case .unavailable: "This extension changed or cannot be moved to the Trash. Check the extensions folder."
            }
        }
    }
}

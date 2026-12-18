import SwiftUI
import Combine

struct InstalledExtension: Identifiable {
    let id: String
    let file: URL
    let source: String
    var enabled: Bool
    var allDisplays = false
    var present = false
    var manifest: ExtensionManifest?
    var item: ExtensionItem?
    var observed: Set<String> = []
    var log: [String] = []
    var error: String?
    var nextRun = Date.distantPast
    var name: String { manifest?.name ?? file.deletingPathExtension().lastPathComponent }
    var builtIn: Bool { id.hasPrefix("builtin.") }
    var fileLabel: String { builtIn ? file.lastPathComponent : String(id.dropFirst("local.".count)) }
    var undeclared: Set<String> { observed.subtracting(manifest?.permissions ?? []) }
}

@MainActor
final class ExtensionStore: ObservableObject {
    static let defaultOrder = ["launcher", "windows", "pins", "builtin.codex", "builtin.claude", "sound", "clock"]
    static let nativeNames = ["launcher": "Applications", "windows": "Windows", "pins": "Pinned shortcuts",
                              "sound": "Audio mixer", "clock": "Clock and calendar"]
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/taskbar/extensions")

    @Published private(set) var plugins: [String: InstalledExtension] = [:]
    @Published private(set) var order: [String]
    @Published var message: String?
    let directory: URL
    private let defaults: UserDefaults
    private let usage: UsageIndicators
    private var readings: AnyCancellable?
    private let files = FileChanges()
    private var discovery: Task<Void, Never>?
    private var wakeup: AnyCancellable?
    private var rediscover = false
    private var removalRevision = 0
    private var jobs: [String: Task<Void, Never>] = [:]
    private var pending: [String: ArraySlice<String>] = [:]

    init(usage: UsageIndicators, directory: URL = ExtensionStore.directory, defaults: UserDefaults = .standard) {
        self.usage = usage
        self.directory = directory
        self.defaults = defaults
        order = defaults.stringArray(forKey: "barOrder") ?? Self.defaultOrder
    }

    var installed: [InstalledExtension] { order.compactMap { plugins[$0] } }
    var leading: [String] { Array(order.prefix(while: { $0 != "windows" })) }
    var trailing: [String] { Array(order.drop(while: { $0 != "windows" }).dropFirst()) }

    func start() {
        guard readings == nil else { return }
        let changes = usage.$codex.map { _ in "codex" }.merge(with: usage.$claude.map { _ in "claude" })
        readings = changes.receive(on: RunLoop.main).sink { [weak self] name in
            guard let self else { return }
            for plugin in installed where plugin.enabled && plugin.manifest != nil && plugin.error == nil &&
                (plugin.id == "builtin." + name || plugin.observed.contains("usage:" + name)) {
                requestRender(plugin.id)
            }
            schedule()
        }
        discoverChanges()
    }

    private func discoverChanges() {
        guard readings != nil else { return }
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
        readings = nil
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
        pending.removeAll()
    }

    private struct Script: Sendable {
        let id: String
        let file: URL
        let source: String
        let error: String?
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
        var files = ["codex", "claude"].map { ("builtin." + $0, ExtensionResources.directory.appending(path: $0 + ".js")) }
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
            do {
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 131072 else {
                    return Script(id: id, file: file, source: "", error: "Use a regular JavaScript file up to 128 KB.")
                }
                return Script(id: id, file: file, source: try String(contentsOf: file, encoding: .utf8), error: nil)
            } catch {
                return Script(id: id, file: file, source: "", error: error.localizedDescription)
            }
        }
        return (scripts, local != nil)
    }

    private func cancel(_ id: String) {
        jobs.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)
    }

    private func uninstall(_ id: String) {
        cancel(id)
        plugins.removeValue(forKey: id)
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
        for file in files {
            let id = file.id
            if let plugin = plugins[id], plugin.source == file.source, file.error == nil || file.error == plugin.error { continue }
            cancel(id)
            plugins[id] = InstalledExtension(id: id, file: file.file, source: file.source,
                enabled: defaults.bool(forKey: enabledKey(id)),
                allDisplays: defaults.bool(forKey: "extension.displays." + id),
                present: defaults.bool(forKey: "extension.present." + id), error: file.error)
        }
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
        wakeup = nil
        for plugin in installed where jobs.count < 4 && jobs[plugin.id] == nil {
            if plugin.manifest == nil {
                if plugin.error == nil { run(plugin.id, action: "inspect") }
            } else if plugin.enabled && plugin.nextRun <= Date() {
                run(plugin.id, action: "render")
            }
        }
        // Each completing job schedules the next waiting extension.
        guard jobs.count < 4, let due = installed.lazy.filter({
            $0.enabled && $0.manifest != nil && self.jobs[$0.id] == nil
        }).map(\.nextRun).min(), due != .distantFuture else { return }
        wakeup = Just(()).delay(for: .seconds(max(0.05, due.timeIntervalSinceNow)), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.schedule() }
    }

    private func enabledKey(_ id: String) -> String {
        switch id {
        case "builtin.codex": UsageOptions.codexKey
        case "builtin.claude": UsageOptions.claudeKey
        default: "extension.enabled." + id
        }
    }

    func setEnabled(_ enabled: Bool, id: String) {
        guard var plugin = plugins[id] else { return }
        defaults.set(enabled, forKey: enabledKey(id))
        cancel(id)
        plugin.enabled = enabled
        plugin.item = nil
        plugin.nextRun = .distantPast
        if enabled { plugin.error = nil }
        plugins[id] = plugin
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
        defaults.set(next, forKey: "barOrder")
    }

    func settings(_ id: String) -> [String: String] {
        defaults.dictionary(forKey: "extension.settings." + id) as? [String: String] ?? [:]
    }

    func saveSettings(_ settings: [String: String], id: String) {
        defaults.set(settings, forKey: "extension.settings." + id)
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

    func run(_ id: String, action: String) {
        guard let plugin = plugins[id], plugin.enabled || action == "inspect" else { return }
        if jobs[id] != nil {
            if action == "render" && pending[id]?.contains(action) == true { return }
            pending[id, default: []].append(action)
            return
        }
        let storageKey = "extension.storage." + id
        var request = ExtensionRequest(source: plugin.source, action: action)
        if action != "inspect" {
            request.settings = settings(id)
            request.storage = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
            if plugins["builtin.codex"]?.enabled == true { request.codex = usage.codex }
            if plugins["builtin.claude"]?.enabled == true { request.claude = usage.claude }
        }
        jobs[id] = Task { [weak self, request] in
            let reply = await ExtensionWorker.run(request)
            guard !Task.isCancelled, let self, var current = plugins[id] else { return }
            jobs[id] = nil
            current.error = reply.error
            current.log = Array((current.log + reply.log).suffix(20))
            current.observed.formUnion(reply.observed)
            if action == "inspect" {
                current.manifest = reply.manifest
            } else {
                current.item = reply.item
                let seconds = current.manifest?.seconds ?? 60
                // Native usage readers already publish changes on their own timers.
                current.nextRun = current.builtIn && reply.error == nil ? .distantFuture :
                    Date().addingTimeInterval(TimeInterval(reply.error == nil ? seconds : max(60, seconds)))
                if reply.error == nil {
                    if request.storage != reply.storage { defaults.set(reply.storage, forKey: storageKey) }
                    if let url = reply.openURL { NSWorkspace.shared.open(url) }
                }
            }
            plugins[id] = current
            if let action = pending[id]?.popFirst() {
                if pending[id]?.isEmpty == true { pending[id] = nil }
                run(id, action: action)
            }
            schedule()
        }
    }

    func openFolder(_ folder: URL? = nil) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = folder ?? directory
            message = NSWorkspace.shared.open(target) ? nil : "Could not open \(target.path) in Finder."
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

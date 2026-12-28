import AppKit
import UniformTypeIdentifiers

struct FileRouting {
    enum Button: String, CaseIterable {
        case popup = "Popup"
        case files = "Files"
        case finder = "Finder"
    }

    static let enabledKey = "standaloneFilesEnabled"
    static let buttonKey = "filesButtonAction"
    static let expandKey = "expandInFiles"
    static let extensionsKey = "extensionFoldersInFiles"

    let enabled: Bool
    let button: Button
    let expandInFiles: Bool
    let extensionFoldersInFiles: Bool

    init(_ defaults: UserDefaults = .standard) {
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        button = enabled ? (Button(rawValue: defaults.string(forKey: Self.buttonKey) ?? "") ?? .popup) : .finder
        expandInFiles = enabled && (defaults.object(forKey: Self.expandKey) as? Bool ?? true)
        extensionFoldersInFiles = enabled && defaults.bool(forKey: Self.extensionsKey)
    }
}

enum FilesLauncher {
    static let identifier = "io.taskbar.files"

    @MainActor static func openDirectory(_ directory: URL, useFiles: Bool) async throws {
        if useFiles, let app = application {
            try await openItem(directory, in: app)
        } else {
            guard let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") else {
                throw CocoaError(.fileNoSuchFile)
            }
            try await openItem(directory, in: finder)
        }
    }

    @MainActor static func destination(_ files: FilesModel, useFiles: Bool) -> URL {
        if let directory = files.directory { return directory }
        if useFiles {
            return URL(string: files.page == .pinned ? "taskbar-files:pinned" : "taskbar-files:recent")!
        }
        return files.page == .pinned ? .homeDirectory : files.downloads
    }

    @MainActor static func folderApplications(_ menu: FileMenuPreferences = .init(), includeHidden: Bool = false) -> [URL] {
        let workspace = NSWorkspace.shared
        var apps = workspace.urlsForApplications(toOpen: UTType.folder)
        if let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            apps.append(terminal)
        }
        var seen: Set<String> = ["io.taskbar.files", "io.taskbar.app", "com.apple.finder"]
        let custom = menu.added.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let choices = (custom + apps).filter { app in
            guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
            return (includeHidden || !menu.hiddenApps.contains(id)) && seen.insert(id).inserted
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return choices.sorted {
            (menu.order.firstIndex(of: $0.path) ?? Int.max) < (menu.order.firstIndex(of: $1.path) ?? Int.max)
        }
    }

    @MainActor static func fileApplications(for file: URL, settings: FileMenuPreferences) -> (preferred: URL?, others: [URL]) {
        let workspace = NSWorkspace.shared
        let preferred = workspace.urlForApplication(toOpen: file)
        var seen = Set([identifier, "io.taskbar.app"])
        if let preferred, let id = Bundle(url: preferred)?.bundleIdentifier { seen.insert(id) }
        let favorites = (settings.fileApps ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let compatible = workspace.urlsForApplications(toOpen: file).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let others = (favorites + compatible).filter { app in
            guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
            return seen.insert(id).inserted
        }
        return (preferred, others)
    }

    @MainActor static func openItem(_ target: URL, in app: URL) async throws {
        _ = try await NSWorkspace.shared.open([target], withApplicationAt: app, configuration: .init())
    }

    static var application: URL? {
        let url = Bundle.main.bundleURL.appending(path: "Contents/Helpers/Files.app")
        return Bundle(url: url)?.bundleIdentifier == identifier ? url : nil
    }

    static var applications: URL { URL.homeDirectory.appending(path: "Applications") }

    // A path-based link follows a replacement of Taskbar.app at the same location.
    @discardableResult
    static func shortcut(to app: URL, in directory: URL = applications) throws -> URL {
        let link = directory.appending(path: "Files.app")
        let manager = FileManager.default
        if (try? manager.destinationOfSymbolicLink(atPath: link.path)) != app.path {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try manager.createSymbolicLink(at: link, withDestinationURL: app)
        }
        return link
    }

    @MainActor static func expand(_ files: FilesModel, useFiles: Bool) async throws {
        let target = destination(files, useFiles: useFiles && application != nil)
        try await openDirectory(target, useFiles: useFiles)
    }
}

// NSFileViewer routes reveal requests. It does not change public.folder associations.
@MainActor
final class RevealInFiles: ObservableObject {
    static let shared = RevealInFiles(defaults: .standard, domain: kCFPreferencesAnyApplication)
    private let key = "NSFileViewer" as CFString
    private let previousKey = "previousRevealViewer"
    private let defaults: UserDefaults
    private let domain: CFString
    @Published private(set) var enabled = false
    @Published private(set) var message: String?

    init(defaults: UserDefaults, domain: CFString) {
        self.defaults = defaults
        self.domain = domain
        refresh()
    }

    private var viewer: String? {
        CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    }

    func refresh() {
        let active = viewer == FilesLauncher.identifier
        if enabled != active {
            enabled = active
            message = nil
        }
    }

    @discardableResult
    func setEnabled(_ requested: Bool) -> Bool {
        refresh()
        guard requested != enabled else { return true }
        if requested {
            // Preserve an unset key as well as a custom viewer across restarts.
            defaults.set(viewer, forKey: previousKey)
        }
        let target = requested ? FilesLauncher.identifier : defaults.string(forKey: previousKey)
        CFPreferencesSetValue(key, target as CFString?, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let saved = CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        refresh()
        guard saved, viewer == target else {
            message = "Couldn’t update the macOS file viewer preference."
            return false
        }
        if !requested { defaults.removeObject(forKey: previousKey) }
        message = nil
        return true
    }
}

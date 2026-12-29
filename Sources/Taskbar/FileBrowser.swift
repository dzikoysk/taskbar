import Foundation
import Observation

struct BrowserItem: Identifiable, Hashable, Sendable {
    let url: URL
    let folder: Bool
    let date: Date?
    let modified: Date?
    let size: Int?
    let available: Bool
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

enum FileBrowser {
    struct Sort: Equatable, Sendable {
        enum Column: String, Sendable { case name = "Name", modified = "Modified", size = "Size" }
        let column: Column
        let ascending: Bool

        func precedes(_ a: BrowserItem, _ b: BrowserItem) -> Bool {
            if a.folder != b.folder { return a.folder }
            let (left, right) = ascending ? (a, b) : (b, a)
            switch column {
            case .size where a.size != b.size:
                guard let x = left.size, let y = right.size else { return a.size != nil }
                return x < y
            case .modified where a.modified != b.modified:
                guard let x = left.modified, let y = right.modified else { return a.modified != nil }
                return x < y
            default:
                let order = left.name.localizedStandardCompare(right.name)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
        }
    }

    struct RecentDays {
        enum Group: String { case today = "Today", yesterday = "Yesterday", earlier = "Earlier" }

        private let today: Date
        private let yesterday: Date

        init(now: Date, calendar: Calendar = .autoupdatingCurrent) {
            today = calendar.startOfDay(for: now)
            yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        }

        func group(for date: Date?) -> Group {
            guard let date, date >= yesterday else { return .earlier }
            return date >= today ? .today : .yesterday
        }
    }

    enum Source: Equatable, Sendable {
        case recent([URL]), folder(URL), references([URL])

        var directories: Set<URL> {
            switch self {
            case .recent(let folders): Set(folders)
            case .folder(let url): [url]
            case .references(let urls): Set(urls.map { $0.deletingLastPathComponent() })
            }
        }
    }

    struct Listing: Sendable {
        var items: [BrowserItem] = []
        var inaccessible: [URL] = []

        @concurrent func matching(_ text: String) async throws -> [BrowserItem] {
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return items }
            return try items.filter {
                try Task.checkCancellation()
                return $0.name.localizedStandardContains(query)
            }
        }
    }

    static func folderURL(_ path: String) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.utf8.contains(0) else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .fileSizeKey,
        .addedToDirectoryDateKey, .contentModificationDateKey
    ]

    @concurrent static func inspect(_ url: URL) async -> BrowserItem { item(url) }

    static func item(_ url: URL) -> BrowserItem {
        let info = try? url.resourceValues(forKeys: keys)
        let date = [info?.addedToDirectoryDate, info?.contentModificationDate].compactMap { $0 }.max()
        let folder = info?.isDirectory == true && info?.isPackage != true
        return BrowserItem(url: url, folder: folder, date: date, modified: info?.contentModificationDate,
                           size: info?.isDirectory == false ? info?.fileSize : nil, available: info != nil)
    }

    @concurrent static func search(_ directory: URL, query: String, showHidden: Bool, sort: Sort?) async throws -> Listing {
        var result = Listing()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return result }
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !showHidden { options.insert(.skipsHiddenFiles) }
        guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
            options: options, errorHandler: { url, _ in
                if result.inaccessible.isEmpty { result.inaccessible.append(url) }
                return !Task.isCancelled
            }) else { return Listing(inaccessible: [directory]) }
        while let url = entries.nextObject() as? URL {
            try Task.checkCancellation()
            if url.lastPathComponent.localizedStandardContains(text) { result.items.append(item(url)) }
        }
        try Task.checkCancellation()
        let order = sort ?? Sort(column: .name, ascending: true)
        try result.items.sort {
            try Task.checkCancellation()
            return order.precedes($0, $1)
        }
        return result
    }

    @concurrent static func read(_ source: Source, showHidden: Bool, sort: Sort? = nil, revealing name: String? = nil) async throws -> Listing {
        var result = Listing()
        if case .references(let urls) = source {
            for url in urls {
                try Task.checkCancellation()
                result.items.append(item(URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)))
            }
            if let sort { result.items.sort(by: sort.precedes) }
            return result
        }
        let recent: Bool
        if case .recent = source { recent = true } else { recent = false }
        var seen = Set<String>()
        for directory in source.directories {
            try Task.checkCancellation()
            do {
                var urls = try FileManager.default.contentsOfDirectory(at: directory,
                    includingPropertiesForKeys: Array(keys), options: showHidden ? [] : [.skipsHiddenFiles])
                if !showHidden, case .folder = source, let name,
                   !urls.contains(where: { $0.lastPathComponent == name }) {
                    let requested = directory.appending(component: name)
                    if requested.lastPathComponent == name, name != ".", name != "..", item(requested).available {
                        urls.append(requested)
                    }
                }
                for url in urls {
                    try Task.checkCancellation()
                    guard seen.insert(url.path).inserted else { continue }
                    let entry = item(url)
                    if recent && (entry.folder || ["crdownload", "part", "download"].contains(url.pathExtension.lowercased())) { continue }
                    result.items.append(entry)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.inaccessible.append(directory)
            }
        }
        let order = sort ?? Sort(column: .name, ascending: true)
        try result.items.sort {
            try Task.checkCancellation()
            if sort == nil && recent && $0.date != $1.date { return ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            return order.precedes($0, $1)
        }
        return result
    }

    struct TrashRequest: Sendable {
        let item: BrowserItem
        private let device: dev_t
        private let inode: ino_t
        private let birth: timespec

        @concurrent static func prepare(_ item: BrowserItem) async throws -> Self {
            try Self(item)
        }

        init(_ item: BrowserItem) throws {
            let url = item.url
            var info = stat()
            guard url.isFileURL, (url.host ?? "").isEmpty,
                  !["", "/", ".", ".."].contains(url.lastPathComponent), url.standardizedFileURL.path != "/",
                  lstat(url.path, &info) == 0 else { throw CocoaError(.fileNoSuchFile) }
            self.item = item
            device = info.st_dev
            inode = info.st_ino
            birth = info.st_birthtimespec
        }

        @concurrent func confirm() async throws -> URL? {
            let current = try TrashRequest(item)
            guard device == current.device, inode == current.inode,
                  birth.tv_sec == current.birth.tv_sec, birth.tv_nsec == current.birth.tv_nsec
            else { throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "This item changed. Select it again."]) }
            var result: NSURL?
            try FileManager.default.trashItem(at: item.url, resultingItemURL: &result)
            return result as URL?
        }
    }

    // FileManager refuses existing destinations. Never remove the original on a drop.
    @concurrent static func copy(_ urls: [URL], into directory: URL) async throws {
        guard directory.isFileURL, (directory.host ?? "").isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        let parent = directory.resolvingSymlinksInPath().standardizedFileURL
        for url in urls {
            guard url.isFileURL, (url.host ?? "").isEmpty, !["", "/", ".", ".."].contains(url.lastPathComponent)
            else { throw CocoaError(.fileReadInvalidFileName) }
            let source = url.resolvingSymlinksInPath().standardizedFileURL
            guard parent.path != source.path, !parent.path.hasPrefix(source.path + "/")
            else { throw CocoaError(.fileWriteInvalidFileName) }
            try FileManager.default.copyItem(at: url, to: parent.appendingPathComponent(url.lastPathComponent))
        }
    }

    @concurrent static func create(_ name: String, in directory: URL, folder: Bool) async throws -> URL {
        guard directory.isFileURL, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.utf8.contains(47), !name.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let target = directory.appendingPathComponent(name, isDirectory: folder)
        if folder {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        } else {
            try Data().write(to: target, options: .withoutOverwriting)
        }
        return target
    }
}

@MainActor @Observable
final class FilesModel {
    enum Page: Equatable {
        case recent, downloads, pinned, folder(URL)
    }

    let downloads: URL
    let preferences: FilePreferences
    var pinned: [URL] { preferences.pinned }
    var folders: [URL] { preferences.folders }
    var showHidden: Bool {
        get { preferences.showHidden }
        set { preferences.showHidden = newValue }
    }
    func togglePin(_ url: URL) { preferences.togglePin(url) }
    func toggleFolder(_ url: URL) { preferences.toggleFolder(url) }

    var folderOrder = FileBrowser.Sort(column: .name, ascending: true)
    private var recentOrder: FileBrowser.Sort?
    private var pinnedOrder: FileBrowser.Sort?
    var sort: FileBrowser.Sort? {
        get {
            switch page {
            case .recent: recentOrder
            case .pinned: pinnedOrder
            default: folderOrder
            }
        }
        set {
            switch page {
            case .recent: recentOrder = newValue
            case .pinned: pinnedOrder = newValue
            default: folderOrder = newValue ?? .init(column: .name, ascending: true)
            }
        }
    }

    var filter = ""
    var searching = false
    var includeSubfolders = false
    func endSearch() {
        filter = ""
        searching = false
        includeSubfolders = false
    }

    // Wait for the refreshed listing before selecting a row or scrolling to it.
    private(set) var revealRevision = 0
    @ObservationIgnored private(set) var pendingReveal: String?

    func copyHere(_ urls: [URL], into directory: URL) async throws {
        guard let first = urls.first else { return }
        try await FileBrowser.copy(urls, into: directory)
        reveal(first.lastPathComponent, in: directory)
    }

    func reveal(_ name: String, in destination: URL) {
        guard directory == destination else { return }
        endSearch()
        pendingReveal = name
        revealRevision += 1
    }

    func takeReveal(in items: [BrowserItem], revision: Int) -> BrowserItem? {
        guard revision == revealRevision, let name = pendingReveal else { return nil }
        pendingReveal = nil
        return items.first { $0.url.lastPathComponent == name }
    }

    var previewItem: BrowserItem?
    private(set) var page = Page.recent {
        didSet {
            endSearch()
            pendingReveal = nil
            previewItem = nil
        }
    }
    private var previous: [Page] = []
    private var next: [Page] = []
    var canGoBack: Bool { !previous.isEmpty }
    var canGoForward: Bool { !next.isEmpty }

    init(defaults: UserDefaults = .standard, downloads: URL = .downloadsDirectory) {
        self.downloads = downloads
        preferences = FilePreferences(defaults: defaults, downloads: downloads)
    }

    init(copying other: FilesModel, page: Page) {
        downloads = other.downloads
        preferences = other.preferences
        folderOrder = other.folderOrder
        self.page = other.canonical(page)
    }

    var title: String {
        switch page {
        case .recent: "Recent"
        case .downloads: "Downloads"
        case .pinned: "Pinned"
        case .folder(let url): url.lastPathComponent
        }
    }

    var directory: URL? {
        switch page {
        case .folder(let url): url
        case .downloads: downloads
        default: nil
        }
    }

    var source: FileBrowser.Source {
        switch page {
        case .recent: return .recent(folders)
        case .pinned: return .references(pinned)
        case .downloads: return .folder(downloads)
        case .folder(let url): return .folder(url)
        }
    }

    func canonical(_ page: Page) -> Page {
        if case .folder(let url) = page, url.path == downloads.path { return .downloads }
        return page
    }

    func select(_ destination: Page) {
        let target = canonical(destination)
        guard page != target else { return }
        previous.append(page)
        next.removeAll()
        page = target
    }

    func back() {
        guard let destination = previous.popLast() else { return }
        next.append(page)
        page = destination
    }

    func forward() {
        guard let destination = next.popLast() else { return }
        previous.append(page)
        page = destination
    }

    func pinDroppedFiles(_ urls: [URL]) {
        let local = urls.filter { $0.isFileURL && ($0.host ?? "").isEmpty }
        guard !local.isEmpty else { return }
        preferences.pin(local)
        select(.pinned)
    }
}

struct FileMenuPreferences: Codable, Equatable {
    enum Placement: String, CaseIterable { case main = "Main", more = "More", hidden = "Hidden" }
    enum Action: String, CaseIterable, Codable {
        case open, openWith, preview, plugins, copyPath, pin, newFile, newFolder, tab, browse, copy, parent, terminal, trash
        var title: String {
            switch self {
            case .open: "Open"
            case .openWith: "Open With"
            case .preview: "Preview / Quick Look"
            case .plugins: "Extension menus"
            case .copyPath: "Copy Path"
            case .pin: "Pin / Unpin"
            case .newFile: "New File"
            case .newFolder: "New Folder"
            case .tab: "Open in New Tab"
            case .browse: "Browse in Other Pane"
            case .copy: "Copy to Other Pane"
            case .parent: "Browse Enclosing Folder"
            case .terminal: "Open File’s Folder in Terminal"
            case .trash: "Move to Trash"
            }
        }
        var initial: Placement {
            switch self {
            case .pin, .tab, .browse, .copy, .parent, .terminal: .more
            default: .main
            }
        }
    }

    struct Group: Codable, Equatable, Identifiable {
        var id = UUID()
        var name: String
        var submenu = false
        var actions: [Action] = []

        var title: String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? (submenu ? "More" : "Section") : trimmed
        }
    }

    struct Layout: Codable, Equatable {
        var groups: [Group]

        mutating func move(_ action: Action, to groupID: UUID?) {
            for index in groups.indices { groups[index].actions.removeAll { $0 == action } }
            if let index = groups.firstIndex(where: { $0.id == groupID }) {
                groups[index].actions.append(action)
            }
        }

        func visible(_ available: Set<Action>) -> [Group] {
            var remaining = available
            return groups.compactMap { group in
                var result = group
                result.actions = group.actions.filter { remaining.remove($0) != nil }
                return result.actions.isEmpty ? nil : result
            }
        }
    }

    var fileLayout: Layout?
    var folderLayout: Layout?
    var fileApps: [String]?

    func layout(folder: Bool) -> Layout {
        if let saved = folder ? folderLayout : fileLayout { return saved }
        // Import the original Main / More / Hidden choices until each layout is edited.
        let actions = Action.allCases.filter { !folder || $0 != .terminal }
        return Layout(groups: [
            Group(name: "Main", actions: actions.filter { self[$0] == .main && $0 != .trash }),
            Group(name: "More", submenu: true, actions: actions.filter { self[$0] == .more }),
            Group(name: "Management", actions: self[.trash] == .main ? [.trash] : [])
        ])
    }

    var showsFolderApps: Bool {
        layout(folder: true).groups.contains { $0.actions.contains(.openWith) }
    }

    private var placements: [String: String] = [:]
    var hiddenApps: Set<String> = []
    var order: [String] = []
    var added: [String] = []

    subscript(action: Action) -> Placement {
        get { placements[action.rawValue].flatMap(Placement.init) ?? action.initial }
        set { placements[action.rawValue] = newValue == action.initial ? nil : newValue.rawValue }
    }
}

@MainActor @Observable
final class FilePreferences {
    static let changed = Notification.Name("io.taskbar.files.preferencesChanged")
    private var reading = false
    private func save(_ value: Any?, _ key: String) {
        guard !reading else { return }
        defaults.set(value, forKey: key)
        DistributedNotificationCenter.default().postNotificationName(Self.changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    private let defaults: UserDefaults
    private(set) var pinned: [URL] = [] {
        didSet { save(pinned.map(\.path), "fileShelfPins") }
    }
    private(set) var folders: [URL] = []
    var menu = FileMenuPreferences() {
        didSet { save(try? JSONEncoder().encode(menu), "filesContextMenu") }
    }
    var showHidden = false { didSet { save(showHidden, "fileShelfHidden") } }

    init(defaults: UserDefaults, downloads: URL) {
        self.defaults = defaults
        self.downloads = downloads
        reload()
    }

    private let downloads: URL
    func reload() {
        reading = true
        defer { reading = false }
        menu = defaults.data(forKey: "filesContextMenu").flatMap {
            try? JSONDecoder().decode(FileMenuPreferences.self, from: $0)
        } ?? FileMenuPreferences()
        let paths = defaults.stringArray(forKey: "fileShelfPins") ?? []
        if paths != pinned.map(\.path) {
            pinned = paths.map { URL(fileURLWithPath: $0, isDirectory: false) }
        }
        folders = (defaults.stringArray(forKey: "fileShelfFolders") ?? [downloads.path]).compactMap(FileBrowser.folderURL)
        showHidden = defaults.bool(forKey: "fileShelfHidden")
    }

    func pin(_ local: [URL]) {
        reload()
        var seen = Set(pinned.map(\.path))
        pinned.insert(contentsOf: local.filter { seen.insert($0.path).inserted }, at: 0)
    }

    func unpin(_ url: URL) {
        reload()
        pinned.removeAll { $0.path == url.path }
    }

    func togglePin(_ url: URL) {
        reload()
        if pinned.contains(where: { $0.path == url.path }) {
            pinned.removeAll { $0.path == url.path }
        } else {
            pinned.insert(url, at: 0)
        }
    }

    func toggleFolder(_ url: URL) {
        reload()
        if folders.contains(where: { $0.path == url.path }) {
            folders.removeAll { $0.path == url.path }
        } else {
            folders.append(url)
        }
        save(folders.map(\.path), "fileShelfFolders")
    }
}

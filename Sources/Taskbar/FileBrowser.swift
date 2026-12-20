import Foundation
import Observation

struct BrowserItem: Identifiable, Equatable, Sendable {
    let url: URL
    let folder: Bool
    let date: Date?
    let available: Bool
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

enum FileBrowser {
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

        func matching(_ text: String) -> [BrowserItem] {
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return query.isEmpty ? items : items.filter { $0.name.localizedStandardContains(query) }
        }
    }

    static func folderURL(_ path: String) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/"), !expanded.utf8.contains(0) else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey,
        .addedToDirectoryDateKey, .contentModificationDateKey
    ]

    private static func item(_ url: URL) -> BrowserItem {
        let info = try? url.resourceValues(forKeys: keys)
        let date = [info?.addedToDirectoryDate, info?.contentModificationDate].compactMap { $0 }.max()
        let folder = info?.isDirectory == true && info?.isPackage != true
        return BrowserItem(url: url, folder: folder, date: date, available: info != nil)
    }

    @concurrent static func read(_ source: Source, showHidden: Bool) async throws -> Listing {
        var result = Listing()
        if case .references(let urls) = source {
            for url in urls {
                try Task.checkCancellation()
                result.items.append(item(URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)))
            }
            return result
        }
        let recent: Bool
        if case .recent = source { recent = true } else { recent = false }
        var seen = Set<String>()
        for directory in source.directories {
            try Task.checkCancellation()
            do {
                let urls = try FileManager.default.contentsOfDirectory(at: directory,
                    includingPropertiesForKeys: Array(keys), options: showHidden ? [] : [.skipsHiddenFiles])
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
        result.items.sort {
            if recent && $0.date != $1.date { return ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            if $0.folder != $1.folder { return $0.folder }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        return result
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
final class FileShelf {
    enum Page: Equatable {
        case recent, downloads, pinned, folder(URL)
    }

    let downloads: URL
    private let defaults: UserDefaults
    private(set) var pinned: [URL] {
        didSet { defaults.set(pinned.map(\.path), forKey: "fileShelfPins") }
    }
    private(set) var folders: [URL]
    var managerID: String? { didSet { defaults.set(managerID, forKey: "fileShelfManager") } }
    var showHidden: Bool { didSet { defaults.set(showHidden, forKey: "fileShelfHidden") } }
    private(set) var page = Page.recent
    private var previous: [Page] = []
    private var next: [Page] = []
    var canGoBack: Bool { !previous.isEmpty }
    var canGoForward: Bool { !next.isEmpty }

    init(defaults: UserDefaults = .standard, downloads: URL = .downloadsDirectory) {
        self.defaults = defaults
        self.downloads = downloads
        pinned = (defaults.stringArray(forKey: "fileShelfPins") ?? []).map { URL(fileURLWithPath: $0, isDirectory: false) }
        folders = (defaults.stringArray(forKey: "fileShelfFolders") ?? [downloads.path]).compactMap(FileBrowser.folderURL)
        managerID = defaults.string(forKey: "fileShelfManager")
        showHidden = defaults.bool(forKey: "fileShelfHidden")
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

    func select(_ destination: Page) {
        var target = destination
        if case .folder(let url) = destination {
            if directory?.path == url.path { return }
            if url.path == downloads.path { target = .downloads }
        }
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
        var seen = Set(pinned.map(\.path))
        let local = urls.filter { $0.isFileURL && ($0.host ?? "").isEmpty }
        guard !local.isEmpty else { return }
        pinned.insert(contentsOf: local.filter { seen.insert($0.path).inserted }, at: 0)
        select(.pinned)
    }

    func togglePin(_ url: URL) {
        if pinned.contains(where: { $0.path == url.path }) {
            pinned.removeAll { $0.path == url.path }
        } else {
            pinned.insert(url, at: 0)
        }
    }

    func toggleFolder(_ url: URL) {
        if folders.contains(where: { $0.path == url.path }) {
            folders.removeAll { $0.path == url.path }
        } else {
            folders.append(url)
        }
        defaults.set(folders.map(\.path), forKey: "fileShelfFolders")
    }
}

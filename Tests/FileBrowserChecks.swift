import Foundation
import UniformTypeIdentifiers

@main
enum FileBrowserChecks {
    @MainActor static func main() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        for (month, day) in [(3, 30), (10, 26)] {
            let midnight = calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
            let yesterday = calendar.date(byAdding: .day, value: -1, to: midnight)!
            let days = FileBrowser.RecentDays(now: midnight.addingTimeInterval(3600), calendar: calendar)
            precondition(days.group(for: midnight) == .today)
            precondition(days.group(for: midnight.addingTimeInterval(-1)) == .yesterday)
            precondition(days.group(for: yesterday) == .yesterday)
            precondition(days.group(for: yesterday.addingTimeInterval(-1)) == .earlier)
            precondition(days.group(for: nil) == .earlier)
        }
        let suite = "io.taskbar.files-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: suite, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        let files = FileShelf(defaults: defaults, downloads: root)
        let folder = try await FileBrowser.create("Sub folder", in: root, folder: true)
        let item = try await FileBrowser.create("test file #1.swift", in: root, folder: false)
        try Data("keep".utf8).write(to: item)
        let other = try await FileBrowser.create(item.lastPathComponent, in: folder, folder: false)
        _ = try await FileBrowser.create(".env", in: root, folder: false)
        _ = try await FileBrowser.create("unfinished.crdownload", in: root, folder: false)
        for bad in ["", "  ", ".", "..", "x/y", "../\u{301}file", "../escaped", "zero\0byte", item.lastPathComponent] {
            do {
                _ = try await FileBrowser.create(bad, in: root, folder: false)
                fatalError("Accepted invalid or existing name: \(bad)")
            } catch {}
        }
        let link = root.appending(path: "link")
        try fm.createSymbolicLink(at: link, withDestinationURL: item)
        do {
            _ = try await FileBrowser.create("link", in: root, folder: false)
            fatalError("Overwrote symlink")
        } catch {}
        try fm.removeItem(at: link)
        let original = try Data(contentsOf: item)
        precondition(original == Data("keep".utf8))
        precondition(FileBrowser.folderURL(root.path)?.path == root.path)
        precondition(FileBrowser.folderURL("relative") == nil)
        let recent = try await FileBrowser.read(files.source, showHidden: false)
        precondition(recent.items.map(\.name) == [item.lastPathComponent])
        files.select(.downloads)
        files.select(.folder(folder))
        files.select(.pinned)
        files.back()
        precondition(files.directory == folder && files.canGoForward)
        files.back()
        precondition(files.directory == root)
        files.forward()
        precondition(files.directory == folder)
        files.select(.folder(root))
        precondition(files.page == .downloads && !files.canGoForward)
        files.back()
        files.back()
        files.back()
        precondition(files.page == .recent && !files.canGoBack)
        files.toggleFolder(folder)
        files.togglePin(folder)
        files.pinDroppedFiles([URL(string: "https://example.com")!])
        precondition(files.page == .recent)
        files.pinDroppedFiles([item, item, other, folder])
        precondition(files.page == .pinned && files.pinned == [item, other, folder])
        precondition(FileShelf(defaults: defaults, downloads: root).pinned.map(\.path) == files.pinned.map(\.path))
        files.togglePin(item)
        files.togglePin(other)
        precondition(fm.fileExists(atPath: item.path))
        let restored = FileShelf(defaults: defaults, downloads: root)
        let combined = try await FileBrowser.read(restored.source, showHidden: false)
        precondition(combined.matching("TEST FILE").count == 2)
        restored.select(.downloads)
        let contents = try await FileBrowser.read(restored.source, showHidden: true)
        precondition(contents.items.first?.folder == true && contents.items.contains { $0.name == ".env" })
        restored.select(.pinned)
        let pins = try await FileBrowser.read(restored.source, showHidden: false)
        precondition(pins.items.first?.folder == true)
        restored.togglePin(combined.items.first { $0.url.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent }!.url)
        try fm.removeItem(at: folder)
        let missing = try await FileBrowser.read(restored.source, showHidden: false)
        precondition(missing.items.count == 2 && missing.items.allSatisfy { !$0.available })
        restored.select(.recent)
        let partial = try await FileBrowser.read(restored.source, showHidden: false)
        precondition(partial.inaccessible.count == 1 && partial.items.count == 1)
        let changes = FileChanges()
        var refreshed = false
        changes.watch([root]) { refreshed = true }
        _ = try await FileBrowser.create("arrived.txt", in: root, folder: false)
        for _ in 0..<50 where !refreshed { try await Task.sleep(for: .milliseconds(50)) }
        changes.stop()
        precondition(refreshed)
        let drag = NSItemProvider(object: item as NSURL)
        precondition(drag.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        let bytes: Data = try await withCheckedThrowingContinuation { continuation in
            drag.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        precondition(URL(dataRepresentation: bytes, relativeTo: nil)?.path == item.path)
        print("File Shelf: creation, no overwrite, filtering, pins, dropped files, file URLs and live directory changes passed.")
    }
}

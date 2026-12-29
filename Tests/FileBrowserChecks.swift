import AppKit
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
        checkRevealViewer(defaults)
        let files = FilesModel(defaults: defaults, downloads: root)
        let initial = FileRouting(defaults)
        precondition(initial.enabled && initial.button == .popup && initial.expandInFiles)
        precondition(!initial.extensionFoldersInFiles)
        defaults.set(FileRouting.Button.files.rawValue, forKey: FileRouting.buttonKey)
        defaults.set(true, forKey: FileRouting.extensionsKey)
        defaults.set(false, forKey: FileRouting.enabledKey)
        let disabled = FileRouting(defaults)
        precondition(disabled.button == .finder && !disabled.expandInFiles && !disabled.extensionFoldersInFiles)
        defaults.set(true, forKey: FileRouting.enabledKey)
        let resumed = FileRouting(defaults)
        precondition(resumed.button == .files && resumed.expandInFiles && resumed.extensionFoldersInFiles)
        defaults.set(false, forKey: FileRouting.expandKey)
        defaults.set(FileRouting.Button.popup.rawValue, forKey: FileRouting.buttonKey)
        let mixed = FileRouting(defaults)
        precondition(mixed.button == .popup && !mixed.expandInFiles && mixed.extensionFoldersInFiles)
        precondition(FilesLauncher.destination(files, useFiles: true).absoluteString == "taskbar-files:recent")
        precondition(FilesLauncher.destination(files, useFiles: false) == root)
        let pinned = FilesModel(copying: files, page: .pinned)
        precondition(FilesLauncher.destination(pinned, useFiles: true).absoluteString == "taskbar-files:pinned")
        precondition(FilesLauncher.destination(pinned, useFiles: false) == .homeDirectory)
        pinned.select(.folder(root))
        precondition(FilesLauncher.destination(pinned, useFiles: false) == root)
        print("Files: verified default routes, Finder fallback, saved choices and virtual locations.")
        let folder = try await FileBrowser.create("Sub folder", in: root, folder: true)
        let item = try await FileBrowser.create("test file #1.swift", in: root, folder: false)
        try Data("keep".utf8).write(to: item)
        let other = try await FileBrowser.create(item.lastPathComponent, in: folder, folder: false)
        let viewer = FilesWorkspace(FilesModel(defaults: defaults, downloads: root))
        viewer.open(await FileBrowser.inspect(item), reuseCurrent: true)
        let model = viewer.current.active
        precondition(model.page == .downloads && viewer.tabs.count == 1)
        precondition(model.takeReveal(in: [FileBrowser.item(item)], revision: model.revealRevision)?.url == item)
        viewer.open(await FileBrowser.inspect(folder), reuseCurrent: false)
        precondition(viewer.current.active.directory == folder && viewer.tabs.count == 2)
        viewer.open(await FileBrowser.inspect(other), reuseCurrent: false)
        precondition(viewer.tabs.count == 2 && viewer.current.active.revealRevision > 0)

        let hiddenFile = try await FileBrowser.create(".env", in: root, folder: false)
        viewer.open(await FileBrowser.inspect(hiddenFile), reuseCurrent: true)
        let pane = viewer.current.active
        let hiddenListing = try await FileBrowser.read(pane.source, showHidden: false, revealing: pane.pendingReveal)
        precondition(pane.takeReveal(in: hiddenListing.items, revision: pane.revealRevision)?.url == hiddenFile)
        let normalListing = try await FileBrowser.read(pane.source, showHidden: false, revealing: pane.pendingReveal)
        precondition(!normalListing.items.contains { $0.url == hiddenFile })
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
        let older = Date(timeIntervalSince1970: 1600000000)
        try fm.setAttributes([.modificationDate: older], ofItemAtPath: item.path)
        let sized = try await FileBrowser.read(.folder(root), showHidden: false, sort: .init(column: .size, ascending: false))
        precondition(sized.items[0].folder && sized.items[0].size == nil)
        precondition(sized.items[1].size == 4 && sized.items[1].modified == older)
        let modified = try await FileBrowser.read(.folder(root), showHidden: false, sort: .init(column: .modified, ascending: false))
        precondition(modified.items.last?.modified == older)
        let small = try await FileBrowser.read(.references([item, other]), showHidden: false, sort: .init(column: .size, ascending: true))
        precondition(small.items.map(\.size) == [0, 4])
        let local = try await sized.matching("TEST FILE")
        precondition(local.map(\.name) == [item.lastPathComponent])
        let cycle = folder.appending(path: "loop")
        try fm.createSymbolicLink(at: cycle, withDestinationURL: root)
        let nested = try await FileBrowser.search(root, query: " TEST FILE ", showHidden: false,
                                                   sort: .init(column: .size, ascending: true))
        precondition(nested.items.map(\.size) == [0, 4])
        try fm.removeItem(at: cycle)
        let hidden = try await FileBrowser.search(root, query: ".env", showHidden: false, sort: nil)
        let visible = try await FileBrowser.search(root, query: ".env", showHidden: true, sort: nil)
        precondition(hidden.items.isEmpty && visible.items.count == 1)
        let blank = try await FileBrowser.search(root, query: " ", showHidden: true, sort: nil)
        precondition(blank.items.isEmpty)
        let cancelled = Task {
            try await FileBrowser.search(root, query: "test", showHidden: true, sort: nil)
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled search completed")
        } catch is CancellationError {}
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
        precondition(FilesModel(defaults: defaults, downloads: root).pinned.map(\.path) == files.pinned.map(\.path))
        files.togglePin(item)
        files.togglePin(other)
        precondition(fm.fileExists(atPath: item.path))
        let restored = FilesModel(defaults: defaults, downloads: root)
        let combined = try await FileBrowser.read(restored.source, showHidden: false)
        let combinedMatches = try await combined.matching("TEST FILE")
        precondition(combinedMatches.count == 2)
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
        let destination = try await FileBrowser.create("Copies", in: root, folder: true)
        let target = FilesModel(defaults: defaults, downloads: root)
        target.select(.folder(destination))
        target.searching = true
        target.filter = "old search"
        let stale = target.revealRevision
        try await target.copyHere([item], into: destination)
        let listingAfterCopy = try await FileBrowser.read(target.source, showHidden: true, sort: target.sort)
        precondition(!target.searching && target.filter.isEmpty)
        precondition(target.takeReveal(in: listingAfterCopy.items, revision: stale) == nil)
        let arrival = target.takeReveal(in: listingAfterCopy.items, revision: target.revealRevision)
        // The listing may resolve /var to /private/var. Use the actual row identity.
        precondition(arrival?.id == listingAfterCopy.items.first?.id && arrival?.url.lastPathComponent == item.lastPathComponent)
        precondition(target.takeReveal(in: listingAfterCopy.items, revision: target.revealRevision) == nil)
        target.select(.downloads)
        target.reveal(item.lastPathComponent, in: destination)
        precondition(target.takeReveal(in: listingAfterCopy.items, revision: target.revealRevision) == nil)
        target.select(.folder(destination))
        do {
            try await target.copyHere([item], into: destination)
            preconditionFailure("Replaced a file on drop")
        } catch { }
        precondition(target.takeReveal(in: listingAfterCopy.items, revision: target.revealRevision) == nil)
        do {
            try await FileBrowser.copy([root], into: destination)
            preconditionFailure("Copied a folder inside itself")
        } catch { }
        let copied = try Data(contentsOf: destination.appendingPathComponent(item.lastPathComponent))
        precondition(copied == original && fm.fileExists(atPath: item.path))
        let request = try await FileBrowser.TrashRequest.prepare(FileBrowser.item(destination))
        try fm.moveItem(at: destination, to: root.appendingPathComponent("Moved"))
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        do {
            _ = try await request.confirm()
            preconditionFailure("Trashed a replacement at a reused path")
        } catch { precondition(fm.fileExists(atPath: destination.path)) }
        let separate = FilesModel(defaults: defaults, downloads: root)
        files.togglePin(item)
        separate.pinDroppedFiles([root])
        precondition(separate.pinned.contains { $0.path == item.path })
        files.preferences.reload()
        precondition(files.pinned.first?.path == root.path)
        let workspace = FilesWorkspace(files)
        let first = workspace.current
        let firstTitle = workspace.windowTitle
        workspace.add(.folder(root))
        let second = workspace.current
        precondition(second.active.page == .downloads && !second.active.canGoBack)
        second.active.filter = "hello"
        second.split()
        precondition(second.onRight && second.active.filter.isEmpty)
        let right = second.selected
        right.model.sort = .init(column: .size, ascending: true)
        second.showPreview = !first.showPreview
        second.first.model.select(.folder(destination))
        precondition(workspace.windowTitle == "Downloads — Files")
        second.onRight = false
        precondition(workspace.windowTitle == "Copies — Files")
        second.onRight = true
        precondition(second.first.commandFolder?.path == destination.path && right.commandFolder?.path == root.path)
        precondition(second.first.terminal == nil && !second.first.showTerminal && second.first.model.sort != right.model.sort)
        workspace.cycle(-1)
        precondition(workspace.windowTitle == firstTitle)
        precondition(workspace.current.second == nil && first.showPreview != second.showPreview)
        workspace.cycle(1)
        precondition(workspace.current.selected === right)
        second.first.model.back()
        second.first.model.filter = "hello"
        second.active.select(.recent)
        precondition(workspace.windowTitle == "Recent — Files")
        second.active.showHidden = true
        precondition(second.first.model.filter == "hello" && second.first.model.page == .downloads && files.showHidden)
        second.active.back()
        precondition(second.active.page == .downloads && !second.first.model.canGoBack)
        second.openOpposite(.pinned)
        precondition(second.first.model.page == .pinned && second.active.page == .downloads)
        second.split()
        precondition(second.second == nil && second.active.page == .downloads && second.selected === right)
        workspace.cycle(-1)
        precondition(workspace.current === first)
        workspace.close(first)
        precondition(workspace.tabs.count == 1 && workspace.current === second)
        workspace.close(second)
        precondition(workspace.tabs.count == 1)
        let handlers = FilesLauncher.folderApplications().compactMap { Bundle(url: $0)?.bundleIdentifier }
        precondition(Set(handlers).count == handlers.count)
        precondition(Set(handlers).isDisjoint(with: ["com.apple.finder", "io.taskbar.files", "io.taskbar.app"]))
        let menuOwner = FilePreferences(defaults: defaults, downloads: root)
        var menu = menuOwner.menu
        for folder in [true, false] {
            let layout = menu.layout(folder: folder)
            precondition(layout.groups.first { $0.actions.contains(.pin) }?.title == "More")
        }
        precondition(menu[.newFile] == .main)
        menu[.newFile] = .more
        precondition(menu[.openWith] == .main && menu[.browse] == .more)
        menu[.openWith] = .more
        menu[.browse] = .main
        menu[.trash] = .hidden
        let legacy = try JSONDecoder().decode(FileMenuPreferences.self, from: Data(
            #"{"placements":{"pin":"Hidden","preview":"More"},"hiddenApps":[],"order":[],"added":[]}"#.utf8))
        precondition(!legacy.layout(folder: true).groups.flatMap(\.actions).contains(.pin))
        precondition(legacy.layout(folder: false).groups[1].actions.contains(.preview))
        var tree = menu.layout(folder: false)
        let group = FileMenuPreferences.Group(name: "Tools", submenu: true)
        tree.groups.append(group)
        tree.move(.newFile, to: group.id)
        tree.move(.openWith, to: group.id)
        tree.move(.copyPath, to: nil)
        let groups = tree.visible([.openWith, .newFile, .copyPath])
        precondition(groups.count == 1 && groups[0].title == "Tools" && groups[0].actions == [.newFile, .openWith])
        menu.fileLayout = tree
        menu.folderLayout = menu.layout(folder: true)
        precondition(menu.showsFolderApps && menu.folderLayout != menu.fileLayout)
        let sample = root.appending(path: "open-with-test.txt")
        try Data().write(to: sample)
        let recommended = NSWorkspace.shared.urlForApplication(toOpen: sample)
        menu.fileApps = recommended.map { [$0.path, $0.path] }
        let choices = FilesLauncher.fileApplications(for: sample, settings: menu)
        precondition(choices.preferred == recommended)
        let ids = (choices.others + [recommended].compactMap { $0 }).compactMap { Bundle(url: $0)?.bundleIdentifier }
        precondition(Set(ids).count == ids.count)
        let allApps = FilesLauncher.folderApplications()
        if let first = handlers.first { menu.hiddenApps.insert(first) }
        menu.order = allApps.reversed().map(\.path)
        if let last = allApps.last { menu.added = [last.path] }
        menuOwner.menu = menu
        let restoredMenu = FilePreferences(defaults: defaults, downloads: root).menu
        precondition(restoredMenu == menu)
        precondition(FilesLauncher.folderApplications(restoredMenu).map(\.path) == Array(menu.order.dropLast()))
        precondition(FilesLauncher.folderApplications(restoredMenu, includeHidden: true).map(\.path) == menu.order)
        menuOwner.menu = .init()
        precondition(FilePreferences(defaults: defaults, downloads: root).menu == FileMenuPreferences())
        let shortcut = try FilesLauncher.shortcut(to: root, in: root.appending(path: "Links"))
        _ = try FilesLauncher.shortcut(to: root, in: shortcut.deletingLastPathComponent())
        do {
            _ = try FilesLauncher.shortcut(to: item, in: shortcut.deletingLastPathComponent())
            preconditionFailure("Replaced an existing shortcut")
        } catch { precondition(shortcut.resolvingSymlinksInPath().path == root.path) }
        print("Files: verified tabs, split history, shared pins, Downloads routing and shortcut protection.")
        print("Files: creation, no overwrite, filtering, pins, dropped files, file URLs and live directory changes passed.")
    }

    @MainActor private static func checkRevealViewer(_ defaults: UserDefaults) {
        let domain = ("io.taskbar.test.viewer." + UUID().uuidString) as CFString
        let key = "NSFileViewer" as CFString
        func read() -> String? {
            CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
        }
        func write(_ value: String?) {
            CFPreferencesSetValue(key, value as CFString?, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            precondition(CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
        }
        defer { write(nil) }
        let initial = RevealInFiles(defaults: defaults, domain: domain)
        precondition(!initial.enabled && read() == nil)
        precondition(initial.setEnabled(true) && read() == FilesLauncher.identifier)
        let restarted = RevealInFiles(defaults: defaults, domain: domain)
        precondition(restarted.enabled && restarted.setEnabled(false) && read() == nil)
        write("example.custom")
        precondition(initial.setEnabled(true))
        precondition(restarted.setEnabled(false) && read() == "example.custom")
        precondition(initial.setEnabled(true))
        write("example.new")
        precondition(initial.setEnabled(false) && read() == "example.new")
        print("Files: verified reveal routing, restoration and external viewer changes.")
    }
}

import AppKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

struct FileShelfPopup: View {
    @Bindable var files: FileShelf
    let dismiss: () -> Void
    @Environment(\.shelfPalette) private var palette
    @State private var listing = FileBrowser.Listing()
    @State private var loading = true
    @State private var revision = 0
    @State private var changes = FileChanges()
    @State private var search = ""
    @State private var path = ""
    @State private var editingPath = false
    @State private var name = ""
    @State private var creatingFolder: Bool?
    @State private var writing = false
    @State private var error: String?
    @State private var selected: String?
    @State private var keyboardSelection = false
    @State private var preview: URL?
    @FocusState private var focus: Field?
    private enum Field { case list, path, name, search }

    private struct Request: Equatable {
        let page: FileShelf.Page
        let source: FileBrowser.Source
        let hidden: Bool
        let revision: Int
    }

    var body: some View {
        let request = Request(page: files.page, source: files.source, hidden: files.showHidden, revision: revision)
        let items = listing.matching(search)
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(palette.symbol)
                        .overlay(alignment: .bottom) {
                            HStack(spacing: 2) {
                                Capsule().frame(width: 4, height: 2)
                                Capsule().frame(width: 8, height: 2)
                            }.foregroundStyle(palette.background).padding(.bottom, 4)
                        }
                    Text("File Shelf").font(.system(size: 13, weight: .semibold))
                }
                .padding(.leading, 7).frame(width: 120, alignment: .leading)
                Divider().frame(height: 18)
                navigation
            }
            Divider()
            HStack(spacing: 8) {
                sidebar
                Divider()
                if let preview {
                    VStack {
                        HStack {
                            Text(preview.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Done") { self.preview = nil }
                        }
                        FileQuickLook(url: preview).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    browser(items)
                }
            }
        }
        .controlSize(.small)
        .focusable()
        .focused($focus, equals: .list)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
            guard focus == .list, preview == nil, !key.modifiers.contains(.command) else { return .ignored }
            return move(key.key == .downArrow ? 1 : -1, items)
        }
        .onKeyPress(.return) {
            guard focus == .list, preview == nil, let item = selection(items) else { return .ignored }
            open(item)
            return .handled
        }
        .onKeyPress(keys: ["[", "]", .upArrow]) { key in
            guard key.modifiers.contains(.command), focus == .list else { return .ignored }
            switch key.key {
            case "[": files.back()
            case "]": files.forward()
            default: goUp()
            }
            return .handled
        }
        .onKeyPress(keys: ["f"]) { key in
            guard key.modifiers == .command, preview == nil else { return .ignored }
            focus = .search
            return .handled
        }
        .onKeyPress(keys: ["l"]) { key in
            guard key.modifiers == .command, preview == nil else { return .ignored }
            editPath()
            return .handled
        }
        .onKeyPress(.space) {
            guard focus == .list else { return .ignored }
            if preview != nil { preview = nil }
            else if let item = selection(items), item.available { preview = item.url }
            return .handled
        }
        .onKeyPress(.escape) {
            if preview != nil { preview = nil }
            else if creatingFolder != nil { creatingFolder = nil; focus = .list }
            else if editingPath { editingPath = false; error = nil; focus = .list }
            else if !search.isEmpty { search = ""; focus = .list }
            else { dismiss() }
            return .handled
        }
        .onChange(of: files.page, initial: true) { resetLocation() }
        .onChange(of: search) { selected = nil }
        .task(id: request) {
            do {
                let next = try await FileBrowser.read(request.source, showHidden: request.hidden)
                try Task.checkCancellation()
                let directories = request.source.directories.subtracting(next.inaccessible)
                changes.watch(directories) { [revision = $revision] in revision.wrappedValue += 1 }
                listing = next
                loading = false
            } catch {}
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if files.page == .recent { revision += 1 }
        }
        .onDisappear { changes.stop() }
        .dropDestination(for: URL.self, isEnabled: files.page == .pinned && files.directory == nil) { urls, _ in
            files.pinDroppedFiles(urls)
        }
    }

    private func browser(_ items: [BrowserItem]) -> some View {
        VStack(spacing: 8) {
            if let creatingFolder {
                HStack {
                    TextField(creatingFolder ? "Folder name" : "File name", text: $name)
                        .focused($focus, equals: .name).onSubmit { create(creatingFolder) }
                    Button("Cancel") { self.creatingFolder = nil }
                    Button("Create") { create(creatingFolder) }.disabled(name.isEmpty)
                }
                .disabled(writing)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(palette.warning).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let failed = listing.inaccessible.first {
                HStack {
                    Label("Cannot read " + failed.path, systemImage: "exclamationmark.triangle")
                        .lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Button("Retry") { revision += 1 }
                }.font(.callout)
            }
            results(items)
            Divider()
            footer(items)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 1) {
            shortcut("Recent", "clock", .recent)
            shortcut("Pinned", "pin", .pinned)
                .dropDestination(for: URL.self) { urls, _ in files.pinDroppedFiles(urls) }
            Text("Locations").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.leading, 9).padding(.top, 10).padding(.bottom, 3)
            shortcut("Home", "house", .folder(.homeDirectory))
            shortcut("Desktop", "desktopcomputer", .folder(.desktopDirectory))
            shortcut("Documents", "doc", .folder(.documentsDirectory))
            shortcut("Downloads", "arrow.down.circle", .downloads)
            shortcut("Applications", "square.grid.2x2", .folder(URL(fileURLWithPath: "/Applications", isDirectory: true)))
            Spacer(minLength: 0)
            Button { editPath() } label: {
                Label("Go to Folder…", systemImage: "folder").frame(height: 26)
            }.buttonStyle(.plain).padding(.leading, 8).disabled(creatingFolder != nil)
        }
        .frame(width: 120)
    }

    private func shortcut(_ label: String, _ symbol: String, _ destination: FileShelf.Page) -> some View {
        let current = files.page == destination
        return Button {
            preview = nil
            if current { resetLocation(); revision += 1 }
            else { files.select(destination) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 17).foregroundStyle(current ? palette.symbol : palette.foreground.opacity(0.7))
                Text(label).font(.system(size: 12, weight: current ? .semibold : .regular))
            }
            .padding(.leading, 8).frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
            .background(palette.highlight.opacity(current ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
    }

    private func footer(_ items: [BrowserItem]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Filter files", text: $search)
                .textFieldStyle(.plain)
                .focused($focus, equals: .search)
                .onSubmit { if let item = selection(items) { open(item) } }
                .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                    move(key.key == .downArrow ? 1 : -1, items)
                }
            if !search.isEmpty {
                icon("xmark.circle.fill", "Clear filter") { search = "" }
            }
            if let folder = files.directory ?? singleSource {
                Button { openFolder(folder) } label: {
                    Label(files.directory == nil ? "Open " + folder.lastPathComponent : "Open Folder",
                          systemImage: "arrow.up.right")
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(palette.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).help(folder.path)
            }
        }
        .padding(.leading, 6)
        .frame(height: 26)
    }

    private func editPath() {
        guard creatingFolder == nil else { return }
        preview = nil
        path = files.directory?.path ?? ""
        editingPath = true
        Task { @MainActor in focus = .path }
    }

    private func resetLocation() {
        editingPath = false
        path = files.directory?.path ?? ""
        search = ""
        name = ""
        error = nil
        creatingFolder = nil
        selected = nil
        preview = nil
        focus = .list
        listing = .init()
        loading = true
    }

    private var singleSource: URL? {
        files.page == .recent && files.folders.count == 1 ? files.folders.first : nil
    }

    private func goUp() {
        guard let directory = files.directory, directory.path != "/" else { return }
        navigate(directory.deletingLastPathComponent())
    }

    private var navigation: some View {
        HStack(spacing: 9) {
            icon("chevron.left", "Back (⌘[)") { files.back() }.disabled(!files.canGoBack)
            icon("chevron.right", "Forward (⌘])") { files.forward() }.disabled(!files.canGoForward)
            icon("arrow.up", "Parent Folder (⌘↑)", perform: goUp)
                .disabled(files.directory == nil || files.directory?.path == "/")
            HStack(spacing: 6) {
                if editingPath {
                    TextField("Enter a folder path", text: $path)
                        .textFieldStyle(.plain)
                        .focused($focus, equals: .path)
                        .onSubmit {
                            guard let url = FileBrowser.folderURL(path) else {
                                error = "Enter a folder path beginning with / or ~."
                                return
                            }
                            navigate(url)
                        }
                    icon("xmark", "Cancel") { editingPath = false; error = nil; focus = .list }
                } else {
                    Button(action: editPath) {
                        HStack(spacing: 7) {
                            Image(systemName: files.directory != nil ? "folder" : files.page == .recent ? "clock" : "pin")
                                .foregroundStyle(.secondary)
                            Text(files.directory?.path ?? (files.page == .recent ? "Recent" : "Pinned"))
                                .lineLimit(1).truncationMode(.head)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Edit path (⌘L)")
                    if let directory = files.directory {
                        icon("doc.on.doc", "Copy Path") { copy(directory) }
                    }
                }
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(palette.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            if files.directory != nil && preview == nil {
                Menu { creation } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Create")
            }
            icon("arrow.clockwise", "Refresh") { revision += 1 }
            options
        }
    }

    private func icon(_ symbol: String, _ label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol).frame(width: 20, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private var creation: some View {
        Group {
            Button("New File…") { beginCreation(false) }
            Button("New Folder…") { beginCreation(true) }
        }
    }

    private func results(_ items: [BrowserItem]) -> some View {
        let activeID = selection(items)?.id
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 1) {
                    if files.page == .recent {
                        let days = FileBrowser.RecentDays(now: .now)
                        ForEach(items.enumerated(), id: \.element.id) { index, item in
                            let group = days.group(for: item.date)
                            if index == 0 || group != days.group(for: items[index - 1].date) {
                                HStack(spacing: 8) {
                                    Text(group.rawValue)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(group == .today ? palette.symbol : palette.foreground.opacity(0.7))
                                    Rectangle().fill(palette.foreground.opacity(0.12)).frame(height: 1)
                                }
                                .padding(.horizontal, 6)
                                .frame(height: 21)
                                .padding(.top, index == 0 ? 0 : 6)
                            }
                            row(item, active: item.id == activeID, group: group).id(item.id)
                        }
                    } else {
                        ForEach(items) { item in row(item, active: item.id == activeID) }
                    }
                }
            }
            .onChange(of: selected) { if keyboardSelection, let selected { reader.scrollTo(selected) } }
            .overlay {
                if loading { ProgressView() }
                else if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "folder").font(.title)
                        Text(emptyMessage).multilineTextAlignment(.center).font(.callout)
                    }.foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .contextMenu { if files.directory != nil { creation } }
        }
    }

    private var emptyMessage: String {
        if !search.isEmpty { return "No matching files" }
        if !listing.inaccessible.isEmpty { return "Check folder access in Privacy & Security." }
        if files.directory != nil { return "Empty folder" }
        switch files.page {
        case .pinned: return "Drop files or folders here to pin them."
        default: return "Add folders to Recent from the settings menu."
        }
    }

    private func selection(_ items: [BrowserItem]) -> BrowserItem? {
        items.first { $0.id == selected } ?? items.first
    }

    private func move(_ step: Int, _ items: [BrowserItem]) -> KeyPress.Result {
        guard !items.isEmpty else { return .ignored }
        keyboardSelection = true
        let current = items.firstIndex { $0.id == selected } ?? 0
        selected = items[min(items.count - 1, max(0, current + step))].id
        return .handled
    }

    private func row(_ item: BrowserItem, active: Bool, group: FileBrowser.RecentDays.Group? = nil) -> some View {
        let showParent = files.directory == nil && singleSource == nil
        let pinned = files.pinned.contains { $0.path == item.id }
        func quickLook() {
            selected = item.id
            focus = .list
            preview = item.url
        }
        return HStack(spacing: 4) {
            HStack(spacing: 9) {
                Image(nsImage: NSWorkspace.shared.icon(for: item.folder ? .folder : UTType(filenameExtension: item.url.pathExtension) ?? .data))
                    .resizable().frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    if !item.available || showParent {
                        Text(item.available ? item.url.deletingLastPathComponent().path : "Unavailable")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 0)
                if item.folder { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                else if !active, let date = item.date {
                    Group {
                        switch group {
                        case .today, .yesterday: Text(date, format: .dateTime.hour().minute())
                        case .earlier: Text(date, format: .dateTime.day().month(.abbreviated).year(.twoDigits))
                        case nil: Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        }
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
            }
            .frame(height: showParent ? 38 : 28)
            .contentShape(Rectangle())
            .help(item.id)
            .onTapGesture { open(item) }
            .onDrag { NSItemProvider(object: item.url as NSURL) }
            if active && item.available {
                Button(action: quickLook) {
                    Text("Preview")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(palette.foreground.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help("Quick Look (Space)")
            }
            if active || pinned {
                ShelfPinButton(symbol: "pin", selected: pinned, label: (pinned ? "Unpin " : "Pin ") + item.name) {
                    files.togglePin(item.url)
                }
            }
        }
        .padding(.horizontal, 6)
        .background(palette.highlight.opacity(active ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside else { return }
            keyboardSelection = false
            selected = item.id
        }
        .contextMenu {
            if item.available {
                Button(item.folder ? "Browse Folder" : "Open") { open(item) }
                Button("Quick Look") { quickLook() }
                Button("Browse Enclosing Folder") { navigate(item.url.deletingLastPathComponent()) }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Button("Open in Terminal") { terminal(item.folder ? item.url : item.url.deletingLastPathComponent()) }
            }
            Button("Copy Path") { copy(item.url) }
            Button(pinned ? "Unpin" : "Pin") { files.togglePin(item.url) }
            if files.directory != nil { Divider(); creation }
        }
    }

    private var options: some View {
        Menu {
            Toggle("Show Hidden Files", isOn: $files.showHidden)
            if let directory = files.directory {
                Button(files.folders.contains(where: { $0.path == directory.path }) ? "Remove Folder from Recent" : "Include Folder in Recent") {
                    files.toggleFolder(directory)
                }
                Button("Open in Terminal") { terminal(directory) }
            }
            Section("Recent folders") {
                Button("Add Folder…") { choose(manager: false) }
                ForEach(files.folders, id: \.path) { url in
                    Menu(url.path) {
                        Button("Browse") { navigate(url) }
                        Button("Remove from Recent") { files.toggleFolder(url) }
                    }
                }
            }
            Section("Open Folder with") {
                Button(files.managerID == nil ? "✓ Finder" : "Finder") { files.managerID = nil }
                if let id = files.managerID {
                    let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    Text("✓ " + (app?.deletingPathExtension().lastPathComponent ?? id))
                }
                Button("Choose Application…") { choose(manager: true) }
            }
        } label: { Image(systemName: "gearshape").frame(width: 24, height: 24) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("File Shelf settings")
    }

    private func choose(manager: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = !manager
        panel.canChooseFiles = manager
        if manager {
            panel.allowedContentTypes = [.applicationBundle]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
        }
        panel.prompt = manager ? "Choose" : "Add to Recent"
        dismiss()
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if manager { files.managerID = Bundle(url: url)?.bundleIdentifier }
            else if !files.folders.contains(where: { $0.path == url.path }) { files.toggleFolder(url) }
        }
    }

    private func navigate(_ url: URL) {
        if files.directory?.path != url.path { files.select(.folder(url)) }
        else { resetLocation(); revision += 1 }
    }

    private func open(_ item: BrowserItem) {
        guard item.available else { error = "This item is unavailable."; return }
        if item.folder { navigate(item.url) }
        else if NSWorkspace.shared.open(item.url) { dismiss() }
        else { error = "Could not open this file." }
    }

    private func openFolder(_ url: URL) { launch(files.managerID ?? "com.apple.finder", directory: url) }
    private func terminal(_ url: URL) { launch("com.apple.Terminal", directory: url) }

    private func launch(_ id: String, directory: URL) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            error = "Application unavailable. Choose another in File Shelf settings."
            return
        }
        Task {
            do {
                _ = try await NSWorkspace.shared.open([directory], withApplicationAt: app, configuration: .init())
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    private func beginCreation(_ folder: Bool) {
        name = ""
        error = nil
        path = files.directory?.path ?? ""
        editingPath = false
        creatingFolder = folder
        Task { @MainActor in focus = .name }
    }

    private func create(_ folder: Bool) {
        guard let directory = files.directory, !writing else { return }
        writing = true
        Task { [name] in
            defer { writing = false }
            do {
                let url = try await FileBrowser.create(name, in: directory, folder: folder)
                guard files.directory == directory else { return }
                if name.hasPrefix(".") { files.showHidden = true }
                creatingFolder = nil
                error = nil
                search = ""
                keyboardSelection = true
                selected = url.path
                revision += 1
            } catch {
                if files.directory == directory { self.error = error.localizedDescription }
            }
        }
    }
}

private struct FileQuickLook: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .compact)!
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {}
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

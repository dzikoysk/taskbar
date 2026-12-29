import AppKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

struct OpenWithMenu: View {
    let target: URL
    let settings: FileMenuPreferences
    var folder = true

    var body: some View {
        if !folder || settings.showsFolderApps {
            Menu("Open With") {
                if folder {
                    applications(FilesLauncher.folderApplications(settings))
                } else {
                    let choices = FilesLauncher.fileApplications(for: target, settings: settings)
                    if let preferred = choices.preferred {
                        application(preferred, preferred: true)
                        Divider()
                    }
                    applications(choices.others)
                }
                Divider()
                Button("Other…", action: chooseApplication)
            }
        }
    }

    private func applications(_ apps: [URL]) -> some View {
        ForEach(apps, id: \.path) { app in application(app) }
    }

    private func application(_ app: URL, preferred: Bool = false) -> some View {
        Button { open(app) } label: {
            Label {
                Text(app.deletingPathExtension().lastPathComponent + (preferred ? " (Default)" : ""))
            } icon: {
                Image(nsImage: icon(app))
            }
        }
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.prompt = "Open"
        panel.canChooseDirectories = false
        NSApp.activate()
        panel.begin { result in
            if result == .OK, let app = panel.url { open(app) }
        }
    }

    private func icon(_ app: URL) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: app.path)
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    private func open(_ app: URL) {
        Task {
            do {
                try await FilesLauncher.openItem(target, in: app)
            } catch {
                NSApp.presentError(error)
            }
        }
    }
}

struct FilesSidebar: View {
    let active: FilesModel
    var showApplications = true
    var plugins: [BrowserPlugin] = []
    @State private var pinnedFolders: Set<String> = []
    var newTab: ((FilesModel.Page) -> Void)?
    var opposite: ((FilesModel.Page) -> Void)?
    @Environment(\.shelfPalette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                location("Recent", "clock", .recent)
                location("Pinned", "pin", .pinned)
                    .dropDestination(for: URL.self) { urls, _ in active.pinDroppedFiles(urls) }
                Text("Locations").font(.caption.bold()).foregroundStyle(.secondary)
                    .padding(.leading, 8).padding(.top, 14)
                location("Home", "house", .folder(.homeDirectory))
                location("Desktop", "desktopcomputer", .folder(.desktopDirectory))
                location("Documents", "doc", .folder(.documentsDirectory))
                location("Downloads", "arrow.down.circle", .downloads)
                if showApplications {
                    location("Applications", "square.grid.2x2", .folder(URL(fileURLWithPath: "/Applications", isDirectory: true)))
                }
                ForEach(plugins) { plugin in
                    if let location = plugin.tools.location, location.path.hasPrefix("/") {
                        self.location(location.title, "folder", .folder(URL(fileURLWithPath: location.path, isDirectory: true)))
                    }
                }
                if !active.pinned.isEmpty {
                    Divider().padding(.vertical, 8)
                    ForEach(active.pinned, id: \.path) { url in
                        Button {
                            let page = active.page
                            Task {
                                let item = await FileBrowser.inspect(url)
                                guard active.page == page, active.pinned.contains(url) else { return }
                                if item.folder { active.select(.folder(url)) }
                                else if item.available { NSWorkspace.shared.open(url) }
                                else { active.select(.pinned) }
                            }
                        } label: {
                            Label(url.lastPathComponent, systemImage: "pin").lineLimit(1).truncationMode(.middle)
                        }.padding(7).contextMenu {
                            if pinnedFolders.contains(url.path) { OpenWithMenu(target: url, settings: active.preferences.menu) }
                            Button("Unpin") { active.togglePin(url) }
                        }
                    }
                }
            }.padding(9)
        }
        .buttonStyle(.plain)
        .frame(width: 155)
        .task(id: active.pinned) {
            let pins = active.pinned
            let result = try? await FileBrowser.read(.references(pins), showHidden: true)
            guard !Task.isCancelled, let result else { return }
            pinnedFolders = Set(result.items.filter(\.folder).map(\.id))
        }
    }

    private func location(_ title: String, _ symbol: String, _ page: FilesModel.Page) -> some View {
        Button { active.select(page) } label: {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(palette.symbol).frame(width: 16) }
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background(active.page == page ? palette.highlight.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .contextMenu {
            switch page {
            case .folder(let directory): OpenWithMenu(target: directory, settings: active.preferences.menu)
            case .downloads: OpenWithMenu(target: active.downloads, settings: active.preferences.menu)
            case .pinned, .recent: EmptyView()
            }
            if let newTab { Button("Open in New Tab") { newTab(page) } }
            if let opposite { Button("Browse in Other Pane") { opposite(page) } }
        }
    }
}

struct FilesBrowserView: View {
    @Bindable var files: FilesModel
    let dismiss: () -> Void
    struct Pane {
        let active: Bool
        let activate: () -> Void
        let newTab: (FilesModel.Page) -> Void
        let opposite: (FilesModel.Page) -> Void
        let otherPane: FilesModel?
        let compact: Bool
        let terminalVisible: Bool
        let terminalFocused: Bool
        let toggleTerminal: () -> Void
        let showPreview: () -> Void
        var plugins: [BrowserPlugin] = []
        var refreshing = false
        var send: (String, String, String?) -> Void = { _, _, _ in }
    }
    var pane: Pane? = nil
    @Environment(\.shelfPalette) private var palette
    @State private var listing = FileBrowser.Listing()
    @State private var loading = true
    @State private var revision = 0
    @State private var changes = FileChanges(background: true)
    private var recursiveQuery: String? {
        guard files.directory != nil, files.searching, files.includeSubfolders else { return nil }
        let query = files.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? nil : query
    }
    @State private var loaded: Request?
    @State private var filtered: [BrowserItem] = []
    @State private var filteredQuery = ""
    @State private var preparingTrash: BrowserItem?
    @State private var path = ""
    @State private var editingPath = false
    @State private var name = ""
    @State private var creatingFolder: Bool?
    @State private var writing = false
    @AppStorage(FileRouting.enabledKey) private var standaloneEnabled = true
    @AppStorage(FileRouting.expandKey) private var expandInFiles = true
    @State private var addedShortcut = false
    @State private var error: String?
    @State private var selected: String?
    @State private var keyboardSelection = false
    @State private var preview: URL?
    @State private var trashTarget: FileBrowser.TrashRequest?
    @FocusState private var focus: Field?
    private enum Field { case list, path, name, search }

    private struct Request: Equatable {
        let page: FilesModel.Page
        let source: FileBrowser.Source
        let hidden: Bool
        let revision: Int
        let revealRevision: Int
        let sort: FileBrowser.Sort?
        let recursiveQuery: String?
    }

    private struct Search: Equatable {
        let request: Request
        let filter: String
    }

    var body: some View {
        let request = Request(page: files.page, source: files.source, hidden: files.showHidden, revision: revision,
                              revealRevision: files.revealRevision, sort: files.sort, recursiveQuery: recursiveQuery)
        let query = request.recursiveQuery == nil ? files.filter : ""
        let items = loaded?.page == request.page && loaded?.recursiveQuery == request.recursiveQuery
            && filteredQuery == query ? filtered : []
        HStack(spacing: 0) {
            if pane == nil {
                FilesSidebar(active: files, showApplications: false)
                Divider()
            }
            interactiveList(items)
                .padding(pane == nil ? 12 : 0)
                .background(palette.foreground.opacity(pane == nil ? 0.035 : 0))
                .dropDestination(for: URL.self, isEnabled: files.page == .pinned || files.directory != nil) { urls, _ in
                    if files.directory != nil { copyItems(urls, into: files) }
                    else { files.pinDroppedFiles(urls) }
                }
        }
        .onAppear {
            if pane?.active != false { focus = .list }
            if pane == nil { files.preferences.reload() }
            else {
                selected = files.previewItem?.id
            }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: FilePreferences.changed)) { _ in
            if pane == nil { files.preferences.reload() }
        }
        .onChange(of: focus) { if focus != nil { pane?.activate() } }
        .onChange(of: pane?.active) {
            if let pane, pane.active && !pane.terminalFocused && focus == nil { focus = .list }
        }
        .onChange(of: pane?.terminalVisible) {
            if let pane, pane.active && !pane.terminalVisible { focus = .list }
        }
        .onChange(of: files.page) { resetLocation() }
        .onChange(of: selected) {
            if pane != nil {
                files.previewItem = selected.flatMap { id in items.first { $0.id == id } }
            }
        }
        .onChange(of: files.filter) {
            selected = nil
        }
        .task(id: preparingTrash) {
            guard let item = preparingTrash else { return }
            do {
                let target = try await FileBrowser.TrashRequest.prepare(item)
                if !Task.isCancelled { trashTarget = target }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { preparingTrash = nil }
        }
        .task(id: Search(request: request, filter: query)) {
            do {
                let next: FileBrowser.Listing
                if loaded == request {
                    next = listing
                } else if let query = request.recursiveQuery, case .folder(let directory) = request.source {
                    changes.stop()
                    loading = true
                    try await Task.sleep(for: .milliseconds(200))
                    next = try await FileBrowser.search(directory, query: query, showHidden: request.hidden, sort: request.sort)
                } else {
                    next = try await FileBrowser.read(request.source, showHidden: request.hidden, sort: request.sort,
                                                      revealing: files.pendingReveal)
                }
                try Task.checkCancellation()
                let directories = request.source.directories.subtracting(next.inaccessible)
                changes.watch(directories) { [revision = $revision] in revision.wrappedValue += 1 }
                let visible = try await next.matching(query)
                try Task.checkCancellation()
                loaded = request
                listing = next
                filtered = visible
                filteredQuery = query
                loading = false
                if let item = files.takeReveal(in: visible, revision: request.revealRevision) {
                    preview = nil
                    editingPath = false
                    keyboardSelection = true
                    selected = item.id
                    pane?.activate()
                    focus = .list
                }
                let current = selected.flatMap { id in visible.first { $0.id == id } }
                if current == nil { selected = nil }
                if pane != nil { files.previewItem = current }
            } catch {}
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if files.page == .recent { revision += 1 }
        }
        .onDisappear {
            changes.stop()
            loaded = nil
            if pane == nil { files.endSearch() }
        }
    }

    private func interactiveList(_ items: [BrowserItem]) -> some View {
        VStack(spacing: 8) {
            navigation(items)
            if let pane {
                ForEach(pane.plugins) { plugin in
                    if let notice = plugin.tools.notice {
                        HStack(spacing: 8) {
                            Text(plugin.name).fontWeight(.semibold).lineLimit(1)
                            Text(notice.text).foregroundStyle(.secondary).lineLimit(2).help(notice.text)
                            Spacer(minLength: 0)
                            Button(notice.action.title) { pane.send(plugin.id, notice.action.id, nil) }
                            Button(notice.dismiss.title) { pane.send(plugin.id, notice.dismiss.id, nil) }
                        }
                        .disabled(pane.refreshing)
                        .buttonStyle(.bordered).font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(palette.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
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
            beginSearch()
            return .handled
        }
        .onKeyPress(keys: ["l"]) { key in
            guard key.modifiers == .command, preview == nil else { return .ignored }
            editPath()
            return .handled
        }
        .onKeyPress(keys: [.delete], phases: .down) { key in
            guard key.modifiers == .command, focus == .list, pane?.active == true,
                  let item = items.first(where: { $0.id == selected }), item.available else { return .ignored }
            requestTrash(item)
            return .handled
        }
        .onKeyPress(.space) {
            guard focus == .list else { return .ignored }
            if preview != nil { preview = nil }
            else if let item = selection(items), item.available { preview = item.url }
            return .handled
        }
        .onKeyPress(.escape) {
            if preparingTrash != nil { preparingTrash = nil }
            else if trashTarget != nil { trashTarget = nil }
            else if preview != nil { preview = nil }
            else if creatingFolder != nil { creatingFolder = nil; focus = .list }
            else if editingPath { editingPath = false; error = nil; focus = .list }
            else if files.searching { files.endSearch(); focus = .list }
            else { dismiss() }
            return .handled
        }
    }

    private func browser(_ items: [BrowserItem]) -> some View {
        VStack(spacing: 8) {
            if let target = trashTarget {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Move “\(target.item.name)” to Trash?").fontWeight(.medium).lineLimit(2)
                    Text(target.item.id).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    HStack {
                        Spacer()
                        Button("Cancel") { trashTarget = nil; focus = .list }
                        Button("Move to Trash", role: .destructive) { moveToTrash(target) }
                    }
                }.padding(10).background(.primary.opacity(0.055), in: .rect(cornerRadius: 8))
            }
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
            columns(count: items.count)
            results(items)
        }
    }

    private func beginSearch() {
        pane?.activate()
        editingPath = false
        error = nil
        files.searching = true
        preview = nil
        Task { @MainActor in focus = .search }
    }

    private func filter(_ items: [BrowserItem]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search by name", text: $files.filter)
                .textFieldStyle(.plain)
                .focused($focus, equals: .search)
                .onSubmit { if let item = selection(items) { open(item) } }
                .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                    move(key.key == .downArrow ? 1 : -1, items)
                }
            if files.directory != nil {
                Toggle("Subfolders", isOn: $files.includeSubfolders)
                    .toggleStyle(.button).fixedSize()
                    .help("Include subfolders in search")
            }
            icon("xmark", "Close search (Esc)") { files.endSearch(); focus = .list }
        }
    }

    private func editPath() {
        guard creatingFolder == nil else { return }
        files.endSearch()
        preview = nil
        path = files.directory?.path ?? ""
        editingPath = true
        Task { @MainActor in focus = .path }
    }

    private func resetLocation() {
        trashTarget = nil
        editingPath = false
        path = files.directory?.path ?? ""
        files.endSearch()
        name = ""
        error = nil
        creatingFolder = nil
        selected = nil
        preview = nil
        if pane?.active != false { focus = .list }
        preparingTrash = nil
        loaded = nil
        listing = .init()
        filtered = []
        loading = true
    }

    private var singleSource: URL? {
        files.page == .recent && files.folders.count == 1 ? files.folders.first : nil
    }

    private func goUp() {
        guard let directory = files.directory, directory.path != "/" else { return }
        navigate(directory.deletingLastPathComponent())
    }

    @ViewBuilder private func pathActions(_ pane: Pane) -> some View {
        let plugins = pane.plugins.filter { $0.tools.toolbar?.placement == "path" }
        if let first = plugins.first, let action = first.tools.toolbar {
            if plugins.count == 1 {
                Button { pane.send(first.id, action.id, nil) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: action.icon ?? "puzzlepiece.extension").font(.caption)
                        Text(action.title).truncationMode(.tail)
                    }
                    .foregroundStyle(palette.highlight)
                    .contentShape(Rectangle())
                }
                .help(first.name + " · " + action.title)
                .accessibilityLabel(first.name + " " + action.title)
                .disabled(pane.refreshing)
            } else {
                Menu {
                    ForEach(plugins) { plugin in
                        if let tool = plugin.tools.toolbar {
                            Button(plugin.name + " · " + tool.title) { pane.send(plugin.id, tool.id, nil) }
                        }
                    }
                } label: { Image(systemName: "puzzlepiece.extension").foregroundStyle(palette.highlight) }
                .menuStyle(.borderlessButton).fixedSize().disabled(pane.refreshing)
            }
        }
    }

    private func breadcrumbs(_ directory: URL) -> some View {
        var parents: [URL] = []
        var current = directory
        while current.path != "/" {
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { break }
            parents.append(parent)
            current = parent
        }
        let home = URL.homeDirectory.path
        func label(_ folder: URL) -> String {
            if folder.path == home { return "~" }
            return folder.path == "/" ? "/" : folder.lastPathComponent
        }
        func trail(_ count: Int) -> some View {
            HStack(spacing: 5) {
                if parents.count > count {
                    Menu {
                        ForEach(parents.dropFirst(count), id: \.path) { parent in
                            Button(parent.path) { navigate(parent) }
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Parent folders")
                }
                ForEach(parents.prefix(count).reversed(), id: \.path) { parent in
                    Button(label(parent)) { navigate(parent) }.help(parent.path)
                        .contextMenu { OpenWithMenu(target: parent, settings: files.preferences.menu) }
                    Image(systemName: "chevron.right").font(.system(size: 9))
                }
            }
            .foregroundStyle(.secondary)
        }
        return HStack(spacing: 5) {
            if !parents.isEmpty {
                ViewThatFits(in: .horizontal) {
                    trail(parents.count).fixedSize()
                    trail(2).fixedSize()
                    trail(1).fixedSize()
                    trail(0)
                }.layoutPriority(-1)
            }
            Button(action: editPath) {
                Text(label(directory)).fontWeight(.medium).truncationMode(.middle)
            }
            .help("Edit path (⌘L)\n" + directory.path)
            .contextMenu { OpenWithMenu(target: directory, settings: files.preferences.menu) }
            if let pane { pathActions(pane) }
            Color.clear.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(-2).contentShape(Rectangle()).onTapGesture(perform: editPath)
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .lineLimit(1)
    }

    private func navigation(_ items: [BrowserItem]) -> some View {
        HStack(spacing: 5) {
            icon("chevron.left", "Back (⌘[)") { files.back() }.disabled(!files.canGoBack)
            icon("chevron.right", "Forward (⌘])") { files.forward() }.disabled(!files.canGoForward)
            icon("arrow.up", "Parent Folder (⌘↑)", perform: goUp)
                .disabled(files.directory == nil || files.directory?.path == "/")
            HStack(spacing: 6) {
                if files.searching {
                    filter(items)
                } else if editingPath {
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
                    if let directory = files.directory {
                        breadcrumbs(directory)
                    } else {
                        Button(action: editPath) {
                            HStack(spacing: 7) {
                                Image(systemName: files.page == .recent ? "clock" : "pin")
                                    .foregroundStyle(.secondary)
                                Text(files.page == .recent ? "Recent" : "Pinned")
                                    .lineLimit(1).truncationMode(.head)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Edit path (⌘L)")
                    }
                    if let directory = files.directory {
                        icon("doc.on.doc", "Copy Path") { copy(directory) }
                    }
                }
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(palette.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            if !files.searching {
                if files.directory != nil && preview == nil {
                    Menu { creation } label: { toolbarSymbol("plus") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Create")
                }
                icon("arrow.clockwise", "Refresh") { revision += 1 }
                icon("magnifyingglass", "Search (⌘F)", perform: beginSearch)
            }
            if let pane {
                let terminal = icon("terminal", "Toggle terminal (⌥⌘T)", perform: pane.toggleTerminal)
                if pane.terminalVisible {
                    terminal.foregroundStyle(palette.symbol)
                } else {
                    terminal
                }
            }
            if pane == nil { options }
            if pane == nil {
                let useFiles = standaloneEnabled && expandInFiles && FilesLauncher.application != nil
                icon("arrow.up.left.and.arrow.down.right", useFiles ? "Open in Files" : "Open in Finder") {
                    Task {
                        do {
                            try await FilesLauncher.expand(files, useFiles: useFiles)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
            if pane == nil { icon("chevron.down", "Close Files", perform: dismiss) }
        }
    }

    private func toolbarSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .resizable().scaledToFit()
            .frame(width: symbol == "terminal" ? 15 : 12, height: 12)
            .frame(width: 20, height: 24).contentShape(Rectangle())
    }

    private func icon(_ symbol: String, _ label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            toolbarSymbol(symbol)
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private var creation: some View {
        Group {
            Button("New File…") { beginCreation(false) }
            Button("New Folder…") { beginCreation(true) }
        }
    }

    private var modifiedWidth: CGFloat { pane == nil ? 95 : 115 }
    private var sizeWidth: CGFloat { pane == nil ? 50 : 65 }

    private func columns(count: Int) -> some View {
        func header(_ column: FileBrowser.Sort.Column) -> some View {
            let current = files.sort?.column == column
            return Button {
                pane?.activate()
                let ascending = current ? files.sort?.ascending == false : column == .name
                files.sort = .init(column: column, ascending: ascending)
            } label: {
                HStack(spacing: 4) {
                    Text(column.rawValue)
                    if column == .name && !loading {
                        Text("(\(count.formatted()))").foregroundStyle(.secondary).monospacedDigit()
                            .accessibilityLabel("\(count) items")
                    }
                    if current {
                        Image(systemName: files.sort?.ascending == true ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                }
                .frame(maxWidth: .infinity, alignment: column == .size ? .trailing : .leading)
                .contentShape(Rectangle())
            }
            .foregroundStyle(current ? .primary : .secondary)
            .accessibilityValue(current ? (files.sort?.ascending == true ? "Ascending" : "Descending") : "")
        }
        return HStack(spacing: 9) {
            header(.name)
            if files.directory == nil && files.sort != nil {
                icon("arrow.uturn.backward", "Restore default order") { pane?.activate(); files.sort = nil }
            }
            header(.modified).frame(width: modifiedWidth)
            header(.size).frame(width: sizeWidth)
        }
        .font(.caption.weight(.medium)).buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private func results(_ items: [BrowserItem]) -> some View {
        let activeID = pane == nil ? (selected ?? items.first?.id) : (pane?.active == true ? selected : nil)
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 1) {
                    if files.page == .recent && files.sort == nil {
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
                            row(item, active: item.id == activeID).id(item.id)
                        }
                    } else {
                        ForEach(items) { item in row(item, active: item.id == activeID).id(item.id) }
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
            .contextMenu {
                if let directory = files.directory {
                    creation
                    if files.preferences.menu.showsFolderApps {
                        Divider()
                        OpenWithMenu(target: directory, settings: files.preferences.menu)
                    }
                }
            }
        }
    }

    private var emptyMessage: String {
        if !files.filter.isEmpty { return "No matching files" }
        if !listing.inaccessible.isEmpty { return "Check folder access in Privacy & Security." }
        if files.directory != nil { return "Empty folder" }
        switch files.page {
        case .pinned: return "Drop files or folders here to pin them."
        default: return "Add folders to Recent from the settings menu."
        }
    }

    private func selection(_ items: [BrowserItem]) -> BrowserItem? {
        selected.flatMap { id in items.first { $0.id == id } } ?? items.first
    }

    private func move(_ step: Int, _ items: [BrowserItem]) -> KeyPress.Result {
        guard !items.isEmpty else { return .ignored }
        keyboardSelection = true
        let current = selected.flatMap { id in items.firstIndex { $0.id == id } } ?? (pane == nil ? 0 : -1)
        selected = items[min(items.count - 1, max(0, current + step))].id
        return .handled
    }

    private func decorationColor(_ color: String?) -> Color {
        switch color {
        case "green": .green
        case "orange": .orange
        case "blue": .blue
        case "red": .red
        default: palette.symbol
        }
    }

    private func row(_ item: BrowserItem, active: Bool) -> some View {
        let details = (pane?.plugins ?? []).compactMap { plugin in
            plugin.tools.decorations?[item.id]?.tooltip.map { plugin.name + " · " + $0 }
        }
        let showParent = recursiveQuery != nil || (files.directory == nil && singleSource == nil)
        let pinned = files.pinned.contains { $0.path == item.id }
        return HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(for: item.folder ? .folder : UTType(filenameExtension: item.url.pathExtension) ?? .data))
                .resizable().frame(width: 20, height: 20)
                .overlay(alignment: .bottomTrailing) {
                    if pinned {
                        Image(systemName: "pin.fill").font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(palette.background)
                            .frame(width: 12, height: 12).background(palette.symbol, in: Circle())
                            .offset(x: 3, y: 1).accessibilityLabel("Pinned")
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                if !item.available || showParent {
                    Text(item.available ? item.url.deletingLastPathComponent().path : "Unavailable")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 0)
            if let pane {
                ForEach(pane.plugins) { plugin in
                    if let mark = plugin.tools.decorations?[item.url.path] {
                        Text(String(mark.text.prefix(6))).font(.caption.monospaced().bold())
                            .foregroundStyle(decorationColor(mark.color))
                            .frame(minWidth: 16, minHeight: 22)
                            .accessibilityLabel(mark.tooltip ?? mark.text)
                            .help(mark.tooltip ?? plugin.name)
                    }
                }
            }
            Text(item.modified?.formatted(date: .numeric, time: .shortened) ?? "—")
                .lineLimit(1).minimumScaleFactor(0.85).frame(width: modifiedWidth, alignment: .leading)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(item.size.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "—")
                .lineLimit(1).minimumScaleFactor(0.85).frame(width: sizeWidth, alignment: .trailing)
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .frame(height: showParent ? 38 : (pane?.compact == true ? 26 : 34))
        .contentShape(Rectangle())
        .help((details + [item.id]).joined(separator: "\n"))
        .onTapGesture(count: pane == nil ? 1 : 2) { open(item) }
        .simultaneousGesture(TapGesture().onEnded {
            if pane != nil { keyboardSelection = false; selected = item.id; focus = .list }
        })
        .onDrag { NSItemProvider(object: item.url as NSURL) }
        .padding(.horizontal, 6)
        .background(palette.highlight.opacity(active ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onHover { inside in
            guard inside, pane == nil else { return }
            keyboardSelection = false
            selected = item.id
        }
        .contextMenu {
            let layout = files.preferences.menu.layout(folder: item.folder)
            let groups = layout.visible(Set(actions(for: item)))
            ForEach(groups.indices, id: \.self) { index in
                let group = groups[index]
                if group.submenu {
                    Menu(group.title) { menuActions(group, item: item, pinned: pinned) }
                } else {
                    if index > 0 { Divider() }
                    menuActions(group, item: item, pinned: pinned)
                }
            }
        }
    }

    private func menuActions(_ group: FileMenuPreferences.Group, item: BrowserItem, pinned: Bool) -> some View {
        ForEach(group.actions, id: \.self) { action in
            menuAction(action, item: item, pinned: pinned)
        }
    }

    private func actions(for item: BrowserItem) -> [FileMenuPreferences.Action] {
        FileMenuPreferences.Action.allCases.filter { action in
            switch action {
            case .pin, .copyPath: true
            case .newFile, .newFolder: files.directory != nil
            case .plugins: pane?.plugins.contains { $0.tools.menu?.isEmpty == false } == true
            case .openWith: item.available
            case .tab, .browse: item.available && pane != nil
            case .copy: item.available && pane?.otherPane?.directory != nil
            case .parent: item.available && files.directory == nil
            case .terminal: item.available && !item.folder
            default: item.available
            }
        }
    }

    @ViewBuilder private func menuAction(_ action: FileMenuPreferences.Action, item: BrowserItem, pinned: Bool) -> some View {
        let folder = item.folder ? item.url : item.url.deletingLastPathComponent()
        switch action {
        case .newFile: Button("New File…") { beginCreation(false) }
        case .newFolder: Button("New Folder…") { beginCreation(true) }
        case .open: Button("Open") { open(item) }
        case .openWith: OpenWithMenu(target: item.url, settings: files.preferences.menu, folder: item.folder)
        case .preview:
            if let pane {
                Button("Preview") { pane.activate(); selected = item.id; files.previewItem = item; pane.showPreview() }
            } else {
                Button("Quick Look") { selected = item.id; focus = .list; preview = item.url }
            }
        case .plugins:
            if let pane {
                ForEach(pane.plugins) { plugin in
                    if let actions = plugin.tools.menu, !actions.isEmpty {
                        Menu(plugin.name) {
                            ForEach(actions) { action in
                                Button(action.title) { pane.send(plugin.id, action.id, item.url.path) }
                            }
                        }
                    }
                }
            }
        case .copyPath: Button("Copy Path") { copy(item.url) }
        case .pin: Button(pinned ? "Unpin" : "Pin") { files.togglePin(item.url) }
        case .tab:
            Button(item.folder ? "Open in New Tab" : "Open Enclosing Folder in New Tab") { pane?.newTab(.folder(folder)) }
        case .browse: Button("Browse in Other Pane") { pane?.opposite(.folder(folder)) }
        case .copy:
            if let destination = pane?.otherPane, destination.directory != nil {
                Button("Copy to Other Pane") { copyItems([item.url], into: destination) }
            }
        case .parent: Button("Browse Enclosing Folder") { navigate(item.url.deletingLastPathComponent()) }
        case .terminal: Button("Open in Terminal") { terminal(folder) }
        case .trash: Button("Move to Trash…", role: .destructive) { requestTrash(item) }
        }
    }

    private func requestTrash(_ item: BrowserItem) {
        preparingTrash = item
    }

    private func moveToTrash(_ target: FileBrowser.TrashRequest) {
        let item = target.item
        trashTarget = nil
        error = nil
        Task {
            do {
                _ = try await target.confirm()
                if files.pinned.contains(where: { $0.path == item.id }) { files.preferences.unpin(item.url) }
                if selected == item.id { selected = nil }
                revision += 1
            } catch { self.error = error.localizedDescription }
        }
    }

    private var options: some View {
        Menu {
            if standaloneEnabled, let app = FilesLauncher.application {
                Button(addedShortcut ? "Shortcut added to ~/Applications" : "Add Files Shortcut to ~/Applications") {
                    do {
                        try FilesLauncher.shortcut(to: app)
                        addedShortcut = true
                    } catch { self.error = error.localizedDescription }
                }.disabled(addedShortcut)
                Divider()
            }
            Toggle("Show Hidden Files", isOn: $files.showHidden)
            if let directory = files.directory {
                Button(files.folders.contains(where: { $0.path == directory.path }) ? "Remove Folder from Recent" : "Include Folder in Recent") {
                    files.toggleFolder(directory)
                }
                OpenWithMenu(target: directory, settings: files.preferences.menu)
            }
            Section("Recent folders") {
                Button("Add Folder…") { chooseRecentFolder() }
                ForEach(files.folders, id: \.path) { url in
                    Menu(url.path) {
                        Button("Browse") { navigate(url) }
                        Button("Remove from Recent") { files.toggleFolder(url) }
                    }
                }
            }
        } label: { toolbarSymbol("gearshape") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Files settings")
    }

    private func chooseRecentFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add to Recent"
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if !files.folders.contains(where: { $0.path == url.path }) { files.toggleFolder(url) }
        }
    }

    private func navigate(_ url: URL) {
        if files.directory?.path != url.path { files.select(.folder(url)) }
        else { resetLocation(); revision += 1 }
    }

    private func open(_ item: BrowserItem) {
        guard item.available else { error = "This item is unavailable."; return }
        if item.folder { navigate(item.url) }
        else if !NSWorkspace.shared.open(item.url) { error = "Could not open this file." }
    }

    private func terminal(_ directory: URL) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            error = "Terminal is unavailable."
            return
        }
        Task {
            do {
                try await FilesLauncher.openItem(directory, in: app)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func copyItems(_ urls: [URL], into destination: FilesModel) {
        guard let directory = destination.directory else { return }
        error = nil
        Task {
            do { try await destination.copyHere(urls, into: directory) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    private func beginCreation(_ folder: Bool) {
        pane?.activate()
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
                files.reveal(url.lastPathComponent, in: directory)
            } catch {
                if files.directory == directory { self.error = error.localizedDescription }
            }
        }
    }
}

struct FileQuickLook: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .compact)!
        // SwiftUI can remove the view before or after its window closes.
        // Give dismantleNSView sole ownership of closing Quick Look.
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {}
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

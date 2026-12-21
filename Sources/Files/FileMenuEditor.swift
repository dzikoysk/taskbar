import SwiftUI
import UniformTypeIdentifiers

struct FileMenuEditor: View {
    let preferences: FilePreferences
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FileMenuPreferences
    @State private var folders: FileMenuPreferences.Layout
    @State private var files: FileMenuPreferences.Layout
    @State private var apps: [URL]
    @State private var showingApps = false
    @State private var folder = false

    init(preferences: FilePreferences) {
        self.preferences = preferences
        let menu = preferences.menu
        _draft = State(initialValue: menu)
        _folders = State(initialValue: menu.layout(folder: true))
        _files = State(initialValue: menu.layout(folder: false))
        _apps = State(initialValue: FilesLauncher.folderApplications(menu, includeHidden: true))
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Context Menu").font(.title3.bold())
                Spacer()
                Picker("Item", selection: $folder) {
                    Text("Files").tag(false)
                    Text("Folders").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Picker("Edit", selection: $showingApps) {
                Text("Actions").tag(false)
                Text("Open With").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if showingApps {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if folder {
                            ForEach(apps.indices, id: \.self) { index in
                                appRow(apps[index], index)
                            }
                        } else {
                            Text("The default app appears first. Add favorites here to list them before other compatible apps for every file.")
                                .foregroundStyle(.secondary).padding(.vertical, 10)
                            let paths = draft.fileApps ?? []
                            ForEach(paths.indices, id: \.self) { index in
                                favorite(paths, index)
                            }
                        }
                    }.padding(.horizontal, 10)
                }.background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            } else {
                MenuTree(layout: folder ? $folders : $files, folder: folder)
            }
            HStack {
                if showingApps {
                    Button("Add App…", action: addApp)
                } else {
                    Button("Add Section") { addGroup(submenu: false) }
                    Button("Add Submenu") { addGroup(submenu: true) }
                }
                Button("Reset") {
                    let defaults = FileMenuPreferences()
                    if !showingApps {
                        if folder { folders = defaults.layout(folder: true) }
                        else { files = defaults.layout(folder: false) }
                    } else if folder {
                        draft.hiddenApps = []
                        draft.order = []
                        draft.added = []
                        reload()
                    } else {
                        draft.fileApps = nil
                    }
                }.help("Restore defaults for this view")
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") {
                    draft.folderLayout = folders
                    draft.fileLayout = files
                    preferences.menu = draft
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 560, height: 550)
    }

    private func addGroup(submenu: Bool) {
        let group = FileMenuPreferences.Group(name: submenu ? "New submenu" : "New section", submenu: submenu)
        if folder { folders.groups.insert(group, at: 0) }
        else { files.groups.insert(group, at: 0) }
    }

    private func favorite(_ paths: [String], _ index: Int) -> some View {
        let path = paths[index]
        return HStack {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 20, height: 20)
            Text(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent).lineLimit(1)
            Spacer()
            Button { draft.fileApps?.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                .help("Remove favorite")
            orderButtons(index, count: paths.count) { draft.fileApps?.swapAt(index, $0) }
        }.buttonStyle(.borderless).frame(height: 34).help(path)
    }

    @ViewBuilder private func appRow(_ app: URL, _ index: Int) -> some View {
        if let id = Bundle(url: app)?.bundleIdentifier {
            let name = app.deletingPathExtension().lastPathComponent
            HStack {
                Toggle(isOn: Binding(get: { !draft.hiddenApps.contains(id) }, set: { visible in
                    if visible { draft.hiddenApps.remove(id) } else { draft.hiddenApps.insert(id) }
                })) {
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 20, height: 20)
                        Text(name).lineLimit(1)
                    }
                }.toggleStyle(.checkbox).help(app.path)
                Spacer()
                if draft.added.contains(app.path) {
                    Button { draft.added.removeAll { $0 == app.path }; reload() } label: { Image(systemName: "minus.circle") }
                        .help("Remove custom app")
                }
                Button { move(index, -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).accessibilityLabel("Move " + name + " up")
                Button { move(index, 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == apps.count - 1).accessibilityLabel("Move " + name + " down")
            }.buttonStyle(.borderless).frame(height: 34)
        }
    }

    private func move(_ index: Int, _ offset: Int) {
        apps.swapAt(index, index + offset)
        draft.order = apps.map(\.path)
    }

    private func reload() {
        apps = FilesLauncher.folderApplications(draft, includeHidden: true)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        if !folder {
            var paths = draft.fileApps ?? []
            paths.removeAll { $0 == url.path }
            draft.fileApps = [url.path] + paths
            return
        }
        draft.hiddenApps.remove(id)
        if !apps.contains(url) { draft.added.insert(url.path, at: 0) }
        reload()
    }
}

@MainActor private func orderButtons(_ index: Int, count: Int, move: @escaping (Int) -> Void) -> some View {
    HStack(spacing: 8) {
        Button { move(index - 1) } label: { Image(systemName: "chevron.up") }
            .disabled(index == 0).help("Move up").accessibilityLabel("Move up")
        Button { move(index + 1) } label: { Image(systemName: "chevron.down") }
            .disabled(index + 1 >= count).help("Move down").accessibilityLabel("Move down")
    }.buttonStyle(.borderless)
}

private struct MenuTree: View {
    typealias Action = FileMenuPreferences.Action
    @Binding var layout: FileMenuPreferences.Layout
    let folder: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(layout.groups) { group in
                    if let index = layout.groups.firstIndex(where: { $0.id == group.id }) {
                        section(group, index)
                    }
                }
                let hidden = Action.allCases.filter { action in
                    !(folder && action == .terminal) && !layout.groups.contains { $0.actions.contains(action) }
                }
                if !hidden.isEmpty {
                    Text("Hidden").font(.headline).foregroundStyle(.secondary)
                    ForEach(hidden, id: \.self) { action in
                        HStack {
                            Text(action.title).foregroundStyle(.secondary)
                            Spacer()
                            destinations(action, current: nil)
                        }
                    }
                }
            }.padding(10)
        }.background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func section(_ group: FileMenuPreferences.Group, _ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: group.submenu ? "folder" : "rectangle.split.1x2")
                TextField(group.submenu ? "Submenu" : "Section", text: Binding(
                    get: { layout.groups.first { $0.id == group.id }?.name ?? "" },
                    set: { name in
                        if let i = layout.groups.firstIndex(where: { $0.id == group.id }) { layout.groups[i].name = name }
                    }
                )).textFieldStyle(.plain).font(.headline)
                Picker("Display", selection: Binding(
                    get: { layout.groups.first { $0.id == group.id }?.submenu ?? false },
                    set: { value in
                        if let i = layout.groups.firstIndex(where: { $0.id == group.id }) { layout.groups[i].submenu = value }
                    }
                )) {
                    Text("Divider").tag(false)
                    Text("Submenu").tag(true)
                }.labelsHidden().frame(width: 114).controlSize(.small)
                Button { layout.groups.remove(at: index) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).disabled(layout.groups.count == 1)
                    .help("Remove group and hide its actions")
                orderButtons(index, count: layout.groups.count) { layout.groups.swapAt(index, $0) }
            }
            if group.actions.isEmpty {
                Text("Use Move to on an action to add it here.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(group.actions, id: \.self) { action in
                HStack {
                    Text(action.title)
                    Spacer()
                    destinations(action, current: group.id)
                    if let i = group.actions.firstIndex(of: action) {
                        orderButtons(i, count: group.actions.count) { layout.groups[index].actions.swapAt(i, $0) }
                    }
                }.padding(.leading, 22).frame(height: 24)
            }
        }
        .padding(10).background(.background, in: RoundedRectangle(cornerRadius: 7))
    }

    private func destinations(_ action: Action, current: UUID?) -> some View {
        Menu(current == nil ? "Show in" : "Move to") {
            ForEach(layout.groups) { group in
                Button(group.title) { layout.move(action, to: group.id) }.disabled(current == group.id)
            }
            if current != nil {
                Divider()
                Button("Hide") { layout.move(action, to: nil) }
            }
        }.fixedSize().controlSize(.small)
    }
}

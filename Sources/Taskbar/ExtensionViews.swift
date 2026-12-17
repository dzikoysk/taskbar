import SwiftUI

struct ExtensionButton: View {
    let plugin: InstalledExtension
    let store: ExtensionStore
    let metrics: ShelfMetrics
    let clockFont: Font
    @Environment(\.shelfPalette) private var palette
    @State private var showDetails = false

    private var tint: Color {
        switch plugin.item?.color {
        case "red": .red
        case "orange": .orange
        case "green": .green
        case "blue": .blue
        case "accent": palette.symbol
        default: palette.foreground.opacity(plugin.id == "builtin.claude" ? 0.6 : 1)
        }
    }

    var body: some View {
        let icon = plugin.item?.icon ?? plugin.manifest?.icon ?? ""
        let usage = plugin.id == "builtin.codex" || plugin.id == "builtin.claude"
        let tooltip = plugin.error ?? plugin.item?.tooltip ?? plugin.name
        Button {
            if plugin.error != nil { store.refresh(plugin.id) }
            else {
                if plugin.item?.popover != nil { showDetails.toggle() }
                if plugin.manifest?.clickable == true { store.run(plugin.id, action: "click") }
            }
        } label: {
            HStack(spacing: metrics.points(usage ? 9 : 3)) {
                if plugin.error != nil {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(palette.warning)
                } else {
                    if icon == "codex" || icon == "claude" {
                        let size = metrics.points(icon == "codex" ? 12 : 14)
                        UsageMark(claude: icon == "claude")
                            .frame(width: size, height: size)
                            .offset(y: usage ? 1 / metrics.displayScale : 0)
                    } else if !icon.isEmpty {
                        Image(systemName: icon).font(.system(size: metrics.points(13)))
                    }
                    Text(verbatim: plugin.item?.text ?? "–").lineLimit(1).monospacedDigit()
                }
            }
            .foregroundStyle(tint)
            .font(usage ? clockFont.weight(.regular) : .system(size: metrics.points(11), weight: .medium))
            .padding(.horizontal, metrics.points(4))
            .frame(minHeight: metrics.buttonHeight)
            .fixedSize(horizontal: true, vertical: false)
            .overlay(alignment: .topTrailing) {
                if plugin.item?.badge == true { Circle().fill(.red).frame(width: metrics.points(7), height: metrics.points(7)) }
            }
        }
        .buttonStyle(ShelfButtonStyle())
        .help(tooltip)
        .accessibilityLabel(plugin.name)
        .accessibilityValue(tooltip)
        .popover(isPresented: $showDetails, arrowEdge: .top) {
            ScrollView {
                Text(verbatim: plugin.item?.popover ?? "").frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding().frame(width: 280, height: 180)
        }
        .contextMenu {
            ForEach(Array((plugin.item?.menu ?? []).enumerated()), id: \.offset) { _, item in
                Button(item.title) { store.run(plugin.id, action: "menu:" + item.id) }
            }
            Divider()
            Button("Refresh \(plugin.name)") { store.refresh(plugin.id) }
            Button("Disable \(plugin.name)") { store.setEnabled(false, id: plugin.id) }
        }
    }
}

struct LayoutSettings: View {
    @State private var centers: [String: CGFloat] = [:]
    @GestureState private var destination: String?

    private func reorder(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($destination) { value, target, _ in
                target = nearest(to: (centers[id] ?? value.startLocation.y) + value.translation.height)
            }
            .onEnded { value in
                guard let target = nearest(to: (centers[id] ?? value.startLocation.y) + value.translation.height),
                      let from = order.firstIndex(of: id),
                      let to = order.firstIndex(of: target), from != to else { return }
                move([from], to: to > from ? to + 1 : to)
            }
    }

    private func nearest(to y: CGFloat) -> String? {
        centers.filter { order.contains($0.key) }
            .min { abs($0.value - y) < abs($1.value - y) }?.key
    }

    @ObservedObject var store: ExtensionStore
    @ObservedObject var catalog: AppCatalog
    @State var editingPins = false

    private var order: [String] { editingPins ? catalog.pinnedApps.map(\.id) : store.order }

    private func move(_ indices: IndexSet, to target: Int) {
        if editingPins { catalog.movePins(indices, to: target) }
        else { store.move(indices, to: target) }
    }

    let manage: () -> Void
    var options = BarOptions()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Layout", selection: $editingPins) {
                    Text("Control order").tag(false)
                    Text("Pinned icons").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                if editingPins {
                    Toggle("Transparent logos by default", isOn: options.$monochromePins)
                        .toggleStyle(.switch).controlSize(.small)
                }
            }
            Text(editingPins
                 ? "Drag icons to reorder them. Choose Default to follow the setting above."
                 : "Drag controls above Windows to put them on the left, or below it to put them on the right.")
                .foregroundStyle(.secondary)
            let pins = editingPins ? catalog.pinnedApps : []
            let rows = editingPins ? pins.map(\.id) : store.order
            List {
                ForEach(rows, id: \.self) { id in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                            .frame(width: 20, height: 24)
                            .contentShape(Rectangle())
                            .highPriorityGesture(reorder(id))
                        let pin = pins.first { $0.id == id }
                        if let pin {
                            Image(nsImage: pin.icon).resizable().frame(width: 20, height: 20)
                            Text(pin.name).lineLimit(1)
                        } else {
                            Text(ExtensionStore.nativeNames[id] ?? store.plugins[id]?.name ?? id)
                                .fontWeight(id == "windows" ? .semibold : .regular).lineLimit(1)
                            if let plugin = store.plugins[id] {
                                Text(plugin.builtIn ? "Built-in extension" : plugin.fileLabel)
                                    .foregroundStyle(.secondary).font(.callout).lineLimit(1)
                            }
                        }
                        Spacer()
                        if let index = rows.firstIndex(of: id) {
                            Button { move([index], to: index - 1) } label: { Image(systemName: "chevron.up") }
                                .disabled(index == 0).accessibilityLabel("Move up")
                            Button { move([index], to: index + 2) } label: { Image(systemName: "chevron.down") }
                                .disabled(index + 1 == rows.count).accessibilityLabel("Move down")
                        }
                        if let pin {
                            let transparent = catalog.transparentPins[id] ?? options.monochromePins
                            Menu {
                                TrayLogoActions(app: pin, catalog: catalog)
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuIndicator(.hidden).fixedSize().disabled(!transparent)
                            .accessibilityLabel("Customize \(pin.name) logo")
                            Picker("Icon for \(pin.name)", selection: Binding(
                                get: { catalog.transparentPins[id] },
                                set: { catalog.setTransparentPin($0, for: id) }
                            )) {
                                Text("Default").tag(nil as Bool?)
                                Text("App icon").tag(Optional(false))
                                Text("Transparent logo").tag(Optional(true))
                            }
                            .labelsHidden().frame(width: 144)
                        } else {
                            visibility(id).frame(width: 144, alignment: .trailing)
                        }
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 4)
                    .background(destination == id ? Color.accentColor.opacity(0.18) : .clear)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midY }
                        action: { centers[id] = $0 }
                    .onDisappear { centers[id] = nil }
                }
                .onMove(perform: move)
            }
            .listStyle(.bordered)
            .overlay {
                if editingPins && order.isEmpty { Text("No pinned icons").foregroundStyle(.secondary) }
            }
            if !editingPins {
                HStack {
                    Text("Show Desktop at the far right")
                    Spacer()
                    options.desktop.picker("Show Desktop")
                }
            }
        }
    }

    @ViewBuilder private func visibility(_ id: String) -> some View {
        Group {
            switch id {
            case "launcher": options.launcher.picker("Applications button")
            case "pins": options.pins.picker("Pinned shortcuts")
            case "sound": options.sound.picker("Audio mixer")
            case "clock": options.clock.picker("Clock and calendar")
            case "windows": Text("Flexible").font(.caption).foregroundStyle(.secondary)
            default:
                if let plugin = store.plugins[id] {
                    if plugin.enabled {
                        ExtensionToggle(plugin: plugin, store: store)
                    } else {
                        Button("Set up", action: manage).help("Review access in Extensions")
                    }
                }
            }
        }
        .labelsHidden().toggleStyle(.switch).controlSize(.small)
    }
}

private struct ExtensionToggle: View {
    let plugin: InstalledExtension
    let store: ExtensionStore

    var body: some View {
        Toggle(plugin.name, isOn: Binding(get: { plugin.enabled }, set: { store.setEnabled($0, id: plugin.id) }))
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
            .disabled(!plugin.enabled && plugin.manifest == nil)
    }
}

struct ExtensionSettings: View {
    @ObservedObject var store: ExtensionStore
    @State private var source: InstalledExtension?
    @State private var creating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("New Extension…") { creating = true }
                Button("Open Folder") { store.openFolder() }
                Spacer()
                Button("Copy AI Instructions") {
                    copy("Copied the API and example. Paste them into a chat with your request.") { try ExtensionGuide.text() }
                }
                Menu("Agent Setup") {
                    if let executable = Bundle.main.executableURL?.path {
                        Button("Copy Agent Prompt") {
                            copy("Paste the prompt into a local agent chat and finish the sentence.") {
                                ExtensionGuide.prompt(executable: executable)
                            }
                        }
                        Button("Copy MCP Config") {
                            copy("Copied JSON for a read-only MCP server. Merge it into your client's mcpServers settings.") {
                                try ExtensionGuide.config(executable: executable)
                            }
                        }
                    }
                }
                .fixedSize()
            }
            Text("Only enable scripts you trust. Access labels are informational. Observed access covers Taskbar APIs from completed runs since the last reload. Crashes and timeouts can leave gaps.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(store.installed) { plugin in
                        ExtensionRow(plugin: plugin, store: store) { source = plugin }
                        Divider()
                    }
                }
                .padding(.horizontal, 12)
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 9))
            if let message = store.message {
                HStack {
                    Text(message).font(.callout).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { store.message = nil }
                }
            }
        }
        .sheet(item: $source) { plugin in
            ExtensionSourceView(plugin: plugin)
        }
        .sheet(isPresented: $creating) { NewExtensionView(store: store) }
    }

    private func copy(_ success: String, text: () throws -> String) {
        do {
            let value = try text()
            NSPasteboard.general.clearContents()
            store.message = NSPasteboard.general.setString(value, forType: .string) ? success : "Could not copy to the clipboard."
        } catch { store.message = error.localizedDescription }
    }
}

private struct NewExtensionView: View {
    let store: ExtensionStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create New Extension").font(.title2.bold())
            TextField("Extension name", text: $name, prompt: Text("My counter"))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onChange(of: name) { error = nil }
            Text("Taskbar will open a project folder with a working counter, a README and editor hints. Edit index.js and save to reload.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(verbatim: error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Extension") {
                    do {
                        let folder = try store.createProject(named: name)
                        dismiss()
                        store.openFolder(folder)
                    } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22).frame(width: 420)
        .onAppear { focused = true }
    }
}

private struct ExtensionSourceView: View {
    let plugin: InstalledExtension
    @Environment(\.dismiss) private var dismiss
    @State private var copyLabel = "Copy Source"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: plugin.fileLabel).font(.headline).lineLimit(1)
            Text(plugin.builtIn ? "Built-in extension • Read only" : "Source when opened • Reopen after saving edits")
                .foregroundStyle(.secondary)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: plugin.source.isEmpty ? (plugin.error ?? "This file is empty.") : plugin.source)
                    .font(.system(.body, design: .monospaced))
                    .fixedSize()
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button(copyLabel) {
                    NSPasteboard.general.clearContents()
                    copyLabel = NSPasteboard.general.setString(plugin.source, forType: .string) ? "Copied" : "Copy Failed"
                }
                .disabled(plugin.source.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 650, height: 420)
    }
}

private struct ExtensionRow: View {
    let plugin: InstalledExtension
    let store: ExtensionStore
    let showSource: () -> Void
    @State private var fields: [String: String] = [:]
    @State private var removal: ExtensionStore.Removal?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(plugin.name).font(.headline).lineLimit(1)
                Text(plugin.builtIn ? "Built-in" : plugin.fileLabel)
                    .foregroundStyle(.secondary).font(.callout).lineLimit(1)
                Spacer()
                Button("Show Source", action: showSource).controlSize(.small)
                if !plugin.builtIn {
                    Button {
                        do { removal = try store.removal(for: plugin.id) }
                        catch { store.message = error.localizedDescription }
                    } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Remove \(plugin.name)")
                    .help("Remove extension").buttonStyle(.borderless)
                }
                Button { store.refresh(plugin.id) } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reload \(plugin.name)").buttonStyle(.borderless)
                ExtensionToggle(plugin: plugin, store: store)
            }
            if let manifest = plugin.manifest {
                if !manifest.description.isEmpty { Text(manifest.description).font(.callout) }
                access("Requested", manifest.permissions)
                access("Observed", plugin.observed.sorted())
                if !plugin.undeclared.isEmpty {
                    access("Undeclared", plugin.undeclared.sorted()).foregroundStyle(.orange)
                }
            }
            if let error = plugin.error {
                Text(verbatim: error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }
            DisclosureGroup("Options and console") {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        if !plugin.builtIn {
                            Button("Open Folder") { store.openFolder(plugin.file.deletingLastPathComponent()) }
                        }
                        if let author = plugin.manifest?.author, !author.isEmpty { Text(verbatim: author) }
                        Spacer()
                        Toggle("All displays", isOn: Binding(get: { plugin.allDisplays },
                            set: { store.setDisplays($0, id: plugin.id) }))
                        if !plugin.builtIn {
                            Toggle("Presentation Mode", isOn: Binding(get: { plugin.present },
                                set: { store.setPresented($0, id: plugin.id) }))
                        }
                    }
                    if let settings = plugin.manifest?.settings, !settings.isEmpty {
                        ForEach(settings.keys.sorted(), id: \.self) { key in
                            TextField(key, text: Binding(get: { fields[key] ?? settings[key] ?? "" }, set: { fields[key] = $0 }))
                        }
                        Button("Apply Settings") { store.saveSettings(fields, id: plugin.id) }
                    }
                    Text(verbatim: plugin.log.isEmpty ? "No console output" : plugin.log.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
                .onAppear { fields = store.settings(plugin.id) }
                .padding(.top, 6)
            }
            .font(.callout)
        }
        .padding(.vertical, 13)
        .alert(item: $removal) { item in
            let name = item.target.lastPathComponent
            let detail = item.isProject
                ? "The entire project folder \"\(name)\" and all its files will move to the Trash."
                : "The file \"\(name)\" will move to the Trash."
            return Alert(title: Text("Remove extension?"),
                         message: Text(verbatim: detail + " Script settings and saved data will remain. Layout and visibility will reset."),
                         primaryButton: .destructive(Text("Move to Trash")) {
                             do {
                                 try store.remove(item)
                                 store.message = "Moved \"\(name)\" to the Trash."
                             } catch { store.message = error.localizedDescription }
                         },
                         secondaryButton: .cancel())
        }
    }

    private func access(_ title: String, _ values: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).foregroundStyle(.secondary).frame(width: 86, alignment: .leading)
            Text(verbatim: values.isEmpty ? "None" : values.joined(separator: ", ")).textSelection(.enabled)
        }
        .font(.callout)
    }
}

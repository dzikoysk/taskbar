import SwiftUI

struct ExtensionButton: View {
    let plugin: InstalledExtension
    let store: ExtensionStore
    let metrics: ShelfMetrics
    @Environment(\.shelfPalette) private var palette
    let show: () -> Void

    var body: some View {
        let icon = plugin.item?.icon ?? plugin.manifest?.icon ?? ""
        let item = plugin.item
        let style = item?.style
        let tint = ExtensionDesign.color(item?.color, palette: palette) ?? palette.foreground
        let tooltip = plugin.error ?? plugin.item?.tooltip ?? plugin.name
        Button {
            if plugin.error != nil { store.refresh(plugin.id) }
            else {
                if item?.popover != nil || item?.panel != nil { show() }
                if plugin.manifest?.clickable == true { store.run(plugin.id, action: "click") }
            }
        } label: {
            HStack(spacing: metrics.points(min(24, max(0, style?.spacing ?? 3)))) {
                if plugin.error != nil {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(palette.warning)
                } else {
                    if !icon.isEmpty {
                        ExtensionIcon(name: icon, plugin: plugin, template: style?.template ?? true,
                            size: metrics.points(min(24, max(8, style?.iconSize ?? 13))))
                    }
                    if let inline = item?.inline {
                        ForEach(Array(inline.enumerated()), id: \.offset) { _, node in
                            ExtensionElement(node: node, plugin: plugin, store: store)
                        }
                    }
                    if item?.text != "" { Text(verbatim: item?.text ?? "–").lineLimit(1).monospacedDigit() }
                }
            }
            .foregroundStyle(tint)
            .opacity(plugin.error == nil ? min(1, max(0.1, style?.opacity ?? 1)) : 1)
            .font(.system(size: metrics.points(min(24, max(8, style?.size ?? 11))),
                          weight: ExtensionDesign.weight(style?.weight ?? "medium")))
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
    private enum Section { case controls, pins, media }
    @State private var section = Section.controls
    @ObservedObject private var media = MediaPreferences.shared
    private var editingPins: Bool { section == .pins }
    private var editingMedia: Bool { section == .media }

    private var order: [String] {
        if editingMedia { return media.sorted(Array(store.mediaSources)) }
        if editingPins { return catalog.pinnedApps.map(\.id) }
        return store.layoutControls
    }

    private func move(_ indices: IndexSet, to target: Int) {
        if editingMedia {
            var next = order
            next.move(fromOffsets: indices, toOffset: target)
            media.reorder(next)
        } else if editingPins { catalog.movePins(indices, to: target) }
        else {
            let visible = order
            let rows = IndexSet(indices.compactMap { store.order.firstIndex(of: visible[$0]) })
            let before = target < visible.count ? store.order.firstIndex(of: visible[target]) : nil
            store.move(rows, to: before ?? store.order.count)
        }
    }

    let manage: () -> Void
    var options = BarOptions()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Layout", selection: $section) {
                    Text("Control order").tag(Section.controls)
                    Text("Pinned icons").tag(Section.pins)
                    Text("Media player").tag(Section.media)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                if editingPins {
                    Toggle("Transparent logos by default", isOn: options.$monochromePins)
                        .toggleStyle(.switch).controlSize(.small)
                }
            }
            if editingMedia {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                    GridRow {
                        Toggle("Show title", isOn: options.$mediaShowTitle)
                        Picker("Text", selection: options.$mediaTextOrder) {
                            ForEach(PlayerStyle.TextOrder.allCases, id: \.self) { order in
                                Text(order.rawValue).tag(order)
                            }
                        }
                        .labelsHidden().disabled(!options.mediaShowTitle)
                        Picker("Position", selection: options.$mediaPosition) {
                            ForEach(PlayerStyle.Position.allCases, id: \.self) { position in
                                Text(position.rawValue.capitalized).tag(position)
                            }
                        }
                        .pickerStyle(.segmented).labelsHidden().disabled(!options.mediaShowTitle)
                    }
                    GridRow {
                        Text("Player icon")
                        Picker("Player icon", selection: options.$mediaIcon) {
                            Text("Match pinned icons").tag(BarOptions.MediaIcon.automatic)
                            Text("Full color").tag(BarOptions.MediaIcon.color)
                            Text("Monochrome").tag(BarOptions.MediaIcon.monochrome)
                            Text("Hidden").tag(BarOptions.MediaIcon.hidden)
                        }.labelsHidden()
                        Picker("Icon position", selection: options.$mediaIconLast) {
                            Text("First").tag(false)
                            Text("Last").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).disabled(options.mediaIcon == .hidden)
                    }
                    GridRow {
                        Toggle("Fixed title width", isOn: options.$mediaFixedWidth)
                            .disabled(!options.mediaShowTitle)
                        Stepper("\(options.mediaTitleWidth) pt", value: options.$mediaTitleWidth, in: 60...400, step: 4)
                            .disabled(!options.mediaShowTitle || !options.mediaFixedWidth)
                        Toggle("Use album cover when available", isOn: options.$mediaCover)
                            .disabled(options.mediaIcon == .hidden)
                            .help("Downloads artwork from the provider’s image host.")
                    }
                    GridRow {
                        Toggle("Keep icon next to title", isOn: options.$mediaAttachIcon)
                            .disabled(!options.mediaShowTitle || options.mediaIcon == .hidden)
                            .gridCellColumns(2)
                        Toggle("Show playback controls", isOn: options.$mediaShowPlayback)
                            .help("Show previous, play or pause, and next on the taskbar.")
                    }
                    ForEach(store.mediaProviders) { plugin in
                        if let manifest = plugin.manifest, !manifest.playerFields.isEmpty {
                            PlayerOptions(store: store, id: plugin.id, manifest: manifest)
                        }
                    }
                }
                Toggle("Hide the player’s window button while its widget is visible", isOn: options.$mediaReplaceWindow)
                    .disabled(!options.canReplacePlayerWindow)
                    .help("Applies to desktop players with a single window. Browser windows stay visible.")
                Divider()
            }
            Text(editingMedia
                 ? "Drag to set playback priority. Pin sources to show only those sources."
                 : editingPins
                 ? "Drag icons to reorder them. Choose Default to follow the setting above."
                 : "Drag controls above Windows to put them on the left, or below it to put them on the right.")
                .foregroundStyle(.secondary)
            let pins = editingPins ? catalog.pinnedApps : []
            let rows = order
            List {
                ForEach(rows, id: \.self) { id in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                            .frame(width: 20, height: 24)
                            .contentShape(Rectangle())
                            .highPriorityGesture(reorder(id))
                        let pin = pins.first { $0.id == id }
                        if editingMedia {
                            Text(store.plugins[id]?.name ?? id)
                                .lineLimit(1)
                        } else if let pin {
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
                        if editingMedia {
                            let pinned = media.pins.contains(id)
                            Button { media.togglePin(id) } label: {
                                Image(systemName: pinned ? "pin.fill" : "pin")
                                    .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
                                    .frame(width: 28, height: 24)
                            }
                            .help(pinned ? "Unpin source" : "Pin source")
                            .accessibilityLabel(pinned ? "Unpin source" : "Pin source")
                        } else if let pin {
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
                if editingPins && rows.isEmpty { Text("No pinned icons").foregroundStyle(.secondary) }
                if editingMedia && rows.isEmpty {
                    Text("Enable a media provider in Extensions.").foregroundStyle(.secondary)
                }
            }
            if section == .controls {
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
            case "media": options.media.picker("Media player")
            case "sound": options.sound.picker("Audio mixer")
            case "clock": options.clock.picker("Clock and calendar")
            case "windows": options.windowDisplayPicker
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

private struct PlayerOptions: View {
    @ObservedObject var store: ExtensionStore
    let id: String
    let manifest: ExtensionManifest

    var body: some View {
        let values = store.settings(id)
        let keys = manifest.playerFields
        ForEach(Array(stride(from: 0, to: keys.count, by: 2)), id: \.self) { start in
            GridRow {
                ForEach(keys[start...].prefix(2), id: \.self) { key in
                    if let field = manifest.fields[key] {
                        Toggle(field.label, isOn: Binding(
                            get: { manifest.playerValue(key, settings: values) },
                            set: { store.setPlayerOption($0, key: key, id: id) }
                        ))
                        .help(field.help ?? field.label)
                        .disabled(field.enabledBy.map { !manifest.playerValue($0, settings: values) } ?? false)
                        .gridCellColumns(key == keys[start] ? 2 : 1)
                    }
                }
            }
        }
    }
}

private struct ExtensionToggle: View {
    let plugin: InstalledExtension
    let store: ExtensionStore

    @State private var review: [String]?

    var body: some View {
        Toggle(plugin.name, isOn: Binding(get: { plugin.enabled }, set: { enabled in
            if enabled && !plugin.builtIn && !plugin.requiredAccess.isEmpty {
                review = plugin.requiredAccess.sorted()
            } else { store.setEnabled(enabled, id: plugin.id) }
        }))
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
            .disabled(!plugin.enabled && plugin.manifest == nil)
            .alert("Allow access for " + plugin.name + "?", isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }), presenting: review) { permissions in
                Button("Cancel", role: .cancel) {}
                Button("Allow and Enable") { store.setEnabled(true, id: plugin.id, approving: Set(permissions)) }
            } message: { permissions in
                let warning = permissions.contains(where: { $0.hasPrefix("process:") })
                    ? "Running programs can give this extension full access to your account. " : ""
                Text(warning + "Only enable code you trust. It can send data over HTTPS.\n\n" + permissions.joined(separator: "\n"))
            }
    }
}

struct ExtensionSettings: View {
    @ObservedObject var store: ExtensionStore
    @State private var source: InstalledExtension?
    @State private var creating = false
    @State private var selection: String?
    @State private var drafts: [String: [String: String]] = [:]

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
            let plugins = store.installed
            let selected = plugins.first { $0.id == selection } ?? plugins.first
            HStack(spacing: 0) {
                List(selection: Binding(get: { selected?.id }, set: { selection = $0 })) {
                    ForEach(plugins) { plugin in
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(plugin.name).lineLimit(1).fontWeight(.medium)
                                Text(plugin.error != nil ? "Error" : plugin.builtIn ? "Built-in" : "Local")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            ExtensionToggle(plugin: plugin, store: store)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .tag(plugin.id)
                        .help(plugin.name)
                    }
                }
                .listStyle(.inset)
                .frame(width: 190)
                Divider()
                if let selected {
                    ExtensionDetails(plugin: selected, store: store, showSource: { source = selected },
                        fields: Binding(get: { drafts[selected.id] ?? store.settings(selected.id) },
                                        set: { drafts[selected.id] = $0 }))
                        .id(selected.id)
                } else {
                    ContentUnavailableView("No extensions", systemImage: "puzzlepiece.extension")
                }
            }
            .background(.background)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary))
            .onChange(of: plugins.map(\.id)) { _, ids in
                drafts = drafts.filter { ids.contains($0.key) }
            }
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
        .sheet(isPresented: $creating) { NewExtensionView(selection: $selection, store: store) }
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
    @Binding var selection: String?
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
                        selection = "local." + folder.lastPathComponent + "/index.js"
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

private struct ExtensionDetails: View {
    let plugin: InstalledExtension
    let store: ExtensionStore
    let showSource: () -> Void
    @Binding var fields: [String: String]
    @State private var saving = false
    @State private var removal: ExtensionStore.Removal?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(plugin.name).font(.title3.bold()).lineLimit(1).help(plugin.name)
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
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !plugin.builtIn {
                        HStack {
                            Text(plugin.fileLabel).lineLimit(1).truncationMode(.middle).help(plugin.fileLabel)
                            Spacer()
                            Button("Open Folder") { store.openFolder(plugin.file.deletingLastPathComponent()) }
                                .controlSize(.small)
                        }
                        .foregroundStyle(.secondary)
                    }
                    if let manifest = plugin.manifest {
                        if !manifest.author.isEmpty { Text(manifest.author).foregroundStyle(.secondary) }
                        if !manifest.description.isEmpty { Text(manifest.description) }
                    }
                    if let error = plugin.error {
                        Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled)
                    }
                    Divider()
                    Text("Options").font(.headline)
                    if plugin.providesMedia {
                        Text("Customize playback in Layout → Media player.").foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Toggle("All displays", isOn: Binding(get: { plugin.allDisplays },
                                set: { store.setDisplays($0, id: plugin.id) }))
                            if !plugin.builtIn {
                                Toggle("Presentation Mode", isOn: Binding(get: { plugin.present },
                                    set: { store.setPresented($0, id: plugin.id) }))
                            }
                        }
                    }
                    if let manifest = plugin.manifest {
                        let options = Grid(alignment: .leading, horizontalSpacing: 18) {
                            PlayerOptions(store: store, id: plugin.id, manifest: manifest)
                        }
                        if let provider = manifest.oauth {
                            let account = OAuthAccount(id: plugin.id, provider: provider)
                            OAuthConnection(store: store, enabled: plugin.enabled, name: plugin.name, account: account) {
                                options
                            }.id(account.service)
                        } else if !manifest.playerFields.isEmpty {
                            options
                        }
                    }
                    if let manifest = plugin.manifest, !manifest.regularFields.isEmpty {
                        ForEach(manifest.regularFields, id: \.self) { key in
                            if let field = manifest.fields[key] {
                                setting(field, key: key, fallback: field.fallback ?? "")
                            }
                        }
                        Button("Apply Settings") {
                            saving = true
                            Task {
                                defer { saving = false }
                                if await store.saveSettings(fields, id: plugin.id) { fields = store.settings(plugin.id) }
                            }
                        }.disabled(saving)
                    }
                    Divider()
                    if !plugin.undeclared.isEmpty {
                        access("Undeclared", plugin.undeclared.sorted()).foregroundStyle(.orange)
                    }
                    DisclosureGroup("Permissions") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Only enable scripts you trust. HTTPS and storage permissions are informational.")
                            access("Requested", plugin.manifest?.permissions ?? [])
                            access("Observed", plugin.observed.sorted())
                            Text("Observed access covers completed runs since the last reload. Crashes and timeouts can leave gaps.")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 6)
                    }
                    Divider()
                    DisclosureGroup("Console") {
                        Text(verbatim: plugin.log.isEmpty ? "No console output" : plugin.log.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        }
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

    @ViewBuilder private func setting(_ field: ExtensionField, key: String, fallback: String) -> some View {
        let value = Binding(get: { fields[key] ?? fallback }, set: { fields[key] = $0 })
        switch field.type {
        case "secret":
            HStack {
                SecureField(field.label + " (unchanged if untouched)", text: value)
                Button("Clear") { fields[key] = "" }
            }
        case "boolean": Toggle(field.label, isOn: Binding(get: { value.wrappedValue == "true" },
                                                        set: { value.wrappedValue = String($0) }))
        case "select":
            Picker(field.label, selection: value) {
                ForEach(field.options ?? [], id: \.self) { Text(verbatim: $0).tag($0) }
            }
        case "number":
            TextField(field.label, text: value).monospacedDigit()
        default: TextField(field.label, text: value)
        }
    }

    private func access(_ title: String, _ values: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).foregroundStyle(.secondary).frame(width: 86, alignment: .leading)
            Text(verbatim: values.isEmpty ? "None" : values.joined(separator: "\n")).textSelection(.enabled)
        }
        .font(.callout)
    }
}

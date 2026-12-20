import SwiftUI
import QuickLook

enum ExtensionDesign {
    static func color(_ name: String?, palette: ShelfPalette) -> Color? {
        switch name {
        case "red": return .red
        case "orange": return .orange
        case "green": return .green
        case "blue": return .blue
        case "accent": return palette.symbol
        case "secondary": return palette.foreground.opacity(0.65)
        default:
            if let name, name.hasPrefix("#"), name.count == 7, let rgb = Int(name.dropFirst(), radix: 16) {
                return ShelfPalette.color(rgb)
            }
            return nil
        }
    }

    static func weight(_ value: String?) -> Font.Weight {
        switch value {
        case "bold": .bold
        case "semibold": .semibold
        case "medium": .medium
        default: .regular
        }
    }

    static func asset(_ name: String, plugin: InstalledExtension) -> URL? {
        if name.hasPrefix("logo:"), !name.contains("/"), !name.utf8.contains(0) {
            let name = String(name.dropFirst(5))
            return ExtensionResources.directory.deletingLastPathComponent().appending(path: "TrayIcons/" + name + ".svg")
        }
        guard name.hasPrefix("./"), plugin.fileLabel.hasSuffix("/index.js") || plugin.builtIn else { return nil }
        let root = plugin.file.deletingLastPathComponent()
        let url = root.appending(path: String(name.dropFirst(2))).standardizedFileURL
        guard ["svg", "png"].contains(url.pathExtension.lowercased()), url.path.hasPrefix(root.path + "/"),
              !name.utf8.contains(0) else { return nil }
        return url
    }
}

struct ExtensionIcon: View {
    let name: String
    let plugin: InstalledExtension
    let template: Bool
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let url = ExtensionDesign.asset(name, plugin: plugin) {
                Group {
                    if let image {
                        Image(nsImage: image).renderingMode(template ? .template : .original).resizable().scaledToFit()
                    } else { Color.clear }
                }
                .task(id: name) {
                    image = nil
                    guard let bytes = await Self.read(url), !Task.isCancelled else { return }
                    image = NSImage(data: bytes)
                }
            } else {
                Image(systemName: name).font(.system(size: size))
            }
        }.frame(width: size, height: size)
    }

    @concurrent private static func read(_ url: URL) async -> Data? {
        guard url.resolvingSymlinksInPath().path == url.path,
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 1_048_576 else { return nil }
        return try? Data(contentsOf: url)
    }
}

struct ExtensionPanel: View {
    let id: String
    @ObservedObject var store: ExtensionStore
    let dismiss: () -> Void
    let resize: (CGFloat) -> Void
    @Environment(\.shelfPalette) private var palette

    var body: some View {
        let current = store.plugins[id]
        ScrollView {
            if let current {
                contents(current)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) }
                        action: { height in DispatchQueue.main.async { resize(height) } }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .tint(palette.foreground)
        .onReceive(store.closePanel) { if $0 == id { dismiss() } }
        .onChange(of: current?.enabled) { if current?.enabled != true { dismiss() } }
    }

    @ViewBuilder private func contents(_ current: InstalledExtension) -> some View {
        if let panel = current.item?.panel {
            if panel.children?.isEmpty == true && panel.text == nil {
                ProgressView().controlSize(.small)
            } else {
                ExtensionElement(node: panel, plugin: current, store: store)
            }
        } else {
            Text(verbatim: current.error ?? current.item?.popover ?? "").textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ExtensionElement: View {
    let node: ExtensionNode
    let plugin: InstalledExtension
    let store: ExtensionStore
    @Environment(\.shelfPalette) private var palette
    @State private var input: String?
    @State private var dragging: Double?
    @State private var preview: URL?
    @State private var loadedPath: String?
    @State private var fileURL: URL?
    @State private var fileIcon: NSImage?

    private var children: some View {
        ForEach(Array((node.children ?? []).enumerated()), id: \.offset) { _, child in
            ExtensionElement(node: child, plugin: plugin, store: store)
        }
    }

    private func send(_ value: Any = NSNull(), action: String? = nil) {
        guard let id = action ?? node.action, let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed) else { return }
        store.run(plugin.id, action: "ui:" + id, payload: String(decoding: data, as: UTF8.self))
    }

    private var label: String { node.text ?? "" }
    private var ratio: Double { min(1, max(0, node.value ?? 0)) }
    private var gap: CGFloat { min(40, max(0, node.spacing ?? 8)) }

    var body: some View {
        let defaultSize: CGFloat = node.type == "caption" ? 11 : 13
        let emphasis = node.weight ?? (node.type == "heading" ? "semibold" : "regular")
        element
            .font(.system(size: min(64, max(8, node.size ?? defaultSize)), weight: ExtensionDesign.weight(emphasis)))
            .foregroundStyle(ExtensionDesign.color(node.color, palette: palette)
                ?? palette.foreground.opacity(node.type == "caption" ? 0.65 : 1))
            .tint(ExtensionDesign.color(node.color, palette: palette) ?? palette.symbol)
    }

    private var actionLabel: some View {
        HStack(spacing: 5) {
            if let icon = node.icon {
                ExtensionIcon(name: icon, plugin: plugin, template: node.template ?? true, size: 12)
            }
            if !label.isEmpty { Text(verbatim: label).lineLimit(1) }
        }
    }

    @ViewBuilder private var element: some View {
        switch node.type {
        case "panel", "column", "section", "list", "sidebar":
            VStack(alignment: .leading, spacing: gap) {
                if !label.isEmpty { Text(verbatim: label).font(.headline) }
                children
            }.frame(maxWidth: .infinity, alignment: .leading)
        case "row", "split": HStack(alignment: node.type == "split" ? .top : .center, spacing: gap) { children }
        case "grid":
            // Popovers need their full ideal height before the first layout pass.
            let cells = node.children ?? []
            let columns = min(31, max(1, node.columns ?? 7))
            VStack(spacing: gap) {
                ForEach(0..<((cells.count + columns - 1) / columns), id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(0..<columns, id: \.self) { column in
                            let i = row * columns + column
                            if i < cells.count {
                                ExtensionElement(node: cells[i], plugin: plugin, store: store)
                                    .frame(maxWidth: .infinity)
                            } else { Color.clear.frame(height: 0) }
                        }
                    }
                }
            }
        case "divider": Divider()
        case "spacer": Spacer(minLength: 0)
        case "icon", "image":
            ExtensionIcon(name: node.icon ?? "", plugin: plugin, template: node.template ?? (node.type == "icon"),
                size: min(320, max(8, node.size ?? (node.type == "image" ? 80 : 16))))
        case "button":
            Button { send() } label: { actionLabel }
                .controlSize(.small)
                .tint(ExtensionDesign.color(node.color, palette: palette) ?? palette.foreground)
        case "item":
            Button { send() } label: {
                actionLabel.frame(maxWidth: .infinity, minHeight: 26).contentShape(.rect)
            }.buttonStyle(ShelfButtonStyle(selected: node.value == 1))
        case "drop":
            Text(verbatim: label)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(palette.foreground.opacity(0.06), in: .rect(cornerRadius: 6))
                .dropDestination(for: URL.self) { urls, _ in
                    let access = ExtensionAccess(grants: plugin.requiredAccess)
                    Task {
                        let paths = await Task.detached {
                            urls.filter { $0.isFileURL && (try? access.file($0.path)) != nil }.map { $0.path }
                        }.value
                        if !paths.isEmpty { send(paths) }
                    }
                }
        case "toggle":
            Toggle(label, isOn: Binding(get: { node.value == 1 }, set: { send($0) })).toggleStyle(.switch).controlSize(.small)
        case "input":
            TextField(node.placeholder ?? "", text: Binding(get: { input ?? label }, set: { input = $0 }))
                .onSubmit { send(input ?? label); input = nil }
                .onChange(of: label) { input = nil }
        case "slider":
            Slider(value: Binding(get: { dragging ?? ratio }, set: { dragging = $0 })) { Text(verbatim: label) }
                onEditingChanged: { editing in if !editing { send(dragging ?? ratio); dragging = nil } }
        case "progress":
            Capsule().fill(palette.foreground.opacity(0.15))
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Capsule().fill(ExtensionDesign.color(node.color, palette: palette) ?? palette.symbol)
                            .frame(width: proxy.size.width * ratio)
                    }
                }
                .frame(height: 5)
                .accessibilityLabel(label.isEmpty ? "Progress" : label)
                .accessibilityValue(ratio.formatted(.percent))
        case "gauge": Gauge(value: ratio) { Text(verbatim: label) }.gaugeStyle(.accessoryCircular)
        case "chart", "sparkline":
            let points = node.values ?? []
            let low = points.min() ?? 0
            let range = max((points.max() ?? 1) - low, 0.000001)
            Canvas { context, size in
                var path = Path()
                for (i, y) in points.enumerated() {
                    let p = CGPoint(x: size.width * Double(i) / Double(max(1, points.count - 1)),
                                    y: size.height * (1 - (y - low) / range))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .foreground, lineWidth: 1.5)
            }.frame(height: min(240, max(18, node.height ?? 46)))
        case "file":
            if let path = node.path {
                HStack {
                    if let url = fileURL, loadedPath == path {
                        Button { send(path) } label: {
                            HStack {
                                if let fileIcon { Image(nsImage: fileIcon).resizable().frame(width: 18, height: 18) }
                                Text(verbatim: label.isEmpty ? url.lastPathComponent : label).lineLimit(1).truncationMode(.middle)
                                Spacer()
                            }.contentShape(.rect)
                        }.buttonStyle(.plain).onDrag { NSItemProvider(object: url as NSURL) }
                        Button("Preview") { preview = url }.controlSize(.small)
                    } else { Text(verbatim: (path as NSString).lastPathComponent).foregroundStyle(.secondary) }
                }
                .frame(minHeight: 20)
                .task(id: path) {
                    let access = ExtensionAccess(grants: plugin.requiredAccess)
                    let url = await Task.detached { try? access.file(path).0 }.value
                    guard !Task.isCancelled else { return }
                    loadedPath = path
                    fileURL = url
                    fileIcon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
                }
                .quickLookPreview($preview)
                .contextMenu {
                    ForEach(node.menu ?? [], id: \.id) { item in Button(item.title) { send(path, action: item.id) } }
                }
            }
        default:
            Text(verbatim: label).monospacedDigit()
                .frame(minWidth: node.width.map { min(320, max(0, $0)) }, alignment: .trailing)
        }
    }
}

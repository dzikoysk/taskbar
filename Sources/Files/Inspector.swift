import SwiftUI

struct Inspector: View {
    let item: BrowserItem?
    var plugins: [BrowserPlugin] = []
    let close: () -> Void
    @Environment(\.shelfPalette) private var palette
    @State private var content: FileContent?
    @State private var watcher = FileChanges(background: true)
    @State private var revision = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sidebar.right").foregroundStyle(.secondary)
                Text(item?.name ?? "Preview").lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                Spacer(minLength: 0)
                if let item, item.available, !item.folder {
                    Button { NSWorkspace.shared.open(item.url) } label: { Image(systemName: "arrow.up.right.square") }
                        .help("Open in Default App")
                }
                Button(action: close) { Image(systemName: "xmark").frame(width: 20) }.help("Hide preview")
            }.buttonStyle(.plain).padding(.horizontal, 12).frame(height: 44)
            Divider()
            ForEach(plugins) { plugin in
                if item != nil, let detail = plugin.tools.preview {
                    Text(detail).font(.caption).lineLimit(4).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10).help(plugin.name)
                    Divider()
                }
            }
            Group {
                if let item, item.available {
                    if item.folder {
                        placeholder("folder", item.url.path)
                    } else {
                        switch content {
                        case .none: ProgressView().controlSize(.small)
                        case .unavailable: placeholder("doc", "Preview unavailable")
                        case .quickLook: FileQuickLook(url: item.url).id(revision)
                        case .text(let text, let truncated):
                            if text.isEmpty { placeholder("doc", "Empty file") }
                            else {
                                VStack(spacing: 0) {
                                    TextPreview(text: text)
                                    if truncated { Text("Showing the first 256 KB").font(.caption).padding(6) }
                                }
                            }
                        }
                    }
                } else { placeholder("doc.text.magnifyingglass", "Select a file to preview it") }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background)
        .frame(minWidth: 250, idealWidth: 370, maxWidth: .infinity, maxHeight: .infinity)
        .task(id: revision) {
            guard let item, item.available, !item.folder else { return }
            watcher.watch([item.url]) { [revision = $revision] in revision.wrappedValue += 1 }
            let next = await FileContent.load(item.url)
            if !Task.isCancelled { content = next }
        }
        .onDisappear { watcher.stop() }
    }

    private func placeholder(_ symbol: String, _ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light))
            Text(message).multilineTextAlignment(.center).textSelection(.enabled)
        }.foregroundStyle(.secondary).padding()
    }
}

private struct TextPreview: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        let view = scroll.documentView as! NSTextView
        view.isEditable = false
        view.focusRingType = .none
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 10, height: 12)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
    }
}

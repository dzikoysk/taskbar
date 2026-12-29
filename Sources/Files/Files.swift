import AppKit
import FilesTerminal
import SwiftUI

@main @MainActor
final class FilesApp: NSObject, NSApplicationDelegate {
    private let workspace = FilesWorkspace(FilesModel(defaults: UserDefaults(suiteName: "io.taskbar.app")!))
    private var window: NSWindow?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        workspace.tabs.flatMap(\.panes).forEach { $0.stopTerminal() }
        guard TerminalSession.closing > 0 else { return .terminateNow }
        Task {
            while TerminalSession.closing > 0 { try? await Task.sleep(for: .milliseconds(50)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = FilesApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reloadPreferences),
            name: FilePreferences.changed, object: nil)
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let child = NSMenu(title: title)
            item.submenu = child
            return child
        }
        let app = submenu("Files")
        app.addItem(withTitle: "Hide Files", action: #selector(NSApp.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Files", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        let file = submenu("File")
        file.addItem(withTitle: "New Tab", action: #selector(addTab), keyEquivalent: "t").target = self
        file.addItem(withTitle: "Close Tab", action: #selector(closeTab), keyEquivalent: "w").target = self
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "W")
        let edit = submenu("Edit")
        for (name, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"),
                                    ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
        }
        let view = submenu("View")
        view.addItem(withTitle: "Toggle Split View", action: #selector(split), keyEquivalent: "d").target = self
        let panel = view.addItem(withTitle: "Toggle Terminal", action: #selector(toggleTerminal), keyEquivalent: "t")
        panel.target = self
        panel.keyEquivalentModifierMask = [.option, .command]
        view.addItem(withTitle: "Next Tab", action: #selector(nextTab), keyEquivalent: "}").target = self
        view.addItem(withTitle: "Previous Tab", action: #selector(previousTab), keyEquivalent: "{").target = self
        view.addItem(withTitle: "Switch Pane", action: #selector(switchPane), keyEquivalent: "`").target = self
        let windows = submenu("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = menu
    }

    @objc private func addTab() { workspace.add() }
    @objc private func closeTab() {
        if workspace.tabs.count == 1 { window?.performClose(nil) }
        else { workspace.close(workspace.current) }
    }
    @objc private func nextTab() { workspace.cycle(1) }
    @objc private func previousTab() { workspace.cycle(-1) }
    @objc private func toggleTerminal() { workspace.current.selected.toggleTerminal() }
    @objc private func split() { workspace.current.split() }
    @objc private func switchPane() {
        if workspace.current.second != nil { workspace.current.onRight.toggle() }
    }

    private var standaloneEnabled: Bool {
        FileRouting(UserDefaults(suiteName: "io.taskbar.app")!).enabled
    }

    private var forwarding = false
    private var pendingOpen: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !forwarding, pendingOpen == nil else { return }
        if standaloneEnabled { show() }
        else { forwardToFinder([.homeDirectory]) }
    }

    // Existing windows may still have active terminal sessions. Only quit a fresh launch.
    private func forwardToFinder(_ folders: [URL]) {
        forwarding = true
        Task {
            for url in folders {
                let item = await FileBrowser.inspect(url)
                guard item.available else { continue }
                let directory = item.folder ? url : url.deletingLastPathComponent()
                do { try await FilesLauncher.openDirectory(directory, useFiles: false) }
                catch { NSApp.presentError(error) }
            }
            if window == nil { NSApp.terminate(nil) }
            forwarding = false
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    @objc private func reloadPreferences(_ notification: Notification) { workspace.current.first.model.preferences.reload() }
    func applicationDidBecomeActive(_ notification: Notification) { reloadPreferences(notification) }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard standaloneEnabled else {
            let folders = urls.filter { $0.isFileURL && ($0.host ?? "").isEmpty }
            forwardToFinder(folders.isEmpty ? [.homeDirectory] : folders)
            return
        }
        let previous = pendingOpen
        pendingOpen = Task {
            await previous?.value
            for url in urls {
                switch url.absoluteString {
                case "taskbar-files:recent", "taskbar-files:pinned":
                    let page: FilesModel.Page = url.absoluteString == "taskbar-files:recent" ? .recent : .pinned
                    if window == nil { workspace.current.first.model.select(page) }
                    else if workspace.current.active.page != page { workspace.add(page) }
                default:
                    guard url.isFileURL, (url.host ?? "").isEmpty else { continue }
                    let item = await FileBrowser.inspect(url.standardizedFileURL)
                    workspace.open(item, reuseCurrent: window == nil)
                }
                show()
            }
            if window == nil { show() }
        }
    }

    private func show() {
        if window == nil {
            let window = ShelfWindowHost(rootView: FilesView(workspace: workspace) { [weak self] title in
                self?.window?.title = title
            })
            window.title = workspace.windowTitle
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.setContentSize(NSSize(width: 1140, height: 700))
            window.center()
            window.setFrameAutosaveName("Files")
            self.window = window
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

private struct FilesView: View {
    let workspace: FilesWorkspace
    let updateTitle: (String) -> Void
    @AppStorage("filesAppearance") private var theme = "Taskbar"
    @AppStorage("filesSidebar") private var showSidebar = true
    @AppStorage("filesCompact") private var compact = false
    @State private var editingMenu = false
    @State private var inherited = taskbarPalette()
    @State private var browser = BrowserPlugins()
    private var context: BrowserContext {
        BrowserContext(page: active.page == .recent ? "recent" : active.page == .pinned ? "pinned" : "folder",
                       directory: active.directory?.path, selection: active.previewItem?.url.path,
                       folder: active.previewItem?.folder, tab: tab.id, pane: tab.onRight ? "right" : "left",
                       split: tab.second != nil, tabs: workspace.tabs.count)
    }
    private var title: String {
        guard let suffix = browser.plugins.compactMap({ $0.tools.titleSuffix }).first else { return workspace.windowTitle }
        return workspace.windowTitle + " · " + String(suffix.prefix(80))
    }
    private var tab: FilesTab { workspace.current }
    private var active: FilesModel { tab.active }
    private var palette: ShelfPalette {
        switch theme {
        case "Light": ShelfPalette(backgroundRGB: 0xf6f7f9, accentRGB: 0x12665c)
        case "Dark": .graphite
        default: inherited
        }
    }

    private static func taskbarPalette() -> ShelfPalette {
        guard let defaults = UserDefaults(suiteName: "io.taskbar.app") else { return .graphite }
        let theme = TaskbarTheme(rawValue: defaults.string(forKey: "taskbarTheme") ?? "") ?? .graphite
        return theme.palette(custom: ShelfPalette(
            backgroundRGB: defaults.object(forKey: "taskbarCustomBackground") as? Int ?? ShelfPalette.graphite.backgroundRGB,
            accentRGB: defaults.object(forKey: "taskbarCustomAccent") as? Int ?? ShelfPalette.graphite.accentRGB))
    }

    var body: some View {
        VStack(spacing: 0) {
            tabs
            Divider()
            HStack(spacing: 0) {
                if showSidebar {
                    FilesSidebar(active: active, plugins: browser.plugins,
                                 newTab: { workspace.add($0) }, opposite: { tab.openOpposite($0) })
                    Divider()
                }
                HSplitView {
                    pane(tab.first)
                    if let other = tab.second { pane(other) }
                    if tab.showPreview {
                        Inspector(item: active.previewItem, plugins: browser.plugins) { tab.showPreview = false }
                            .id(active.previewItem)
                    }
                }.id(tab.id)
            }
        }
        .background(palette.background)
        .frame(minWidth: max(620, (showSidebar ? 160 : 0) + (tab.second == nil ? 380 : 760) + (tab.showPreview ? 255 : 0)),
               minHeight: tab.first.showTerminal || tab.second?.showTerminal == true ? 495 : 420)
        .environment(\.shelfPalette, palette)
        .tint(palette.symbol)
        .environment(\.colorScheme, palette.scheme)
        .sheet(isPresented: $editingMenu) {
            FileMenuEditor(preferences: active.preferences)
        }
        .onAppear {
            browser.showTerminal = { [workspace] in
                let pane = workspace.current.selected
                if !pane.showTerminal { pane.toggleTerminal() }
            }
            browser.start()
        }
        .onDisappear { browser.stop() }
        .onChange(of: context, initial: true) { browser.update(context) }
        .onChange(of: title, initial: true) { updateTitle(title) }
        .onChange(of: palette.scheme, initial: true) {
            NSApp.appearance = NSAppearance(named: palette.scheme == .dark ? .darkAqua : .aqua)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            inherited = Self.taskbarPalette()
        }
    }

    private var preferences: some View {
        Menu {
            Picker("Appearance", selection: $theme) {
                Text("Match Taskbar").tag("Taskbar")
                Text("Light").tag("Light")
                Text("Dark").tag("Dark")
            }
            Button("Context Menu…") { editingMenu = true }
            Toggle("Compact Rows", isOn: $compact)
            Toggle("Show Hidden Files", isOn: Binding(get: { active.showHidden }, set: { active.showHidden = $0 }))
            Divider()
            Toggle("Sidebar", isOn: $showSidebar)
            Toggle("Preview", isOn: Bindable(tab).showPreview)
            Button(tab.selected.showTerminal ? "Hide Terminal" : "Show Terminal") { tab.selected.toggleTerminal() }
        } label: { Image(systemName: "slider.horizontal.3").frame(width: 26, height: 28) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("View options")
    }

    private func tool(_ symbol: String, _ label: String, active: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 28, height: 28)
                .foregroundStyle(active ? palette.symbol : palette.foreground.opacity(0.75))
                .background(active ? palette.highlight.opacity(0.13) : Color.clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }.help(label).accessibilityLabel(label)
    }

    private var tabs: some View {
        HStack(spacing: 5) {
            tool("sidebar.left", "Toggle Sidebar") { showSidebar.toggle() }
            Divider().frame(height: 17).padding(.horizontal, 4)
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(workspace.tabs) { item in
                            HStack(spacing: 6) {
                                Button { workspace.current = item } label: {
                                    Label(item.title, systemImage: item.second == nil ? "folder" : "rectangle.split.2x1")
                                        .lineLimit(1).truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                                if workspace.tabs.count > 1 {
                                    Button { workspace.close(item) } label: {
                                        Image(systemName: "xmark").font(.caption).frame(width: 20, height: 24)
                                    }.help("Close Tab")
                                }
                            }
                            .padding(.leading, 10).padding(.trailing, 5).frame(width: item.second == nil ? 168 : 242, height: 30)
                            .help(item.title)
                            .background(workspace.current === item ? Color.primary.opacity(0.10) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .id(item.id)
                        }
                    }
                }
                .onChange(of: tab.id) { reader.scrollTo(tab.id) }
            }
            browserActions
            tool("plus", "New Tab (⌘T)") { workspace.add() }
            Divider().frame(height: 17).padding(.horizontal, 3)
            tool("rectangle.split.2x1", "Split View (⌘D)", active: tab.second != nil) { tab.split() }
            tool("sidebar.right", "Preview (⌥⌘P)", active: tab.showPreview) { tab.showPreview.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            preferences
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10).frame(height: 46)
    }

    @ViewBuilder private var browserActions: some View {
        let actions = browser.plugins.filter { $0.tools.toolbar != nil && $0.tools.toolbar?.placement != "path" }
        let send = browser.action
        if let first = actions.first, let tool = first.tools.toolbar {
            if actions.count == 1 {
                Button { send(first.id, tool.id, nil) } label: {
                    Label(tool.title, systemImage: tool.icon ?? "puzzlepiece.extension")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 155)
                }.help(first.name + " · " + tool.title).disabled(browser.refreshing)
            } else {
                Menu {
                    ForEach(actions) { plugin in
                        if let action = plugin.tools.toolbar {
                            Button(plugin.name + " · " + action.title) { send(plugin.id, action.id, nil) }
                        }
                    }
                } label: { Image(systemName: "puzzlepiece.extension") }
                .menuStyle(.borderlessButton).fixedSize().disabled(browser.refreshing)
            }
        }
    }

    private func pane(_ pane: FilesPane) -> some View {
        let tab = self.tab
        let selected = tab.selected === pane
        func activate() { tab.onRight = tab.second === pane }
        return VSplitView {
            FilesBrowserView(files: pane.model, dismiss: {}, pane: .init(active: selected,
                activate: activate,
                newTab: { workspace.add($0) }, opposite: { page in
                    activate()
                    tab.openOpposite(page)
                }, otherPane: (tab.first === pane ? tab.second : tab.first)?.model,
                compact: compact, terminalVisible: pane.showTerminal, terminalFocused: pane.terminal?.hasFocus == true,
                toggleTerminal: { activate(); pane.toggleTerminal() }, showPreview: { tab.showPreview = true },
                plugins: selected ? browser.plugins : [], refreshing: browser.refreshing, send: browser.action))
                .padding(12)
                .frame(minHeight: 285, maxHeight: .infinity)
            if pane.showTerminal, let session = pane.terminal {
                TerminalPanel(session: session, active: selected, activate: activate, restart: pane.startTerminal)
                    .id(ObjectIdentifier(session))
            }
        }
        .frame(minWidth: 375, maxWidth: .infinity)
        .background(palette.background.overlay(palette.foreground.opacity(0.035)))
        .overlay(alignment: .top) {
            if selected && tab.second != nil { Rectangle().fill(.tint).frame(height: 2) }
        }
        .simultaneousGesture(TapGesture().onEnded { activate() })
        .id(ObjectIdentifier(pane))
    }
}

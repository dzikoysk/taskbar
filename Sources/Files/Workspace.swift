import AppKit
import FilesTerminal
import Observation

@MainActor @Observable
final class FilesPane {
    let model: FilesModel
    private(set) var terminal: TerminalSession?
    private(set) var showTerminal = false

    func toggleTerminal() {
        if !showTerminal && terminal == nil { startTerminal() }
        showTerminal.toggle()
    }

    func startTerminal() {
        guard terminal?.running != true else { return }
        terminal = TerminalSession(directory: commandFolder ?? .homeDirectory)
    }

    func stopTerminal() {
        showTerminal = false
        terminal?.stop()
        terminal = nil
    }

    init(_ model: FilesModel) { self.model = model }

    var commandFolder: URL? {
        if let folder = model.directory { return folder }
        if let item = model.previewItem, item.available {
            return item.folder ? item.url : item.url.deletingLastPathComponent()
        }
        if model.page == .recent, model.folders.count == 1 { return model.folders.first }
        return nil
    }
}

@MainActor @Observable
final class FilesTab: Identifiable {
    let id = UUID()
    var first: FilesPane
    var second: FilesPane?
    var onRight = false
    var showPreview = UserDefaults.standard.object(forKey: "filesPreview") as? Bool ?? true
    var selected: FilesPane { onRight ? second ?? first : first }
    private var opposite: FilesPane? { onRight ? first : second }
    var panes: [FilesPane] { [first, second].compactMap { $0 } }
    var active: FilesModel { selected.model }
    var title: String { first.model.title + (second.map { "  ·  " + $0.model.title } ?? "") }

    init(_ model: FilesModel) { first = FilesPane(model) }

    func split() {
        if let opposite {
            opposite.stopTerminal()
            first = selected
            self.second = nil
            onRight = false
        } else {
            openOpposite(active.page)
            onRight = true
        }
    }

    func openOpposite(_ page: FilesModel.Page) {
        if let opposite { opposite.model.select(page) }
        else { second = FilesPane(FilesModel(copying: first.model, page: page)) }
    }
}

@MainActor @Observable
final class FilesWorkspace {
    private(set) var tabs: [FilesTab]
    var current: FilesTab
    var windowTitle: String { "\(current.active.title) — Files" }

    init(_ model: FilesModel) {
        if UserDefaults.standard.bool(forKey: "filesNewest") {
            model.folderOrder = .init(column: .modified, ascending: false)
        }
        let initial = FilesTab(model)
        current = initial
        tabs = [initial]
    }

    func open(_ item: BrowserItem, reuseCurrent: Bool) {
        let directory = item.folder ? item.url : item.url.deletingLastPathComponent()
        let page = current.active.canonical(.folder(directory))
        if current.active.page != page {
            if reuseCurrent { current.active.select(page) }
            else { add(page) }
        }
        if !item.folder, let destination = current.active.directory {
            current.active.reveal(item.name, in: destination)
        }
    }

    func add(_ page: FilesModel.Page? = nil) {
        let source = current.active
        current = FilesTab(FilesModel(copying: source, page: page ?? source.page))
        tabs.append(current)
    }

    func close(_ tab: FilesTab) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.panes.forEach { $0.stopTerminal() }
        tabs.remove(at: index)
        if current === tab { current = tabs[min(index, tabs.count - 1)] }
    }

    func cycle(_ step: Int) {
        guard let index = tabs.firstIndex(where: { $0 === current }) else { return }
        current = tabs[(index + step + tabs.count) % tabs.count]
    }
}

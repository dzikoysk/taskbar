import SwiftUI

@MainActor @Observable
final class BrowserPlugins {
    private(set) var plugins: [BrowserPlugin] = []
    private(set) var refreshing = false
    var showTerminal: () -> Void = {}
    private var revision = UUID()
    private var context: BrowserContext?
    private var subscribed = false
    private var pending: Task<Void, Never>?
    @ObservationIgnored private lazy var channel = BrowserChannel(host: false) { [weak self] in self?.receive($0) }

    func start() { channel.start() }
    func stop() {
        pending?.cancel()
        channel.stop()
        subscribed = false
        plugins = []
    }

    private func receive(_ message: BrowserMessage?) {
        switch message {
        case .showTerminal(let id) where revision == id && subscribed: showTerminal()
        case .ready: channel.send(.ready)
        case .subscribe(let enabled):
            subscribed = enabled
            publish()
        case .tools(let id, let tools) where subscribed && revision == id:
            refreshing = false
            plugins = tools
        case nil: subscribed = false; publish()
        default: break
        }
    }

    func update(_ next: BrowserContext) {
        let sameLocation = context?.page == next.page && context?.directory == next.directory && context?.tab == next.tab && context?.pane == next.pane
        context = next
        publish(keepLayout: sameLocation)
    }

    private func publish(keepLayout: Bool = false) {
        pending?.cancel()
        revision = UUID()
        refreshing = keepLayout && !plugins.isEmpty
        if refreshing {
            for index in plugins.indices {
                plugins[index].tools.preview = nil
                plugins[index].tools.menu = nil
            }
        } else { plugins = [] }
        guard subscribed, let context else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, !Task.isCancelled else { return }
            channel.send(.context(revision, context))
        }
    }

    var action: (String, String, String?) -> Void {
        { [weak self, revision] plugin, id, path in
            guard let self, revision == self.revision else { return }
            channel.send(.action(revision, plugin, id, path))
        }
    }
}

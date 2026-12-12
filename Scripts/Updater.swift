import AppKit
import Combine
import Sparkle

// Only this child process links Sparkle. It accepts preferences, never URLs or paths.
@main @MainActor
final class Updater: NSObject, SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    private let host: Bundle
    private var channel: UpdateRequest.Channel
    private var pendingCheck: AnyCancellable?
    private lazy var updater = SPUUpdater(hostBundle: host, applicationBundle: host,
        userDriver: SPUStandardUserDriver(hostBundle: host, delegate: self), delegate: self)

    init(host: Bundle, preferences: UpdateRequest) {
        self.host = host
        channel = preferences.channel
    }

    static func main() {
        let host = Bundle.main
        guard host.bundleIdentifier == "io.taskbar.app" else { exit(1) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            var driver: Updater?
            do {
                for try await line in FileHandle.standardInput.bytes.lines {
                    let request = try JSONDecoder().decode(UpdateRequest.self, from: Data(line.utf8))
                    if driver == nil {
                        let new = Updater(host: host, preferences: request)
                        try new.updater.start()
                        driver = new
                    }
                    driver?.apply(request)
                }
            } catch {
                NSLog("Taskbar update error: %@", error.localizedDescription)
                exit(1)
            }
            NSApp.terminate(nil)
        }
        app.run()
    }

    private func apply(_ request: UpdateRequest) {
        let changedChannel = channel != request.channel
        channel = request.channel
        let automatic = request.mode != .manual
        if updater.automaticallyChecksForUpdates != automatic { updater.automaticallyChecksForUpdates = automatic }
        let install = request.mode == .install
        if updater.automaticallyDownloadsUpdates != install { updater.automaticallyDownloadsUpdates = install }
        if changedChannel { updater.resetUpdateCycleAfterShortDelay() }
        if request.checkNow {
            pendingCheck = updater.publisher(for: \.canCheckForUpdates)
                .filter { $0 }.first().receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.updater.checkForUpdates() }
        }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                   forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        // Give the update window a Dock icon so it can be found behind other windows.
        if handleShowingUpdate { NSApp.setActivationPolicy(.regular) }
    }

    func standardUserDriverWillFinishUpdateSession() { NSApp.setActivationPolicy(.accessory) }

    func feedURLString(for updater: SPUUpdater) -> String? {
        let key = channel == .beta ? "TaskbarBetaFeedURL" : "SUFeedURL"
        return host.object(forInfoDictionaryKey: key) as? String
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        channel == .beta ? ["beta"] : []
    }
}

import Combine
import Foundation

struct UsageOptions: Equatable {
    static let codexKey = "showCodex"
    static let claudeKey = "showClaude"
    let codex = UserDefaults.standard.bool(forKey: Self.codexKey)
    let claude = UserDefaults.standard.bool(forKey: Self.claudeKey)
}

@MainActor
final class UsageIndicators: ObservableObject {
    @Published private(set) var codex: UsageReading?
    @Published private(set) var claude: ClaudeUsage.Snapshot?
    private var timer: AnyCancellable?
    private var preferences: AnyCancellable?
    private var codexRefresh: Task<Void, Never>?
    private var claudeRefresh: Task<Void, Never>?
    private let claudeFiles = FileChanges()
    private var claudeDirty = false
    private var staleReadings = [Bool]()
    private var lastCodexRead: Date?

    func start() {
        preferences = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: RunLoop.main)
            .map { _ in UsageOptions() }
            .prepend(UsageOptions())
            .removeDuplicates()
            .sink { [weak self] options in self?.update(options) }
    }

    func stop() {
        timer = nil
        preferences = nil
        claudeFiles.stop()
        claudeDirty = false
        codexRefresh?.cancel()
        claudeRefresh?.cancel()
        codexRefresh = nil
        claudeRefresh = nil
        lastCodexRead = nil
    }

    private func update(_ options: UsageOptions, tick: Bool = false) {
        if !tick {
            timer = nil
            if options.codex || options.claude {
                timer = Timer.publish(every: 10, on: .main, in: .common).autoconnect().sink { [weak self] _ in
                    self?.update(UsageOptions(), tick: true)
                }
            }
        }
        if !options.claude {
            claudeFiles.stop()
            claudeDirty = false
            claudeRefresh?.cancel()
            claudeRefresh = nil
            if claude != nil { claude = nil }
        } else if !tick {
            refreshClaude()
        } else if let snapshot = claude, snapshot.current.count != snapshot.readings.count {
            refreshClaude()
        }

        if let snapshot = claude {
            let stale = snapshot.readings.map(ClaudeUsage.Snapshot.stale)
            if stale != staleReadings {
                staleReadings = stale
                claude = snapshot
            }
        }

        guard options.codex else {
            codexRefresh?.cancel()
            codexRefresh = nil
            if codex != nil { codex = nil }
            lastCodexRead = nil
            return
        }
        if codex?.isCurrent == false { codex = nil }
        let now = Date()
        guard codexRefresh == nil, lastCodexRead.map({ now.timeIntervalSince($0) >= 120 }) ?? true else { return }
        lastCodexRead = now
        codexRefresh = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { CodexUsage.read() }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.codexRefresh = nil
            if UsageOptions().codex {
                self.codex = result?.isCurrent == true ? result : nil
            }
        }
    }

    private func refreshClaude() {
        guard UsageOptions().claude else { return }
        guard claudeRefresh == nil else { claudeDirty = true; return }
        claudeFiles.watch([ClaudeUsage.cache, ClaudeUsage.history]) { [weak self] in
            self?.refreshClaude()
        }
        claudeRefresh = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { UsageOptions().claude ? ClaudeUsage.read() : nil }.value
            guard !Task.isCancelled, let self else { return }
            self.claudeRefresh = nil
            if UsageOptions().claude, self.claude != result {
                self.staleReadings = result?.readings.map(ClaudeUsage.Snapshot.stale) ?? []
                self.claude = result
            }
            if self.claudeDirty {
                self.claudeDirty = false
                self.refreshClaude()
            }
        }
    }
}

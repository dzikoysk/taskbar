import CoreGraphics
import Foundation

final class PreviewFrame {
    let source: CGWindowID
    let image: CGImage

    init(source: CGWindowID, image: CGImage) {
        self.source = source
        self.image = image
    }
}

@MainActor
final class PreviewCache {
    typealias ID = ShelfWindow.ID
    private let saved: NSCache<NSNumber, PreviewFrame>
    private let capture: @MainActor (ShelfWindow, CGWindowID?) async -> PreviewFrame?
    var onFrame: ((ID, PreviewFrame) -> Void)?
    private var retained = Set<ID>()
    private var current: [ID: ShelfWindow] = [:]
    private var queue: [ShelfWindow] = []
    private var jobs: [ID: Task<Void, Never>] = [:]
    private var attempted: [ID: (time: ContinuousClock.Instant, window: ShelfWindow, backoff: Duration, succeeded: Bool)] = [:]

    init(saved: NSCache<NSNumber, PreviewFrame> = NSCache(),
         capture: @escaping @MainActor (ShelfWindow, CGWindowID?) async -> PreviewFrame?) {
        self.saved = saved
        self.capture = capture
        saved.totalCostLimit = 32 * 1024 * 1024
    }

    func frame(for id: ID) -> PreviewFrame? { saved.object(forKey: NSNumber(value: id)) }

    // A successful frame may have been evicted for memory pressure. Don't
    // refill it in the background until the window changes or the user asks.
    private func needsCapture(_ window: ShelfWindow) -> Bool {
        guard let last = attempted[window.id] else { return true }
        return !last.succeeded || last.window != window
    }

    func needsRetry(_ windows: [ShelfWindow]) -> Bool {
        windows.contains { window in
            window.onActiveSpace && window.frame != nil && needsCapture(window) && jobs[window.id] == nil && frame(for: window.id) == nil &&
                (!window.isMinimized || attempted[window.id]?.window.isMinimized != true)
        }
    }

    func pause() {
        for (id, task) in jobs {
            task.cancel()
            attempted[id] = nil
        }
        jobs.removeAll()
        queue.removeAll()
    }

    func clear() {
        onFrame = nil
        pause()
        retained.removeAll()
        current.removeAll()
        attempted.removeAll()
        saved.removeAllObjects()
    }

    func update(_ windows: [ShelfWindow], retaining missing: Set<ID>, forDesktop: Bool = false) {
        current = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let active = Set(current.keys)
        let keep = active.union(missing)
        for id in retained.subtracting(keep) { saved.removeObject(forKey: NSNumber(value: id)) }
        retained = keep
        for id in Array(jobs.keys) where !active.contains(id) || (forDesktop && current[id]?.onActiveSpace == false) {
            jobs.removeValue(forKey: id)?.cancel()
        }
        attempted = attempted.filter { active.contains($0.key) }
        let now = ContinuousClock.now
        let needed = windows.filter { window in
            guard window.onActiveSpace, window.frame != nil, forDesktop || needsCapture(window), frame(for: window.id) == nil,
                  jobs[window.id] == nil else { return false }
            if window.isMinimized { return !forDesktop && attempted[window.id]?.window.isMinimized != true }
            guard !forDesktop, let last = attempted[window.id] else { return true }
            // Retry promptly when a window becomes usable. Back off for unchanged failures.
            let changed = last.window != window
            return now - last.time >= (changed ? .milliseconds(300) : last.backoff)
        }
        queue = needed.filter(\.isFocused) + needed.filter { !$0.isFocused && !$0.isMinimized } + needed.filter(\.isMinimized)
        fillAvailableSlots()
    }

    private func fillAvailableSlots() {
        while jobs.count < 3, !queue.isEmpty {
            let item = queue.removeFirst()
            if jobs[item.id] == nil && frame(for: item.id) == nil { start(item) }
        }
    }

    private func start(_ window: ShelfWindow) {
        let id = window.id
        let previous = frame(for: id)?.source
        let firstAttempt = attempted[id] == nil
        var backoff: Duration = .seconds(3)
        if let last = attempted[id], last.window == window {
            backoff = min(last.backoff * 2, .seconds(30))
        }
        attempted[id] = (.now, window, backoff, false)
        let job = Task { [weak self, capture] in
            guard !Task.isCancelled else { return }
            var result = await capture(window, previous)
            // AX can publish a new window before ScreenCaptureKit has its first frame.
            if result == nil, previous == nil, firstAttempt, !window.isMinimized, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let latest = self?.current[id] else { return }
                self?.attempted[id]?.window = latest
                result = await capture(latest, nil)
            }
            guard !Task.isCancelled, let self else { return }
            if let result {
                self.attempted[id]?.succeeded = true
                self.saved.setObject(result, forKey: NSNumber(value: id),
                                     cost: result.image.bytesPerRow * result.image.height)
                self.onFrame?(id, result)
            }
            self.finished(id)
        }
        jobs[id] = job
        // A minimized or protected window may never deliver a frame. Release the
        // worker without letting a late callback replace a newer thumbnail.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.jobs[id] == job else { return }
            self.jobs[id]?.cancel()
            self.finished(id)
        }
    }

    private func finished(_ id: ID) {
        jobs[id] = nil
        fillAvailableSlots()
    }

    func request(_ id: ID) async -> PreviewFrame? {
        for _ in 0..<2 {
            let deadline = ContinuousClock.now + .milliseconds(550)
            // Reserve a fourth capture for direct user actions.
            while jobs[id] == nil && jobs.count >= 4 && !Task.isCancelled && .now < deadline {
                try? await Task.sleep(for: .milliseconds(15))
            }
            guard let target = current[id], !Task.isCancelled else { return nil }
            if jobs[id] == nil && jobs.count < 4 {
                queue.removeAll { $0.id == id }
                start(target)
            }
            guard let job = jobs[id] else { break }
            while jobs[id] == job && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(15))
            }
            // A hover may have joined a capture from before the minimize animation.
            guard frame(for: id) == nil, let latest = current[id], !Task.isCancelled,
                  jobs[id] != nil || attempted[id]?.window.isMinimized != latest.isMinimized else { break }
        }
        return frame(for: id)
    }

    func prepareDesktop(_ windows: [ShelfWindow], retaining missing: Set<ID>, fastMinimize: Bool = false) async {
        update(windows, retaining: missing, forDesktop: true)
        let deadline = ContinuousClock.now + .milliseconds(fastMinimize ? 90 : 850)
        while jobs.keys.contains(where: { current[$0]?.onActiveSpace == true }) && !Task.isCancelled && .now < deadline {
            // Don't spend the whole Show Desktop budget on a few stalled apps.
            if !queue.isEmpty {
                for id in Array(jobs.keys) where !queue.isEmpty {
                    if let start = attempted[id]?.time, .now - start > .milliseconds(300) {
                        jobs[id]?.cancel()
                        finished(id)
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }
}

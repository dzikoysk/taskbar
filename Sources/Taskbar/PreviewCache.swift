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
    private let saved = NSCache<NSNumber, PreviewFrame>()
    private let capture: @MainActor (ShelfWindow, CGWindowID?) async -> PreviewFrame?
    private var retained = Set<ID>()
    private var queue: [ShelfWindow] = []
    private var jobs: [ID: Task<Void, Never>] = [:]
    private var attempted: [ID: (time: ContinuousClock.Instant, window: ShelfWindow, backoff: Duration)] = [:]

    init(capture: @escaping @MainActor (ShelfWindow, CGWindowID?) async -> PreviewFrame?) {
        self.capture = capture
        saved.countLimit = 48
        saved.totalCostLimit = 32 * 1024 * 1024
    }

    func frame(for id: ID) -> PreviewFrame? { saved.object(forKey: NSNumber(value: id)) }

    func clear() {
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        queue.removeAll()
        retained.removeAll()
        attempted.removeAll()
        saved.removeAllObjects()
    }

    func update(_ windows: [ShelfWindow], retaining missing: Set<ID>, forDesktop: Bool = false) {
        let active = Set(windows.map(\.id))
        let keep = active.union(missing)
        for id in retained.subtracting(keep) { saved.removeObject(forKey: NSNumber(value: id)) }
        retained = keep
        for id in Array(jobs.keys) where !active.contains(id) { jobs.removeValue(forKey: id)?.cancel() }
        attempted = attempted.filter { active.contains($0.key) }
        let now = ContinuousClock.now
        let needed = windows.filter { window in
            guard !window.isMinimized, window.frame != nil, frame(for: window.id) == nil,
                  jobs[window.id] == nil else { return false }
            guard !forDesktop, let last = attempted[window.id] else { return true }
            // Retry promptly when a window becomes usable. Back off for unchanged failures.
            let changed = last.window != window
            return now - last.time >= (changed ? .milliseconds(300) : last.backoff)
        }
        queue = needed.filter(\.isFocused) + needed.filter { !$0.isFocused }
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
        var backoff: Duration = .seconds(3)
        if let last = attempted[id], last.window == window {
            backoff = min(last.backoff * 2, .seconds(30))
        }
        attempted[id] = (.now, window, backoff)
        let job = Task { [weak self, capture] in
            guard !Task.isCancelled else { return }
            let result = await capture(window, previous)
            guard !Task.isCancelled, let self else { return }
            if let result {
                self.saved.setObject(result, forKey: NSNumber(value: id),
                                     cost: result.image.bytesPerRow * result.image.height)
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

    func request(_ window: ShelfWindow) async -> PreviewFrame? {
        let id = window.id
        let deadline = ContinuousClock.now + .milliseconds(550)
        // Reserve a fourth capture for direct user actions.
        while jobs[id] == nil && jobs.count >= 4 && !Task.isCancelled && .now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        guard retained.contains(id), !Task.isCancelled else { return nil }
        if jobs[id] == nil && jobs.count < 4 {
            queue.removeAll { $0.id == id }
            start(window)
        }
        let job = jobs[id]
        while let job, jobs[id] == job && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(15))
        }
        return frame(for: id)
    }

    func prepareDesktop(_ windows: [ShelfWindow], retaining missing: Set<ID>) async {
        update(windows, retaining: missing, forDesktop: true)
        let deadline = ContinuousClock.now + .milliseconds(850)
        while !jobs.isEmpty && !Task.isCancelled && .now < deadline {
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

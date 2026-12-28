import CoreGraphics
import Foundation

@MainActor
enum PreviewCacheChecks {
    static func run() async {
        let image = CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 40,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        func window(_ id: UInt64, minimized: Bool = false) -> ShelfWindow {
            ShelfWindow(id: id, pid: 101, appName: "Sample", title: String(id), frame: frame, displayID: 1,
                        isMinimized: minimized, isFocused: id == 16 && !minimized)
        }
        var linked = window(90)
        linked.onActiveSpace = false
        var linkedAttempts = 0
        let paired = PreviewCache { item, _ in
            linkedAttempts += 1
            return PreviewFrame(source: CGWindowID(item.id), image: image)
        }
        await paired.prepareDesktop([linked], retaining: [])
        precondition(linkedAttempts == 0 && !paired.needsRetry([linked]))
        let hovered = await paired.request(linked.id)
        precondition(hovered != nil && linkedAttempts == 1)
        paired.update([linked], retaining: [])
        precondition(paired.frame(for: linked.id) != nil)
        let sleeping = window(91, minimized: true)
        paired.update([linked, sleeping], retaining: [])
        paired.pause()
        precondition(paired.frame(for: linked.id) != nil && paired.needsRetry([sleeping]))
        let spaceSwitch = PreviewCache { item, _ in
            if item.id < 4 { try? await Task.sleep(for: .seconds(2)) }
            return PreviewFrame(source: CGWindowID(item.id), image: image)
        }
        var previous = (1...3).map { window(UInt64($0)) }
        spaceSwitch.update(previous, retaining: [])
        for index in previous.indices { previous[index].onActiveSpace = false }
        await spaceSwitch.prepareDesktop(previous + [window(4)], retaining: [])
        precondition(spaceSwitch.frame(for: 4) != nil)
        let many = (1...60).map { window(UInt64($0)) }
        var captures = 0
        let storage = NSCache<NSNumber, PreviewFrame>()
        let tiny = PreviewCache(saved: storage) { item, _ in
            captures += 1
            return PreviewFrame(source: CGWindowID(item.id), image: image)
        }
        await tiny.prepareDesktop(many, retaining: [])
        tiny.update(many, retaining: [])
        precondition(many.allSatisfy { tiny.frame(for: $0.id) != nil })
        precondition(captures == many.count && !tiny.needsRetry(many))

        storage.removeAllObjects()
        tiny.update(many, retaining: [])
        precondition(!tiny.needsRetry(many))
        let reloaded = await tiny.request(1)
        precondition(reloaded?.source == 1 && captures == many.count + 1)

        let windows = (1...16).map { window(UInt64($0)) }
        var started = [UInt64]()
        var inFlight = 0
        var peak = 0
        let cache = PreviewCache { window, previous in
            started.append(window.id)
            inFlight += 1
            peak = max(peak, inFlight)
            defer { inFlight -= 1 }
            try? await Task.sleep(for: .milliseconds(80))
            return PreviewFrame(source: previous ?? CGWindowID(window.id), image: image)
        }
        await cache.prepareDesktop(windows, retaining: [])
        precondition(windows.allSatisfy { cache.frame(for: $0.id) != nil })
        precondition(peak == 3 && started.count == 16 && started.prefix(3).contains(16))
        print("Show Desktop: 16/16 previews ready with 80 ms simulated captures, peak concurrency \(peak).")

        let minimized = window(1, minimized: true)
        let transition = PreviewCache { item, _ in
            guard item.isMinimized else { return nil }
            return PreviewFrame(source: CGWindowID(item.id), image: image)
        }
        transition.update([windows[0]], retaining: [])
        transition.update([minimized], retaining: [])
        let recovered = await transition.request(minimized.id)
        precondition(recovered?.source == 1, "The hover only waited for the obsolete visible-window capture")

        let delayedScan = PreviewCache { item, _ in
            guard item.isMinimized else { return nil }
            return PreviewFrame(source: CGWindowID(item.id), image: image)
        }
        delayedScan.update([windows[0]], retaining: [])
        let missed = await delayedScan.request(1)
        precondition(missed == nil)
        var delivered: [UInt64] = []
        delayedScan.onFrame = { id, _ in delivered.append(id) }
        delayedScan.update([minimized], retaining: [])
        for _ in 0..<50 where delivered.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(delivered == [1], "A delayed minimize scan left the fallback panel stale")
        delayedScan.clear()
        precondition(delayedScan.onFrame == nil)

        var firstSeenCounts = 0
        let firstSeenMinimized = PreviewCache { _, _ in firstSeenCounts += 1; return nil }
        firstSeenMinimized.update([minimized], retaining: [])
        try? await Task.sleep(for: .milliseconds(50))
        firstSeenMinimized.update([minimized], retaining: [])
        try? await Task.sleep(for: .milliseconds(50))
        precondition(firstSeenCounts == 1, "Try a minimized window once without repeatedly capturing it")

        var warmAttempts = 0
        let opening = PreviewCache { item, _ in
            warmAttempts += 1
            if warmAttempts == 1 { return nil }
            return PreviewFrame(source: CGWindowID(item.id), image: image)
        }
        opening.update([windows[0]], retaining: [])
        try? await Task.sleep(for: .milliseconds(450))
        opening.update([minimized], retaining: [])
        precondition(opening.frame(for: 1) != nil && warmAttempts == 2, "An opening window missed its first usable frame")
        print("Quick minimize: verified first-frame retry, in-flight transition, late recovery and bounded minimized capture.")
        cache.update([], retaining: [1])
        precondition(cache.frame(for: 1) != nil && cache.frame(for: 2) == nil)
        cache.update([minimized], retaining: [])
        precondition(cache.frame(for: 1) != nil && started.count == 16)
        precondition(!cache.needsRetry([minimized]))
        cache.clear()
        cache.update([minimized], retaining: [])
        precondition(!cache.needsRetry([minimized]))
        precondition(cache.frame(for: 1) == nil)
        let result = await cache.request(minimized.id)
        precondition(result?.source == 1 && started.count == 17)

        cache.update(windows, retaining: [])
        let hover = await cache.request(windows[0].id)
        precondition(peak == 4 && hover?.source == 1)
        cache.clear()
        try? await Task.sleep(for: .milliseconds(100))
        precondition(windows.allSatisfy { cache.frame(for: $0.id) == nil })

        var attempts = 0
        let retry = PreviewCache { item, previous in
            attempts += 1
            if attempts <= 2 { return nil }
            return PreviewFrame(source: previous ?? CGWindowID(item.id), image: image)
        }
        await retry.prepareDesktop([windows[0]], retaining: [])
        precondition(retry.frame(for: 1) == nil)
        await retry.prepareDesktop([windows[0]], retaining: [])
        precondition(retry.frame(for: 1)?.source == 1 && attempts == 3)
        retry.update([], retaining: [])
        precondition(retry.frame(for: 1) == nil)
        let fast = PreviewCache { _, _ in
            try? await Task.sleep(for: .seconds(1))
            return nil
        }
        let fastStart = ContinuousClock.now
        await fast.prepareDesktop([windows[0]], retaining: [], fastMinimize: true)
        precondition(ContinuousClock.now - fastStart < .milliseconds(500))
        fast.pause()
        let stalled = PreviewCache { item, _ in
            let slow = item.id == 16 || item.id < 3
            try? await Task.sleep(for: .milliseconds(slow ? 1500 : 35))
            return PreviewFrame(source: CGWindowID(item.id), image: image)
        }
        await stalled.prepareDesktop(windows, retaining: [])
        precondition(windows[2...14].allSatisfy { stalled.frame(for: $0.id) != nil })
        precondition(stalled.frame(for: 16) == nil && stalled.frame(for: 2) == nil)
        let late = PreviewCache { item, _ in
            try? await Task.sleep(for: .milliseconds(700))
            return PreviewFrame(source: CGWindowID(item.id), image: image)
        }
        late.update([minimized], retaining: [])
        let delayed = await late.request(minimized.id)
        precondition(delayed?.source == 1)
        print("Preview recovery: healthy windows behind stalled jobs captured, slow hover delivered without re-entry.")
        print("Preview cache: verified minimized fallback, retention, hover priority, cancellation and retry.")
    }
}

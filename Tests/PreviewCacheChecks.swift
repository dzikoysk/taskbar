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
        cache.update([], retaining: [1])
        precondition(cache.frame(for: 1) != nil && cache.frame(for: 2) == nil)
        cache.update([minimized], retaining: [])
        precondition(cache.frame(for: 1) != nil && started.count == 16)
        cache.clear()
        cache.update([minimized], retaining: [])
        precondition(cache.frame(for: 1) == nil)
        let result = await cache.request(minimized)
        precondition(result?.source == 1 && started.count == 17)

        cache.update(windows, retaining: [])
        let hover = await cache.request(windows[0])
        precondition(peak == 4 && hover?.source == 1)
        cache.clear()
        try? await Task.sleep(for: .milliseconds(100))
        precondition(windows.allSatisfy { cache.frame(for: $0.id) == nil })

        var attempts = 0
        let retry = PreviewCache { item, previous in
            attempts += 1
            if attempts == 1 { return nil }
            return PreviewFrame(source: previous ?? CGWindowID(item.id), image: image)
        }
        await retry.prepareDesktop([windows[0]], retaining: [])
        precondition(retry.frame(for: 1) == nil)
        await retry.prepareDesktop([windows[0]], retaining: [])
        precondition(retry.frame(for: 1)?.source == 1 && attempts == 2)
        retry.update([], retaining: [])
        precondition(retry.frame(for: 1) == nil)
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
        let delayed = await late.request(minimized)
        precondition(delayed?.source == 1)
        print("Preview recovery: healthy windows behind stalled jobs captured, slow hover delivered without re-entry.")
        print("Preview cache: verified minimized fallback, retention, hover priority, cancellation and retry.")
    }
}

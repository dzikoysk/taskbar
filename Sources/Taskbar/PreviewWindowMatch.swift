import CoreGraphics

struct PreviewWindowCandidate {
    let id: CGWindowID
    let pid: pid_t
    let title: String?
    let frame: CGRect
}

enum PreviewWindowMatch {
    static func find(
        _ window: ShelfWindow, in candidates: [PreviewWindowCandidate],
        allowsTitleBarDifference: Bool = false, requiresTitle: Bool = false
    ) -> CGWindowID? {
        guard let frame = window.frame, !frame.isEmpty else { return nil }
        let owned = candidates.filter { $0.pid == window.pid }
        let matches = owned.filter { framesMatch($0.frame, frame) }
        if matches.count == 1, let match = matches.first,
           match.title == window.title || (!requiresTitle && match.title?.isEmpty != false) {
            return match.id
        }
        guard matches.allSatisfy({ $0.title?.isEmpty == false }) else { return nil }
        let titles = matches.filter { $0.title == window.title }
        if titles.count == 1 { return titles.first?.id }
        let named = owned.filter { $0.title == window.title }
        guard allowsTitleBarDifference, matches.isEmpty, named.count == 1, let candidate = named.first else { return nil }
        // AppKit and the capture service can disagree on title-bar bounds.
        guard abs(frame.minX - candidate.frame.minX) <= 3,
              abs(frame.maxX - candidate.frame.maxX) <= 3,
              abs(frame.maxY - candidate.frame.maxY) <= 3,
              abs(frame.minY - candidate.frame.minY) <= 30 else { return nil }
        return candidate.id
    }

    static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 &&
        abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
    }
}

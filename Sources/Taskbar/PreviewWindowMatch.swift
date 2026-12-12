import CoreGraphics

struct PreviewWindowCandidate {
    let id: CGWindowID
    let pid: pid_t
    let title: String?
    let frame: CGRect
    let isOnScreen: Bool
}

enum PreviewWindowMatch {
    static func find(
        _ window: ShelfWindow, in candidates: [PreviewWindowCandidate],
        peers: [ShelfWindow] = [], previousID: CGWindowID? = nil
    ) -> CGWindowID? {
        guard let frame = window.frame, !frame.isEmpty else { return nil }
        let owned = candidates.filter { $0.pid == window.pid }
        let siblings = peers.filter { $0.pid == window.pid && $0.id != window.id }
        let overlapping = siblings.filter { $0.frame.map { framesMatch($0, frame) } == true }
        // A previously verified window ID disambiguates two maximized windows
        // even when one changes its title. Never follow it across processes.
        if let previousID {
            guard let known = owned.first(where: { $0.id == previousID }), !window.isMinimized || !known.isOnScreen,
                  framesMatch(known.frame, frame) || (known.title == window.title && near(known.frame, frame))
            else { return nil }
            return known.id
        }
        let matches = owned.filter { framesMatch($0.frame, frame) }
        let conflicts = siblings.filter { sibling in
            guard let bounds = sibling.frame else { return false }
            return matches.contains { framesMatch($0.frame, bounds) }
        }
        // For two identical windows we can resolve both when only one is
        // minimized and the capture list independently confirms the split.
        if overlapping.count == 1, let twin = overlapping.first, twin.title == window.title,
           twin.isMinimized != window.isMinimized, conflicts == [twin],
           matches.count == 2, matches.allSatisfy({ $0.title == window.title }),
           matches[0].isOnScreen != matches[1].isOnScreen {
            return matches.first(where: { $0.isOnScreen != window.isMinimized })?.id
        }
        guard !overlapping.contains(where: { $0.title == window.title }),
              !conflicts.contains(where: { $0.title == window.title }) else { return nil }
        let eligible = matches.filter { !window.isMinimized || !$0.isOnScreen }
        let requiresTitle = window.isMinimized || !overlapping.isEmpty || !conflicts.isEmpty
        if eligible.count == 1, let match = eligible.first,
           match.title == window.title || (!requiresTitle && match.title?.isEmpty != false) {
            return match.id
        }
        guard eligible.allSatisfy({ $0.title?.isEmpty == false }) else { return nil }
        let titles = eligible.filter { $0.title == window.title }
        if titles.count == 1 { return titles.first?.id }
        let named = owned.filter { $0.title == window.title }
        guard matches.isEmpty, named.count == 1, let candidate = named.first,
              !window.isMinimized || !candidate.isOnScreen,
              !siblings.contains(where: { $0.title == window.title }),
              near(candidate.frame, frame) else { return nil }
        return candidate.id
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        // Allow small differences in borders and title bars only for unique names.
        abs(a.minX - b.minX) <= 8 && abs(a.maxX - b.maxX) <= 8 &&
        abs(a.maxY - b.maxY) <= 8 && abs(a.minY - b.minY) <= 30
    }

    static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 &&
        abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
    }
}

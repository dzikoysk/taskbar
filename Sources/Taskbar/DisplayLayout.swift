import CoreGraphics

struct ShelfDisplay: Equatable {
    let id: CGDirectDisplayID
    let bounds: CGRect
    let usableBounds: CGRect
    let isPrimary: Bool

    init(id: CGDirectDisplayID, bounds: CGRect, usableBounds: CGRect? = nil, isPrimary: Bool) {
        self.id = id
        self.bounds = bounds
        self.usableBounds = usableBounds ?? bounds
        self.isPrimary = isPrimary
    }
}

enum DisplayLayout {
    static func display(for frame: CGRect?, among displays: [ShelfDisplay]) -> CGDirectDisplayID? {
        let preferred = displays.sorted { left, right in
            if left.isPrimary != right.isPrimary { return left.isPrimary }
            return left.id < right.id
        }
        guard let frame, !frame.isEmpty, !frame.isInfinite else { return preferred.first?.id }

        var best: ShelfDisplay?
        var bestArea: CGFloat = 0
        for display in preferred {
            let overlap = frame.intersection(display.bounds)
            guard !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                best = display
                bestArea = area
            }
        }
        if let best { return best.id }

        let center = CGPoint(x: frame.midX, y: frame.midY)
        return preferred.min {
            distanceSquared(from: center, to: $0.bounds) < distanceSquared(from: center, to: $1.bounds)
        }?.id
    }

    static func sizeAboveShelf(_ frame: CGRect, in usableBounds: CGRect, shelfHeight: CGFloat) -> CGSize? {
        // macOS can leave a small margin around filled and tiled windows.
        let edgeMargin: ClosedRange<CGFloat> = -2...12
        let bottomMargin = usableBounds.maxY - frame.maxY
        let availableHeight = usableBounds.maxY - shelfHeight - max(0, bottomMargin) - frame.minY
        guard edgeMargin.contains(frame.minY - usableBounds.minY), edgeMargin.contains(bottomMargin),
              frame.minX >= usableBounds.minX - 2, frame.maxX <= usableBounds.maxX + 2,
              availableHeight > 0, availableHeight < frame.height else { return nil }
        return CGSize(width: frame.width, height: availableHeight)
    }

    private static func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

enum TaskStripLayout {
    static let spacing: CGFloat = 5
    static let minimumWidth: CGFloat = 32
    static let maximumWidth: CGFloat = 156

    static func buttonWidth(available: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return maximumWidth }
        let gaps = CGFloat(count - 1) * spacing
        return min(maximumWidth, max(minimumWidth, (available - gaps) / CGFloat(count)))
    }
}

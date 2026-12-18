import CoreGraphics
import Foundation

enum FullScreenMode: String, CaseIterable, Sendable {
    case hidden = "Hidden"
    case autoHide = "Auto-hide"
    case visible = "Always visible"

    static let key = "fullScreenMode"
    static let animationKey = "animateFullScreenBar"
    static let delayKey = "fullScreenRevealDelayMS"
    static let defaultDelay = 200.0
    static let defaultAnimation = true
    static let delayRange = 0.0...2000.0
}

struct BarLayout: Equatable, Sendable {
    enum Position: String, Sendable { case bottom, top }
    static let heightKey = "taskbarHeight"
    static let positionKey = "taskbarPosition"
    static let heights = 32...60
    static let border: CGFloat = 4
    static let baseControlHeight = CGFloat(heights.lowerBound) - border
    var scale: CGFloat { (height - Self.border) / Self.baseControlHeight }
    var fullScreen = FullScreenMode.autoHide
    var animateFullScreen = FullScreenMode.defaultAnimation
    var revealDelay = FullScreenMode.defaultDelay
    let position: Position
    let height: CGFloat

    init(position: Position = .bottom, height: Int = 32) {
        self.position = position
        self.height = CGFloat(Self.heights.contains(height) ? height : Self.heights.lowerBound)
    }

    init(defaults: UserDefaults) {
        self.init(position: Position(rawValue: defaults.string(forKey: Self.positionKey) ?? "") ?? .bottom,
                  height: defaults.integer(forKey: Self.heightKey))
        fullScreen = FullScreenMode(rawValue: defaults.string(forKey: FullScreenMode.key) ?? "") ?? .autoHide
        animateFullScreen = defaults.object(forKey: FullScreenMode.animationKey) as? Bool ?? FullScreenMode.defaultAnimation
        let delay = defaults.double(forKey: FullScreenMode.delayKey)
        if defaults.object(forKey: FullScreenMode.delayKey) != nil && FullScreenMode.delayRange.contains(delay) {
            revealDelay = delay
        }
    }

    func atRevealEdge(_ point: CGPoint, in screen: CGRect) -> Bool {
        guard point.x >= screen.minX, point.x < screen.maxX else { return false }
        let distance = position == .bottom ? point.y - screen.minY : screen.maxY - point.y
        return distance >= 0 && distance <= 2
    }

    func overlayFrame(in screen: CGRect, topInset: CGFloat) -> CGRect {
        let inset = position == .top ? topInset : 0
        return frame(in: screen.divided(atDistance: inset, from: .maxYEdge).remainder)
    }

    // AppKit measures y from the bottom. Keep the four-point resize strip
    // next to app windows, leaving the outer edge clickable.
    func frame(in usable: CGRect) -> CGRect {
        usable.divided(atDistance: height, from: position == .top ? .maxYEdge : .minYEdge).slice
    }

    func controls(in frame: CGRect) -> CGRect {
        frame.divided(atDistance: Self.border, from: position == .top ? .minYEdge : .maxYEdge).remainder
    }

    static func popupY(for shelf: CGRect, in usable: CGRect, height: CGFloat) -> CGFloat {
        let y = shelf.midY > usable.midY ? shelf.minY - height : shelf.maxY
        return max(usable.minY, min(y, usable.maxY - height))
    }
}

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

    // Accessibility coordinates grow downward, unlike AppKit's panel frames.
    static func fittedFrame(_ frame: CGRect, in usableBounds: CGRect, layout: BarLayout) -> CGRect? {
        // macOS can leave a small margin around filled and tiled windows.
        let edgeMargin: ClosedRange<CGFloat> = -2...12
        let bottomMargin = usableBounds.maxY - frame.maxY
        let availableHeight = usableBounds.maxY - layout.height - max(0, bottomMargin) - frame.minY
        guard edgeMargin.contains(frame.minY - usableBounds.minY), edgeMargin.contains(bottomMargin),
              frame.minX >= usableBounds.minX - 2, frame.maxX <= usableBounds.maxX + 2,
              availableHeight > 0, availableHeight < frame.height else { return nil }
        let y = layout.position == .top ? max(usableBounds.minY, frame.minY) + layout.height : frame.minY
        return CGRect(x: frame.minX, y: y, width: frame.width, height: availableHeight)
    }

    private static func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

// These are layout dimensions, not a transform on the rendered view. Round
// fixed measurements to the pixel grid of the display hosting this bar.
struct ShelfMetrics {
    static let marginKey = "taskbarButtonMargin"
    static let roundedKey = "taskbarRoundedButtons"
    static let margins = 0...6
    static let defaultMargin = 2
    let height: CGFloat
    let displayScale: CGFloat

    func points(_ base: CGFloat) -> CGFloat {
        (base * height / BarLayout.baseControlHeight * displayScale).rounded() / displayScale
    }

    var margin = defaultMargin
    var position = BarLayout.Position.bottom
    var rounded = true
    var cornerRadius: CGFloat { rounded ? 8 * height / BarLayout.baseControlHeight : 0 }

    // Keep icons and overlays inside the interactive panel even when the
    // highlight extends into the adjacent, click-through resize strip.
    var buttonHeight: CGFloat { min(height - BarLayout.border, height + BarLayout.border - 2 * outerInset) }

    private var outerInset: CGFloat {
        CGFloat(Self.margins.contains(margin) ? margin : Self.defaultMargin) / displayScale
    }

    // Measure both gaps inside the bar, excluding the two-pixel window border.
    private var borderThickness: CGFloat { 2 / displayScale }
    private var innerInset: CGFloat { outerInset + borderThickness }
    var highlightTop: CGFloat { position == .bottom ? innerInset : outerInset }
    var highlightBottom: CGFloat { position == .bottom ? outerInset : innerInset }
    var highlightHeight: CGFloat { height + BarLayout.border - highlightTop - highlightBottom }
    var extendsIntoBorder: Bool { innerInset < BarLayout.border }

    // Center labels and highlights together without moving the hit target.
    var centerOffset: CGFloat { (position == .top ? 1 : -1) * (BarLayout.border - borderThickness) / 2 }
    var spacing: CGFloat { points(TaskStripLayout.spacing) }
}

enum TaskStripLayout {
    static let spacing: CGFloat = 5
    static let minimumWidth: CGFloat = 32
    static let widthKey = "taskbarButtonMaxWidth"
    static let widths = 96...480
    static let maximumWidth: CGFloat = 156

    static func buttonWidth(available: CGFloat, count: Int, limit: Int = Int(maximumWidth),
                            metrics: ShelfMetrics = ShelfMetrics(height: BarLayout.baseControlHeight, displayScale: 1)) -> CGFloat {
        let maximumWidth = metrics.points(widths.contains(limit) ? CGFloat(limit) : Self.maximumWidth)
        guard count > 0 else { return maximumWidth }
        let gaps = CGFloat(count - 1) * metrics.spacing
        return min(maximumWidth, max(metrics.points(minimumWidth), (available - gaps) / CGFloat(count)))
    }
}

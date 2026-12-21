import AppKit
import SwiftUI

enum LauncherIcon: String, CaseIterable {
    static let key = "taskbarLauncherIcon"
    case grid = "square.grid.2x2.fill"
    case apps = "circle.grid.3x3.fill"
    case menu = "line.3.horizontal"
    case search = "magnifyingglass"
    case command = "command"
    case stack = "square.stack.3d.up.fill"

    var title: String { String(describing: self).capitalized }
}

enum BarMaterial: String, CaseIterable {
    case solid = "Solid"
    case glass = "Glass"
    case transparent = "Transparent"

    static let key = "taskbarMaterial"
    static let opacityKey = "taskbarBackgroundOpacity"

    static func read(from defaults: UserDefaults = .standard) -> Self {
        if let value = defaults.string(forKey: key), let material = Self(rawValue: value) { return material }
        // Preserve the Glass toggle from existing installations.
        return defaults.bool(forKey: "taskbarGlass") ? .glass : .solid
    }
}

struct ShelfAppearance: DynamicProperty {
    @AppStorage(LauncherIcon.key) var launcherIcon = LauncherIcon.grid
    @AppStorage(BarLayout.positionKey) var position = BarLayout.Position.bottom
    @AppStorage("taskbarTheme") var theme = TaskbarTheme.graphite
    @AppStorage("taskbarCustomBackground") var backgroundRGB = ShelfPalette.graphite.backgroundRGB
    @AppStorage("taskbarCustomAccent") var accentRGB = ShelfPalette.graphite.accentRGB
    @AppStorage(BarMaterial.key) var material = BarMaterial.read()
    @AppStorage(BarMaterial.opacityKey) var opacity = 0.35
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency

    var custom: ShelfPalette { ShelfPalette(backgroundRGB: backgroundRGB, accentRGB: accentRGB) }
    var palette: ShelfPalette { theme.palette(custom: custom) }
    var effectiveMaterial: BarMaterial { reduceTransparency ? .solid : material }

    @MainActor func color(_ key: WritableKeyPath<ShelfPalette, Int> & Sendable) -> Binding<Color> {
        Binding {
            ShelfPalette.color(palette[keyPath: key])
        } set: { value in
            guard let rgb = ShelfPalette.rgb(value) else { return }
            var next = palette
            next[keyPath: key] = rgb
            backgroundRGB = next.backgroundRGB
            accentRGB = next.accentRGB
            theme = .custom
        }
    }
}

private struct ShelfBackground: View {
    let palette: ShelfPalette
    let glass: Bool
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if glass {
            shape.fill(palette.background.opacity(0.32))
                .glassEffect(.regular.tint(palette.background.opacity(0.4)), in: shape)
                .environment(\.colorScheme, palette.scheme)
        } else {
            shape.fill(palette.background)
                .overlay {
                    if cornerRadius > 0 { shape.strokeBorder(palette.foreground.opacity(0.14)) }
                }
        }
    }
}

struct BarBackdrop: View {
    @ObservedObject var edge: ShelfEdge
    var appearance = ShelfAppearance()

    var body: some View {
        background.overlay {
            Canvas { context, _ in
                for piece in edge.pieces {
                    var layer = context
                    layer.clip(to: Path(piece.clip))
                    let shape = RoundedRectangle(cornerRadius: piece.radius)
                    layer.fill(shape.path(in: piece.frame), with: .color(piece.color))
                }
            }
        }
    }

    @ViewBuilder private var background: some View {
        if appearance.effectiveMaterial == .transparent {
            appearance.palette.background.opacity(appearance.opacity)
        } else {
            ShelfBackground(palette: appearance.palette, glass: appearance.effectiveMaterial == .glass, cornerRadius: 0)
        }
    }
}

struct ShelfSurface: ViewModifier {
    var appearance = ShelfAppearance()
    // The controls sit above the full-width backdrop. Only popups draw their own glass.
    var cornerRadius: CGFloat? = nil

    func body(content: Content) -> some View {
        let palette = appearance.palette
        content
            .foregroundStyle(palette.foreground)
            .tint(palette.symbol)
            .environment(\.shelfPalette, palette)
            .background {
                if let cornerRadius {
                    // Extend the attached corners and border past the clip for a flush join in solid and glass themes.
                    ShelfBackground(palette: palette, glass: appearance.effectiveMaterial == .glass, cornerRadius: cornerRadius)
                        .padding(appearance.position == .top ? .top : .bottom, -2 * cornerRadius)
                        .clipped()
                } else {
                    // A fully transparent control window can pass mouse hits through gaps.
                    appearance.effectiveMaterial == .solid ? palette.background : Color.black.opacity(0.01)
                }
            }
            .environment(\.colorScheme, palette.scheme)
    }
}

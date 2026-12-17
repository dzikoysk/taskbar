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

enum TaskbarTheme: String, CaseIterable {
    case graphite = "Graphite"
    case slate = "Slate"
    case midnight = "Midnight"
    case forest = "Forest"
    case custom = "Custom"

    func palette(custom: ShelfPalette) -> ShelfPalette {
        switch self {
        case .slate: .slate
        case .graphite: .graphite
        case .midnight: ShelfPalette(backgroundRGB: 0x161633, accentRGB: 0xB3B0FF)
        case .forest: ShelfPalette(backgroundRGB: 0x0B251D, accentRGB: 0xA6EB91)
        case .custom: custom
        }
    }
}

struct ShelfPalette: Equatable {
    static let graphite = ShelfPalette(backgroundRGB: 0x1D1D1D, accentRGB: 0xE8E8E8)
    static let slate = ShelfPalette(backgroundRGB: 0x141D24, accentRGB: 0x78DBCA)
    var backgroundRGB: Int
    var accentRGB: Int

    var background: Color { Self.color(backgroundRGB) }
    var accent: Color { Self.color(accentRGB) }
    var scheme: ColorScheme { Self.luminance(backgroundRGB) > 0.179 ? .light : .dark }
    var foreground: Color { scheme == .light ? .black : .white }
    var warning: Color { scheme == .light ? Color(red: 0.52, green: 0.21, blue: 0) : .yellow }

    private var hasContrast: Bool {
        let a = Self.luminance(backgroundRGB)
        let b = Self.luminance(accentRGB)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05) >= 3
    }

    // Keep the tint in selections even when small symbols need more contrast.
    var symbol: Color { hasContrast ? accent : foreground }
    var highlight: Color { hasContrast ? accent : accent.mix(with: foreground, by: 0.6) }

    static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    static func rgb(_ color: Color) -> Int? {
        guard let value = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        return byte(value.redComponent) << 16 | byte(value.greenComponent) << 8 | byte(value.blueComponent)
    }

    private static func luminance(_ rgb: Int) -> Double {
        func linear(_ byte: Int) -> Double {
            let c = Double(byte & 255) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
    }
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

private enum ShelfPaletteKey: EnvironmentKey {
    static let defaultValue = ShelfPalette.graphite
}

extension EnvironmentValues {
    var shelfPalette: ShelfPalette {
        get { self[ShelfPaletteKey.self] }
        set { self[ShelfPaletteKey.self] = newValue }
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

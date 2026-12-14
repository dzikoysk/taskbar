import AppKit
import SwiftUI

enum TaskbarTheme: String, CaseIterable {
    case slate = "Slate"
    case graphite = "Graphite"
    case midnight = "Midnight"
    case forest = "Forest"
    case custom = "Custom"

    func palette(custom: ShelfPalette) -> ShelfPalette {
        switch self {
        case .slate: .slate
        case .graphite: ShelfPalette(backgroundRGB: 0x1D1D1D, accentRGB: 0xE8E8E8)
        case .midnight: ShelfPalette(backgroundRGB: 0x161633, accentRGB: 0xB3B0FF)
        case .forest: ShelfPalette(backgroundRGB: 0x0B251D, accentRGB: 0xA6EB91)
        case .custom: custom
        }
    }
}

struct ShelfPalette: Equatable {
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

struct ShelfAppearance: DynamicProperty {
    static let glassKey = "taskbarGlass"
    @AppStorage("taskbarTheme") var theme = TaskbarTheme.slate
    @AppStorage("taskbarCustomBackground") var backgroundRGB = ShelfPalette.slate.backgroundRGB
    @AppStorage("taskbarCustomAccent") var accentRGB = ShelfPalette.slate.accentRGB
    @AppStorage(Self.glassKey) var glass = false
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency

    var custom: ShelfPalette { ShelfPalette(backgroundRGB: backgroundRGB, accentRGB: accentRGB) }
    var palette: ShelfPalette { theme.palette(custom: custom) }
    var usesGlass: Bool { glass && !reduceTransparency }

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
    static let defaultValue = ShelfPalette.slate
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
    var appearance = ShelfAppearance()

    var body: some View {
        ShelfBackground(palette: appearance.palette, glass: appearance.usesGlass, cornerRadius: 0)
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
                    // Extend the lower corners and border past the clip for a flush join in solid and glass themes.
                    ShelfBackground(palette: palette, glass: appearance.usesGlass, cornerRadius: cornerRadius)
                        .padding(.bottom, -2 * cornerRadius)
                        .clipped()
                } else {
                    // A fully transparent control window can pass mouse hits through gaps.
                    appearance.usesGlass ? Color.black.opacity(0.01) : palette.background
                }
            }
            .environment(\.colorScheme, palette.scheme)
    }
}

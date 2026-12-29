import SwiftUI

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

private enum ShelfPaletteKey: EnvironmentKey {
    static let defaultValue = ShelfPalette.graphite
}

extension EnvironmentValues {
    var shelfPalette: ShelfPalette {
        get { self[ShelfPaletteKey.self] }
        set { self[ShelfPaletteKey.self] = newValue }
    }
}

struct ShelfPinButton: View {
    let symbol: String
    let selected: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: selected ? "\(symbol).fill" : symbol)
                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .background(.tint.opacity(selected ? 0.20 : 0), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}

// AppKit can assign focus on open or click. Only Tab navigation needs a ring.
@MainActor @Observable
final class FocusAppearance {
    private(set) var keyboard = false

    func track(_ event: NSEvent) {
        switch event.type {
        case .keyDown where event.keyCode == 48: // Tab, including Shift-Tab
            keyboard = true
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            keyboard = false
        default: break
        }
    }
}

struct FocusContent<Content: View>: View {
    let content: Content
    let focus: FocusAppearance

    var body: some View {
        content.focusEffectDisabled(!focus.keyboard)
    }
}

final class ShelfWindowHost: NSWindow {
    private var focusAppearance: FocusAppearance?

    convenience init(rootView: some View) {
        let focus = FocusAppearance()
        let content = FocusContent(content: rootView, focus: focus)
        self.init(contentViewController: NSHostingController(rootView: content))
        focusAppearance = focus
    }

    override func sendEvent(_ event: NSEvent) {
        focusAppearance?.track(event)
        // Taskbar runs without an Edit menu to route paste to the active field.
        if event.type == .keyDown, event.charactersIgnoringModifiers == "v",
           let editor = firstResponder as? NSTextView, editor.isFieldEditor, editor.isEditable {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
            if modifiers == .control || modifiers == .command {
                editor.paste(nil)
                return
            }
        }
        super.sendEvent(event)
    }
}

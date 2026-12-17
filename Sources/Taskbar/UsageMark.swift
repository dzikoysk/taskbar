import SwiftUI

struct UsageMark: View {
    let claude: Bool

    private static let codex = NSImage(contentsOf: ExtensionResources.directory
        .deletingLastPathComponent().appending(path: "TrayIcons/codex.svg"))

    var body: some View {
        Group {
            if claude {
                claudeMark
            } else if let image = Self.codex {
                Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName: "terminal").resizable().scaledToFit()
            }
        }
        .accessibilityHidden(true)
    }

    private var claudeMark: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 16)
            let lengths: [CGFloat] = [7.6, 6.8, 7.7, 6.9, 7.1, 7.8, 6.9, 7.6, 7, 7.4, 6.6, 7.7]
            context.translateBy(x: 8, y: 8)
            for length in lengths {
                var ray = Path()
                ray.move(to: CGPoint(x: -1.25, y: 0.6))
                ray.addLine(to: CGPoint(x: -0.65, y: -length))
                ray.addLine(to: CGPoint(x: 0.85, y: -length + 0.25))
                ray.addLine(to: CGPoint(x: 1.15, y: 0.6))
                ray.closeSubpath()
                context.fill(ray, with: .foreground)
                context.rotate(by: .degrees(30))
            }
        }
    }
}

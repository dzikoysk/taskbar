import SwiftUI

struct UsageMark: View {
    let claude: Bool

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 16)
            if claude {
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
            } else {
                var outline = Path()
                outline.move(to: CGPoint(x: 4, y: 13.8))
                outline.addCurve(to: CGPoint(x: 2, y: 5.7), control1: CGPoint(x: 0, y: 13), control2: CGPoint(x: 0, y: 8))
                outline.addCurve(to: CGPoint(x: 13.6, y: 5.4), control1: CGPoint(x: 3, y: 0.7), control2: CGPoint(x: 11, y: 0.4))
                outline.addCurve(to: CGPoint(x: 11.6, y: 13.8), control1: CGPoint(x: 16.4, y: 8), control2: CGPoint(x: 15.4, y: 13))
                outline.closeSubpath()
                outline.move(to: CGPoint(x: 5, y: 6.3))
                outline.addLine(to: CGPoint(x: 7, y: 8.3))
                outline.addLine(to: CGPoint(x: 5, y: 10.3))
                outline.move(to: CGPoint(x: 8.7, y: 10.3))
                outline.addLine(to: CGPoint(x: 11, y: 10.3))
                context.stroke(outline, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

import CoreGraphics

@main
enum DisplayLayoutChecks {
    static func main() async {
        if CommandLine.arguments.dropFirst() == ["app-server", "--listen", "stdio://"] {
            UsageChecks.respondToClient()
            return
        }
        let primary = ShelfDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), isPrimary: true)
        let external = ShelfDisplay(id: 2, bounds: CGRect(x: -1920, y: -240, width: 1920, height: 1080), isPrimary: false)
        let displays = [primary, external]

        expect(CGRect(x: 20, y: 50, width: 700, height: 500), to: 1, on: displays, "Window on primary")
        expect(CGRect(x: -1500, y: 120, width: 700, height: 500), to: 2, on: displays, "Window on external")

        let spanning = CGRect(x: -300, y: 10, width: 500, height: 400)
        expect(spanning, to: 2, on: displays, "Spanning window primarily on external")
        expect(spanning.offsetBy(dx: 100, dy: 0), to: 1, on: displays, "Spanning window moved onto primary")
        expect(spanning.offsetBy(dx: 50, dy: 0), to: 1, on: [external, primary], "Equal overlap prefers primary")

        let lastFrame = CGRect(x: -1200, y: 120, width: 700, height: 500)
        expect(lastFrame, to: 1, on: [primary], "Last frame after unplugging external")
        expect(nil, to: 1, on: [external, primary], "Unknown frame prefers primary")
        expect(lastFrame, to: nil, on: [], "No displays")

        let upper = ShelfDisplay(id: 3, bounds: CGRect(x: 100, y: -1000, width: 1600, height: 1000), isPrimary: false)
        expect(CGRect(x: 300, y: -820, width: 700, height: 650), to: 3, on: [primary, upper], "Vertical display arrangement")
        print("Display routing: 9 checks passed")
        checkWindowFit()
        checkTaskStrip()
        WindowInventoryChecks.run()
        await PreviewCacheChecks.run()
        WindowSlotChecks.run()
        UsageChecks.run()
    }

    private static func checkTaskStrip() {
        precondition(TaskStripLayout.buttonWidth(available: 800, count: 2) == 156)
        let several = TaskStripLayout.buttonWidth(available: 800, count: 10)
        precondition(several * 10 + TaskStripLayout.spacing * 9 == 800)
        precondition(TaskStripLayout.buttonWidth(available: 800, count: 30) == 32)
        precondition(TaskStripLayout.buttonWidth(available: 0, count: 2) == 32)
        precondition(TaskStripLayout.buttonWidth(available: 1200, count: 2, limit: 400) == 400)
        precondition(TaskStripLayout.buttonWidth(available: 800, count: 10, limit: 400) == several)
        precondition(TaskStripLayout.buttonWidth(available: 800, count: 2, limit: -1) == 156)
        for pixels: CGFloat in [1, 2] {
            for height in stride(from: 28, through: 56, by: 2) {
                let metrics = ShelfMetrics(height: CGFloat(height), displayScale: pixels)
                precondition(metrics.margin == 2 && metrics.highlightBottom * pixels == 2)
                for position in [BarLayout.Position.top, .bottom] {
                    for margin in ShelfMetrics.margins {
                        let m = ShelfMetrics(height: CGFloat(height), displayScale: pixels, margin: margin, position: position)
                        var square = m
                        square.rounded = false
                        precondition(m.cornerRadius > 0 && square.cornerRadius == 0)
                        precondition(square.highlightHeight == m.highlightHeight)
                        let inner = margin + 2
                        let panelY = position == .bottom ? BarLayout.border : 0
                        let center = panelY + m.height / 2 + m.centerOffset
                        precondition(center - m.highlightHeight / 2 == m.highlightTop)
                        precondition(m.highlightTop * pixels == CGFloat(position == .bottom ? inner : margin))
                        precondition(m.highlightBottom * pixels == CGFloat(position == .top ? inner : margin))
                        precondition(m.highlightHeight * pixels == (m.height + BarLayout.border) * pixels - CGFloat(margin + inner))
                        precondition(m.buttonHeight >= m.points(19))
                    }
                }
                for base: CGFloat in [7, 9, 11, 12, 14, 18, 19, 26] {
                    let rendered = metrics.points(base) * pixels
                    precondition(rendered == rendered.rounded())
                    precondition(abs(rendered - base * CGFloat(height) / 28 * pixels) <= 0.501)
                }
                let width = TaskStripLayout.buttonWidth(available: 800, count: 10, metrics: metrics)
                precondition(abs(width * 10 + metrics.spacing * 9 - 800) < 0.01)
            }
        }
        print("Task strip sizing: verified limits and automatic shrinking")
    }

    private static func checkWindowFit() {
        let usable = CGRect(x: -1920, y: -210, width: 1920, height: 1010)
        let top = BarLayout(position: .top, height: 46)
        let bar = top.frame(in: usable)
        precondition(bar.maxY == usable.maxY && bar.height == 46)
        precondition(top.controls(in: bar).minY == bar.minY + 4)
        precondition(BarLayout.popupY(for: bar, in: usable, height: 184) == bar.minY - 184)
        precondition(BarLayout(height: 999).height == 32)
        precondition(DisplayLayout.fittedFrame(usable, in: usable, layout: top) ==
                     CGRect(x: -1920, y: -164, width: 1920, height: 964))
        guard let fitted = DisplayLayout.fittedFrame(usable, in: usable, layout: BarLayout()) else {
            preconditionFailure("A window filling the usable bounds should fit above the shelf.")
        }
        precondition(fitted.size == CGSize(width: 1920, height: 978))

        let tile = CGRect(x: usable.midX + 8, y: usable.minY + 8, width: 944, height: 994)
        precondition(DisplayLayout.fittedFrame(tile, in: usable, layout: BarLayout())?.size == CGSize(width: 944, height: 962))
        precondition(DisplayLayout.fittedFrame(tile.offsetBy(dx: 20, dy: 0), in: usable, layout: BarLayout()) == nil)
        precondition(DisplayLayout.fittedFrame(CGRect(x: -1200, y: 200, width: 900, height: 600), in: usable, layout: BarLayout()) == nil)
        precondition(DisplayLayout.fittedFrame(usable.insetBy(dx: 0, dy: 16), in: usable, layout: BarLayout()) == nil)
        precondition(DisplayLayout.fittedFrame(fitted, in: usable, layout: BarLayout()) == nil)
        precondition(top.scale == 1.5 && BarLayout().scale == 1)
        precondition(DisplayLayout.fittedFrame(tile, in: usable, layout: top) ==
                     CGRect(x: tile.minX, y: tile.minY + 46, width: tile.width, height: tile.height - 46))
        print("Window fit: verified top and bottom placement, scale and tile margins")
    }

    private static func expect(
        _ frame: CGRect?, to expected: CGDirectDisplayID?, on displays: [ShelfDisplay], _ description: String
    ) {
        let actual = DisplayLayout.display(for: frame, among: displays)
        precondition(actual == expected, "\(description): expected \(String(describing: expected)), got \(String(describing: actual))")
    }
}

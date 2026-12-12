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
        print("Task strip sizing: 4 checks passed")
    }

    private static func checkWindowFit() {
        let usable = CGRect(x: -1920, y: -210, width: 1920, height: 1010)
        let height: CGFloat = 32
        guard let fitted = DisplayLayout.sizeAboveShelf(usable, in: usable, shelfHeight: height) else {
            preconditionFailure("A window filling the usable bounds should fit above the shelf.")
        }
        precondition(fitted == CGSize(width: 1920, height: 978))

        let tile = CGRect(x: usable.midX + 8, y: usable.minY + 8, width: 944, height: 994)
        precondition(DisplayLayout.sizeAboveShelf(tile, in: usable, shelfHeight: height) == CGSize(width: 944, height: 962))
        precondition(DisplayLayout.sizeAboveShelf(tile.offsetBy(dx: 20, dy: 0), in: usable, shelfHeight: height) == nil)
        precondition(DisplayLayout.sizeAboveShelf(CGRect(x: -1200, y: 200, width: 900, height: 600), in: usable, shelfHeight: height) == nil)
        precondition(DisplayLayout.sizeAboveShelf(usable.insetBy(dx: 0, dy: 16), in: usable, shelfHeight: height) == nil)
        precondition(DisplayLayout.sizeAboveShelf(CGRect(origin: usable.origin, size: fitted), in: usable, shelfHeight: height) == nil)
        print("Window fit: 6 checks passed")
    }

    private static func expect(
        _ frame: CGRect?, to expected: CGDirectDisplayID?, on displays: [ShelfDisplay], _ description: String
    ) {
        let actual = DisplayLayout.display(for: frame, among: displays)
        precondition(actual == expected, "\(description): expected \(String(describing: expected)), got \(String(describing: actual))")
    }
}

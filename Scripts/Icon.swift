import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)

func drawIcon(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    defer { NSGraphicsContext.restoreGraphicsState() }
    let scale = CGFloat(pixels) / 128
    context.cgContext.scaleBy(x: scale, y: scale)

    func shape(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius)
    }

    let navy = NSColor(srgbRed: 0.045, green: 0.078, blue: 0.135, alpha: 1)
    let steel = NSColor(srgbRed: 0.20, green: 0.28, blue: 0.36, alpha: 1)
    let mint = NSColor(srgbRed: 0.46, green: 0.96, blue: 0.84, alpha: 1)
    let tile = shape(12, 12, 104, 104, 24)
    NSGradient(starting: navy, ending: steel)!.draw(in: tile, angle: 90)
    NSColor.white.withAlphaComponent(0.18).setStroke()
    tile.stroke()
    NSColor.white.withAlphaComponent(0.40).setFill()
    shape(30, 62, 52, 33, 6).fill()
    navy.setFill()
    shape(45, 50, 56, 38, 8).fill()
    mint.setFill()
    shape(48, 53, 50, 32, 5).fill()
    shape(28, 31, 32, 12, 4).fill()
    NSColor.white.withAlphaComponent(0.75).setFill()
    shape(64, 31, 20, 12, 4).fill()
    shape(88, 31, 12, 12, 4).fill()
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try drawIcon(pixels: points * scale).write(to: directory.appendingPathComponent(name))
    }
}

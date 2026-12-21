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

    func gray(_ value: CGFloat) -> NSColor {
        NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
    }
    let tile = shape(12, 12, 104, 104, 24)
    NSGradient(starting: gray(0.085), ending: gray(0.27))!.draw(in: tile, angle: 90)
    NSColor.white.withAlphaComponent(0.16).setStroke()
    tile.stroke()
    if CommandLine.arguments.last == "Files" {
        let folder = NSBezierPath()
        folder.move(to: NSPoint(x: 34, y: 94))
        folder.line(to: NSPoint(x: 51, y: 94))
        folder.curve(to: NSPoint(x: 67, y: 84),
                     controlPoint1: NSPoint(x: 58, y: 94), controlPoint2: NSPoint(x: 60, y: 84))
        folder.line(to: NSPoint(x: 94, y: 84))
        folder.appendArc(withCenter: NSPoint(x: 94, y: 76), radius: 8, startAngle: 90, endAngle: 0, clockwise: true)
        folder.line(to: NSPoint(x: 102, y: 43))
        folder.appendArc(withCenter: NSPoint(x: 94, y: 43), radius: 8, startAngle: 0, endAngle: -90, clockwise: true)
        folder.line(to: NSPoint(x: 34, y: 35))
        folder.appendArc(withCenter: NSPoint(x: 34, y: 43), radius: 8, startAngle: -90, endAngle: -180, clockwise: true)
        folder.line(to: NSPoint(x: 26, y: 86))
        folder.appendArc(withCenter: NSPoint(x: 34, y: 86), radius: 8, startAngle: 180, endAngle: 90, clockwise: true)
        folder.close()
        NSGradient(starting: gray(0.82), ending: .white)!.draw(in: folder, angle: 90)
    } else {
        // Two windows above the bar, with a matching button for each.
        gray(0.64).setFill()
        shape(28, 57, 48, 40, 7).fill()
        gray(0.17).setFill()
        shape(46, 46, 58, 46, 10).fill()
        NSGradient(starting: gray(0.84), ending: .white)!.draw(in: shape(50, 50, 50, 38, 6), angle: 90)
        NSColor.white.setFill()
        shape(28, 30, 42, 12, 4).fill()
        gray(0.64).setFill()
        shape(76, 30, 24, 12, 4).fill()
    }
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try drawIcon(pixels: points * scale).write(to: directory.appendingPathComponent(name))
    }
}

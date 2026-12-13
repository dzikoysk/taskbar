import AppKit

// Finder overlays the actual app and Applications icons at (162, 167) and (478, 167).
let coast = NSImage(contentsOfFile: "docs/coast.png")!
for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640 * scale, pixelsHigh: 420 * scale,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: 640, height: 420)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .none
    let sky = NSColor(srgbRed: 0.94, green: 0.97, blue: 1, alpha: 1)
    sky.setFill()
    NSRect(x: 0, y: 0, width: 640, height: 420).fill()
    coast.draw(in: NSRect(x: 0, y: 0, width: 640, height: 209))
    NSGradient(starting: sky.withAlphaComponent(0), ending: sky)!
        .draw(in: NSRect(x: 0, y: 110, width: 640, height: 100), angle: 90)
    sky.setFill()
    NSRect(x: 0, y: 209, width: 640, height: 2).fill()
    func center(_ text: NSString, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(srgbRed: 0.11, green: 0.19, blue: 0.28, alpha: 1)
        ]
        text.draw(at: NSPoint(x: (640 - text.size(withAttributes: attributes).width) / 2, y: y),
                  withAttributes: attributes)
    }
    center("Install Taskbar", 355, 27, .bold)
    center("Drag Taskbar to Applications, then open it there.", 328, 15, .regular)
    let arrow = NSBezierPath()
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 3
    arrow.move(to: NSPoint(x: 284, y: 253))
    arrow.line(to: NSPoint(x: 356, y: 253))
    arrow.move(to: NSPoint(x: 344, y: 265))
    arrow.line(to: NSPoint(x: 356, y: 253))
    arrow.line(to: NSPoint(x: 344, y: 241))
    NSColor(srgbRed: 0.13, green: 0.5, blue: 0.49, alpha: 1).setStroke()
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to:
        URL(filePath: CommandLine.arguments[1]).appending(path: name))
}

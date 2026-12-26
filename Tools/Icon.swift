import AppKit

// Draw the same record mark at the pixel density of each Finder icon.
func drawIcon(_ pixels: Int, _ filename: String) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let scale = CGFloat(pixels) / 128
    context.cgContext.scaleBy(x: scale, y: scale)
    let tile = NSBezierPath(roundedRect: NSRect(x: 6, y: 6, width: 116, height: 116), xRadius: 28, yRadius: 28)
    NSGradient(starting: NSColor(srgbRed: 0.76, green: 0.04, blue: 0.16, alpha: 1),
               ending: NSColor(srgbRed: 1, green: 0.35, blue: 0.33, alpha: 1))!.draw(in: tile, angle: 80)
    NSColor.white.set()
    let ring = NSBezierPath(ovalIn: NSRect(x: 28, y: 28, width: 72, height: 72))
    ring.lineWidth = 7
    ring.stroke()
    NSBezierPath(ovalIn: NSRect(x: 43, y: 43, width: 42, height: 42)).fill()
    NSGraphicsContext.current = nil
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: filename))
}

for n in [16, 32, 128, 256, 512] {
    let base = ".build/Recorder.iconset/icon_\(n)x\(n)"
    try drawIcon(n, base + ".png")
    try drawIcon(2 * n, base + "@2x.png")
}

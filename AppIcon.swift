import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        let unit = CGFloat(pixels) / 1024
        context.cgContext.scaleBy(x: unit, y: unit)
        let tile = NSBezierPath(roundedRect: NSRect(x: 94, y: 94, width: 836, height: 836), xRadius: 186, yRadius: 186)
        let blue = NSColor(srgbRed: 0.04, green: 0.28, blue: 0.85, alpha: 1)
        let cyan = NSColor(srgbRed: 0.12, green: 0.73, blue: 1, alpha: 1)
        NSGradient(starting: blue, ending: cyan)!.draw(in: tile, angle: 65)
        NSColor.white.setFill()
        for (i, h) in [142, 310, 540, 352, 170].enumerated() {
            let rect = NSRect(x: 512 + (i-2)*118 - 39, y: 512-h/2, width: 78, height: h)
            NSBezierPath(roundedRect: rect, xRadius: 39, yRadius: 39).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(filename))
    }
}

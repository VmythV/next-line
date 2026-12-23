import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let n = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current?.cgContext.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
        let face = NSBezierPath(roundedRect: NSRect(x: 100, y: 98, width: 824, height: 824), xRadius: 193, yRadius: 193)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.26)
        shadow.shadowOffset = .init(width: 0, height: -14)
        shadow.shadowBlurRadius = 25
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.black.setFill()
        face.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: NSColor(srgbRed: 0.075, green: 0.098, blue: 0.14, alpha: 1),
                   ending: NSColor(srgbRed: 0.19, green: 0.235, blue: 0.29, alpha: 1))!.draw(in: face, angle: 80)
        NSColor.white.withAlphaComponent(0.2).setStroke()
        face.lineWidth = 7
        face.stroke()
        let prompt = NSBezierPath()
        prompt.move(to: .init(x: 297, y: 677))
        prompt.line(to: .init(x: 484, y: 513))
        prompt.line(to: .init(x: 297, y: 349))
        prompt.lineCapStyle = .round
        prompt.lineJoinStyle = .round
        prompt.lineWidth = 87
        NSColor.white.setStroke()
        prompt.stroke()
        NSColor(srgbRed: 0.34, green: 0.91, blue: 0.73, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 505, y: 306, width: 256, height: 82), xRadius: 41, yRadius: 41).fill()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name))
    }
}

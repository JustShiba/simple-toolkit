import AppKit

private func color(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

private func tile(inset: CGFloat) -> NSBezierPath {
    let edge = NSRect(x: 100, y: 100, width: 824, height: 824).insetBy(dx: inset, dy: inset)
    let r = 220 - inset
    let path = NSBezierPath()
    // Smooth, tangent corners with the same optical inset in all icon sizes.
    for i in 0..<4 {
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            switch i {
            case 0: NSPoint(x: edge.minX + x, y: edge.minY + y)
            case 1: NSPoint(x: edge.maxX - y, y: edge.minY + x)
            case 2: NSPoint(x: edge.maxX - x, y: edge.maxY - y)
            default: NSPoint(x: edge.minX + y, y: edge.maxY - x)
            }
        }
        if i == 0 { path.move(to: p(0, r)) } else { path.line(to: p(0, r)) }
        path.curve(to: p(r, 0), controlPoint1: p(0, 0.34 * r), controlPoint2: p(0.34 * r, 0))
    }
    path.close()
    return path
}

private func icon(pixels: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let scale = CGFloat(pixels) / 1024
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)!
    var transform = AffineTransform()
    transform.scale(scale)
    (transform as NSAffineTransform).concat()

    let base = tile(inset: 0)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
    shadow.shadowBlurRadius = 21 * scale
    shadow.shadowColor = color(0x160002, alpha: 0.29)
    shadow.set()
    color(0x590B0F).setFill()
    base.fill()
    NSGraphicsContext.restoreGraphicsState()
    let rim = NSGradient(colors: [color(0xFF4648), color(0xA51C21), color(0x4E0A0C), color(0xB42934)])!
    rim.draw(in: base, angle: -46)
    let red = NSGradient(colors: [color(0xBE292B), color(0x801719), color(0x39080A), color(0x5C0F14), color(0xAB2330)],
                         atLocations: [0, 0.31, 0.62, 0.81, 1], colorSpace: .sRGB)!
    red.draw(in: tile(inset: 8), angle: -52)
    let mark = Brand.fox(in: NSRect(x: 265, y: 192, width: 539, height: 621))
    NSGradient(colors: [color(0xFFF9F3), color(0xF1E1D8), color(0xFFF5EB)])!.draw(in: mark, angle: -68)
    return image.representation(using: .png, properties: [:])!
}

// Optional 2:1 repository card using the same artwork as the app bundle.
private func repositoryCard() -> Data {
    let card = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 640,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: card)!
    let rect = NSRect(x: 0, y: 0, width: 1280, height: 640)
    NSGradient(colors: [color(0x301216), color(0x161417), color(0x0C0D10)])!.draw(in: rect, angle: -14)
    NSImage(data: icon(pixels: 512))!.draw(in: NSRect(x: 48, y: 118, width: 404, height: 404))
    func line(_ value: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, ink: Int) {
        let label = NSAttributedString(string: value, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color(ink)
        ])
        label.draw(at: CGPoint(x: 488, y: y))
    }
    line("Simple Toolkit", y: 310, size: 96, weight: .bold, ink: 0xFFF9F6)
    line("Eight native utilities for Mac", y: 238, size: 48, weight: .medium, ink: 0xCDC7CA)
    return card.representation(using: .png, properties: [:])!
}

@main
struct RenderIcon {
    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--social" {
            try repositoryCard().write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 1 ? "" : "@2x"
                let filename = "icon_\(size)x\(size)\(suffix).png"
                try icon(pixels: size * scale).write(to: directory.appendingPathComponent(filename))
            }
        }
    }
}

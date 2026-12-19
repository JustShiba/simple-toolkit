import AppKit

enum Brand {
    /// One outline for the full-colour application icon and the menu bar template.
    /// The drawing space is 215 × 246, with its origin at the upper left.
    static func fox(in rect: NSRect) -> NSBezierPath {
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: rect.minX + x * rect.width / 215, y: rect.maxY - y * rect.height / 246)
        }
        let path = NSBezierPath()
        path.windingRule = .evenOdd
        func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.curve(to: p(x, y), controlPoint1: p(x1, y1), controlPoint2: p(x2, y2))
        }
        path.move(to: p(11.5, 212))
        curve(-20, 152, 17, 89, 84, 60)
        curve(97, 39, 116, 24, 124.5, 0.5)
        curve(133, 13, 133, 30, 137.5, 43.5)
        curve(156, 52, 168, 54, 178, 73)
        curve(185, 86, 195, 93, 214.5, 104)
        curve(204, 119, 195, 124, 178, 120)
        curve(113, 92, 22, 137, 11.5, 212)
        path.close()
        path.move(to: p(144.5, 75))
        curve(157, 75, 167, 76, 173.5, 89)
        curve(159, 88.5, 152, 82.5, 144.5, 75)
        path.close()
        path.move(to: p(29, 246))
        curve(19, 207, 46, 156, 101, 152.8)
        curve(129, 150, 149, 159, 178, 145)
        curve(142, 191, 63, 178, 29, 246)
        path.close()
        return path
    }

    @MainActor static func menuIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            fox(in: NSRect(x: 1, y: 0, width: 16, height: 18)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Simple Toolkit"
        return image
    }
}

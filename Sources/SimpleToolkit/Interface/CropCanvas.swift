import AppKit

final class CropCanvas: NSView {
    override var isFlipped: Bool { true }
    var image: NSImage? { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var selection = ImageRecipe.full { didSet { needsDisplay = true } }
    var message = L("Перетащите изображения") { didSet { needsDisplay = true } }
    var canEdit = true
    var choose: (() -> Void)?
    var drop: (([URL]) -> Void)?
    var changed: ((CGRect) -> Void)?
    var ratio: CGFloat?
    var reset: (() -> Void)?
    var dragging: ((CGRect) -> Void)?
    var showsResult = false { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var result: NSImage? { didSet { needsDisplay = true } }
    private var highlight = false { didSet { needsDisplay = true } }
    private var start: CGPoint?
    private var moving: CGRect?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        setAccessibilityLabel(L("Изображение и область обрезки"))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        highlight = canEdit
        return canEdit ? .copy : []
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { highlight = false }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        highlight = false
        let urls = ImageService.files(sender.draggingPasteboard)
        guard canEdit, !urls.isEmpty else { return false }
        drop?(urls)
        return true
    }
    private var photo: CGRect {
        guard let image else { return .zero }
        let area = bounds.insetBy(dx: 14, dy: 14)
        let scale = min(area.width / image.size.width, area.height / image.size.height)
        let w = image.size.width * scale, h = image.size.height * scale
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }
    private var box: CGRect {
        let r = photo
        return CGRect(x: r.minX + selection.minX * r.width, y: r.minY + selection.minY * r.height,
                      width: selection.width * r.width, height: selection.height * r.height)
    }
    override func resetCursorRects() {
        guard !showsResult else { return }
        addCursorRect(bounds, cursor: image == nil ? .pointingHand : .crosshair)
        if selection != ImageRecipe.full, box.width > 18, box.height > 18 {
            addCursorRect(box.insetBy(dx: 8, dy: 8), cursor: .openHand)
        }
    }

    private func unit(_ point: CGPoint) -> CGPoint {
        let r = photo
        return CGPoint(x: min(1, max(0, (point.x - r.minX) / r.width)),
                       y: min(1, max(0, (point.y - r.minY) / r.height)))
    }
    override func mouseDown(with event: NSEvent) {
        guard canEdit, !showsResult else { return }
        guard image != nil else { choose?(); return }
        let p = convert(event.locationInWindow, from: nil)
        moving = nil
        start = nil
        if event.clickCount == 2 {
            reset?()
            window?.invalidateCursorRects(for: self)
            return
        }
        let b = box
        for x in [b.minX, b.maxX] where abs(p.x - x) <= 9 {
            for y in [b.minY, b.maxY] where abs(p.y - y) <= 9 {
                start = unit(CGPoint(x: 2 * b.midX - x, y: 2 * b.midY - y))
                return
            }
        }
        guard photo.contains(p) else { return }
        start = unit(p)
        if selection != ImageRecipe.full && b.contains(p) { moving = selection }
    }
    override func mouseDragged(with event: NSEvent) {
        guard canEdit, image != nil, let start else { return }
        let p = unit(convert(event.locationInWindow, from: nil))
        if var r = moving {
            r.origin.x = min(1 - r.width, max(0, r.minX + p.x - start.x))
            r.origin.y = min(1 - r.height, max(0, r.minY + p.y - start.y))
            selection = r
        } else if abs(p.x - start.x) * photo.width > 3 && abs(p.y - start.y) * photo.height > 3 {
            selection = ImageCrop.drag(from: start, to: p, ratio: ratio)
        }
        dragging?(selection)
    }
    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        moving = nil
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if canEdit { changed?(selection) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
        NSColor.labelColor.withAlphaComponent(0.055).setFill()
        border.fill()
        if highlight { NSColor.controlAccentColor.setStroke(); border.lineWidth = 2; border.stroke() }
        if showsResult {
            if let result {
                let area = bounds.insetBy(dx: 14, dy: 14)
                let scale = min(area.width / result.size.width, area.height / result.size.height)
                let w = result.size.width * scale, h = result.size.height * scale
                result.draw(in: CGRect(x: area.midX - w/2, y: area.midY - h/2, width: w, height: h),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                let text = NSAttributedString(string: message, attributes: [.font: NSFont.systemFont(ofSize: 13),
                                                                           .foregroundColor: NSColor.secondaryLabelColor])
                text.draw(at: CGPoint(x: bounds.midX - text.size().width/2, y: bounds.midY - 8))
            }
            return
        }
        guard let image else {
            let config = NSImage.SymbolConfiguration(pointSize: 36, weight: .light)
                .applying(.init(paletteColors: [.secondaryLabelColor]))
            let icon = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            let pt = CGPoint(x: bounds.midX, y: bounds.midY)
            icon?.draw(in: CGRect(x: pt.x - 26, y: pt.y - 48, width: 52, height: 45),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            for (text, dy, font, color) in [(message, 9.0, NSFont.systemFont(ofSize: 15, weight: .medium), NSColor.labelColor),
                                            (L("Нажмите для выбора или вставьте через ⌘V"), 33, .systemFont(ofSize: 12), .secondaryLabelColor)] {
                let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
                s.draw(at: CGPoint(x: pt.x - s.size().width / 2, y: pt.y + dy))
            }
            return
        }
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: photo, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        guard selection != ImageRecipe.full else { return }
        let b = box
        let mask = NSBezierPath(rect: photo)
        mask.appendRect(b)
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.52).setFill()
        mask.fill()
        NSColor.white.setStroke()
        NSBezierPath(rect: b).stroke()
        if start != nil {
            NSColor.white.withAlphaComponent(0.5).setStroke()
            for i in [1.0 / 3, 2.0 / 3] {
                let x = b.minX + i * b.width, y = b.minY + i * b.height
                NSBezierPath.strokeLine(from: .init(x: x, y: b.minY), to: .init(x: x, y: b.maxY))
                NSBezierPath.strokeLine(from: .init(x: b.minX, y: y), to: .init(x: b.maxX, y: y))
            }
        }
        NSColor.white.setFill()
        for x in [b.minX, b.maxX] {
            for y in [b.minY, b.maxY] {
                NSBezierPath(roundedRect: CGRect(x: x - 4, y: y - 4, width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
            }
        }
    }
}

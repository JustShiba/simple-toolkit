import AppKit
import ImageIO

@MainActor
final class HistoryPreview {
    let panel = HistoryPanel(interactive: false)

    init() { panel.title = L("Просмотр записи") }

    nonisolated static func thumbnail(_ data: Data) async -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return image
    }

    nonisolated static func firstPage(_ data: Data) async -> CGImage? {
        guard !Task.isCancelled, let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider), !document.isEncrypted,
              let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else { return nil }
        let scale = 720 / max(box.width, box.height)
        guard scale.isFinite else { return nil }
        let width = max(1, Int(box.width * scale))
        let height = max(1, Int(box.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private let outline = CAShapeLayer()
    private var requestedSize = NSSize.zero

    func display(_ row: ClipRow, payload: ClipPayload, image: CGImage?, layout: HistoryLayout,
                 rowY: CGFloat, icon: NSImage, present: Bool) {
        guard let surface = panel.contentView else { return }
        surface.subviews.forEach { $0.removeFromSuperview() }
        let padding: CGFloat = 12
        let arrow = HistoryLayout.tip
        let margin = padding * 2 + arrow
        let chrome: CGFloat = 74
        let limit = layout.previewLimit
        let maxWidth = max(1, limit.width - margin)
        let maxHeight = max(1, limit.height - chrome)
        let nameFont = NSFont.systemFont(ofSize: 12, weight: .medium)
        let font = NSFont.systemFont(ofSize: 13)
        let date = DateFormatter()
        date.locale = Locale(identifier: Localization.current.rawValue)
        date.dateFormat = L("d MMMM yyyy 'в' HH:mm:ss")
        let stamp = date.string(from: row.copied)
        let metaFont = NSFont.systemFont(ofSize: 11)
        let meta = row.kind.title
        let sourceW = (row.source.name as NSString).size(withAttributes: [.font: nameFont]).width + 20
        let metaW = ceil((meta as NSString).size(withAttributes: [.font: metaFont]).width) + 6
        let dateW = ceil((stamp as NSString).size(withAttributes: [.font: metaFont]).width)
        let minWidth = min(maxWidth, max(dateW + 5, min(sourceW + metaW + 17, 246)))
        var bodyWidth: CGFloat
        var bodyHeight: CGFloat
        var textView: NSTextView?
        var textHeight: CGFloat = 0

        if let image {
            let ratio = min(1, maxWidth / CGFloat(image.width), maxHeight / CGFloat(image.height))
            bodyWidth = max(minWidth, ceil(CGFloat(image.width) * ratio))
            bodyHeight = ceil(CGFloat(image.height) * ratio)
        } else {
            let value = Self.previewText(row, payload)
            let measured = (String(value.prefix(512)) as NSString).boundingRect(
                with: NSSize(width: maxWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
            bodyWidth = min(maxWidth, max(minWidth, ceil(measured.width) + 3))
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: bodyWidth, height: 18))
            text.isEditable = false
            text.isSelectable = false
            text.drawsBackground = false
            text.font = font
            text.textColor = .labelColor
            text.isVerticallyResizable = true
            text.isHorizontallyResizable = false
            text.autoresizingMask = .width
            text.textContainerInset = .zero
            text.textContainer?.lineFragmentPadding = 0
            text.textContainer?.widthTracksTextView = true
            text.textContainer?.lineBreakMode = .byWordWrapping
            text.string = value
            if let manager = text.layoutManager, let container = text.textContainer {
                // Only lay out the visible portion up front for long copies.
                manager.allowsNonContiguousLayout = true
                manager.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: bodyWidth, height: maxHeight + 20), in: container)
                textHeight = max(17, ceil(manager.usedRect(for: container).height) + 1)
            }
            bodyHeight = min(maxHeight, max(17, textHeight))
            textView = text
        }
        requestedSize = NSSize(width: bodyWidth + margin, height: bodyHeight + chrome)
        let bubble = layout.attachment(size: requestedSize, at: rowY)
        position(layout: layout, rowY: rowY)
        let x = padding + (bubble.pointsLeft ? arrow : 0)
        let detail = NSRect(x: x, y: 63, width: bodyWidth, height: bodyHeight)
        if let image {
            let picture = NSImageView(frame: detail)
            picture.imageScaling = .scaleProportionallyDown
            picture.image = NSImage(cgImage: image, size: .zero)
            surface.addSubview(picture)
        } else if let text = textView {
            let scroll = NSScrollView(frame: detail)
            scroll.drawsBackground = false
            scroll.scrollerStyle = .overlay
            scroll.hasVerticalScroller = textHeight > bodyHeight
            scroll.autohidesScrollers = true
            scroll.documentView = text
            text.sizeToFit()
            text.scroll(.zero)
            surface.addSubview(scroll)
        }
        let rule = NSBox(frame: NSRect(x: x, y: 52, width: bodyWidth, height: 1))
        rule.boxType = .separator
        surface.addSubview(rule)
        let source = NSImageView(image: icon)
        source.imageScaling = .scaleProportionallyUpOrDown
        source.frame = NSRect(x: x, y: 29, width: 15, height: 15)
        surface.addSubview(source)
        let name = Controls.label(row.source.name, size: 12, weight: .medium)
        name.frame = NSRect(x: x + 20, y: 28, width: max(0, bodyWidth - metaW - 27), height: 17)
        surface.addSubview(name)
        let kind = Controls.label(meta, size: 11, color: .secondaryLabelColor)
        kind.alignment = .right
        kind.frame = NSRect(x: x + bodyWidth - metaW, y: 29, width: metaW, height: 15)
        surface.addSubview(kind)
        let time = Controls.label(stamp, size: 11, color: .secondaryLabelColor)
        time.frame = NSRect(x: x, y: 10, width: bodyWidth, height: 15)
        surface.addSubview(time)
        if present { panel.showPanel() }
    }

    func position(layout: HistoryLayout, rowY: CGFloat) {
        let placement = layout.attachment(size: requestedSize, at: rowY)
        panel.setFrame(placement.frame, display: false)
        guard let surface = panel.contentView as? NSVisualEffectView else { return }
        let size = placement.frame.size
        let path = Self.outlinePath(size: size, y: placement.tipY, pointsLeft: placement.pointsLeft)
        let mask = NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path)
            context.setFillColor(gray: 1, alpha: 1)
            context.fillPath()
            return true
        }
        surface.maskImage = mask
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if outline.superlayer == nil { surface.layer?.addSublayer(outline) }
        outline.frame = surface.bounds
        outline.path = path
        outline.fillColor = nil
        outline.strokeColor = NSColor.gray.withAlphaComponent(0.45).cgColor
        outline.lineWidth = 1
        CATransaction.commit()
        panel.invalidateShadow()
    }

    // One continuous outline keeps the arrow and sheet visually joined.
    private static func outlinePath(size: NSSize, y: CGFloat, pointsLeft: Bool) -> CGPath {
        let path = CGMutablePath()
        let w = size.width
        let h = size.height
        let left = HistoryLayout.tip
        let radius: CGFloat = 12
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: pointsLeft ? x : w - x, y: y)
        }
        path.move(to: point(left, y + 11))
        path.addCurve(to: point(left - 2, y + 7), control1: point(left, y + 9), control2: point(left - 1, y + 8))
        path.addLine(to: point(2, y + 1.8))
        path.addQuadCurve(to: point(2, y - 1.8), control: point(0, y))
        path.addLine(to: point(left - 2, y - 7))
        path.addCurve(to: point(left, y - 11), control1: point(left - 1, y - 8), control2: point(left, y - 9))
        path.addArc(tangent1End: point(left, 0), tangent2End: point(w, 0), radius: radius)
        path.addArc(tangent1End: point(w, 0), tangent2End: point(w, h), radius: radius)
        path.addArc(tangent1End: point(w, h), tangent2End: point(left, h), radius: radius)
        path.addArc(tangent1End: point(left, h), tangent2End: point(left, 0), radius: radius)
        path.closeSubpath()
        return path
    }

    private static func previewText(_ row: ClipRow, _ payload: ClipPayload) -> String {
        if row.kind == .files { return payload.files.map(\.path).joined(separator: "\n\n") }
        let plain = payload.plain
        if !plain.isEmpty { return plain }
        let flavors = payload.items.first ?? []
        if let rtf = flavors.first(where: { $0.type == NSPasteboard.PasteboardType.rtf.rawValue }),
           let text = NSAttributedString(rtf: rtf.data, documentAttributes: nil) { return text.string }
        if let rtfd = flavors.first(where: { $0.type == NSPasteboard.PasteboardType.rtfd.rawValue }),
           let text = NSAttributedString(rtfd: rtfd.data, documentAttributes: nil) { return text.string }
        // Never load a remote page or resolve external resources to preview a copy.
        if let html = flavors.first(where: { $0.type == NSPasteboard.PasteboardType.html.rawValue }),
           let text = String(data: html.data, encoding: .utf8) { return text }
        return L("Форматы записи\n\n") + payload.formatNames
    }
}

import AppKit

struct HistoryLayout {
    static let rowHeight: CGFloat = 24
    static let header: CGFloat = 35
    static let footer: CGFloat = 34
    let list: NSRect
    private let area: NSRect
    private let rightSide: Bool
    let previewLimit: NSSize
    static let tip: CGFloat = 10

    struct Attachment {
        let frame: NSRect
        let pointsLeft: Bool
        let tipY: CGFloat
    }

    /// Keep the list still while the preview follows the highlighted row.
    func attachment(size: NSSize, at rowY: CGFloat) -> Attachment {
        let w = min(ceil(size.width), previewLimit.width)
        let h = min(ceil(size.height), previewLimit.height)
        let x = rightSide ? list.maxX + 1 : list.minX - w - 1
        let y = min(max(floor(rowY - h / 2), area.minY), area.maxY - h)
        let inset = min(23, h / 2)
        return Attachment(frame: NSRect(x: x, y: y, width: w, height: h), pointsLeft: rightSide,
                          tipY: min(h - inset, max(inset, rowY - y)))
    }

    init(cursor: NSPoint, visible: NSRect, count: Int) {
        area = visible.insetBy(dx: 8, dy: 8)
        let gap: CGFloat = 1
        let width = min(348, floor((area.width - gap) * 0.55))
        let previewWidth = min(338, area.width - width - gap)
        let height = min(area.height, Self.header + Self.footer + CGFloat(max(3, min(count, 11))) * Self.rowHeight)
        let preferredX = min(max(cursor.x - 20, area.minX), area.maxX - width)
        let needs = previewWidth + gap
        let right = area.maxX - preferredX - width
        let left = preferredX - area.minX
        let onRight = right >= needs || right >= left
        let x = onRight ? min(preferredX, area.maxX - width - needs) : max(preferredX, area.minX + needs)
        let below = cursor.y - height - 5
        let above = cursor.y + 5
        let y = below >= area.minY ? below : min(above, area.maxY - height)
        list = NSRect(x: x, y: y, width: width, height: height)
        rightSide = onRight
        previewLimit = NSSize(width: previewWidth, height: min(area.height, 332))
    }
}

@MainActor
final class HistoryPanel: NSPanel {
    let interactive: Bool
    var handleKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { interactive }
    override var canBecomeMain: Bool { false }
    var body: NSView {
        if #available(macOS 26, *), let glass = contentView as? NSGlassEffectView,
           let content = glass.contentView { return content }
        return contentView!
    }

    init(interactive: Bool) {
        self.interactive = interactive
        // A key-capable nonactivating panel receives search input without
        // activating Simple Toolkit or disturbing the frontmost application.
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        if #available(macOS 26, *), interactive,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glass = NSGlassEffectView(frame: .zero)
            glass.style = .regular
            glass.cornerRadius = 14
            let content = NSView(frame: .zero)
            content.autoresizingMask = [.width, .height]
            glass.contentView = content
            contentView = glass
            return
        }
        let surface = NSVisualEffectView(frame: .zero)
        surface.blendingMode = .behindWindow
        surface.material = .menu
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = interactive ? 11 : 0
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = interactive ? 0.5 : 0
        surface.layer?.borderColor = NSColor.gray.withAlphaComponent(0.38).cgColor
        contentView = surface
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey?(event) == true { return }
        super.sendEvent(event)
    }

    func showPanel() {
        let fade = !interactive && !isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if fade { alphaValue = 0.1 }
        orderFrontRegardless()
        if interactive { makeKey() }
        if fade {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.10
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1
            }
        }
    }

    func separator(at y: CGFloat) {
        let line = NSBox(frame: NSRect(x: 12, y: y, width: frame.width - 24, height: 1))
        line.boxType = .separator
        body.addSubview(line)
    }
}

final class HistoryTable: NSTableView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    var hover: ((Int) -> Void)?
    var actionsForRow: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        return actionsForRow?(index)
    }

    private var tracker: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracker { removeTrackingArea(tracker) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracker = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index >= 0 { hover?(index) }
    }
}

final class HistoryRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}

final class HistoryCell: NSTableCellView {
    private let title = Controls.label("", size: 12)
    private let icon = NSImageView()
    private let key = Controls.label("", size: 11, weight: .medium, color: .secondaryLabelColor)

    override init(frame: NSRect) {
        super.init(frame: frame)
        textField = title
        imageView = icon
        title.lineBreakMode = .byTruncatingMiddle
        title.maximumNumberOfLines = 1
        key.alignment = .right
        icon.imageScaling = .scaleProportionallyUpOrDown
        [title, icon, key].forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            title.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
            key.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor
        }
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 6, y: floor(bounds.midY) - 7, width: 14, height: 14)
        key.frame = NSRect(x: bounds.width - 40, y: floor(bounds.midY) - 7, width: 32, height: 15)
        title.frame = NSRect(x: 26, y: floor(bounds.midY) - 8, width: max(0, bounds.width - (key.stringValue.isEmpty ? 34 : 67)), height: 16)
    }

    func configure(_ row: ClipRow, icon image: NSImage, index: Int) {
        title.stringValue = row.title
        icon.image = image
        key.stringValue = index < 9 ? "⌘\(index + 1)" : ""
        setAccessibilityLabel(row.title + ", " + row.source.name)
        needsLayout = true
    }
}

/// A full click target with only the symbol and title visible.
final class HistoryButton: NSButton {
    private var tracker: NSTrackingArea?
    private let handler: () -> Void
    var onHover: (() -> Void)?
    var destructive = false { didSet { needsDisplay = true } }
    private var hovered = false { didSet { needsDisplay = true } }
    var isClearAction = false
    override var isEnabled: Bool {
        didSet {
            if !isEnabled { hovered = false }
            window?.invalidateCursorRects(for: self)
        }
    }

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        handler = action
        super.init(frame: .zero)
        isBordered = false
        self.title = title
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        imagePosition = .imageLeading
        font = .systemFont(ofSize: 11.5, weight: .medium)
        target = self
        self.action = #selector(performAction)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func performAction() { handler() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracker { removeTrackingArea(tracker) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracker = area
    }

    override func cursorUpdate(with event: NSEvent) {
        (isEnabled ? NSCursor.pointingHand : .arrow).set()
    }
    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    func setHovered(_ inside: Bool) {
        hovered = inside && isEnabled
        if hovered { onHover?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = isEnabled && (hovered || isHighlighted)
        let tint: NSColor = isClearAction ? .systemRed : .controlAccentColor
        let color: NSColor = !isEnabled ? .disabledControlTextColor :
            (active || destructive ? tint : .labelColor.withAlphaComponent(0.82))
        let foreground = isHighlighted ? color.withAlphaComponent(0.6) : color
        var style: [NSAttributedString.Key: Any] = [.font: font!, .foregroundColor: foreground]
        if active { style[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        let label = title as NSString
        let size = label.size(withAttributes: style)
        let start = isClearAction ? floor(bounds.width - size.width - 24) : 6
        if let symbol = image?.withSymbolConfiguration(.init(paletteColors: [foreground])) {
            let scale = 13 / max(symbol.size.width, symbol.size.height)
            let w = symbol.size.width * scale
            let h = symbol.size.height * scale
            symbol.draw(in: NSRect(x: start + (13 - w) / 2, y: bounds.midY - h / 2, width: w, height: h),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        label.draw(at: NSPoint(x: start + 18, y: floor((bounds.height - size.height) / 2)), withAttributes: style)
    }
}

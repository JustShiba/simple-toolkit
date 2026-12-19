import AppKit

/// One small, keyboard-accessible control per setting. The popover and its
/// wrapping text fields exist only while the user is reading an explanation.
final class SettingInfo: NSButton, NSPopoverDelegate {
    let key: String
    private var heading: String
    private var bubble: NSPopover?

    init(_ title: String, _ key: String) {
        self.key = key
        heading = title
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        contentTintColor = .secondaryLabelColor
        target = self
        action = #selector(showHelp)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 19),
            heightAnchor.constraint(equalToConstant: 19)
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
        updateTitle(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateTitle(_ name: String) {
        heading = name
        let label = L("Подробнее о настройке «%@»", name)
        setAccessibilityLabel(label)
        toolTip = label
    }

    var explanation: String {
        let bundle = Localization.bundles[Localization.current]
        let fallback = Localization.bundles[.en]?.localizedString(forKey: key, value: nil, table: "SettingHelp")
        return bundle?.localizedString(forKey: key, value: fallback, table: "SettingHelp") ?? fallback ?? key
    }

    override func mouseEntered(with event: NSEvent) { contentTintColor = .controlAccentColor }
    override func mouseExited(with event: NSEvent) { contentTintColor = .secondaryLabelColor }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { bubble?.close() }
        super.viewWillMove(toWindow: newWindow)
    }

    func makeContent() -> NSViewController {
        let title = Controls.label(heading, weight: .semibold, wrap: true)
        let text = Controls.label(explanation, size: 12, wrap: true)
        let width: CGFloat = 254
        for field in [title, text] { field.preferredMaxLayoutWidth = width }
        let content = Controls.column([title, text], spacing: 6)
        content.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: width),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 15),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -15),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 13),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -13)
        ])
        let controller = NSViewController()
        controller.view = root
        controller.preferredContentSize = root.fittingSize
        root.setFrameSize(controller.preferredContentSize)
        return controller
    }

    @objc private func showHelp() {
        if let bubble, bubble.isShown { bubble.performClose(nil); return }
        guard window != nil else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.delegate = self
        popover.contentViewController = makeContent()
        bubble = popover
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }

    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === bubble { bubble = nil }
    }
}

extension Controls {
    static func explained(_ field: NSTextField, _ key: String?) -> NSView {
        guard let key else { return field }
        field.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let info = SettingInfo(field.stringValue, key)
        return line([field, info, spacer()], spacing: 4)
    }
}

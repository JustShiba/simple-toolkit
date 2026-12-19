import AppKit

@MainActor
final class ActionButton: NSButton {
    private let performAction: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        performAction = action
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        target = self
        self.action = #selector(run)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func run() { performAction() }
}

@MainActor
final class Toggle: NSSwitch {
    private let onToggle: (Bool) -> Void

    init(_ label: String, on: Bool, action: @escaping (Bool) -> Void) {
        onToggle = action
        super.init(frame: .zero)
        state = on ? .on : .off
        setAccessibilityLabel(label)
        target = self
        self.action = #selector(run)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func run() { onToggle(state == .on) }
}

@MainActor
final class LayoutMenu: NSPopUpButton {
    private let select: (String) -> Void

    convenience init(_ label: String, choices: [KeyboardLayouts.Choice], current: String, action: @escaping (String) -> Void) {
        self.init(label, choices: choices.map { ($0.id, $0.title) }, current: current, width: 143, action: action)
    }

    init(_ label: String, choices: [(id: String, title: String)], current: String, width: CGFloat = 160, action: @escaping (String) -> Void) {
        self.select = action
        super.init(frame: .zero, pullsDown: false)
        for choice in choices {
            addItem(withTitle: choice.title)
            lastItem?.representedObject = choice.id
            if choice.id == current { selectItem(at: numberOfItems - 1) }
        }
        setAccessibilityLabel(label)
        target = self
        self.action = #selector(run)
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func run() {
        if let id = selectedItem?.representedObject as? String { select(id) }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
enum Controls {
    static func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor, wrap: Bool = false) -> NSTextField {
        let field = wrap ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.setContentHuggingPriority(.init(240), for: .horizontal)
        if !wrap { field.lineBreakMode = .byTruncatingTail }
        return field
    }

    static func hint(_ text: String) -> NSTextField {
        label(text, size: 12, color: .secondaryLabelColor, wrap: true)
    }

    static func icon(_ name: String, size: CGFloat = 18, color: NSColor = .controlAccentColor) -> NSImageView {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        let view = NSImageView(image: image ?? NSImage())
        view.contentTintColor = color
        view.widthAnchor.constraint(equalToConstant: size * 1.4).isActive = true
        view.setAccessibilityElement(false)
        return view
    }

    static func badge(_ name: String) -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.titlePosition = .noTitle
        box.cornerRadius = 9
        box.fillColor = .controlAccentColor
        box.contentViewMargins = .zero
        let image = icon(name, size: 19, color: .white)
        image.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(image)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 38),
            box.heightAnchor.constraint(equalToConstant: 38),
            image.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            image.centerYAnchor.constraint(equalTo: box.centerYAnchor)
        ])
        return box
    }

    static func column(_ children: [NSView], spacing: CGFloat = 0, inset: CGFloat = 0) -> NSView {
        let view = FlippedView()
        var top = view.topAnchor
        for (index, child) in children.enumerated() {
            view.addSubview(child)
            child.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
                child.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
                child.topAnchor.constraint(equalTo: top, constant: index == 0 ? 0 : spacing)
            ])
            top = child.bottomAnchor
        }
        top.constraint(equalTo: view.bottomAnchor).isActive = true
        return view
    }

    static func line(_ children: [NSView], spacing: CGFloat = 10) -> NSStackView {
        let stack = NSStackView(views: children)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.distribution = .fill
        stack.detachesHiddenViews = false
        return stack
    }

    static func spacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        return spacer
    }

    static func section(_ title: String, _ body: NSView, help: String? = nil, accessory: NSView? = nil, note: String? = nil) -> NSView {
        let name = explained(label(title, weight: .semibold), help)
        let header = accessory.map { line([name, $0]) } ?? name
        var views = [column([header], inset: 3), body]
        if let note { views.append(column([hint(note)], inset: 3)) }
        return column(views, spacing: 8)
    }

    static func group(_ rows: [NSView]) -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.contentViewMargins = .zero
        box.cornerRadius = 12
        box.borderWidth = 0.6
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
        var pieces: [NSView] = []
        for row in rows {
            if !pieces.isEmpty {
                let separator = NSBox()
                separator.boxType = .separator
                pieces.append(column([separator], inset: 14))
            }
            pieces.append(row)
        }
        let content = column(pieces)
        content.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: box.topAnchor, constant: 1),
            content.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1),
            content.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 1),
            content.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -1)
        ])
        return box
    }

    static func row(_ title: String, help: String? = nil, detail: String? = nil, detailField: NSTextField? = nil, icon: NSView? = nil,
                    controls: [NSView] = [], height: CGFloat = 46, emphasized: Bool = false,
                    open: (() -> Void)? = nil) -> NSView {
        let name = explained(label(title, size: emphasized ? 14 : 13, weight: emphasized ? .semibold : .regular), help)
        let subtitle = detailField ?? detail.map { hint($0) }
        let body = subtitle.map { column([name, $0], spacing: 3) } ?? name
        let contents = ([icon].compactMap { $0 }) + [body] + controls
        let stack = line(contents, spacing: 13)
        let padding: CGFloat = open == nil ? 10 : 7
        stack.edgeInsets = NSEdgeInsets(top: padding, left: 14, bottom: padding, right: 14)
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
        guard let open else { return stack }
        let button = ActionButton("", action: open)
        button.isBordered = false
        button.toolTip = L("Настроить сервис")
        button.setAccessibilityLabel(L("Настроить «%@»", String(describing: title)))
        // The entire row opens settings. The switch is a separate hit target.
        let overlay = ServiceRow(content: stack, button: button)
        return overlay
    }
}

private final class ServiceRow: NSView {
    let button: NSButton

    init(content: NSView, button: NSButton) {
        self.button = button
        super.init(frame: .zero)
        for view in [button, content] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var ancestor: NSView? = hit
        while let view = ancestor, view !== self {
            if view is NSSwitch || view is SettingInfo { return hit }
            ancestor = view.superview
        }
        return button
    }
}

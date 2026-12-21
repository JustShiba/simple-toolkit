import AppKit

@MainActor
final class ToolkitWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let toolkit: Toolkit
    private let split = NSSplitViewController()
    private let sidebar = Sidebar()
    private let detail = NSViewController()
    private let scroll = NSScrollView()
    private var selectedService: (any ToolkitService)?
    private let backID = NSToolbarItem.Identifier("Back")
    private let toolbar = NSToolbar(identifier: "Toolkit")
    let sample = NSTextField(string: "")
    private var initialSample = ""
    var onClose: (() -> Void)?

    init(toolkit: Toolkit) {
        self.toolkit = toolkit
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 782, height: 508),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = toolkit.runsInBackground
        window.delegate = self
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 720, height: 410)
        window.isRestorable = false

        split.splitView.isVertical = true
        let leading = NSSplitViewItem(sidebarWithViewController: sidebar)
        leading.minimumThickness = 194
        leading.maximumThickness = 260
        leading.preferredThicknessFraction = 0.27
        leading.canCollapse = true
        leading.canCollapseFromWindowResize = false
        leading.titlebarSeparatorStyle = .none

        detail.view = NSView()
        let content = NSSplitViewItem(viewController: detail)
        content.minimumThickness = 510
        content.titlebarSeparatorStyle = .none
        split.addSplitViewItem(leading)
        split.addSplitViewItem(content)
        window.contentViewController = split

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        if #unavailable(macOS 15) { toolbar.showsBaselineSeparator = false }
        window.toolbar = toolbar
        scroll.hasVerticalScroller = true
        scroll.wantsLayer = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        detail.view.addSubview(scroll)
        let guide = detail.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: guide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: detail.view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        ])

        sample.bezelStyle = .roundedBezel
        sample.font = .systemFont(ofSize: 15)
        sample.controlSize = .large
        sample.placeholderString = L("Введите текст и выделите его")
        sample.setAccessibilityLabel(L("Проверка сочетаний"))
        sample.heightAnchor.constraint(equalToConstant: 34).isActive = true
        sample.allowsEditingTextAttributes = false
        toolkit.updates.onChange = { [weak self] in
            guard let self, self.selectedService == nil, self.sidebar.page == .general else { return }
            self.render()
        }
        sidebar.openService = { [weak self] in self?.showService($0) }
        sidebar.navigate = { [weak self] page in
            guard let self, self.selectedService != nil || self.window?.title != page.title else { return }
            self.showPage(page)
        }
        showPage(.services)
        window.setContentSize(NSSize(width: 790, height: 516))
        window.center()
        if Bundle.main.bundleIdentifier != nil { window.setFrameAutosaveName("SimpleToolkit.Main") }
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    func suggestSample(_ text: String) {
        if sample.stringValue == initialSample { sample.stringValue = text }
        initialSample = text
    }

    func showPage(_ page: Sidebar.Page) {
        selectedService = nil
        sidebar.select(page)
        render()
    }

    func showService(_ service: any ToolkitService) {
        selectedService = service
        (service as? ClipboardService)?.refreshStorageStatus()
        render()
    }

    // Only the activation row and missing-permission actions remain interactive.
    func alwaysAvailable<T: NSView>(_ view: T) -> T {
        view.identifier = .init("ServiceActivation")
        return view
    }

    private func disableOptions(_ page: NSView) {
        func disable(_ view: NSView) {
            if let control = view as? NSControl { control.isEnabled = false }
            for child in view.subviews { disable(child) }
        }
        func dim(_ view: NSView) -> Bool {
            if view is SettingInfo || view.identifier?.rawValue == "ServiceActivation" { return true }
            var children = [NSView]()
            for child in view.subviews where !dim(child) { children.append(child) }
            guard children.count < view.subviews.count else { return false }
            for child in children {
                child.alphaValue = 0.66
                disable(child)
            }
            return true
        }
        _ = dim(page)
    }

    func render() {
        guard let window else { return }
        window.hidesOnDeactivate = toolkit.runsInBackground
        sample.placeholderString = L("Введите текст и выделите его")
        sample.setAccessibilityLabel(L("Проверка сочетаний"))
        sidebar.update(active: toolkit.services.filter { toolkit.isActive($0) }, selection: selectedService)
        let offset = scroll.contentView.bounds.origin
        let page: NSView
        let oldTitle = window.title
        if let service = selectedService {
            window.title = service.title
            if !toolbar.items.contains(where: { $0.itemIdentifier == backID }) {
                let separator = toolbar.items.firstIndex { $0.itemIdentifier == .sidebarTrackingSeparator }
                toolbar.insertItem(withItemIdentifier: backID, at: separator.map { $0 + 1 } ?? 0)
            }
            sample.isEnabled = true
            page = service.makeSettings(in: self)
            if !toolkit.isActive(service) { disableOptions(page) }
        } else {
            if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == backID }) {
                toolbar.removeItem(at: index)
            }
            window.title = sidebar.page.title
            page = sidebar.page == .services ? servicesPage() : generalPage()
        }
        let document = FlippedView()
        if oldTitle != window.title, window.isVisible, !window.isMiniaturized,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            scroll.layer?.add(fade, forKey: "page")
        }
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(page)
        page.translatesAutoresizingMaskIntoConstraints = false
        let clip = scroll.contentView
        let fill = page.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -48)
        fill.priority = .init(950)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            page.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            page.widthAnchor.constraint(lessThanOrEqualToConstant: 680),
            fill,
            page.topAnchor.constraint(equalTo: document.topAnchor, constant: 12),
            page.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24)
        ])
        document.layoutSubtreeIfNeeded()
        if oldTitle == window.title { document.scroll(offset) }
        else { document.scroll(.zero) }
    }

    @objc func back() {
        if selectedService != nil { showPage(.services) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [backID]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == backID else { return nil }
        let back = NSToolbarItem(itemIdentifier: id)
        back.label = L("Назад")
        back.toolTip = L("Назад к сервисам")
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: L("Назад"))
        back.isNavigational = true
        back.target = self
        back.action = #selector(self.back)
        return back
    }
}

final class Sidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Page: Int, CaseIterable {
        case services, general
        var title: String { self == .services ? L("Сервисы") : L("Настройки") }
        var symbol: String { self == .services ? "square.grid.2x2" : "gearshape" }
    }

    var navigate: ((Page) -> Void)?
    var openService: ((any ToolkitService) -> Void)?
    private let table = NSTableView()
    private var active = [any ToolkitService]()
    private var language = Localization.current
    private var syncing = false
    private var groupRow: Int { Page.allCases.count }
    private var firstServiceRow: Int { groupRow + 1 }
    private(set) var page = Page.services

    override func loadView() {
        view = NSView()
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.addTableColumn(NSTableColumn(identifier: .init("page")))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 32
        table.backgroundColor = .clear
        table.allowsEmptySelection = false
        table.focusRingType = .none
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clicked)
        scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.widthAnchor.constraint(equalToConstant: 30).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let name = Controls.label("Simple Toolkit", size: 12, weight: .medium, color: .secondaryLabelColor)
        let brand = Controls.line([logo, name], spacing: 6)
        brand.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(brand)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 9),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3),
            scroll.bottomAnchor.constraint(equalTo: brand.topAnchor, constant: -8),
            brand.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            brand.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -8),
            brand.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -15)
        ])
    }

    func select(_ page: Page) {
        self.page = page
    }

    func update(active services: [any ToolkitService], selection: (any ToolkitService)?) {
        syncing = true
        defer { syncing = false }
        if language != Localization.current || active.map(\.id) != services.map(\.id) {
            language = Localization.current
            active = services
            table.reloadData()
        }
        // A disabled service can still be open in the detail view. In that
        // case keep the main Services row selected, without leaving the page.
        let row: Int
        if let selection {
            page = .services
            row = active.firstIndex { $0.id == selection.id }.map { firstServiceRow + $0 } ?? page.rawValue
        } else {
            row = page.rawValue
        }
        if table.selectedRow != row {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    @objc private func clicked() {
        if table.clickedRow == Page.services.rawValue, page == .services { navigate?(.services) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing else { return }
        let row = table.selectedRow
        if let next = Page(rawValue: row) {
            page = next
            navigate?(next)
        } else if active.indices.contains(row - firstServiceRow) {
            openService?(active[row - firstServiceRow])
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        active.isEmpty ? groupRow : firstServiceRow + active.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { row == groupRow }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { row != groupRow }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        if row == groupRow {
            let header = Controls.label(L("Активны"), size: 11, weight: .semibold, color: .secondaryLabelColor)
            header.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(header)
            cell.textField = header
            NSLayoutConstraint.activate([
                header.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 7),
                header.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4)
            ])
            return cell
        }
        let title: String, symbol: String
        if let page = Page(rawValue: row) {
            title = page.title
            symbol = page.symbol
        } else {
            guard active.indices.contains(row - firstServiceRow) else { return nil }
            let service = active[row - firstServiceRow]
            title = service.title
            symbol = service.symbol
            cell.toolTip = title
        }
        let name = Controls.label(title, size: 13, weight: .medium)
        let icon = Controls.icon(symbol, size: 15)
        let line = Controls.line([icon, name], spacing: 8)
        line.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(line)
        cell.textField = name
        cell.imageView = icon
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            line.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            line.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}

import AppKit

@MainActor
final class HistoryPicker: NSObject, NSWindowDelegate, NSMenuDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let panel = HistoryPanel(interactive: true)
    private var bubble: HistoryPreview?
    var preview: HistoryPreview {
        if let bubble { return bubble }
        let view = HistoryPreview()
        bubble = view
        return view
    }
    private unowned let service: ClipboardService
    private var destination: NSRunningApplication?
    private let deliver: ((ClipPayload) -> Bool)?
    private let search = NSSearchField()
    private let scroll = NSScrollView()
    private let table = HistoryTable()
    private let empty = Controls.label("", size: 13, color: .secondaryLabelColor)
    private var rows: [ClipRow] = []
    private var placement: HistoryLayout?
    private var initialPosition: (cursor: NSPoint, area: NSRect)?
    private var icons = [String: NSImage]()
    private var previewTask: Task<Void, Never>?
    private var queryTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?
    private var displayedID: Int64?
    private var outsideMonitor: Any?
    private var localMonitor: Any?
    private(set) var isOpen = false
    private weak var previousWindow: NSWindow?
    private var confirming = false
    private var menuTracking = false
    private var filtering = false
    private enum PendingChoice { case highlighted, row(Int) }
    private var pendingChoice: PendingChoice?
    private var pendingHighlight = 0
    private lazy var preferences = HistoryButton(L("Настройки…"), symbol: "gearshape") { [weak self] in self?.settings() }
    private lazy var clear = HistoryButton(L("Очистить…"), symbol: "trash") { [weak self] in self?.clearHistory() }

    init(service: ClipboardService, deliver: ((ClipPayload) -> Bool)? = nil) {
        self.service = service
        self.deliver = deliver
        super.init()
        panel.title = L("История буфера")
        panel.delegate = self
        panel.handleKey = { [weak self] event in self?.key(event) ?? false }
    }

    func show(at point: NSPoint, destination: NSRunningApplication?) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main,
              destination?.isActive != false, !isOpen else { return }
        self.destination = destination
        isOpen = true
        initialPosition = (point, screen.visibleFrame)
        let bounds = HistoryLayout(cursor: point, visible: screen.visibleFrame, count: 11)
        placement = bounds
        panel.setFrame(bounds.list, display: false)
        if search.superview == nil { buildControls(bounds) }
        empty.stringValue = L("Загрузка…")
        empty.isHidden = false
        clear.isEnabled = false
        if destination?.processIdentifier == getpid() { previousWindow = NSApp.keyWindow }
        // The snapshot runner has no destination and stays offscreen.
        if destination != nil { panel.showPanel() }
        panel.makeFirstResponder(search)
        guard isOpen else { return }
        if destination != nil { monitorOutsideClicks() }
        reload()
    }

    private func buildControls(_ bounds: HistoryLayout) {
        panel.contentView?.layoutSubtreeIfNeeded()
        let w = bounds.list.width
        let h = bounds.list.height
        let surface = panel.body
        search.controlSize = .small
        search.frame = NSRect(x: 8, y: h - 29, width: w - 16, height: 23)
        search.autoresizingMask = .minYMargin
        search.placeholderString = L("Поиск по истории")
        search.setAccessibilityLabel(L("Поиск по истории"))
        search.sendsSearchStringImmediately = true
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 12)
        search.delegate = self
        surface.addSubview(search)
        scroll.frame = NSRect(x: 6, y: HistoryLayout.footer, width: w - 12,
                              height: h - HistoryLayout.header - HistoryLayout.footer)
        scroll.autoresizingMask = .height
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("copy"))
        column.width = scroll.contentSize.width
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .plain
        table.headerView = nil
        table.intercellSpacing = .zero
        table.rowHeight = HistoryLayout.rowHeight
        table.focusRingType = .none
        table.backgroundColor = .clear
        table.allowsEmptySelection = false
        table.allowsColumnReordering = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.hover = { [weak self] index in self?.highlight(index) }
        table.actionsForRow = { [weak self] index in self?.contextMenu(for: index) }
        scroll.documentView = table
        surface.addSubview(scroll)
        empty.frame = NSRect(x: 14, y: scroll.frame.midY - 9, width: w - 28, height: 18)
        empty.autoresizingMask = [.minYMargin, .maxYMargin]
        empty.alignment = .center
        empty.stringValue = L("Загрузка…")
        surface.addSubview(empty)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(repositionPreview),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        panel.separator(at: HistoryLayout.footer - 3)
        preferences.frame = NSRect(x: 6, y: 3, width: 106, height: 26)
        clear.frame = NSRect(x: w - 112, y: 3, width: 106, height: 26)
        clear.isClearAction = true
        for button in [preferences, clear] {
            button.onHover = { [weak self] in self?.hidePreview() }
            surface.addSubview(button)
        }
        panel.initialFirstResponder = search
    }

    private func monitorOutsideClicks() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            if self?.menuTracking == false { self?.dismiss() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if let self, !self.menuTracking, event.window !== self.panel, event.window !== self.bubble?.panel { self.dismiss() }
            return event
        }
    }

    func dismiss(returnFocus: Bool = false) {
        guard isOpen else { return }
        isOpen = false
        queryTask?.cancel()
        selectionTask?.cancel()
        queryTask = nil
        selectionTask = nil
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        outsideMonitor = nil
        localMonitor = nil
        hidePreview()
        bubble = nil
        panel.orderOut(nil)
        if returnFocus, destination?.processIdentifier == getpid(), NSApp.isActive,
           previousWindow?.isVisible == true {
            previousWindow?.makeKey()
        }
        destination = nil
        previousWindow = nil
        menuTracking = false
        if confirming { setConfirming(false) }
        panel.makeFirstResponder(nil)
        search.stringValue = ""
        rows.removeAll()
        table.reloadData()
        icons.removeAll()
    }

    func windowDidResignKey(_ notification: Notification) {
        if !menuTracking { dismiss() }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard isOpen else { return }
        if confirming { setConfirming(false) }
        reload()
    }

    private func reload(index: Int = 0) {
        queryTask?.cancel()
        selectionTask?.cancel()
        selectionTask = nil
        hidePreview()
        filtering = true
        pendingChoice = nil
        pendingHighlight = index
        let term = search.stringValue
        queryTask = Task { [weak self, service] in
            await service.flush()
            guard !Task.isCancelled else { return }
            let matches = try? await service.store.rows(matching: term)
            guard !Task.isCancelled else { return }
            self?.update(matches)
        }
    }

    private func update(_ matches: [ClipRow]?) {
        filtering = false
        rows = matches ?? []
        if let position = initialPosition {
            // Fit once. Filtering must not move the search field under the pointer.
            initialPosition = nil
            let fitted = HistoryLayout(cursor: position.cursor, visible: position.area, count: rows.count)
            placement = fitted
            panel.setFrame(fitted.list, display: true)
            clear.isEnabled = service.hasEntries || !rows.isEmpty
        }
        table.reloadData()
        empty.isHidden = !rows.isEmpty
        empty.stringValue = matches == nil ? L("Не удалось открыть историю") :
            (search.stringValue.isEmpty ? L("Скопируйте текст, файл или изображение") : L("Ничего не найдено"))
        if !rows.isEmpty {
            let selected = min(rows.count - 1, max(0, pendingHighlight))
            table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            table.scrollRowToVisible(selected)
        }
        if search.stringValue.isEmpty { clear.isEnabled = !rows.isEmpty }
        if let pendingChoice {
            self.pendingChoice = nil
            switch pendingChoice {
            case .highlighted: choose(table.selectedRow)
            case .row(let index): choose(index)
            }
        }
    }

    private func icon(_ row: ClipRow) -> NSImage {
        let key = row.source.bundle.isEmpty ? row.kind.symbol : row.source.bundle
        if let cached = icons[key] { return cached }
        let icon = ClipboardService.sourceIcon(row.source.bundle, fallback: row.kind.symbol)
        icons[key] = icon
        return icon
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        HistoryRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("clip")
        let view = tableView.makeView(withIdentifier: id, owner: self) as? HistoryCell ?? HistoryCell()
        view.identifier = id
        view.configure(rows[index], icon: icon(rows[index]), index: index)
        return view
    }

    func highlight(_ index: Int, scrollTo: Bool = false) {
        guard rows.indices.contains(index), !confirming, !filtering, !menuTracking, selectionTask == nil else { return }
        if table.selectedRow != index {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        if scrollTo { table.scrollRowToVisible(index) }
        let row = rows[index]
        guard displayedID != row.id, let placement else { return }
        hidePreview()
        displayedID = row.id
        previewTask = Task { [weak self, service] in
            do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
            guard let payload = try? await service.store.payload(row.id), !Task.isCancelled else { return }
            var image: CGImage?
            if row.kind == .image, let bytes = payload.image {
                image = await HistoryPreview.thumbnail(bytes)
            } else if row.kind == .document, let pdf = payload.items.first?.first(where: { $0.type == "com.adobe.pdf" }) {
                image = await HistoryPreview.firstPage(pdf.data)
            }
            guard let self, !Task.isCancelled, let y = self.anchorY(at: index) else { return }
            self.preview.display(row, payload: payload, image: image, layout: placement, rowY: y, icon: self.icon(row), present: self.destination != nil)
        }
    }

    private func anchorY(at index: Int) -> CGFloat? {
        guard rows.indices.contains(index) else { return nil }
        let rect = table.rect(ofRow: index).intersection(scroll.documentVisibleRect)
        guard !rect.isEmpty else { return nil }
        let center = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        return panel.convertPoint(toScreen: center).y
    }

    @objc private func repositionPreview() {
        guard let id = displayedID, let placement else { return }
        let index = table.selectedRow
        guard rows.indices.contains(index), rows[index].id == id,
              let y = anchorY(at: index) else { hidePreview(); return }
        if let bubble, bubble.panel.isVisible { bubble.position(layout: placement, rowY: y) }
    }

    private func hidePreview() {
        previewTask?.cancel()
        previewTask = nil
        displayedID = nil
        bubble?.panel.orderOut(nil)
    }

    // With just a caret, convert the whole query. Never edit behind the picker.
    func convertQuery(using command: TextCommand, layout: LayoutPair) {
        guard isOpen, !menuTracking, !confirming else { return }
        if let editor = search.currentEditor() as? NSTextView {
            guard !editor.hasMarkedText() else { return }
            SelectionEditor.replaceLocal(in: editor, using: command, layout: layout, entireFieldIfEmpty: true)
            // AppKit sends textDidChange synchronously through the field editor.
        } else {
            let input = search.stringValue
            let result = command.apply(to: input, layout: layout)
            guard !input.isEmpty, result != input else { return }
            search.stringValue = result
            if destination != nil { panel.makeFirstResponder(search) }
            reload()
        }
    }

    private enum RowAction: Int { case insert, plain, copy, delete, edit, enableAndEdit }

    private func contextMenu(for index: Int) -> NSMenu? {
        guard isOpen, !filtering, !confirming, rows.indices.contains(index) else { return nil }
        hidePreview()
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let row = rows[index]
        let menu = NSMenu()
        menu.delegate = self
        func add(_ action: RowAction, _ title: String, _ symbol: String) {
            let item = menu.addItem(withTitle: title, action: #selector(contextAction(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.tag = action.rawValue
            item.target = self
            // Bind the action to the original record even if search results change.
            item.representedObject = row.id
        }
        add(.insert, L("Вставить"), "doc.on.clipboard")
        if row.kind == .text || row.kind == .link {
            add(.plain, L("Вставить без форматирования"), "textformat")
        }
        add(.copy, L("Скопировать"), "doc.on.doc")
        if row.canEditImage, service.editImage != nil {
            if service.imagesEnabled?() == true {
                add(.edit, L("Открыть в редакторе"), "crop")
            } else {
                add(.enableAndEdit, L("Включить и открыть редактор"), "crop")
            }
        }
        menu.addItem(.separator())
        add(.delete, L("Удалить из истории"), "trash")
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) { menuTracking = true }
    func menuDidClose(_ menu: NSMenu) { menuTracking = false }

    @objc private func contextAction(_ sender: NSMenuItem) {
        guard isOpen, !filtering, let id = sender.representedObject as? Int64,
              let index = rows.firstIndex(where: { $0.id == id }), let action = RowAction(rawValue: sender.tag)
        else { return }
        if action == .delete {
            service.delete(id)
            reload(index: index)
            if destination != nil { panel.makeFirstResponder(search) }
            return
        }
        choose(index, action: action)
    }

    @objc private func clicked() { if !filtering { choose(table.clickedRow) } }

    private func choose(_ index: Int, action: RowAction = .insert) {
        if filtering { pendingChoice = .row(index); return }
        guard !confirming, rows.indices.contains(index), selectionTask == nil else { return }
        let row = rows[index]
        let input = ModifierGesture.pasteInputCounter
        let target = destination
        hidePreview()
        selectionTask = Task { [weak self, service] in
            let payload = try? await service.store.payload(row.id)
            guard let self, self.isOpen, !Task.isCancelled else { return }
            self.selectionTask = nil
            guard let data = action == .plain ? payload?.unformatted : payload else {
                self.reload()
                NSSound.beep()
                return
            }
            if action == .edit || action == .enableAndEdit {
                self.dismiss()
                service.editImage?(data, action == .enableAndEdit)
                return
            }
            // Return the keyboard to the original app before changing the board.
            // A nonactivating panel never requires waiting for app activation.
            self.dismiss(returnFocus: true)
            let source = row.kind == .text || row.kind == .link ? row.source : nil
            if action == .copy {
                if !service.copy(data, from: source) { NSSound.beep() }
                return
            }
            guard let target else {
                _ = self.deliver?(data)
                return
            }
            guard !target.isTerminated, target.isActive,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
                  input == ModifierGesture.pasteInputCounter else { return }
            if let source {
                guard service.copy(data, from: source) else { NSSound.beep(); return }
                guard input == ModifierGesture.pasteInputCounter else { return }
                if !service.pasteCopiedHistory(to: target.processIdentifier) { NSSound.beep() }
            } else if !service.paste(data, to: target.processIdentifier) {
                NSSound.beep()
            }
        }
    }

    private func settings() {
        if confirming { setConfirming(false); return }
        dismiss()
        service.openPreferences?()
    }

    private func setConfirming(_ value: Bool) {
        confirming = value
        hidePreview()
        clear.title = value ? L("Удалить всё") : L("Очистить…")
        clear.destructive = value
        preferences.title = value ? L("Отмена") : L("Настройки…")
        preferences.image = NSImage(systemSymbolName: value ? "xmark" : "gearshape", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    }

    private func clearHistory() {
        guard confirming else { setConfirming(true); return }
        service.clear()
        setConfirming(false)
        search.stringValue = ""
        reload()
    }

    private func key(_ event: NSEvent) -> Bool {
        let mods = Modifiers(event.modifierFlags)
        let code = event.keyCode
        if code == 53 {
            if confirming { setConfirming(false) } else { dismiss(returnFocus: true) }
            return true
        }
        guard !confirming else { return code == 36 || code == 76 }
        if mods == .command {
            let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            if let number = digits.firstIndex(of: code) { choose(number); return true }
            if code == 43 { settings(); return true }
        }
        guard mods.isEmpty, (search.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return false }
        let index = filtering ? pendingHighlight : table.selectedRow
        func navigate(_ offset: Int) {
            let next = max(0, index + offset)
            if filtering { pendingHighlight = next }
            else { highlight(min(rows.count - 1, next), scrollTo: true) }
        }
        switch code {
        case 36, 76:
            if filtering { pendingChoice = .highlighted } else { choose(index) }
        case 125: navigate(1)
        case 126: navigate(-1)
        case 121: navigate(10)
        case 116: navigate(-10)
        default: return false
        }
        return true
    }
}

import AppKit

@MainActor
final class HistoryPicker: NSObject, NSWindowDelegate, NSMenuDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let panel = HistoryPanel(interactive: true)
    let preview = HistoryPreview()
    private let service: ClipboardService
    private let destination: NSRunningApplication?
    private let deliver: (ClipPayload) -> Bool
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
    private var closed = false
    private weak var previousWindow: NSWindow?
    private var confirming = false
    private var menuTracking = false
    private var filtering = false
    private var pendingChoice: Int?
    private lazy var preferences = HistoryButton(L("Настройки…"), symbol: "gearshape") { [weak self] in self?.settings() }
    private lazy var clear = HistoryButton(L("Очистить…"), symbol: "trash") { [weak self] in self?.clearHistory() }
    var didClose: (() -> Void)?

    init(service: ClipboardService, destination: NSRunningApplication? = nil, deliver: @escaping (ClipPayload) -> Bool) {
        self.service = service
        self.destination = destination
        self.deliver = deliver
        super.init()
        panel.title = L("История буфера")
        panel.delegate = self
        panel.handleKey = { [weak self] event in self?.key(event) ?? false }
    }

    func show(at point: NSPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main,
              destination?.isActive != false else {
            dismiss()
            return
        }
        // Establish the keyboard target in the shortcut callback itself.
        // A slow store read must never leave the old text field accepting input.
        initialPosition = (point, screen.visibleFrame)
        present(HistoryLayout(cursor: point, visible: screen.visibleFrame, count: 11))
        if !closed { reload() }
    }

    private func present(_ bounds: HistoryLayout) {
        placement = bounds
        panel.setFrame(bounds.list, display: false)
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
        clear.isEnabled = false
        panel.initialFirstResponder = search
        panel.makeFirstResponder(search)
        // The snapshot runner has no destination. Keep it entirely offscreen
        // and never take user input while measuring and rendering test data.
        guard let destination else {
            panel.contentView?.layoutSubtreeIfNeeded()
            return
        }
        if destination.processIdentifier == getpid() { previousWindow = NSApp.keyWindow }
        NotificationCenter.default.addObserver(self, selector: #selector(ensureKeyboardFocus),
                                               name: NSApplication.didBecomeActiveNotification, object: NSApp)
        // Activation orders both the main and key window to the front.
        // Assign both roles before activating so settings stay where they were.
        panel.showPanel()
        if !NSApp.isActive {
            if #available(macOS 14, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
        }
        ensureKeyboardFocus()
        DispatchQueue.main.async { [weak self] in self?.ensureKeyboardFocus() }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            if self?.menuTracking == false { self?.dismiss() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if let self, !self.menuTracking, event.window !== self.panel, event.window !== self.preview.panel { self.dismiss() }
            return event
        }
    }

    @objc private func ensureKeyboardFocus() {
        guard !closed, !menuTracking, NSApp.isActive else { return }
        if !panel.isKeyWindow { panel.makeKey() }
        if search.currentEditor() == nil || panel.firstResponder !== search.currentEditor() {
            panel.makeFirstResponder(search)
        }
    }

    func dismiss(returnFocus: Bool = false) {
        guard !closed else { return }
        closed = true
        queryTask?.cancel()
        previewTask?.cancel()
        selectionTask?.cancel()
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        NotificationCenter.default.removeObserver(self)
        panel.delegate = nil
        preview.panel.orderOut(nil)
        if returnFocus, NSApp.isActive, let destination, !destination.isTerminated {
            if destination.processIdentifier == getpid() {
                if previousWindow?.isVisible == true { previousWindow?.makeKey() }
            } else {
                if #available(macOS 14, *) { NSApp.yieldActivation(to: destination) }
                destination.activate(options: [])
            }
        }
        panel.orderOut(nil)
        didClose?()
    }

    func windowDidResignKey(_ notification: Notification) {
        if !menuTracking { dismiss() }
    }

    func controlTextDidChange(_ obj: Notification) {
        if confirming { setConfirming(false) }
        reload()
    }

    private func reload(index: Int = 0) {
        queryTask?.cancel()
        hidePreview()
        filtering = true
        pendingChoice = nil
        let term = search.stringValue
        queryTask = Task { [weak self, service] in
            await service.flush()
            guard !Task.isCancelled else { return }
            let matches = try? await service.store.rows(matching: term)
            guard !Task.isCancelled else { return }
            self?.update(matches, selecting: index)
        }
    }

    private func update(_ matches: [ClipRow]?, selecting index: Int = 0) {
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
            let selected = min(rows.count - 1, max(0, index))
            table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            table.scrollRowToVisible(selected)
        }
        if search.stringValue.isEmpty { clear.isEnabled = !rows.isEmpty }
        if let pendingChoice {
            self.pendingChoice = nil
            choose(pendingChoice)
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
        guard rows.indices.contains(index), !confirming, !filtering, !menuTracking else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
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
        if preview.panel.isVisible { preview.position(layout: placement, rowY: y) }
    }

    private func hidePreview() {
        previewTask?.cancel()
        displayedID = nil
        preview.panel.orderOut(nil)
    }

    // With just a caret, convert the whole query. Never edit behind the picker.
    func convertQuery(using command: TextCommand, layout: LayoutPair) {
        guard !closed, !menuTracking, !confirming else { return }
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
        guard !closed, !filtering, !confirming, rows.indices.contains(index) else { return nil }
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
        guard !closed, !filtering, let id = sender.representedObject as? Int64,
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
        if filtering { pendingChoice = index; return }
        guard !confirming, rows.indices.contains(index), selectionTask == nil else { return }
        let id = rows[index].id
        let row = rows[index]
        selectionTask = Task { [weak self, service, deliver] in
            let payload = try? await service.store.payload(id)
            guard let self, !self.closed, !Task.isCancelled else { return }
            guard let data = action == .plain ? payload?.unformatted : payload else {
                self.selectionTask = nil
                self.reload()
                NSSound.beep()
                return
            }
            if action == .edit || action == .enableAndEdit {
                self.dismiss()
                service.editImage?(data, action == .enableAndEdit)
                return
            }
            let copiedText = row.kind == .text || row.kind == .link
            if action == .copy {
                let source = copiedText ? row.source : nil
                if !service.copy(data, from: source) { NSSound.beep() }
                self.dismiss(returnFocus: true)
                return
            }
            if copiedText {
                guard service.copy(data, from: row.source) else {
                    self.selectionTask = nil
                    NSSound.beep()
                    return
                }
            }
            let target = self.destination
            let input = ModifierGesture.interactionCounter
            self.dismiss(returnFocus: true)
            // Wait briefly for activation, never paste into a different window
            // after a subsequent click or keystroke.
            Task { @MainActor in
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
                try? await Task.sleep(for: .milliseconds(55))
                while let target, !target.isActive, NSApp.isActive, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(15))
                }
                guard target == nil || (target?.isActive == true && input == ModifierGesture.interactionCounter) else { return }
                if copiedText, let target {
                    guard service.pasteCopiedHistory(to: target.processIdentifier) else { NSSound.beep(); return }
                } else {
                    guard deliver(data) else { NSSound.beep(); return }
                }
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
        let index = table.selectedRow
        switch code {
        case 36, 76: choose(filtering ? 0 : index)
        case 125: highlight(min(index + 1, rows.count - 1), scrollTo: true)
        case 126: highlight(max(index - 1, 0), scrollTo: true)
        case 121: highlight(min(index + 10, rows.count - 1), scrollTo: true)
        case 116: highlight(max(index - 10, 0), scrollTo: true)
        default: return false
        }
        return true
    }
}

import AppKit

/// Exercise the real AppKit views with isolated preferences and no external
/// selection. Run via make preview. The release executable excludes this file.
@main
@MainActor
struct Preview {
    static func main() {
        Localization.use(.ru)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        _ = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in
            MainActor.assumeIsolated {
                do {
                    try exercise()
                    NSApp.terminate(nil)
                } catch { fatalError("Preview failed, \(error)") }
            }
        }
        app.run()
    }

    private static func exercise() throws {
        let app = NSApplication.shared
        app.applicationIconImage = NSImage(contentsOfFile: ".build/preview-assets/Fox.icns")!
        let domain = "local.simpletoolkit.preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        var allowed = false
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        defer { try? FileManager.default.removeItem(at: folder) }
        let access = Access(defaults: defaults, clipboardCheck: { true }, screenCheck: { false }, check: { allowed })
        let toolkit = Toolkit(defaults: defaults, access: access, storageURL: folder.appendingPathComponent("history.db"))
        precondition(toolkit.theme == .system)
        toolkit.theme = .light
        let controller = ToolkitWindow(toolkit: toolkit)
        toolkit.onChange = { [weak controller] in controller?.render() }
        toolkit.changed()
        let window = controller.window!
        window.setContentSize(NSSize(width: 790, height: 516))
        window.center()
        let root = window.contentView!.superview!

        func settle() {
            let end = Date(timeIntervalSinceNow: 0.18)
            while let event = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                app.sendEvent(event)
                if Date() >= end { break }
            }
            app.updateWindows()
            root.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        func capture(_ view: NSView) -> NSBitmapImageRep {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            // Glass is composited by WindowServer. In headless checks capture
            // the actual controls over a solid backing for contrast instead.
            let content = (view.window as? HistoryPanel)?.body ?? view
            guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
                preconditionFailure("Missing preview with bounds \(content.bounds)")
            }
            content.cacheDisplay(in: content.bounds, to: rep)
            if content !== view {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                content.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    NSBezierPath(roundedRect: content.bounds, xRadius: 14, yRadius: 14).addClip()
                    content.bounds.fill(using: .destinationOver)
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            return rep
        }
        func snapshot(_ name: String, _ other: NSView? = nil) throws {
            settle()
            let root = other ?? root
            let rep = capture(root)
            let data = rep.representation(using: .png, properties: [:])!
            try data.write(to: URL(fileURLWithPath: ".build/\(name).png"))
            print(name, root.bounds, "saved")
        }

        try snapshot("services")
        // Exercise both granted presentations without registering any
        // system shortcuts or touching the developer's privacy preferences.
        access.onChange = { [weak controller] in controller?.render() }
        allowed = true
        access.refresh()
        precondition(!toolkit.needsAccess && !toolkit.showAccessGroup)
        try snapshot("services-granted")
        // Repository screenshots use the real controls and isolated defaults.
        // Only render preferences here. Do not start the services.
        let showcase = [toolkit.clipboard as any ToolkitService, toolkit.stats, toolkit.images]
        let saved = showcase.map(\.isEnabled)
        for service in showcase { service.isEnabled = true }
        window.setContentSize(NSSize(width: 922, height: 610))
        for language in [AppLanguage.en, .ru, .uk] {
            Localization.use(language)
            controller.render()
            settle()
            let split = window.contentViewController as! NSSplitViewController
            let scroll = split.splitViewItems[1].viewController.view.subviews.first as! NSScrollView
            let list = scroll.documentView!.subviews[0].subviews[0]
            list.wantsLayer = true
            list.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            try snapshot("services-list-" + language.rawValue, list)
        }
        for (service, value) in zip(showcase, saved) { service.isEnabled = value }
        window.setContentSize(NSSize(width: 790, height: 516))
        Localization.use(.ru)
        controller.render()
        let nav = children(window.contentView!).compactMap { $0 as? NSTableView }.first!
        precondition(nav.numberOfRows == 4)
        nav.selectRowIndexes([3], byExtendingSelection: false)
        precondition(window.title == toolkit.services[0].title)
        toolkit.services[0].isEnabled = false
        controller.render()
        precondition(nav.numberOfRows == 2 && nav.selectedRow == 0 && !controller.sample.isEnabled)
        toolkit.services[0].isEnabled = true
        controller.render()
        precondition(nav.selectedRow == 3 && controller.sample.isEnabled)
        nav.selectRowIndexes([0], byExtendingSelection: false)
        precondition(window.title == "Сервисы")
        print("Active sidebar and direct navigation OK")
        for service in [toolkit.ruler, toolkit.windows, toolkit.awake, toolkit.stats, toolkit.images] {
            controller.showService(service)
            try snapshot("settings-" + service.id)
        }
        toolkit.stats.isEnabled = true
        controller.showService(toolkit.stats)
        settle()
        let checks = children(root).compactMap { $0 as? NSButton }.filter { button in
            MenuMetric.allCases.contains { $0.title == button.title }
        }
        let cpu = checks.first { $0.tag == MenuMetric.cpu.rawValue }!
        let memory = checks.first { $0.tag == MenuMetric.memory.rawValue }!
        precondition(checks.count == 7 && !cpu.isEnabled && memory.isEnabled)
        memory.performClick(nil)
        precondition(cpu.isEnabled && toolkit.stats.metrics == [.cpu, .memory])
        try snapshot("stats-multiple")
        cpu.performClick(nil)
        precondition(!memory.isEnabled && toolkit.stats.metrics == [.memory])
        func cityMenus() -> [LayoutMenu] {
            children(root).compactMap { $0 as? LayoutMenu }.filter { $0.item(withTitle: L("Лондон")) != nil }
        }
        let world = checks.first { $0.tag == MenuMetric.world.rawValue }!
        precondition(cityMenus().count == 2 && cityMenus().allSatisfy { !$0.isEnabled })
        world.performClick(nil)
        settle()
        precondition(cityMenus().count == 2 && cityMenus().allSatisfy { $0.isEnabled })
        let first = cityMenus().first { $0.titleOfSelectedItem == "UTC" }!
        first.selectItem(withTitle: L("Минск"))
        precondition(first.sendAction(first.action!, to: first.target))
        let second = cityMenus().first { $0.titleOfSelectedItem == L("Выкл.") }!
        second.selectItem(withTitle: L("Киев"))
        precondition(second.sendAction(second.action!, to: second.target))
        precondition(toolkit.stats.clockReadings(at: Date()).map { $0.code } == ["MSQ", "KYIV"])
        try snapshot("stats-clocks")
        let monitor = toolkit.stats.makeMenu()
        toolkit.stats.menuNeedsUpdate(monitor)
        toolkit.stats.menuWillOpen(monitor)
        let readout = monitor.items.first!.view!
        precondition(readout.hitTest(NSPoint(x: 30, y: 15)) == nil)
        precondition(monitor.items.filter { $0.isEnabled && !$0.isSeparatorItem }.count == 1)
        precondition(monitor.items.last!.action != nil)
        var openedMonitor = false
        toolkit.stats.openSettings = {
            controller.showService(toolkit.stats)
            openedMonitor = true
        }
        controller.showPage(.general)
        toolkit.stats.menuDidClose(monitor)
        monitor.performActionForItem(at: monitor.numberOfItems - 1)
        settle()
        precondition(openedMonitor && window.title == toolkit.stats.title)
        toolkit.stats.openSettings = nil
        print("Read-only monitor and settings command OK")
        let updated = children(root).compactMap { $0 as? NSButton }.first { $0.title == MenuMetric.world.title }!
        updated.performClick(nil)
        settle()
        precondition(cityMenus().count == 2 && cityMenus().allSatisfy { !$0.isEnabled })
        precondition(toolkit.stats.clockReadings(at: Date()).isEmpty)
        toolkit.stats.isEnabled = false
        print("Multiple menu metrics, clock selection and disabled city menus OK")
        let editor = ImageEditor(defaults: defaults)
        let editorView = editor.window!.contentView!.superview!
        try snapshot("editor-empty", editorView)
        editor.add([URL(fileURLWithPath: ".build/services-granted.png"), URL(fileURLWithPath: ".build/settings-stats.png")])
        settle()
        settle()
        try snapshot("editor-preview", editorView)
        let inspector = children(editorView)
        let menus = inspector.compactMap { $0 as? NSPopUpButton }
        let formats = menus.first { $0.item(withTitle: "WebP") != nil }!
        let scale = menus.first { $0.item(withTitle: "50 %") != nil }!
        let ratio = menus.first { $0.item(withTitle: L("Квадрат  1:1")) != nil }!
        let output = inspector.compactMap { $0 as? NSSegmentedControl }.first { $0.label(forSegment: 0) == L("Кадр") }!
        let surface = inspector.compactMap { $0 as? CropCanvas }.first!
        let quality = inspector.compactMap { $0 as? NSSlider }.first!
        func selectOption(_ menu: NSPopUpButton, _ title: String) {
            menu.selectItem(withTitle: title)
            precondition(menu.sendAction(menu.action!, to: menu.target))
        }
        selectOption(ratio, L("Квадрат  1:1"))
        selectOption(scale, "50 %")
        selectOption(formats, ImageFormat.ico.title)
        precondition(scale.selectedTag() == 32 && !quality.isEnabled)
        selectOption(formats, "WebP")
        precondition(quality.isEnabled && scale.selectedTag() == -50 && surface.ratio != nil)
        output.selectedSegment = 1
        precondition(output.sendAction(output.action!, to: output.target))
        for _ in 0..<12 where surface.result == nil { settle() }
        let side = min(surface.image!.size.width, surface.image!.size.height) / 2
        precondition(surface.result?.size == CGSize(width: side, height: side))
        try snapshot("editor-result", editorView)
        var closed = false
        editor.onClose = { closed = true }
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                      timestamp: 0, windowNumber: editor.window!.windowNumber,
                                      context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                      isARepeat: false, keyCode: 53)!
        editor.window!.keyDown(with: escape)
        precondition(closed)
        for key in ["image.output", "image.side", "image.iconSide", "image.quality"] { defaults.removeObject(forKey: key) }
        print("WebP, crop, resizing, ICO and editor Esc OK")
        Localization.use(.en)
        let demo = ImageEditor(defaults: defaults)
        let demoRoot = demo.window!.contentView!.superview!
        demo.addClipboard(try Data(contentsOf: URL(fileURLWithPath: ".build/preview-assets/AppIcon.iconset/icon_512x512@2x.png")))
        let demoMenus = children(demoRoot).compactMap { $0 as? NSPopUpButton }
        settle()
        settle()
        selectOption(demoMenus.first { $0.item(withTitle: "WebP") != nil }!, "WebP")
        selectOption(demoMenus.first { $0.item(withTitle: "50 %") != nil }!, "50 %")
        for _ in 0..<5 { settle() }
        try snapshot("editor-en", demoRoot)
        demo.close()
        for key in ["image.output", "image.side", "image.iconSide", "image.quality"] { defaults.removeObject(forKey: key) }
        Localization.use(.ru)
        controller.showService(toolkit.mouse)
        try snapshot("mouse-settings")
        toolkit.mouse.selected = .trackpad
        toolkit.theme = .dark
        controller.render()
        try snapshot("trackpad-settings")
        toolkit.theme = .light
        controller.showPage(.general)
        try snapshot("settings-granted")
        toolkit.language = .en
        precondition(window.title == "Settings" && toolkit.images.title == "Images")
        try snapshot("settings-en")
        toolkit.language = .uk
        precondition(window.title == "Параметри" && toolkit.images.title == "Зображення")
        try snapshot("settings-uk")
        controller.showPage(.services)
        try snapshot("services-uk")
        toolkit.language = .ru
        controller.showPage(.general)
        func themeControl(in view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl { return control }
            for subview in view.subviews {
                if let control = themeControl(in: subview) { return control }
            }
            return nil
        }
        let control = themeControl(in: root)!
        precondition(control.selectedSegment == 1)
        control.selectedSegment = 2
        precondition(control.sendAction(control.action!, to: control.target))
        precondition(toolkit.theme == .dark)
        try snapshot("settings-dark")
        precondition(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        toolkit.theme = .light
        controller.showService(toolkit.clipboard)
        try snapshot("clipboard-settings")
        toolkit.clipboard.ignored = ["com.apple.Notes": "Заметки"]
        toolkit.clipboard.isEnabled = true
        controller.render()
        try snapshot("clipboard-settings-active")
        controller.showPage(.services)
        try snapshot("services-both")
        toolkit.theme = .dark
        try snapshot("services-dark")
        toolkit.theme = .light
        toolkit.clipboard.isEnabled = false
        allowed = false
        access.refresh()
        controller.showPage(.services)
        controller.showService(toolkit.services[0])
        try snapshot("text")
        precondition(!controller.sample.isEnabled)
        allowed = true
        access.refresh()
        settle()
        precondition(controller.sample.isEnabled)
        controller.sample.selectText(nil)
        if let editor = controller.sample.currentEditor() as? NSTextView {
            SelectionEditor.replaceLocal(in: editor, using: .layout,
                                         layout: (toolkit.services[0] as! TextService).layouts.currentPair())
            precondition(editor.string == "привет")
            SelectionEditor.replaceLocal(in: editor, using: .letterCase, layout: LayoutPair([]))
            precondition(editor.string == "ПРИВЕТ")
            print("Local editor OK")
        } else { preconditionFailure("Missing field editor") }
        toolkit.theme = .dark
        try snapshot("text-dark")
        allowed = false
        access.refresh()
        controller.showPage(.general)
        try snapshot("settings")
        controller.showPage(.services)
        window.setContentSize(NSSize(width: 720, height: 410))
        try snapshot("compact")
        controller.showService(toolkit.services[0])
        settle()
        let split = window.contentViewController as! NSSplitViewController
        let scroll = split.splitViewItems[1].viewController.view.subviews.first as! NSScrollView
        let doc = scroll.documentView!
        precondition(doc.frame.height > scroll.contentView.bounds.height)
        doc.scroll(NSPoint(x: 0, y: doc.bounds.height))
        settle()
        precondition(scroll.contentView.bounds.origin.y > 0)
        print("Compact scrolling OK")
        window.orderOut(nil)
        toolkit.theme = .light
        let service = toolkit.clipboard
        let image = try Data(contentsOf: URL(fileURLWithPath: ".build/preview-assets/AppIcon.iconset/icon_256x256.png"))
        var ready = false
        Task {
            let samples = [
                "План на пятницу\n\n" + String(repeating: "Сверить список изменений перед выпуском и подготовить сборку для проверки.\n", count: 8),
                "https://developer.apple.com/design/", "Список покупок", "Снимок экрана", "файл",
                "Изображение", "Завтра в 10 утра", "Договорились, спасибо!"
            ]
            for (index, sample) in samples.enumerated() {
                let source = index % 2 == 0 ? ClipSource(bundle: "com.apple.Notes", name: "Заметки")
                    : ClipSource(bundle: "com.apple.Safari", name: "Safari")
                let flavor: ClipPayload.Flavor
                switch index {
                case 5: flavor = .init(type: "public.png", data: image)
                case 4: flavor = .init(type: "public.file-url", data: URL(fileURLWithPath: "/tmp/Пример.pdf").dataRepresentation)
                default: flavor = .init(type: "public.utf8-plain-text", data: Data(sample.utf8))
                }
                _ = try await service.store.insert(.init(items: [[flavor]]), from: source, at: Date())
            }
            ready = true
        }
        let deadline = Date().addingTimeInterval(4)
        while !ready && Date() < deadline { settle() }
        precondition(ready)
        var delivered: ClipPayload?
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let memoryEditor = ImageEditor(defaults: defaults, board: board)
        let testPicker = HistoryPicker(service: service) { _ in preconditionFailure("Editing should never paste") }
        let normalEdit = service.editImage
        service.editImage = { payload, enable in
            precondition(!enable && payload.image == image)
            memoryEditor.addClipboard(payload.image!)
        }
        let testPoint = NSPoint(x: NSScreen.main!.visibleFrame.midX, y: NSScreen.main!.visibleFrame.midY)
        service.present(testPicker, at: testPoint)
        settle()
        settle()
        let rows = children(testPicker.panel.body).compactMap { $0 as? HistoryTable }.first!
        precondition(rows.actionsForRow?(2)?.item(withTitle: "Включить и открыть редактор") != nil)
        toolkit.images.isEnabled = true
        let imageMenu = rows.actionsForRow?(2)!
        let edit = imageMenu!.indexOfItem(withTitle: "Открыть в редакторе")
        precondition(edit >= 0)
        imageMenu!.performActionForItem(at: edit)
        settle()
        settle()
        precondition(!testPicker.panel.isVisible)
        let controls = children(memoryEditor.window!.contentView!)
        let crop = controls.compactMap { $0 as? CropCanvas }.first!
        precondition(crop.image?.size == NSSize(width: 256, height: 256))
        crop.changed?(CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        let copy = controls.compactMap { $0 as? NSButton }.first { $0.title == "Скопировать" }!
        precondition(copy.isEnabled)
        copy.performClick(nil)
        settle()
        settle()
        let result = NSImage(pasteboard: board)!
        precondition(result.size == NSSize(width: 128, height: 256))
        precondition(board.types?.contains(.fileURL) == false && board.types?.contains(.png) == true)
        try snapshot("editor-clipboard", memoryEditor.window!.contentView!.superview!)
        memoryEditor.copy(nil)
        board.clearContents()
        board.setString("Next copy", forType: .string)
        settle()
        precondition(board.string(forType: .string) == "Next copy")
        let pasteEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                          timestamp: 0, windowNumber: memoryEditor.window!.windowNumber,
                                          context: nil, characters: "v", charactersIgnoringModifiers: "v",
                                          isARepeat: false, keyCode: 9)!
        let savedCrop = crop.selection
        precondition(memoryEditor.window!.performKeyEquivalent(with: pasteEvent))
        precondition(crop.selection == savedCrop && board.string(forType: .string) == "Next copy")
        board.clearContents()
        board.setData(image, forType: .png)
        let revision = board.changeCount
        precondition(memoryEditor.window!.performKeyEquivalent(with: pasteEvent))
        settle()
        settle()
        precondition(crop.image != nil && crop.selection == ImageRecipe.full && revision == board.changeCount)
        let back = children(memoryEditor.window!.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "Назад" }!
        precondition(back.isEnabled)
        back.performClick(nil)
        settle()
        settle()
        precondition(crop.selection == savedCrop)
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: ".build/settings-en.png").absoluteURL as NSURL])
        memoryEditor.paste(nil)
        settle()
        settle()
        precondition(crop.image != nil && crop.image!.size.width != 256)
        print("Editor paste, file paste and existing crop OK")
        memoryEditor.close()
        toolkit.images.isEnabled = false
        service.editImage = normalEdit
        print("Image history → crop → clipboard and concurrent copy OK")
        let picker = HistoryPicker(service: service) { delivered = $0; return true }
        let area = NSScreen.main!.visibleFrame
        service.present(picker, at: NSPoint(x: area.midX - 250, y: area.midY + 150))
        precondition(picker.panel.styleMask.contains(.nonactivatingPanel) && !picker.panel.canBecomeMain)
        precondition(picker.preview.panel.styleMask.contains(.nonactivatingPanel) && !picker.preview.panel.canBecomeKey)
        let search = picker.panel.body.subviews.compactMap { $0 as? NSSearchField }.first!
        let table = picker.panel.body.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? HistoryTable }.first!
        precondition(search.currentEditor() != nil && picker.panel.firstResponder === search.currentEditor())
        settle()
        settle()
        precondition(!picker.panel.isVisible && picker.panel.frame.width == 348)
        try snapshot("history", picker.panel.contentView)
        precondition(picker.panel.body.bounds.size == picker.panel.frame.size)
        precondition(search.frame.maxY == picker.panel.frame.height - 6)
        picker.highlight(0)
        settle()
        settle()
        let shortSize = picker.preview.panel.frame.size
        precondition(shortSize.width > 0 && shortSize.height > 0 && shortSize.width < 338 && shortSize.height < 132)
        try snapshot("history-short", picker.preview.panel.contentView)
        func pairSnapshot(_ name: String, using source: HistoryPicker? = nil) throws {
            let picker = source ?? picker
            let frame = picker.panel.frame.union(picker.preview.panel.frame)
            let data = NSImage(size: frame.size, flipped: false) { _ in
                for box in [picker.panel, picker.preview.panel] {
                    guard let view = box.contentView else { return false }
                    let rep = capture(view)
                    rep.draw(in: box.frame.offsetBy(dx: -frame.minX, dy: -frame.minY))
                }
                return true
            }
            guard let tiff = data.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { preconditionFailure("Missing pair") }
            try png.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        try pairSnapshot("history-menu")
        picker.highlight(7)
        settle()
        settle()
        precondition(!picker.preview.panel.isVisible && picker.preview.panel.frame.size != .zero)
        try snapshot("history-text", picker.preview.panel.contentView)
        precondition(shortSize.height < picker.preview.panel.frame.height)
        let textScroll = picker.preview.panel.body.subviews.compactMap { $0 as? NSScrollView }.first!
        let previewText = textScroll.documentView!
        precondition(previewText.frame.height > textScroll.contentSize.height)
        previewText.scroll(NSPoint(x: 0, y: previewText.frame.height))
        settle()
        precondition(textScroll.contentView.bounds.origin.y > 0)
        toolkit.theme = .dark
        picker.highlight(2)
        settle()
        settle()
        try snapshot("history-dark", picker.panel.contentView)
        try snapshot("history-image", picker.preview.panel.contentView)
        try pairSnapshot("history-menu-dark")
        for panel in [picker.panel, picker.preview.panel] {
            precondition(panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        }
        picker.highlight(3)
        settle()
        try snapshot("history-file", picker.preview.panel.contentView)
        let footer = picker.panel.body.subviews.compactMap { $0 as? HistoryButton }
        precondition(footer.count == 2 && footer.allSatisfy(\.isEnabled))
        footer[0].setHovered(true)
        try snapshot("history-hover", picker.panel.contentView)
        footer[0].setHovered(false)
        footer[1].performClick(nil)
        precondition(footer[1].title == "Удалить всё" && footer[0].title == "Отмена")
        try snapshot("history-confirm", picker.panel.contentView)
        footer[0].performClick(nil)
        precondition(footer[1].title == "Очистить…")
        let deleteKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                         windowNumber: picker.panel.windowNumber, context: nil, characters: "\u{7f}",
                                         charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
        precondition(picker.panel.handleKey?(deleteKey) == false)
        settle()
        precondition(table.numberOfRows == 8)
        let actions = table.actionsForRow?(0)!
        precondition(actions?.items.map(\.title) == ["Вставить", "Вставить без форматирования", "Скопировать", "", "Удалить из истории"])
        precondition(actions?.items.allSatisfy { $0.keyEquivalent.isEmpty } == true)
        let images = table.actionsForRow?(2)!
        precondition(images?.items.contains(where: { $0.title == "Вставить без форматирования" }) == false)
        let remove = table.actionsForRow?(4)!
        remove?.performActionForItem(at: remove!.numberOfItems - 1)
        settle()
        settle()
        precondition(table.numberOfRows == 7)
        print("Context-only deletion and native Command-Delete OK")
        search.stringValue = "ghbdtn"
        let text = toolkit.services[0] as! TextService
        text.bindings[0].perform()
        settle()
        precondition(search.stringValue == "привет")
        text.bindings[1].perform()
        settle()
        precondition(search.stringValue == "ПРИВЕТ")
        precondition(table.numberOfRows == 0)
        search.stringValue = "pfdnhf"
        if picker.panel.makeFirstResponder(search), let editor = search.currentEditor() as? NSTextView {
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            text.bindings[0].perform()
            settle()
            precondition(editor.string == "завтра")
            precondition(table.numberOfRows == 1)
            editor.setSelectedRange(NSRange(location: 0, length: 3))
            text.bindings[1].perform()
            precondition(editor.string == "ЗАВтра")
            picker.panel.makeFirstResponder(nil)
            print("Field editor and selected query OK")
        }
        print("Layout and case in picker OK")
        search.stringValue = "ЗАВТРА"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        settle()
        precondition(table.numberOfRows == 1)
        try snapshot("history-filter", picker.panel.contentView)
        let accept = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: picker.panel.windowNumber, context: nil, characters: "\r",
                                      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        search.stringValue = "спасибо"
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        precondition(picker.panel.handleKey?(accept) == true)
        settle()
        settle()
        precondition(delivered?.plain == "Договорились, спасибо!")
        precondition(!picker.panel.isVisible && !picker.preview.panel.isVisible)
        print("History filter, keyboard selection and scrolling OK")
        let otherPicker = HistoryPicker(service: service) { _ in false }
        var didOpenSettings = false
        service.openPreferences = { didOpenSettings = true }
        service.present(otherPicker, at: NSPoint(x: area.maxX - 10, y: area.midY + 120))
        settle()
        settle()
        otherPicker.highlight(1)
        settle()
        settle()
        precondition(otherPicker.preview.panel.frame.maxX < otherPicker.panel.frame.minX)
        try snapshot("history-preview-left", otherPicker.preview.panel.contentView)
        otherPicker.panel.body.subviews.compactMap { $0 as? HistoryButton }.first!.performClick(nil)
        precondition(didOpenSettings && !otherPicker.panel.isVisible)
        print("Adaptive preview and footer controls OK")
        let typing = HistoryPicker(service: service) { _ in false }
        service.present(typing, at: NSPoint(x: area.midX, y: area.midY))
        let field = typing.panel.initialFirstResponder as! NSSearchField
        let input = field.currentEditor() as! NSTextView
        // Type before yielding to the first read of the history database.
        input.insertText("pfdnhf", replacementRange: input.selectedRange())
        text.bindings[0].perform()
        settle()
        let results = typing.panel.body.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? HistoryTable }.first!
        precondition(field.stringValue == "завтра" && results.numberOfRows == 1)
        precondition(typing.panel.firstResponder === input && field.frame.maxY <= typing.panel.frame.height)
        typing.dismiss()
        Localization.use(.en)
        toolkit.theme = .dark
        let demoHistory = ClipboardService(defaults: defaults, access: access, editor: SelectionEditor(),
                                           storageURL: folder.appendingPathComponent("english-demo.db"))
        var populated = false
        Task {
            let items = ["Friday checklist", "https://developer.apple.com/design/", "Shopping list",
                         "Meeting notes", "Brief.pdf", "Image", "Tomorrow at 10 AM", "Sounds good, thanks!"]
            for (index, item) in items.enumerated() {
                let source = index.isMultiple(of: 2) ? ClipSource(bundle: "com.apple.Notes", name: "Notes")
                    : ClipSource(bundle: "com.apple.Safari", name: "Safari")
                let flavor: ClipPayload.Flavor
                switch index {
                case 5: flavor = .init(type: "public.png", data: image)
                case 4: flavor = .init(type: "public.file-url", data: URL(fileURLWithPath: "/tmp/Brief.pdf").dataRepresentation)
                default: flavor = .init(type: "public.utf8-plain-text", data: Data(item.utf8))
                }
                _ = try await demoHistory.store.insert(.init(items: [[flavor]]), from: source, at: Date())
            }
            populated = true
        }
        let limit = Date().addingTimeInterval(4)
        while !populated && Date() < limit { settle() }
        precondition(populated)
        let demoPicker = HistoryPicker(service: demoHistory) { _ in false }
        demoHistory.present(demoPicker, at: NSPoint(x: area.midX - 250, y: area.midY + 150))
        settle()
        settle()
        demoPicker.highlight(2)
        settle()
        settle()
        try pairSnapshot("history-menu-en", using: demoPicker)
        demoPicker.dismiss()
        Localization.use(.ru)
        toolkit.theme = .system
        precondition(app.appearance == nil)
        print("Immediate search, focus, appearance and theme switching OK")
        toolkit.shutDown()
        func children(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { children($0) } }
        for service in toolkit.services {
            service.isEnabled = false
            controller.showService(service)
            let views = children(controller.window!.contentView!)
            let help = views.compactMap { $0 as? SettingInfo }
            precondition(help.contains { $0.key == service.id }, service.id)
            for button in help {
                precondition(button.isEnabled && button.explanation != button.key, button.key)
                let size = button.makeContent().preferredContentSize
                precondition(size.width == 284 && size.height > 50, button.key)
            }
            let switches = views.compactMap { $0 as? NSSwitch }
            precondition(switches.filter(\.isEnabled).count == 1, service.id)
            precondition(!views.contains { ($0 as? NSSlider)?.isEnabled == true || ($0 as? NSPopUpButton)?.isEnabled == true })
            if service.needsScreen {
                precondition(views.contains { ($0 as? NSButton)?.title == "Разрешить…" && ($0 as? NSButton)?.isEnabled == true })
            }
        }
        print("Disabled controls, activation buttons and setting explanations OK")
    }
}

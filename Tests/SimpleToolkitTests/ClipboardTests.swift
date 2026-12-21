import AppKit
import Carbon.HIToolbox
import Testing
@testable import SimpleToolkit

private let notes = ClipSource(bundle: "test.notes", name: "Заметки")
private let second = ClipSource(bundle: "test.other", name: "Другой редактор")

private func textClip(_ text: String) -> ClipPayload {
    .init(items: [[.init(type: "public.utf8-plain-text", data: Data(text.utf8))]])
}

private func location() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("simpletoolkit-tests-" + UUID().uuidString)
        .appendingPathComponent("history.db")
}

@Test func historySurvivesReopeningAndSearchesBodyAndSource() async throws {
    let file = location()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let store = ClipboardStore(file: file, capacity: 1024 * 1024)
    let text = String(repeating: "текст ", count: 50) + "СНЕГ 👋"
    let date = Date(timeIntervalSince1970: 12345)
    #expect(try await store.insert(textClip(text), from: notes, at: date))
    #expect(try await store.insert(textClip("https://example.org/a"), from: second, at: date))
    let copy = ClipboardStore(file: file, capacity: 1024 * 1024)
    let results = try await copy.rows(matching: "снег")
    #expect(results.count == 1)
    let found = try #require(results.first)
    #expect(found.source == notes)
    #expect(found.copied == date)
    #expect(try await copy.payload(found.id)?.plain == text)
    #expect(try await copy.rows(matching: "РЕДАКТОР").first?.kind == .link)
    #expect(try await copy.rows(matching: "%").isEmpty)
    #expect(try await copy.insert(textClip(text), from: second, at: date.addingTimeInterval(10)))
    let deduplicated = try await copy.rows()
    #expect(deduplicated.count == 2)
    #expect(deduplicated.first?.source == second)
    #expect(deduplicated.first?.copied == date.addingTimeInterval(10))
    #expect(try await copy.payload(found.id) == nil)
    try await copy.delete(deduplicated[0].id)
    #expect(try await store.rows().count == 1)
    try await store.clear()
    #expect(try await copy.rows().isEmpty)
    let attr = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect(attr[.posixPermissions] as? Int == 0o600)
}

@Test @MainActor func choosingTextCopiesItAndPromotesItToNewest() async throws {
    let domain = "clipboard.tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    let file = location()
    let board = NSPasteboard.withUniqueName()
    let access = Access(defaults: defaults, clipboardCheck: { true }, check: { true })
    let service = ClipboardService(defaults: defaults, access: access, editor: SelectionEditor(), storageURL: file, board: board)
    defer {
        service.setRunning(false)
        defaults.removePersistentDomain(forName: domain)
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
    let earlier = Date(timeIntervalSince1970: 12345)
    let selected = textClip("selected text")
    try await service.store.insert(selected, from: notes, at: earlier)
    try await service.store.insert(textClip("newer item"), from: second, at: earlier.addingTimeInterval(1))
    #expect(try await service.store.rows().first?.title == "newer item")
    board.setString("current copy", forType: .string)
    service.isEnabled = true
    service.setRunning(true)
    #expect(service.copy(selected, from: notes))
    await service.flush()
    let rows = try await service.store.rows()
    #expect(rows.map(\.title) == ["selected text", "newer item"])
    #expect(rows.first?.source == notes)
    #expect((rows.first?.copied ?? .distantPast) > earlier.addingTimeInterval(1))
    #expect(board.string(forType: .string) == "selected text")
}

@Test func storageEnforcesActualByteLimitOldestFirst() async throws {
    let file = location()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let budget = 100 * 1024
    let store = ClipboardStore(file: file, capacity: budget)
    func size() throws -> Int { try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1 }
    for i in 1...20 {
        let data = Data(repeating: UInt8(i), count: 20 * 1024)
        let clip = ClipPayload(items: [[.init(type: "public.png", data: data)]])
        #expect(try await store.insert(clip, from: notes, at: Date(timeIntervalSince1970: Double(i))))
        #expect(try size() <= budget)
    }
    let rows = try await store.rows()
    #expect(rows.count >= 2 && rows.count < 6)
    #expect(rows[0].kind == .image)
    #expect(rows[0].copied == Date(timeIntervalSince1970: 20))
    #expect(rows[1].copied == Date(timeIntervalSince1970: 19))
    let tooLarge = ClipPayload(items: [[.init(type: "public.png", data: Data(count: 94 * 1024))]])
    #expect(try await !store.insert(tooLarge, from: notes, at: Date()))
    #expect(try await store.rows().map(\.id) == rows.map(\.id))
    try await store.setCapacity(50 * 1024)
    #expect(try size() <= 50 * 1024)
    #expect(try await store.rows().map(\.id) == [rows[0].id])
}

@Test @MainActor func privateItemsAndIgnoredSourcesNeverEnterHistory() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    func read(_ ignored: Set<String> = [], budget: Int = 1_000) -> (ClipPayload, ClipSource)? {
        ClipboardReader.capture(board, revision: board.changeCount, app: notes, ignored: ignored, budget: budget)
    }
    for flag in ["ConcealedType", "TransientType", "AutoGeneratedType"] {
        let item = NSPasteboardItem()
        item.setString("sensitive", forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard." + flag))
        board.clearContents()
        board.writeObjects([item])
        #expect(read() == nil)
    }
    let item = NSPasteboardItem()
    item.setString("hello", forType: .string)
    item.setString(second.bundle, forType: .init("org.nspasteboard.source"))
    board.clearContents()
    board.writeObjects([item])
    #expect(read([notes.bundle]) == nil)
    #expect(read([second.bundle]) == nil)
    #expect(read(budget: 2) == nil)
    #expect(read()?.1.bundle == second.bundle)
    #expect(read()?.0.plain == "hello")
    #expect(ClipboardReader.capture(board, revision: board.changeCount - 1, app: notes, ignored: [], budget: 10) == nil)
}

@Test @MainActor func historyReopensCleanlyAndAcceptsNavigationBeforeTheFirstRead() async throws {
    _ = NSApplication.shared
    let domain = "clipboard.picker." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    let file = location()
    let board = NSPasteboard.withUniqueName()
    let editor = SelectionEditor()
    let access = Access(defaults: defaults, clipboardCheck: { true }, check: { true })
    let service = ClipboardService(defaults: defaults, access: access, editor: editor, storageURL: file, board: board)
    defer {
        service.closeHistory()
        defaults.removePersistentDomain(forName: domain)
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
    for text in ["older", "newer"] {
        try await service.store.insert(textClip(text), from: notes, at: Date())
    }
    var delivered: [String] = []
    let picker = HistoryPicker(service: service) { delivered.append($0.plain); return true }
    let point = try #require(NSScreen.main).visibleFrame.origin
    func press(_ code: UInt16) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: picker.panel.windowNumber, context: nil, characters: "",
                                     charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        picker.panel.sendEvent(event)
    }
    service.present(picker, at: point)
    let search = try #require(picker.panel.initialFirstResponder as? NSSearchField)
    let tables = picker.panel.body.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? HistoryTable }
    let table = try #require(tables.first)
    #expect(table.acceptsFirstMouse(for: nil) && !table.acceptsFirstResponder)
    search.stringValue = "newer"
    picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    press(36)
    press(53)
    #expect(!service.isShowingHistory)
    #expect(editor.handleLocalCommand?(.letterCase, LayoutPair([])) == false)
    for expected in ["older", "newer"] {
        service.present(picker, at: point)
        #expect(search.stringValue.isEmpty && search.currentEditor() != nil)
        #expect(table.numberOfColumns == 1 && service.isShowingHistory)
        if expected == "older" { press(125) }
        press(36)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while service.isShowingHistory && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!service.isShowingHistory)
        #expect(delivered.last == expected)
    }
    #expect(delivered == ["older", "newer"])
    #expect(board.string(forType: .string) == nil)
}

@Test @MainActor func pasteUsesTheCommandLayerOfTheKeyboardLayout() throws {
    for (name, paste, copy) in [("ABC", 9, 8), ("Dvorak", 47, 34), ("DVORAK-QWERTYCMD", 9, 8), ("Russian", 9, 8)] {
        let filter = [kTISPropertyInputSourceID!: "com.apple.keylayout." + name] as CFDictionary
        let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        let layout = try #require(list?.first)
        #expect(KeyboardLayouts.commandKey(9, in: layout) == UInt16(paste))
        #expect(KeyboardLayouts.commandKey(8, in: layout) == UInt16(copy))
    }
}

@Test @MainActor func historyPasteSendsOneMatchingCommandKeyPair() throws {
    let (down, up) = try #require(TemporaryPaste.commandEvents(UInt16(kVK_ANSI_V)))
    #expect(down.type == .keyDown && up.type == .keyUp)
    #expect(down.getIntegerValueField(.keyboardEventKeycode) == up.getIntegerValueField(.keyboardEventKeycode))
    #expect(down.flags == up.flags)
    #expect(down.flags.contains(.maskCommand))
    #expect(down.flags.rawValue & UInt64(NX_DEVICELCMDKEYMASK) != 0)
    #expect(down.flags.intersection([.maskShift, .maskAlternate, .maskControl]).isEmpty)
}

@Test @MainActor func newHistoryTextSupersedesTemporaryPasteWithoutWaitingForRestore() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("original", forType: .string)
    var sent: [String] = []
    let paste = TemporaryPaste(board: board) { _, _ in
        sent.append(board.string(forType: .string) ?? "")
        return true
    }
    #expect(paste.insert(textClip("temporary"), into: 42, stillSelected: { true }))
    #expect(!paste.pasteCurrent(into: 42, stillSelected: { true }))
    board.clearContents()
    board.setString("new selection", forType: .string)
    #expect(!paste.pasteCurrent(into: 42, stillSelected: { false }))
    #expect(paste.pasteCurrent(into: 42, stillSelected: { true }))
    paste.restore()
    #expect(board.string(forType: .string) == "new selection")
    #expect(sent == ["temporary", "new selection"])
}

@Test @MainActor func captureAndPastePreserveFormatsAndLastCopy() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let rich = Data("{\\rtf1 hello}".utf8)
    let item = NSPasteboardItem()
    item.setData(rich, forType: .rtf)
    item.setString("hello", forType: .string)
    board.writeObjects([item])
    let clip = try #require(ClipboardReader.capture(board, revision: board.changeCount, app: notes,
                                                    ignored: [], budget: 10_000)?.0)
    #expect(clip.plain == "hello")
    board.clearContents()
    board.setString("последняя копия", forType: .string)
    var sent: [UInt16] = []
    let paste = TemporaryPaste(board: board) { _, key in
        sent.append(key)
        if sent.count == 1 {
            #expect(board.data(forType: .rtf) == rich)
            #expect(board.string(forType: .string) == "hello")
            #expect(ClipboardReader.capture(board, revision: board.changeCount, app: notes, ignored: [], budget: 10_000) == nil)
        }
        return true
    }
    #expect(!paste.insert(clip, into: 42, stillSelected: { false }))
    #expect(paste.insert(clip, into: 42, stillSelected: { true }))
    #expect(sent == [9])
    var restored = -1
    paste.didRestore = { restored = $0 }
    paste.restore()
    #expect(restored == board.changeCount)
    #expect(board.string(forType: .string) == "последняя копия")
    #expect(paste.pasteCurrent(into: 42, stillSelected: { true }))
    #expect(sent == [9, 9])
    #expect(paste.insert(clip, into: 42, stillSelected: { true }))
    #expect(sent == [9, 9, 9])
    board.clearContents()
    board.setString("скопировано позже", forType: .string)
    paste.restore()
    #expect(board.string(forType: .string) == "скопировано позже")
}

@Test @MainActor func multipleFilesAndCustomDataRoundTrip() async throws {
    let file = location()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let store = ClipboardStore(file: file, capacity: 200_000)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let urls = [URL(fileURLWithPath: "/tmp/Один.pdf"), URL(fileURLWithPath: "/tmp/Second.png")]
    board.writeObjects(urls.map { $0 as NSURL })
    let clip = try #require(ClipboardReader.capture(board, revision: board.changeCount, app: notes,
                                                    ignored: [], budget: 100_000)?.0)
    #expect(clip.files == urls)
    #expect(clip.describe().kind == .files)
    try await store.insert(clip, from: notes, at: Date())
    let special = ClipPayload(items: [[.init(type: "org.example.custom", data: Data([0, 25, 255]))]])
    try await store.insert(special, from: second, at: Date())
    let rows = try await store.rows()
    #expect(rows.count == 2)
    #expect(try await store.payload(rows[0].id) == special)
    #expect(try await store.payload(rows[1].id) == clip)
    #expect(try await store.rows(matching: "second.png").count == 1)
}

@Test @MainActor func collectionOnlyRunsAfterOptInAndBothPermissions() async throws {
    let domain = "clipboard.tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    let file = location()
    let board = NSPasteboard.withUniqueName()
    defer {
        defaults.removePersistentDomain(forName: domain)
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
    var ax = false
    var read = true
    let access = Access(defaults: defaults, clipboardCheck: { read }, check: { ax })
    let service = ClipboardService(defaults: defaults, access: access, editor: SelectionEditor(), storageURL: file, board: board)
    access.onChange = { service.setRunning(service.isEnabled) }
    defer { service.setRunning(false); access.onChange = nil }
    board.setString("before opt-in", forType: .string)
    #expect(!service.isEnabled && !service.running)
    #expect(service.shortcut == Shortcut([.command, .shift], key: 9))
    service.isEnabled = true
    service.setRunning(true)
    #expect(!service.running)
    read = false
    ax = true
    access.refresh()
    #expect(!service.running)
    read = true
    access.refresh()
    #expect(service.running)
    service.checkForChanges(source: notes)
    await service.flush()
    #expect(!FileManager.default.fileExists(atPath: file.path))
    func copy(_ text: String, from source: ClipSource) {
        board.clearContents()
        board.setString(text, forType: .string)
        service.checkForChanges(source: source)
    }
    service.sessionChanged(NSWorkspace.screensDidSleepNotification)
    #expect(!service.running)
    copy("while asleep", from: second)
    service.sessionChanged(NSWorkspace.screensDidWakeNotification)
    #expect(service.running)
    service.checkForChanges(source: second)
    service.ignored[notes.bundle] = notes.name
    copy("not included", from: notes)
    copy("included", from: second)
    await service.flush()
    #expect(try await service.store.rows().map(\.title) == ["included"])
    read = false
    copy("after revocation", from: second)
    #expect(!service.running)
    read = true
    access.refresh()
    service.checkForChanges(source: second)
    #expect(try await service.store.rows().map(\.title) == ["included"])
    copy("clear while write is pending", from: second)
    service.clear()
    await service.flush()
    #expect(try await service.store.rows().isEmpty)
    #expect(board.string(forType: .string) == "clear while write is pending")
    ax = false
    access.refresh()
    #expect(!service.running)
}

@Test func pickerFitsOnSelectedMonitor() {
    for frame in [NSRect(x: -1280, y: -320, width: 1280, height: 760),
                  NSRect(x: 0, y: 30, width: 1440, height: 830),
                  NSRect(x: 1440, y: 0, width: 620, height: 385)] {
        for x in [frame.minX, frame.midX, frame.maxX - 1] {
            for y in [frame.minY, frame.midY, frame.maxY - 1] {
                for count in [0, 1, 25, 5000] {
                    let layout = HistoryLayout(cursor: NSPoint(x: x, y: y), visible: frame, count: count)
                    #expect(frame.contains(layout.list))
                    for size in [NSSize(width: 212, height: 94), NSSize(width: 500, height: 600)] {
                        for row in [layout.list.minY + 40, layout.list.midY, layout.list.maxY - 43] {
                            let bubble = layout.attachment(size: size, at: row)
                            #expect(frame.contains(bubble.frame))
                            #expect(!layout.list.intersects(bubble.frame))
                            #expect(bubble.frame.minY + bubble.tipY == row)
                            #expect(bubble.frame.height <= layout.previewLimit.height)
                            #expect(bubble.frame.width <= layout.previewLimit.width)
                            #expect(bubble.pointsLeft == (layout.list.maxX < bubble.frame.minX))
                        }
                    }
                    #expect(layout.list.minX < x || x == frame.minX)
                }
            }
        }
    }
}

@Test @MainActor func historyShortcutsAndLimitsPersistWithoutInterceptingPaste() {
    let domain = "history.settings." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let file = location()
    let toolkit = Toolkit(defaults: defaults, storageURL: file)
    let service = toolkit.clipboard
    #expect(toolkit.conflict(for: service.shortcut, replacing: TextCommand.layout.defaultShortcut) != nil)
    #expect(toolkit.conflict(for: .init(.command, key: 9), replacing: service.shortcut) != nil)
    service.shortcut = .init(.command, key: 9)
    #expect(service.shortcut == ClipboardService.defaultShortcut)
    service.shortcut = .init([.control, .option], key: 9)
    service.limit = 25
    service.ignored[notes.bundle] = notes.name
    let second = Toolkit(defaults: defaults, storageURL: file).clipboard
    #expect(second.limit == 25)
    #expect(second.shortcut == .init([.control, .option], key: 9))
    #expect(second.ignored[notes.bundle] == notes.name)
}

@Test @MainActor func onlyPickerUsesEntireQueryWhenNothingIsSelected() {
    _ = NSApplication.shared
    let field = NSTextView()
    let pair = LayoutPair([("g","п"), ("h","р"), ("b","и"), ("d","в"), ("t","е"), ("n","т")])
    field.string = "ghbdtn"
    field.setSelectedRange(.init(location: 6, length: 0))
    SelectionEditor.replaceLocal(in: field, using: .layout, layout: pair)
    #expect(field.string == "ghbdtn")
    SelectionEditor.replaceLocal(in: field, using: .layout, layout: pair, entireFieldIfEmpty: true)
    #expect(field.string == "привет")
    field.setSelectedRange(.init(location: 0, length: 3))
    SelectionEditor.replaceLocal(in: field, using: .letterCase, layout: pair, entireFieldIfEmpty: true)
    #expect(field.string == "ПРИвет")
    #expect(field.selectedRange() == .init(location: 0, length: 3))
}

@Test @MainActor func explicitCopyAndPlainPasteKeepSeparateFormats() async throws {
    let board = NSPasteboard.withUniqueName()
    let file = location()
    let domain = "local.simpletoolkit.actions." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    let access = Access(defaults: defaults, clipboardCheck: { true }, check: { true })
    let service = ClipboardService(defaults: defaults, access: access, editor: SelectionEditor(), storageURL: file, board: board)
    defer {
        service.setRunning(false)
        defaults.removePersistentDomain(forName: domain)
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
    let html = Data("<b>test</b>".utf8)
    let clip = ClipPayload(items: [[.init(type: "public.html", data: html),
                                    .init(type: "public.utf8-plain-text", data: Data("test".utf8))]])
    #expect(clip.unformatted == textClip("test"))
    #expect(ClipPayload(items: [[.init(type: "public.png", data: Data([128]))]]).unformatted == nil)
    #expect(!service.copy(clip))
    service.isEnabled = true
    service.setRunning(true)
    #expect(service.copy(clip))
    #expect(board.data(forType: .html) == html)
    #expect(board.string(forType: .string) == "test")
    #expect(board.types?.contains(.init("org.nspasteboard.TransientType")) == false)
    service.checkForChanges(source: notes)
    await service.flush()
    #expect(try await service.store.rows().isEmpty)
}

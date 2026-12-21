import AppKit
import Testing
@testable import SimpleToolkit

@MainActor
private func temporaryDefaults(_ body: (UserDefaults) -> Void) {
    let name = "local.simpletoolkit.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    body(defaults)
}

@Test @MainActor func themePersistsAndUnknownValuesFollowSystem() {
    temporaryDefaults { defaults in
        let access = Access(defaults: defaults, clipboardCheck: { false }, check: { false })
        let toolkit = Toolkit(defaults: defaults, access: access)
        #expect(toolkit.theme == .system)
        #expect(toolkit.theme.appearance == nil)
        for theme in [AppTheme.dark, .light, .system] {
            toolkit.theme = theme
            let reopened = Toolkit(defaults: defaults, access: access)
            #expect(reopened.theme == theme)
        }
        defaults.set("other", forKey: "appearance")
        #expect(toolkit.theme == .system)
    }
}

@Test @MainActor func historySearchAcceptsKeysWithoutActivatingItsApp() {
    _ = NSApplication.shared
    let search = HistoryPanel(interactive: true)
    let preview = HistoryPanel(interactive: false)
    #expect(search.canBecomeKey && !search.canBecomeMain && !search.becomesKeyOnlyIfNeeded)
    #expect(!preview.canBecomeMain)
    #expect(search.styleMask.contains(.nonactivatingPanel))
    #expect(!preview.canBecomeKey && preview.styleMask.contains(.nonactivatingPanel))
    #expect(Brand.menuIcon().isTemplate)
    if #available(macOS 26, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
        #expect(search.contentView is NSGlassEffectView)
    }
}

@Test func oneShortcutPerPressAcrossFocusChanges() {
    let shortcut = Shortcut([.command, .shift], key: 9)
    var presses = ShortcutPresses()
    for i in 0..<100 {
        let t = Double(i) * 0.1
        let count = UInt32(i)
        let down = presses.press(shortcut, time: t, releases: count)
        let duplicate = presses.press(shortcut, time: t + 0.001, releases: count)
        let autoRepeat = presses.press(shortcut, time: t + 0.06, releases: count)
        #expect(down && !duplicate && !autoRepeat)
        // Every other release happens in another application.
        if i.isMultiple(of: 2) { presses.release(key: 9) }
    }
}

@Test @MainActor func manualLaunchOpensSettingsAndServicesStayInTheBackground() {
    temporaryDefaults { defaults in
        let access = Access(defaults: defaults, clipboardCheck: { false }, check: { false })
        let toolkit = Toolkit(defaults: defaults, access: access)
        #expect(toolkit.runsInBackground)
        #expect(!toolkit.showsWindowOnLaunch(atLogin: true, defaultLaunch: true))
        #expect(!toolkit.showsWindowOnLaunch(atLogin: true, defaultLaunch: false))
        #expect(toolkit.showsWindowOnLaunch(atLogin: false, defaultLaunch: true))
        #expect(!toolkit.showsWindowOnLaunch(atLogin: false, defaultLaunch: false))
        toolkit.runsInBackground = false
        let reopened = Toolkit(defaults: defaults, access: access)
        #expect(!reopened.runsInBackground)
        #expect(reopened.showsWindowOnLaunch(atLogin: true, defaultLaunch: false))
        #expect(reopened.showsWindowOnLaunch(atLogin: false, defaultLaunch: true))
        #expect(!reopened.showsWindowOnLaunch(atLogin: false, defaultLaunch: false))
        reopened.runsInBackground = true
        #expect(toolkit.runsInBackground)
        #expect(!toolkit.clipboard.isEnabled)
    }
}

@Test @MainActor func macLayout() {
    temporaryDefaults { defaults in
        let layouts = KeyboardLayouts(defaults: defaults)
        layouts.select("ABC", firstSlot: true)
        layouts.select("Russian", firstSlot: false)
        let pair = layouts.currentPair()
        #expect(pair.convert("ghbdtn") == "привет")
        #expect(pair.convert("руддщ") == "hello")
        #expect(pair.convert("Ghbdtn^ vbh!") == "Привет, мир!")
        #expect(pair.convert("Привет, мир!") == "Ghbdtn^ vbh!")
        #expect(pair.convert("qwertyuiop[]\\asdfghjkl;'zxcvbnm,.") == "йцукенгшщзхъёфывапролджэячсмитьбю")
        #expect(pair.convert("ЯЁЮ") == "Z|>")
        #expect(pair.convert("ghbdtn руддщ\t🙂 123\n中") == "привет hello\t🙂 123\n中")
        #expect(pair.convert("") == "")
    }
}

@Test @MainActor func pcLayout() {
    temporaryDefaults { defaults in
        let layouts = KeyboardLayouts(defaults: defaults)
        layouts.select("ABC", firstSlot: true)
        layouts.select("RussianWin", firstSlot: false)
        let pair = layouts.currentPair()
        #expect(pair.convert("Ghbdtn? vbh/") == "Привет, мир.")
        #expect(pair.convert("Ёж") == "~;")
        #expect(pair.convert("`~") == "ёЁ")
    }
}

@Test @MainActor func languageChoicesPersistAndSwap() {
    temporaryDefaults { defaults in
        let layouts = KeyboardLayouts(defaults: defaults)
        layouts.select("ABC", firstSlot: true)
        layouts.select("Byelorussian", firstSlot: false)
        let pair = layouts.currentPair()
        #expect(pair.convert("ghsdbn") == "прывіт")
        #expect(pair.convert("прывітанне") == "ghsdbnfyyt")
        layouts.select("Byelorussian", firstSlot: true)
        let saved = KeyboardLayouts(defaults: defaults)
        #expect(saved.first == "Byelorussian")
        #expect(saved.second == "ABC")
        saved.select("Unknown", firstSlot: true)
        #expect(saved.first == "Byelorussian")
    }
}

@Test func ambiguousPunctuationUsesActiveSource() {
    let keys: [(Character, Character)] = [("a","ф"), (".","ю"), ("/",".")]
    #expect(LayoutPair(keys).convert(".") == "ю")
    #expect(LayoutPair(keys, preferSecond: true).convert(".") == "/")
    #expect(LayoutPair(keys, preferSecond: true).convert("a.") == "фю")
}

@Test func letterCase() {
    let layout = LayoutPair([])
    let command = TextCommand.letterCase
    #expect(command.apply(to: "Hello, Мир! 👋", layout: layout) == "HELLO, МИР! 👋")
    #expect(command.apply(to: "ЁЖ И ABC", layout: layout) == "ёж и abc")
    #expect(command.apply(to: "Straße", layout: layout) == "STRASSE")
    #expect(command.apply(to: "123 -- 😌", layout: layout) == "123 -- 😌")
}

@Test func modifiersFireOnceOnLastRelease() {
    var gesture = ModifierGesture()
    for flags: Modifiers in [.command, [.command, .control], [.control, .option, .command], [.option, .command], .option] {
        #expect(gesture.update(flags, time: 0.1, inputCounter: 1) == nil)
    }
    #expect(gesture.update([], time: 0.2, inputCounter: 1) == TextCommand.layout.defaultShortcut.modifiers)
    #expect(gesture.update([], time: 0.3, inputCounter: 1) == nil)
    _ = gesture.update([.shift, .command, .option], time: 1, inputCounter: 2)
    #expect(gesture.update([], time: 2, inputCounter: 2) == TextCommand.letterCase.defaultShortcut.modifiers)
}

@Test func rejectsTypingDragsAndIncompleteChords() {
    var gesture = ModifierGesture()
    let flags: Modifiers = [.option, .control, .command]
    _ = gesture.update(flags, time: 0, inputCounter: 20)
    #expect(gesture.update([], time: 0.1, inputCounter: 21) == nil)
    _ = gesture.update(flags, time: 1, inputCounter: 21)
    #expect(gesture.update([], time: 4, inputCounter: 21) == nil)
    _ = gesture.update(flags, time: 5, inputCounter: 21)
    gesture.cancel()
    #expect(gesture.update([], time: 5.1, inputCounter: 21) == nil)
    _ = gesture.update([.control, .option], time: 6, inputCounter: 22)
    _ = gesture.update(.control, time: 6.1, inputCounter: 22)
    _ = gesture.update([.control, .command], time: 6.2, inputCounter: 22)
    #expect(gesture.update([], time: 6.3, inputCounter: 22) == nil)
}

@Test func validatesShortcuts() {
    #expect(Shortcut(.command).validationError != nil)
    #expect(Shortcut(.shift, key: 12).validationError != nil)
    #expect(Shortcut(.command, key: 12).validationError != nil)
    #expect(Shortcut([.control, .shift], key: 88).validationError == nil)
    #expect(Shortcut([.option, .command], key: 8).label == "⌥ ⌘ C")
    #expect(Shortcut([.command, .option]).validationError == nil)
}

@Test @MainActor func settingsAndConflicts() {
    temporaryDefaults { defaults in
        let toolkit = Toolkit(defaults: defaults)
        let service = toolkit.services[0] as! TextService
        #expect(service.isEnabled)
        #expect(service.enabled(.letterCase))
        service.setEnabled(false, for: .letterCase)
        service.isEnabled = false
        let custom = Shortcut([.control, .shift], key: 9)
        service.setShortcut(custom, for: .layout)
        let copy = TextService(defaults: defaults)
        #expect(!copy.isEnabled)
        #expect(!copy.enabled(.letterCase))
        #expect(copy.enabled(.layout))
        #expect(copy.shortcut(.layout) == custom)
        #expect(toolkit.conflict(for: custom, replacing: service.shortcut(.letterCase)) != nil)
        #expect(toolkit.conflict(for: custom, replacing: custom) == nil)
        copy.restoreShortcuts()
        #expect(service.shortcut(.layout) == TextCommand.layout.defaultShortcut)
        #expect(!service.enabled(.letterCase))
    }
}

@Test @MainActor func selectionAndUnicodeLength() {
    _ = NSApplication.shared
    let field = NSTextView()
    field.string = "🏠 Straße!"
    field.setSelectedRange(NSRange(location: 3, length: 6))
    SelectionEditor.replaceLocal(in: field, using: .letterCase, layout: LayoutPair([]))
    #expect(field.string == "🏠 STRASSE!")
    #expect(field.selectedRange() == NSRange(location: 3, length: 7))
    field.setSelectedRange(NSRange(location: 0, length: 0))
    SelectionEditor.replaceLocal(in: field, using: .letterCase, layout: LayoutPair([]))
    #expect(field.string == "🏠 STRASSE!")
    field.selectAll(nil)
    field.isEditable = false
    SelectionEditor.replaceLocal(in: field, using: .letterCase, layout: LayoutPair([]))
    #expect(field.string == "🏠 STRASSE!")
}

@Test @MainActor func privatePasteboardRestoration() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let item = NSPasteboardItem()
    item.setString("Before", forType: .string)
    item.setData(Data([0, 1, 2]), forType: .rtf)
    board.writeObjects([item])
    let paste = TemporaryPaste(board: board)
    #expect(!paste.prepare("Unselected") { false })
    #expect(board.string(forType: .string) == "Before")
    #expect(paste.prepare("During") { true })
    #expect(board.string(forType: .string) == "During")
    paste.restore()
    #expect(board.string(forType: .string) == "Before")
    #expect(board.data(forType: .rtf) == Data([0, 1, 2]))
    #expect(paste.prepare("During") { true })
    board.clearContents()
    board.setString("New user copy", forType: .string)
    paste.restore()
    #expect(board.string(forType: .string) == "New user copy")
}

@Test @MainActor func typingBeforeShortcutDoesNotCancelIt() {
    var gesture = ModifierGesture()
    for _ in "ghbdtn" { gesture.cancel() }
    let inputs: [(NSEvent.ModifierFlags, UInt16)] = [
        (.control, 59), ([.control, .option], 58), ([.control, .option, .command], 55),
        ([.control, .command], 58), (.control, 55), ([], 59)
    ]
    var results: [Modifiers] = []
    for (index, input) in inputs.enumerated() {
        let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: input.0,
                                    timestamp: Double(index) * 0.02, windowNumber: 0, context: nil,
                                    characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                    keyCode: input.1)!
        if let chord = gesture.receive(event) { results.append(chord) }
    }
    #expect(results == [TextCommand.layout.defaultShortcut.modifiers])
}

@Test @MainActor func protectedPasteboardIsNotOverwritten() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let item = NSPasteboardItem()
    item.setString("Before", forType: .string)
    item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
    board.writeObjects([item])
    let paste = TemporaryPaste(board: board)
    #expect(!paste.prepare("During") { true })
    #expect(board.string(forType: .string) == "Before")
}

@Test @MainActor func accessGatesServicesAndHidesGrantedPermissions() {
    temporaryDefaults { defaults in
        var allowed = false
        let access = Access(defaults: defaults, check: { allowed })
        let toolkit = Toolkit(defaults: defaults, access: access)
        var transitions = 0
        access.onChange = { transitions += 1 }
        #expect(toolkit.needsAccess && toolkit.showAccessGroup)
        allowed = true
        access.settingsClosed()
        #expect(!toolkit.needsAccess && !toolkit.showAccessGroup)
        #expect(toolkit.isActive(toolkit.services[0]))
        #expect(!toolkit.isActive(toolkit.clipboard))
        access.refresh()
        #expect(transitions == 1)
        allowed = false
        access.refresh()
        #expect(transitions == 2)
        #expect(toolkit.needsAccess && toolkit.showAccessGroup)
        #expect(!toolkit.isActive(toolkit.services[0]))
        #expect(toolkit.showAccessGroup)
    }
}

@Test @MainActor func screenRequestRetriesAfterAnOldBuildOrRemovedPermission() async {
    let name = "local.simpletoolkit.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(true, forKey: "access.screen.requested")
    var requests = 0, probes = 0, settings = 0
    var granted = false
    let access = Access(defaults: defaults, clipboardCheck: { true }, screenCheck: { granted },
                        screenRequest: { requests += 1; return false },
                        screenProbe: { probes += 1; return probes == 2 },
                        openScreenSettings: { settings += 1 }, check: { false })
    let missing = await access.report()
    #expect(!missing.screen && requests == 0 && probes == 0)
    access.requestScreen()
    access.requestScreen()
    #expect(requests == 1 && settings == 0)
    await access.pendingScreenRequest?.value
    access.settingsClosed()
    #expect(probes == 1 && settings == 1 && !access.screen)
    access.requestScreen()
    granted = true
    await access.pendingScreenRequest?.value
    access.settingsClosed()
    access.requestScreen()
    #expect(access.screen && requests == 2 && probes == 2 && settings == 1)
}

@Test @MainActor func permissionReportChecksUsableAccessSeparately() async {
    let access = Access(clipboardCheck: { true }, screenCheck: { true }, screenProbe: { false }, check: { true })
    let report = await access.report(postCheck: { false })
    #expect(report.accessibility && !report.postEvents)
    #expect(report.screen && !report.displays)
}

@Test @MainActor func screenApprovalCanRestartTheAppBeforeTheServiceStarts() {
    temporaryDefaults { defaults in
        let denied = Access(defaults: defaults, clipboardCheck: { true }, screenCheck: { false },
                            screenRequest: { true }, screenProbe: { false }, check: { true })
        let first = Toolkit(defaults: defaults, access: denied)
        first.setEnabled(true, for: first.ruler)
        #expect(!first.isActive(first.ruler))
        denied.settingsClosed()
        first.shutDown()
        let granted = Access(defaults: defaults, clipboardCheck: { true }, screenCheck: { true }, check: { true })
        let next = Toolkit(defaults: defaults, access: granted)
        next.changed()
        #expect(next.isActive(next.ruler))
        #expect(!next.isActive(next.windows))
        #expect(defaults.object(forKey: "access.pendingServices") == nil)
        next.shutDown()
    }
}

@Test func usesEditorCapabilitiesOnly() {
    let empty = NSRange(location: 3, length: 0)
    let selected = NSRange(location: 3, length: 6)
    #expect(SelectionSource(text: "ghbdtn", range: selected, canPaste: true) == .readable("ghbdtn"))
    #expect(SelectionSource(text: "ghbdtn", range: nil, canPaste: true) == .readable("ghbdtn"))
    #expect(SelectionSource(text: nil, range: empty, canPaste: true) == .skip)
    #expect(SelectionSource(text: "", range: nil, canPaste: true) == .skip)
    #expect(SelectionSource(text: nil, range: selected, canPaste: true) == .copy)
    #expect(SelectionSource(text: nil, range: nil, canPaste: true) == .copy)
    #expect(SelectionSource(text: nil, range: nil, canPaste: false) == .skip)
}

@Test @MainActor func copyFallbackUsesOnlyNewTextAndRestoresOriginal() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("Before", forType: .string)
    var pasted = ""
    var keys: [UInt16] = []
    let paste = TemporaryPaste(board: board) { pid, code in
        #expect(pid == 42)
        keys.append(code)
        if code == 8 {
            board.clearContents()
            board.setString("ghbdtn", forType: .string)
        } else if code == 9 { pasted = board.string(forType: .string) ?? "" }
        return true
    }
    paste.copyAndReplace(in: 42, stillSelected: { true }) { $0 == "ghbdtn" ? "привет" : "incorrect" }
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(350))
    while keys.count < 2 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(keys == [8, 9])
    #expect(pasted == "привет")
    try await Task.sleep(for: .milliseconds(350))
    #expect(board.string(forType: .string) == "Before")
}

@Test @MainActor func emptyCopyAndFocusLossNeverPaste() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("unrelated", forType: .string)
    var sent: [UInt16] = []
    let paste = TemporaryPaste(board: board) { _, code in sent.append(code); return true }
    paste.copyAndReplace(in: 42, stillSelected: { true }) { $0.uppercased() }
    try await Task.sleep(for: .milliseconds(390))
    #expect(sent == [8])
    #expect(board.string(forType: .string) == "unrelated")
    var current = true
    let other = TemporaryPaste(board: board) { _, code in
        sent.append(code)
        current = false
        board.clearContents()
        board.setString("independent copy", forType: .string)
        return true
    }
    other.copyAndReplace(in: 42, stillSelected: { current }) { $0.uppercased() }
    try await Task.sleep(for: .milliseconds(90))
    #expect(sent == [8, 8])
    #expect(board.string(forType: .string) == "independent copy")
}

@Test func acknowledgedButIgnoredSelectionWriteRequiresVerification() {
    let selected = NSRange(location: 3, length: 6)
    let input = SelectionSource.readable("ghbdtn")
    func disposition(_ status: AXError, _ range: NSRange?, _ text: String?) -> SelectionWrite {
        SelectionWrite.resolve(status: status, original: input, range: selected,
                               observedRange: range, observedText: text)
    }
    #expect(disposition(.success, selected, "ghbdtn") == .verify)
    #expect(disposition(.success, selected, "привет") == .applied)
    #expect(disposition(.success, NSRange(location: 9, length: 0), "") == .applied)
    #expect(disposition(.success, NSRange(location: 12, length: 6), "ghbdtn") == .applied)
    #expect(disposition(.cannotComplete, selected, "ghbdtn") == .uncertain)
    #expect(disposition(.attributeUnsupported, selected, "ghbdtn") == .unavailable)
    #expect(SelectionWrite.resolve(status: .success, original: input, range: nil,
                                   observedRange: nil, observedText: "ghbdtn") == .verify)
}

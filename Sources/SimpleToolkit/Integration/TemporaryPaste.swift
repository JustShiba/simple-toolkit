import AppKit
import Carbon.HIToolbox

/// Short-lived replacement shared by text commands and history insertion.
/// Never publish an intermediate item to Universal Clipboard.
@MainActor
final class TemporaryPaste {
    typealias SendKey = (pid_t, UInt16) -> Bool
    private typealias Snapshot = [NSPasteboardItem]

    var didRestore: ((Int) -> Void)?
    var isTemporary: Bool { waitForCopy != nil || pending?.revision == board.changeCount }

    private let board: NSPasteboard
    private let send: SendKey
    private var pending: (revision: Int, items: Snapshot)?
    private var waitForCopy: Task<Void, Never>?
    private var restoreLater: Task<Void, Never>?
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    init(board: NSPasteboard = .general, send: SendKey? = nil) {
        self.board = board
        self.send = send ?? { pid, key in
            guard let (down, up) = Self.commandEvents(key),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !IsSecureEventInputEnabled() else { return false }
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
            return true
        }
    }

    static func commandEvents(_ key: UInt16) -> (CGEvent, CGEvent)? {
        let layout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        let code = layout.map { KeyboardLayouts.commandKey(key, in: $0) } ?? key
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return nil }
        source.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitSystemDefinedEvents],
                                                         state: .eventSuppressionStateSuppressionInterval)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return nil }
        // Some editors also check which physical Command key is held.
        down.flags = [.maskCommand, CGEventFlags(rawValue: UInt64(NX_DEVICELCMDKEYMASK))]
        up.flags = down.flags
        return (down, up)
    }

    /// Keep all selected formats and the user's most recent copy independent.
    @discardableResult
    func insert(_ clip: ClipPayload, into pid: pid_t, stillSelected: () -> Bool) -> Bool {
        guard pending == nil, waitForCopy == nil, !clip.items.isEmpty else { return false }
        let revision = board.changeCount
        guard let original = snapshot() else { return false }
        guard let result = clip.pasteboardItems(temporary: true) else { return false }
        guard stillSelected(), board.changeCount == revision else { return false }
        board.prepareForNewContents(with: .currentHostOnly)
        let success = board.writeObjects(result)
        pending = (board.changeCount, original)
        guard success else { restore(); return false }
        return paste(into: pid, stillSelected: stillSelected)
    }

    /// The selection is readable but not writable through Accessibility.
    func insert(_ text: String, into pid: pid_t, stillSelected: () -> Bool) {
        guard prepare(text, stillSelected: stillSelected) else { CommandTrace.stage("paste preparation blocked"); return }
        paste(into: pid, stillSelected: stillSelected)
    }

    /// Maccy-style paste after the selected item has already been copied to
    /// the system pasteboard. Leave that copy available to the user.
    @discardableResult
    func pasteCurrent(into pid: pid_t, stillSelected: () -> Bool) -> Bool {
        // A new explicit copy supersedes a still-pending temporary paste.
        // Its old restore task must neither block nor overwrite the new item.
        if let pending, pending.revision != board.changeCount { restore() }
        guard pending == nil, waitForCopy == nil, stillSelected() else { return false }
        return send(pid, UInt16(kVK_ANSI_V))
    }

    /// A custom editor may expose only the focus or selection range. Ask
    /// that editor to copy, never treating pre-existing clipboard text as input.
    func copyAndReplace(in pid: pid_t, stillSelected: @escaping () -> Bool,
                        transform: @escaping (String) -> String) {
        guard pending == nil, waitForCopy == nil else { return }
        let revision = board.changeCount
        guard let original = snapshot(), stillSelected(), board.changeCount == revision else {
            CommandTrace.stage("copy preparation blocked"); return
        }
        let clicks = Self.clickCount
        let keys = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        // Start the deadline before posting. A busy main thread must never
        // extend the window into a later unrelated clipboard change.
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
        guard send(pid, UInt16(kVK_ANSI_C)) else { return }
        CommandTrace.stage("copy sent")
        waitForCopy = Task { [weak self] in
            guard let self else { return }
            defer { self.waitForCopy = nil }
            while ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard ContinuousClock.now < deadline else { CommandTrace.stage("copy timeout"); return }
                let current = self.board.changeCount
                // Allow the single synthetic C. Never use a subsequent user copy.
                guard Self.clickCount == clicks,
                      CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) &- keys <= 1
                else { return }
                guard current != revision else { continue }
                CommandTrace.stage("copy received")
                guard stillSelected(), self.board.types?.contains(Self.concealed) != true,
                      self.board.changeCount == current else { return }
                self.pending = (current, original)
                guard let copied = self.board.string(forType: .string), !copied.isEmpty,
                      self.board.changeCount == current else { self.restore(); return }
                let result = transform(copied)
                guard result != copied, stillSelected() else { self.restore(); return }
                guard self.write(result, replacing: current, original: original) else { return }
                self.paste(into: pid, stillSelected: stillSelected)
                return
            }
        }
    }

    private static var clickCount: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
            &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
    }

    @discardableResult
    private func paste(into pid: pid_t, stillSelected: () -> Bool) -> Bool {
        guard stillSelected(), board.changeCount == pending?.revision,
              send(pid, UInt16(kVK_ANSI_V)) else { restore(); return false }
        CommandTrace.stage("paste sent")
        restoreLater = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.restore()
        }
        return true
    }

    func prepare(_ text: String, stillSelected: () -> Bool) -> Bool {
        guard pending == nil, waitForCopy == nil else { return false }
        let revision = board.changeCount
        guard let original = snapshot(), stillSelected() else { return false }
        return write(text, replacing: revision, original: original)
    }

    private func write(_ text: String, replacing revision: Int, original: Snapshot) -> Bool {
        guard board.changeCount == revision else { pending = nil; return false }
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        board.prepareForNewContents(with: .currentHostOnly)
        let success = board.writeObjects([item])
        pending = (board.changeCount, original)
        if !success { restore() }
        return success
    }

    func restore() {
        waitForCopy?.cancel()
        restoreLater?.cancel()
        restoreLater = nil
        guard let pending else { return }
        self.pending = nil
        guard board.changeCount == pending.revision else { return }
        board.prepareForNewContents(with: .currentHostOnly)
        if !pending.items.isEmpty { board.writeObjects(pending.items) }
        didRestore?(board.changeCount)
    }

    private func snapshot(maxBytes: Int = 64 * 1024 * 1024) -> Snapshot? {
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny { return nil }
        guard let contents = board.pasteboardItems else {
            return board.types?.isEmpty == true ? [] : nil
        }
        if contents.isEmpty, board.types?.isEmpty != true { return nil }
        var saved: Snapshot = []
        var remaining = maxBytes
        for item in contents {
            let copy = NSPasteboardItem()
            guard !item.types.isEmpty, !item.types.contains(Self.concealed) else { return nil }
            for type in item.types {
                // AppKit sometimes advertises an extra, synthesized UTF-16
                // flavor without backing data. It is recreated from .string.
                guard let data = item.data(forType: type) else {
                    if type.rawValue == "public.utf16-external-plain-text", item.types.contains(.string) { continue }
                    return nil
                }
                guard data.count <= remaining, copy.setData(data, forType: type) else { return nil }
                remaining -= data.count
            }
            saved.append(copy)
        }
        return saved
    }
}

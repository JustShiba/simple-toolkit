import AppKit
import Carbon.HIToolbox

@MainActor
final class SelectionEditor {
    private var paste: TemporaryPaste?
    var handleLocalCommand: ((TextCommand, LayoutPair) -> Bool)?
    var beforeTemporaryCopy: (() -> Void)?
    var onClipboardRestored: ((Int) -> Void)?
    var isTemporaryClipboard: Bool { paste?.isTemporary == true }

    func pasteHistory(_ payload: ClipPayload, to pid: pid_t) -> Bool {
        let focused = {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
        }
        guard focused() else { return false }
        if pid != getpid(), let field = FocusedSelection.focusedElement(pid), !field.isSafeField { return false }
        return clipboard.insert(payload, into: pid, stillSelected: focused)
    }

    func pasteCopiedHistory(to pid: pid_t) -> Bool {
        let focused = {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
        }
        guard focused() else { return false }
        // History text is already on the system pasteboard. Match Maccy's
        // normal paste path and let the target app handle Cmd+V. Querying its
        // Accessibility focus here is slow and unreliable in custom editors.
        return clipboard.pasteCurrent(into: pid, stillSelected: focused)
    }

    func replaceSelection(using command: TextCommand, layout: LayoutPair) {
        // Keep commands in the search field even during an activation change.
        if handleLocalCommand?(command, layout) == true { return }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        if pid == getpid() {
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            Self.replaceLocal(in: editor, using: command, layout: layout)
            return
        }

        guard AXIsProcessTrusted() else { CommandTrace.stage("permission missing"); return }
        guard !IsSecureEventInputEnabled(), let target = FocusedSelection(pid: pid) else {
            CommandTrace.stage("protected field or multiple selection")
            return
        }

        let transform: (String) -> String = { command.apply(to: $0, layout: layout) }
        switch target.selection {
        case .readable(let text):
            let result = transform(text)
            guard result != text else { CommandTrace.stage("unchanged conversion"); return }
            guard target.isCurrent else { CommandTrace.stage("selection changed"); return }
            switch target.replace(with: result) {
            case .applied, .uncertain:
                return
            case .unavailable:
                guard target.canPaste else { CommandTrace.stage("read-only"); return }
                beforeTemporaryCopy?()
                clipboard.insert(result, into: pid) { target.isCurrent }
            case .verify:
                // Some editors acknowledge AXSelectedText but do not modify
                // the selection. Only retry if the original text is still selected.
                let input = ModifierGesture.interactionCounter
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.075) { [weak self] in
                    guard let self, target.canPaste, input == ModifierGesture.interactionCounter,
                          AXIsProcessTrusted(), target.isCurrent else { return }
                    CommandTrace.stage("unchanged AX selection, retry by paste")
                    self.beforeTemporaryCopy?()
                    self.clipboard.insert(result, into: pid) { target.isCurrent }
                }
            }
        case .copy:
            CommandTrace.stage("copy fallback")
            beforeTemporaryCopy?()
            clipboard.copyAndReplace(in: pid, stillSelected: { target.isCurrent }, transform: transform)
        case .skip:
            CommandTrace.stage("no selection or read-only")
            return
        }
    }

    private var clipboard: TemporaryPaste {
        if let paste { return paste }
        let created = TemporaryPaste()
        created.didRestore = { [weak self] in self?.onClipboardRestored?($0) }
        paste = created
        return created
    }

    static func replaceLocal(in editor: NSTextView, using command: TextCommand, layout: LayoutPair,
                             entireFieldIfEmpty: Bool = false) {
        guard editor.isEditable, !(editor.delegate is NSSecureTextField),
              editor.selectedRanges.count == 1 else { return }
        let contents = editor.string as NSString
        var range = editor.selectedRange()
        if entireFieldIfEmpty && range.length == 0 { range = NSRange(location: 0, length: contents.length) }
        guard range.length > 0, range.location != NSNotFound, NSMaxRange(range) <= contents.length else { return }
        let selected = contents.substring(with: range)
        let result = command.apply(to: selected, layout: layout)
        guard result != selected else { return }
        editor.insertText(result, replacementRange: range)
        let newRange = NSRange(location: range.location, length: result.utf16.count)
        if NSMaxRange(newRange) <= (editor.string as NSString).length,
           (editor.string as NSString).substring(with: newRange) == result {
            editor.setSelectedRange(newRange)
        }
    }

    func finishPendingPaste() { paste?.restore() }
}

/// Decide by field capabilities, never by application or website name.
enum SelectionSource: Equatable {
    case readable(String)
    case copy
    case skip

    init(text: String?, range: NSRange?, canPaste: Bool) {
        if let text, !text.isEmpty {
            self = .readable(text)
        } else if !canPaste || range?.length == 0 || (text == "" && range == nil) {
            self = .skip
        } else {
            // Some editors provide a non-empty range without exposing the
            // string. Others expose neither and only implement Copy/Paste.
            self = .copy
        }
    }
}

/// A successful AX call may leave the original text selected. Distinguish it
/// from a completed edit and from an ambiguous timeout before retrying.
enum SelectionWrite: Equatable {
    case applied, unavailable, verify, uncertain

    static func resolve(status: AXError, original: SelectionSource, range: NSRange?,
                        observedRange: NSRange?, observedText: @autoclosure () -> String?) -> Self {
        guard status != .cannotComplete else { return .uncertain }
        guard status == .success else { return .unavailable }
        guard case .readable(let text) = original else { return .uncertain }
        guard let range else { return .verify }
        if observedRange == range && observedText() == text { return .verify }
        return .applied
    }
}

@MainActor
private struct FocusedSelection {
    let pid: pid_t
    let element: AXUIElement?
    let range: NSRange?
    let selection: SelectionSource
    let canPaste: Bool

    init?(pid: pid_t) {
        let element = Self.focusedElement(pid)
        guard element?.isSafeField != false else { return nil }
        if let ranges = element?.attribute(kAXSelectedTextRangesAttribute) as? [Any], ranges.count > 1 { return nil }
        self.pid = pid
        self.element = element
        range = element?.selectionRange
        // AX is optional in many custom text editors. An absent field or
        // unreported role must not block their standard Copy/Paste commands.
        canPaste = element?.permitsTextEditing ?? true
        selection = SelectionSource(text: element?.selectedText(in: range), range: range, canPaste: canPaste)
    }

    static func focusedElement(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        guard let object = app.attribute(kAXFocusedUIElementAttribute) ?? system.attribute(kAXFocusedUIElementAttribute),
              CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        let field = object as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(field, &owner) == .success, owner == pid else { return nil }
        AXUIElementSetMessagingTimeout(field, 0.3)
        return field
    }

    var isCurrent: Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !IsSecureEventInputEnabled() else { return false }
        let current = Self.focusedElement(pid)
        guard let element else { return current?.isSafeField != false && current?.permitsTextEditing != false }
        guard let focused = current, focused.isSafeField, focused.selectionRange == range else { return false }
        if case .readable(let text) = selection {
            // Certain providers recreate the AX object on every query.
            return focused.selectedText(in: range) == text
        }
        return CFEqual(focused, element)
    }

    func replace(with value: String) -> SelectionWrite {
        guard let element else { return .unavailable }
        // Do not assume a successful AX write just because the browser
        // exposes a selection. Use the supported editing command instead.
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable) == .success,
              writable.boolValue else { return .unavailable }
        let status = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, value as CFString)
        let observed = status == .success ? element.selectionRange : nil
        let result = SelectionWrite.resolve(status: status, original: selection, range: range,
                                            observedRange: observed, observedText: element.selectedText(in: range))
        if result == .applied, let range, let caret = observed, caret.length == 0,
           caret.location == range.location + value.utf16.count {
            var changed = CFRange(location: range.location, length: value.utf16.count)
            if let newRange = AXValueCreate(.cfRange, &changed) {
                AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, newRange)
            }
        }
        return result
    }
}

private extension AXUIElement {
    var isSafeField: Bool {
        attribute(kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole &&
            attribute("AXProtectedContent") as? Bool != true &&
            attribute(kAXEnabledAttribute) as? Bool != false
    }

    var permitsTextEditing: Bool {
        attribute("AXReadOnly") as? Bool != true && attribute("AXEditable") as? Bool != false
    }

    func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value
    }

    var selectionRange: NSRange? {
        guard let object = attribute(kAXSelectedTextRangeAttribute),
              CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(object as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func selectedText(in range: NSRange?) -> String? {
        let text = attribute(kAXSelectedTextAttribute) as? String
        if let text, !text.isEmpty { return text }
        guard let range, range.length > 0 else { return text }
        var selected = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &selected) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            self, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value
        ) == .success else { return nil }
        return value as? String
    }
}

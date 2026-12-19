import AppKit

@MainActor
final class Recorder {
    private let alert = NSAlert()
    private let display = Controls.label(L("Нажмите клавиши"), size: 20, weight: .medium)
    private let message = Controls.hint("")
    private var monitor: Any?
    private var gesture = ModifierGesture()
    private var candidate: Shortcut?
    private var usingKey = false

    func present(in window: NSWindow, title: String, current: Shortcut, toolkit: Toolkit,
                 requiresKey: Bool = false, save: @escaping (Shortcut) -> Void) {
        alert.messageText = title
        alert.informativeText = requiresKey ? L("Нажмите модификаторы и клавишу, затем отпустите.") : L("Нажмите новое сочетание и отпустите все клавиши. Можно использовать только модификаторы, например ⌃ ⌥ ⌘.")
        alert.addButton(withTitle: L("Сохранить"))
        alert.addButton(withTitle: L("Отмена"))
        alert.buttons[0].isEnabled = false
        alert.buttons[1].keyEquivalent = "\u{1B}"
        let panel = NSView(frame: NSRect(x: 0, y: 0, width: 310, height: 74))
        display.alignment = .center
        display.frame = NSRect(x: 0, y: 39, width: 310, height: 32)
        message.alignment = .center
        message.frame = NSRect(x: 0, y: 0, width: 310, height: 35)
        message.stringValue = L("Сейчас   ") + current.label
        panel.addSubview(display)
        panel.addSubview(message)
        alert.accessoryView = panel

        toolkit.shortcuts.stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self, NSApp.keyWindow == self.alert.window || event.window == self.alert.window else { return event }
            let flags = Modifiers(event.modifierFlags)
            if event.type == .keyDown {
                if event.keyCode == 53 || (flags.isEmpty && event.keyCode == 36 && self.candidate != nil) {
                    return event
                }
                if !event.isARepeat {
                    self.usingKey = !flags.isEmpty
                    self.choose(Shortcut(flags, key: event.keyCode), toolkit: toolkit, current: current)
                }
                return nil
            }

            let chord = self.gesture.receive(event)
            if flags.isEmpty {
                if !requiresKey, !self.usingKey, let chord {
                    self.choose(Shortcut(chord), toolkit: toolkit, current: current)
                }
                self.usingKey = false
            } else if !self.usingKey {
                self.candidate = nil
                self.alert.buttons[0].isEnabled = false
                self.display.stringValue = flags.symbols
                self.message.stringValue = L("Отпустите клавиши или добавьте ещё одну.")
            }
            return event
        }
        alert.beginSheetModal(for: window) { [self] response in
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if response == .alertFirstButtonReturn, let candidate { save(candidate) }
            toolkit.changed()
        }
    }

    private func choose(_ shortcut: Shortcut, toolkit: Toolkit, current: Shortcut) {
        let warning = toolkit.conflict(for: shortcut, replacing: current)
        display.stringValue = shortcut.label
        message.stringValue = warning ?? L("Нажмите «Сохранить» или введите другое сочетание.")
        message.textColor = warning == nil ? .secondaryLabelColor : .systemRed
        candidate = warning == nil ? shortcut : nil
        alert.buttons[0].isEnabled = candidate != nil
    }
}

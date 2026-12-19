import AppKit

struct Binding {
    let title: String
    let shortcut: Shortcut
    let enabled: Bool
    let perform: @MainActor () -> Void
}

@MainActor
protocol ToolkitService: AnyObject {
    var id: String { get }
    var title: String { get }
    var summary: String { get }
    var symbol: String { get }
    var isEnabled: Bool { get set }
    var needsAccessibility: Bool { get }
    var needsClipboard: Bool { get }
    var needsScreen: Bool { get }
    func setRunning(_ enabled: Bool)
    var bindings: [Binding] { get }
    func makeSettings(in window: ToolkitWindow) -> NSView
}

extension ToolkitService {
    var needsClipboard: Bool { false }
    var needsScreen: Bool { false }
    func setRunning(_ enabled: Bool) {}
}

/// All saved values are local preferences. A disabled service keeps its bindings
/// for later but contributes no active shortcuts to the shared listener.
@MainActor
final class TextService: ToolkitService {
    let id = "text"
    var title: String { L("Работа с текстом") }
    var summary: String { L("Смена раскладки и регистра выделенного текста") }
    let symbol = "keyboard"
    private let defaults: UserDefaults
    private let editing: SelectionEditor
    private(set) lazy var layouts = KeyboardLayouts(defaults: defaults)

    init(defaults: UserDefaults = .standard, editing: SelectionEditor = SelectionEditor()) {
        self.defaults = defaults
        self.editing = editing
    }

    var isEnabled: Bool {
        get { defaults.object(forKey: "text.enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "text.enabled") }
    }

    func enabled(_ command: TextCommand) -> Bool {
        defaults.object(forKey: key(command, "enabled")) as? Bool ?? true
    }

    func setEnabled(_ enabled: Bool, for command: TextCommand) {
        defaults.set(enabled, forKey: key(command, "enabled"))
    }

    func shortcut(_ command: TextCommand) -> Shortcut {
        guard let data = defaults.data(forKey: key(command, "shortcut")),
              let saved = try? JSONDecoder().decode(Shortcut.self, from: data),
              saved.validationError == nil else { return command.defaultShortcut }
        return saved
    }

    func setShortcut(_ shortcut: Shortcut, for command: TextCommand) {
        guard shortcut.validationError == nil else { return }
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: key(command, "shortcut"))
    }

    func restoreShortcuts() {
        for command in TextCommand.allCases {
            defaults.removeObject(forKey: key(command, "shortcut"))
        }
    }

    let needsAccessibility = true

    var bindings: [Binding] {
        TextCommand.allCases.map { command in
            Binding(title: command.title, shortcut: shortcut(command), enabled: enabled(command)) { [weak self] in
                guard let self, self.isEnabled, self.enabled(command) else { return }
                self.editing.replaceSelection(using: command, layout: command == .layout ? self.layouts.currentPair() : LayoutPair([]))
            }
        }
    }

    private func key(_ command: TextCommand, _ field: String) -> String {
        "text.\(command.rawValue).\(field)"
    }
}

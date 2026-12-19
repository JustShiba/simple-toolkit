import AppKit

@MainActor
class Utility: NSObject, ToolkitService {
    let defaults: UserDefaults
    let id: String
    private let titleKey: String
    private let summaryKey: String
    var title: String { L(titleKey) }
    var summary: String { L(summaryKey) }
    let symbol: String
    let needsAccessibility: Bool
    let needsScreen: Bool
    var notify: (() -> Void)?
    var bindings: [Binding] { [] }
    var isEnabled: Bool {
        get { defaults.bool(forKey: id + ".enabled") }
        set { defaults.set(newValue, forKey: id + ".enabled") }
    }

    init(_ defaults: UserDefaults, id: String, title: String, summary: String, symbol: String,
         accessibility: Bool = false, screen: Bool = false) {
        self.defaults = defaults
        self.id = id
        self.titleKey = title
        self.summaryKey = summary
        self.symbol = symbol
        self.needsAccessibility = accessibility
        self.needsScreen = screen
    }

    func setRunning(_ enabled: Bool) {}
    func makeSettings(in controller: ToolkitWindow) -> NSView { header(controller) }

    func header(_ controller: ToolkitWindow, title: String = L("Включить сервис")) -> NSView {
        var views = [Controls.group([Controls.row(title, help: id, controls: [controller.serviceToggle(self)])])]
        if !controller.toolkit.authorized(self) { views.append(controller.accessGroup(for: self)) }
        return controller.alwaysAvailable(Controls.column(views, spacing: 12))
    }

    func flag(_ name: String, _ fallback: Bool = false) -> Bool {
        defaults.object(forKey: id + "." + name) as? Bool ?? fallback
    }
    func toggle(_ name: String, _ label: String, default initial: Bool = false,
                change: (() -> Void)? = nil) -> NSView {
        let control = Toggle(label, on: flag(name, initial)) { [weak self] value in
            guard let self else { return }
            self.defaults.set(value, forKey: self.id + "." + name)
            change?()
        }
        return Controls.row(label, help: id + "." + name, controls: [control])
    }

    func choice(_ name: String, _ label: String, _ options: [(Int, String)], initial: Int,
                change: (() -> Void)? = nil) -> NSView {
        let key = id + "." + name
        let control = LayoutMenu(label, choices: options.map { (id: String($0.0), title: $0.1) },
                                 current: String(defaults.object(forKey: key) as? Int ?? initial)) { [weak self] value in
            self?.defaults.set(Int(value), forKey: key)
            change?()
        }
        return Controls.row(label, help: id + "." + name, controls: [control])
    }

    func shortcut(_ fallback: Shortcut) -> Shortcut {
        guard let data = defaults.data(forKey: id + ".shortcut"),
              let saved = try? JSONDecoder().decode(Shortcut.self, from: data),
              saved.validationError == nil, saved.key != nil else { return fallback }
        return saved
    }

    func shortcutRow(_ controller: ToolkitWindow) -> NSView {
        guard let action = bindings.first else { return NSView() }
        let current = action.shortcut
        let button = ActionButton(current.label) { [weak controller] in
            guard let controller, let window = controller.window else { return }
            Recorder().present(in: window, title: action.title, current: current, toolkit: controller.toolkit,
                               requiresKey: true) { [weak self] new in
                guard let self else { return }
                self.defaults.set(try? JSONEncoder().encode(new), forKey: self.id + ".shortcut")
            }
        }
        button.font = .systemFont(ofSize: 15, weight: .medium)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 94).isActive = true
        let busy = controller.toolkit.shortcuts.unavailable.contains(current)
        return Controls.row(action.title, help: id + ".shortcut", detail: busy ? L("Сочетание занято. Выберите другое.") : nil, controls: [button])
    }
}

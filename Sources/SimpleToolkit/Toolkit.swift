import AppKit

enum AppTheme: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: L("Системная")
        case .light: L("Светлая")
        case .dark: L("Тёмная")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
final class Toolkit {
    private let defaults: UserDefaults
    let services: [any ToolkitService]
    let shortcuts = ShortcutCenter()
    let access: Access
    let clipboard: ClipboardService
    let mouse: MouseService
    let ruler: RulerService
    let windows: WindowService
    let awake: AwakeService
    let stats: StatsService
    let images: ImageService
    let updates: UpdateChecker
    private let editor = SelectionEditor()
    private var waiting: Set<String> = [] {
        didSet {
            if waiting.isEmpty { defaults.removeObject(forKey: "access.pendingServices") }
            else { defaults.set(waiting.sorted(), forKey: "access.pendingServices") }
        }
    }
    private var screenAfterAccessibility: String?
    var onChange: (() -> Void)?
    var onLanguageChange: (() -> Void)?

    var language: AppLanguage {
        get { AppLanguage(rawValue: defaults.string(forKey: "interfaceLanguage") ?? "") ?? .system }
        set {
            defaults.set(newValue.rawValue, forKey: "interfaceLanguage")
            applyLanguage()
        }
    }

    func applyLanguage() {
        let old = Localization.current
        Localization.use(language)
        if old != Localization.current {
            clipboard.closeHistory()
            (services.first as? TextService)?.layouts.reload()
            stats.languageChanged()
            images.languageChanged()
            onLanguageChange?()
        }
        onChange?()
    }

    init(defaults: UserDefaults = .standard, access: Access? = nil, storageURL: URL? = nil) {
        self.defaults = defaults
        let access = access ?? Access(defaults: defaults)
        self.access = access
        clipboard = ClipboardService(defaults: defaults, access: access, editor: editor, storageURL: storageURL)
        mouse = MouseService(defaults: defaults, canUseAccessibility: { access.trusted })
        ruler = RulerService(defaults)
        windows = WindowService(defaults)
        awake = AwakeService(defaults)
        stats = StatsService(defaults)
        images = ImageService(defaults)
        updates = UpdateChecker(defaults: defaults)
        services = [TextService(defaults: defaults, editing: editor), clipboard, mouse, ruler, windows, awake, stats, images]
        // macOS may quit and reopen the app before the prompt completes.
        // Carry explicit requests across that restart, without prompting at login.
        if let pending = defaults.stringArray(forKey: "access.pendingServices") {
            waiting = Set(services.filter { $0.needsAccessibility || $0.needsScreen || $0.needsClipboard }
                .map(\.id)).intersection(pending)
            defaults.removeObject(forKey: "access.pendingServices")
        }
        for case let utility as Utility in services {
            utility.notify = { [weak self] in self?.changed() }
        }
        clipboard.imagesEnabled = { [weak self] in self?.images.isEnabled == true }
        clipboard.editImage = { [weak self] payload, enable in
            guard let self else { return }
            if enable { self.setEnabled(true, for: self.images) }
            self.images.openFromHistory(payload)
        }
        access.onChange = { [weak self] in self?.changed() }
    }

    var theme: AppTheme {
        get { AppTheme(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system }
        set {
            defaults.set(newValue.rawValue, forKey: "appearance")
            applyTheme()
        }
    }

    func applyTheme() {
        NSApp?.appearance = theme.appearance
    }

    var runsInBackground: Bool {
        get { defaults.object(forKey: "runInBackground") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "runInBackground") }
    }

    func showsWindowOnLaunch(atLogin: Bool, defaultLaunch: Bool) -> Bool {
        atLogin ? !runsInBackground : defaultLaunch
    }

    var needsAccess: Bool { !access.trusted && services.contains(where: \.needsAccessibility) }
    var needsClipboardAccess: Bool {
        !access.canReadClipboard && (clipboard.isEnabled || waiting.contains(clipboard.id))
    }
    var needsScreenAccess: Bool {
        !access.screen && services.contains { $0.needsScreen && ($0.isEnabled || waiting.contains($0.id)) }
    }
    var showAccessGroup: Bool { needsAccess || needsClipboardAccess || needsScreenAccess }

    func authorized(_ service: any ToolkitService) -> Bool {
        (!service.needsAccessibility || access.trusted) && (!service.needsClipboard || access.canReadClipboard) && (!service.needsScreen || access.screen)
    }

    // Saved intent survives an OS permission change. UI, menu, keyboard and
    // background collection all use the same effective state.
    func isActive(_ service: any ToolkitService) -> Bool {
        service.isEnabled && authorized(service)
    }

    func setEnabled(_ enabled: Bool, for service: any ToolkitService) {
        access.refresh()
        if enabled && !authorized(service) {
            waiting.insert(service.id)
            changed()
            if service.needsAccessibility && !access.trusted {
                if service.needsScreen && !access.screen { screenAfterAccessibility = service.id }
                access.request()
            }
            else if service.needsScreen && !access.screen { access.requestScreen() }
            else { access.requestClipboard() }
            return
        }
        waiting.remove(service.id)
        if screenAfterAccessibility == service.id { screenAfterAccessibility = nil }
        service.isEnabled = enabled
        changed()
    }

    func changed() {
        // Windows & Dock needs both grants. Continue the user's enable action
        // once, even if they approved the first prompt in System Settings.
        if access.trusted, let pending = screenAfterAccessibility {
            screenAfterAccessibility = nil
            if waiting.contains(pending), !access.screen { access.requestScreen() }
        }
        for service in services where waiting.contains(service.id) && authorized(service) {
            waiting.remove(service.id)
            service.isEnabled = true
        }
        for service in services { service.setRunning(isActive(service)) }
        let bindings = services.filter { isActive($0) }.flatMap(\.bindings)
        shortcuts.configure(bindings, global: access.trusted || isActive(images) || isActive(ruler))
        onChange?()
    }

    func conflict(for shortcut: Shortcut, replacing old: Shortcut) -> String? {
        if let message = shortcut.validationError { return message }
        if shortcut != old, let existing = services.flatMap(\.bindings).first(where: { $0.shortcut == shortcut }) {
            return L("Сочетание занято командой «%@».", String(describing: existing.title))
        }
        return nil
    }

    func shutDown() {
        updates.stop()
        shortcuts.stop()
        for service in services { service.setRunning(false) }
        editor.finishPendingPaste()
    }
}

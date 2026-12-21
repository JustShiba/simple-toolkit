import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let toolkit = Toolkit()
    private var controller: ToolkitWindow?
    private var statusItem: NSStatusItem?
    private var firstLaunch = true

    static func main() {
        let app = NSApplication.shared
        let delegate = autoreleasepool { AppDelegate() }
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        toolkit.applyLanguage()
        toolkit.onLanguageChange = { [weak self] in self?.installMainMenu() }
        NotificationCenter.default.addObserver(self, selector: #selector(localeChanged),
                                               name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        toolkit.applyTheme()
        installMainMenu()
        if let url = Bundle.main.url(forResource: "Fox", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = Brand.menuIcon()
        status.button?.toolTip = "Simple Toolkit"
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        statusItem = status
        toolkit.onChange = { [weak self] in self?.controller?.render() }
        toolkit.clipboard.openPreferences = { [weak self] in
            guard let self else { return }
            self.openWindow()
            self.controller?.showService(self.toolkit.clipboard)
        }
        NSApp.servicesProvider = toolkit.images
        if UserDefaults.standard.integer(forKey: "finderServiceRevision") < 2 {
            NSUpdateDynamicServices()
            UserDefaults.standard.set(2, forKey: "finderServiceRevision")
        }
        toolkit.stats.openSettings = { [weak self] in
            guard let self else { return }
            self.openWindow()
            self.controller?.showService(self.toolkit.stats)
            if NSApp.isHidden { NSApp.unhide(nil) }
            self.controller?.window?.makeKeyAndOrderFront(nil)
        }
        toolkit.images.openSettings = { [weak self] in
            guard let self else { return }
            self.openWindow()
            self.controller?.showService(self.toolkit.images)
        }
        toolkit.images.willPresent = { [weak self] in
            guard let self else { return }
            self.toolkit.clipboard.closeHistory()
            // An editor launched from another app must not also bring up settings.
            guard !NSRunningApplication.current.isActive, let settings = self.controller?.window,
                  settings.isVisible, !settings.isMiniaturized else { return }
            settings.orderOut(nil)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(settingsFocus(_:)),
                              name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(settingsFocus(_:)),
                              name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(sessionChanged(_:)), name: name, object: nil)
        }
        toolkit.changed()
        toolkit.updates.schedule()
        let login = Login.wasLaunchedAtLogin
        let regular = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if (regular || login) && toolkit.showsWindowOnLaunch(atLogin: login) { openWindow() }
        firstLaunch = false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A utility window can be key without requesting the settings window.
        if !firstLaunch && !toolkit.clipboard.isShowingHistory && !toolkit.windows.isSwitching &&
            !toolkit.ruler.isPresenting && !toolkit.images.isPresenting { openWindow() }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard toolkit.runsInBackground, controller != nil || toolkit.images.isPresenting,
              let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEQuitApplication),
              event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) == nil,
              let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock"
        else { return .terminateNow }
        // Finish processing Dock's request before changing activation policy.
        DispatchQueue.main.async { [weak self] in
            self?.toolkit.clipboard.closeHistory()
            self?.toolkit.images.hide()
            self?.controller?.window?.close()
        }
        return .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !toolkit.runsInBackground
    }

    @objc private func localeChanged() {
        if toolkit.language == .system { toolkit.applyLanguage() }
    }

    @objc private func sessionChanged(_ notification: Notification) {
        toolkit.mouse.engine.cancelMotion()
        toolkit.clipboard.sessionChanged(notification.name)
        toolkit.windows.close()
        toolkit.ruler.dismiss(returnFocus: false)
        toolkit.awake.check()
    }

    @objc private func settingsFocus(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if notification.name == NSWorkspace.didDeactivateApplicationNotification {
            toolkit.mouse.engine.cancelMotion()
            toolkit.clipboard.appLostFocus(app)
        }
        guard app.bundleIdentifier == "com.apple.systempreferences" else { return }
        if notification.name == NSWorkspace.didActivateApplicationNotification {
            toolkit.access.watchSettings()
        } else {
            toolkit.access.settingsClosed()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // AppKit can signal activation for a key nonactivating panel while
        // another process still owns the menu bar and the user's document.
        if !toolkit.clipboard.isShowingHistory { toolkit.access.refresh() }
        toolkit.shortcuts.resetGestures()
    }

    func applicationDidResignActive(_ notification: Notification) {
        toolkit.shortcuts.resetGestures()
    }

    func applicationWillTerminate(_ notification: Notification) {
        toolkit.shutDown()
    }

    @objc private func openWindow() {
        toolkit.clipboard.closeHistory()
        toolkit.access.refresh()
        if controller == nil {
            NSApp.setActivationPolicy(.regular)
            let newWindow = ToolkitWindow(toolkit: toolkit)
            newWindow.onClose = { [weak self] in
                guard let self else { return }
                self.controller = nil
                guard self.toolkit.runsInBackground else { return }
                NSApp.setActivationPolicy(.accessory)
                // Let AppKit drain the window's autorelease pool before
                // returning free allocator pages to macOS. No recurring timer.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard self?.controller == nil else { return }
                    malloc_zone_pressure_relief(nil, 0)
                }
            }
            controller = newWindow
        }
        if let window = controller?.window, window.isMiniaturized { window.deminiaturize(nil) }
        controller?.showWindow(nil)
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
    }

    @objc private func preferences() {
        openWindow()
        controller?.showPage(.general)
    }

    @objc private func showServices() {
        openWindow()
        controller?.showPage(.services)
    }

    @objc private func back() { controller?.back() }
    @objc private func openRelease() { NSWorkspace.shared.open(UpdateChecker.releases) }

    @objc private func toggleService(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let service = toolkit.services.first(where: { $0.id == id }) else { return }
        toolkit.setEnabled(!toolkit.isActive(service), for: service)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        toolkit.access.refresh()
        menu.removeAllItems()
        // Give every group the same symbol column. AppKit otherwise reserves
        // space only for the actions for which it supplies system symbols.
        @discardableResult
        func add(_ title: String, _ symbol: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            return item
        }
        if toolkit.isActive(toolkit.images) {
            add(L("Обработать изображения…"), "crop", #selector(ImageService.show)).target = toolkit.images
        }
        if toolkit.isActive(toolkit.ruler) {
            add(L("Измерить на экране"), "ruler", #selector(RulerService.show)).target = toolkit.ruler
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        for service in toolkit.services {
            let item = add(service.title, service.symbol, #selector(toggleService))
            if service.id == toolkit.awake.id && toolkit.awake.isEnabled {
                item.title += " · " + toolkit.awake.status
            }
            item.representedObject = service.id
            item.state = toolkit.isActive(service) ? .on : .off
        }
        menu.addItem(.separator())
        if case .available(let version) = toolkit.updates.status {
            add(L("Доступна версия %@", version), "arrow.down.circle", #selector(openRelease))
        }
        add(L("Настройки…"), "gearshape", #selector(showServices))
        add(L("Завершить"), "power", #selector(NSApp.terminate(_:)), key: "q").target = NSApp
    }

    private func installMainMenu() {
        let root = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            root.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let app = submenu("Simple Toolkit")
        app.addItem(withTitle: L("О Simple Toolkit"), action: #selector(NSApp.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: L("Настройки…"), action: #selector(preferences), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: L("Скрыть Simple Toolkit"), action: #selector(NSApp.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: L("Завершить Simple Toolkit"), action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")

        let edit = submenu(L("Правка"))
        edit.addItem(withTitle: L("Отменить"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("Повторить"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("Вырезать"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Скопировать"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Вставить"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Выбрать всё"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let view = submenu(L("Вид"))
        view.addItem(withTitle: L("Назад"), action: #selector(back), keyEquivalent: "[").target = self
        let sidebar = view.addItem(withTitle: L("Боковое меню"), action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.control, .command]

        let window = submenu(L("Окно"))
        window.addItem(withTitle: L("Свернуть"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: L("Закрыть"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = window
        NSApp.mainMenu = root
    }
}

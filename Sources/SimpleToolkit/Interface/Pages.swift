import AppKit

private typealias UI = Controls

extension ToolkitWindow {
    func servicesPage() -> NSView {
        let rows = toolkit.services.map { service in
            UI.row(service.title, help: service.id, detail: service.summary, icon: UI.badge(service.symbol),
                   controls: [serviceToggle(service), UI.icon("chevron.right", size: 12, color: .tertiaryLabelColor)],
                   height: 54, emphasized: true) { [weak self] in self?.showService(service) }
        }
        var groups = [UI.column([
            UI.group(rows),
            UI.column([UI.hint(L("Нажмите на название сервиса, чтобы настроить его."))], inset: 3)
        ], spacing: 8)]

        if toolkit.showAccessGroup { groups.append(accessGroup()) }
        let active = toolkit.services.filter { toolkit.isActive($0) }.flatMap(\.bindings).filter(\.enabled)
        if !active.isEmpty {
            let shortcuts = active.map { binding in
                let busy = toolkit.shortcuts.unavailable.contains(binding.shortcut)
                let keys = UI.label(binding.shortcut.label, size: 16, weight: .medium, color: .secondaryLabelColor)
                keys.alignment = .right
                keys.setContentCompressionResistancePriority(.required, for: .horizontal)
                return UI.row(binding.title, detail: busy ? L("Сочетание занято. Выберите другое.") : nil, controls: [keys])
            }
            groups.append(UI.section(L("Сочетания клавиш"), UI.group(shortcuts)))
        }
        return UI.column(groups, spacing: 25)
    }

    func accessGroup(for service: (any ToolkitService)? = nil) -> NSView {
        let access = toolkit.access
        var rows: [NSView] = []
        if toolkit.needsAccess && service?.needsAccessibility != false {
            let button = ActionButton(access.requested ? L("Открыть настройки…") : L("Разрешить…")) { access.request() }
            let detail = access.requested
                ? L("Включите Simple Toolkit в настройках macOS.")
                : L("Нужен для замены текста, вставки и настройки прокрутки.")
            rows.append(UI.row(L("Универсальный доступ"), help: "accessibility", detail: detail, icon: UI.icon("accessibility", size: 23),
                               controls: [button], height: 66))
            if access.requested {
                let reveal = ActionButton(L("Показать в Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                reveal.controlSize = .small
                rows.append(UI.row(L("Доступ уже включён?"), help: "accessFix", detail: L("Завершите работу через меню лисы и снова откройте эту копию."), controls: [reveal]))
            }
        }
        if !access.canReadClipboard && (service?.needsClipboard ?? toolkit.needsClipboardAccess) {
            let button = ActionButton(L("Открыть настройки…")) { access.requestClipboard() }
            rows.append(UI.row(L("Буфер обмена"), help: "clipboardAccess", detail: L("Для истории разрешите Simple Toolkit всегда вставлять из других приложений."),
                               icon: UI.icon("doc.on.clipboard"), controls: [button], height: 66))
        }
        if !access.screen && (service?.needsScreen ?? toolkit.needsScreenAccess) {
            let button = ActionButton(L("Разрешить…")) { access.requestScreen() }
            rows.append(UI.row(L("Запись экрана"), help: "screenAccess", detail: L("Для лупы и миниатюр окон. Если macOS попросит, перезапустите приложение."),
                               icon: UI.icon("rectangle.dashed.badge.record"), controls: [button], height: 66))
        }
        return alwaysAvailable(UI.group(rows))
    }

    func serviceToggle(_ service: any ToolkitService) -> NSSwitch {
        Toggle(service.title, on: toolkit.isActive(service)) { [weak self] value in
            self?.toolkit.setEnabled(value, for: service)
        }
    }

    @objc private func selectTheme(_ sender: NSSegmentedControl) {
        guard AppTheme.allCases.indices.contains(sender.selectedSegment) else { return }
        toolkit.theme = AppTheme.allCases[sender.selectedSegment]
    }

    func generalPage() -> NSView {
        let themes = NSSegmentedControl(labels: AppTheme.allCases.map(\.title), trackingMode: .selectOne,
                                        target: self, action: #selector(selectTheme(_:)))
        themes.selectedSegment = AppTheme.allCases.firstIndex(of: toolkit.theme) ?? 0
        themes.setAccessibilityLabel(L("Тема оформления"))
        themes.setContentCompressionResistancePriority(.required, for: .horizontal)
        let login = Toggle(L("Запускать при входе"), on: Login.enabled) { [weak self] enabled in
            guard let self, let window = self.window else { return }
            Login.change(to: enabled, in: window)
            self.render()
        }
        let background = Toggle(L("Работать в фоне"), on: toolkit.runsInBackground) { [weak self] enabled in
            self?.toolkit.runsInBackground = enabled
            self?.render()
        }
        let language = LayoutMenu(L("Язык"), choices: AppLanguage.allCases.map { (id: $0.rawValue, title: $0.title) },
                                  current: toolkit.language.rawValue) { [weak self] id in
            self?.toolkit.language = AppLanguage(rawValue: id) ?? .system
        }
        let launch = UI.group([
            UI.row(L("Язык"), help: "language", icon: UI.icon("globe"), controls: [language]),
            UI.row(L("Тема оформления"), help: "theme", icon: UI.icon("circle.lefthalf.filled"), controls: [themes]),
            UI.row(L("Запускать при входе"), help: "login", detail: Login.needsApproval ? L("Требуется подтверждение в настройках macOS.") : nil,
                   icon: UI.icon("power"), controls: [login]),
            UI.row(L("Работать в фоне"), help: "background", icon: UI.icon("menubar.rectangle"), controls: [background])
        ])
        let permissions = ActionButton(L("Проверить доступ…")) { [weak self] in self?.checkPermissions() }
        let quit = ActionButton(L("Завершить работу")) { NSApp.terminate(nil) }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let note = toolkit.runsInBackground
            ? L("После закрытия окна сервисы продолжат работать. Чтобы открыть окно снова, нажмите на лису в строке меню.")
            : L("При закрытии окна Simple Toolkit завершит работу.")
        var sections = [UI.section(L("Основные"), launch, note: note)]
        if toolkit.showAccessGroup { sections.append(UI.section(L("Разрешения"), accessGroup())) }
        let updates = toolkit.updates
        let automatic = Toggle(L("Проверять автоматически"), on: updates.automatic) { [weak updates] on in
            updates?.automatic = on
        }
        let check = ActionButton(L("Проверить")) { [weak updates] in updates?.check() }
        let message: String
        var actions: [NSView] = [check]
        switch updates.status {
        case .idle: message = L("Версия ") + version
        case .checking: message = L("Проверяем GitHub…"); check.isEnabled = false
        case .current: message = L("Установлена последняя версия")
        case .failed: message = L("Не удалось проверить GitHub")
        case .available(let latest):
            message = L("Доступна версия %@", latest)
            actions.insert(ActionButton(L("Скачать…")) { NSWorkspace.shared.open(UpdateChecker.releases) }, at: 0)
        }
        sections.append(UI.section(L("Обновления"), UI.group([
            UI.row(L("Проверка обновлений"), help: "updates.check", detail: message,
                   icon: UI.icon("arrow.triangle.2.circlepath"), controls: actions, height: 58),
            UI.row(L("Проверять автоматически"), help: "updates.auto", detail: L("Раз в сутки через GitHub Releases"),
                   icon: UI.icon("clock"), controls: [automatic], height: 58)
        ])))
        sections.append(UI.section(L("О приложении"), UI.group([
            UI.row("Simple Toolkit", detail: L("Версия ") + version, controls: [permissions, quit])
        ])))
        return UI.column(sections, spacing: 24)
    }

    private func checkPermissions() {
        guard !checkingPermissions else { return }
        checkingPermissions = true
        Task { [weak self, access = toolkit.access] in
            let report = await access.report()
            guard let self else { return }
            self.checkingPermissions = false
            guard let window = self.window, window.isVisible, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = L("Разрешения")
            func status(_ granted: Bool, _ working: Bool) -> String {
                if !granted { return L("Нет доступа") }
                return working ? L("Работает") : L("Доступ выдан, проверка не прошла")
            }
            var lines = [
                L("Универсальный доступ") + " — " + status(report.accessibility, report.postEvents),
                L("Запись экрана") + " — " + status(report.screen, report.displays),
                "", Bundle.main.bundleURL.path
            ]
            if !report.postEvents || !report.displays {
                lines += ["", L("Если разрешение уже включено, завершите работу через меню лисы и снова откройте эту копию.")]
            }
            alert.informativeText = lines.joined(separator: "\n")
            alert.addButton(withTitle: L("Закрыть"))
            var requests: [() -> Void] = []
            if !report.accessibility {
                alert.addButton(withTitle: L("Универсальный доступ"))
                requests.append { access.request() }
            }
            if !report.screen {
                alert.addButton(withTitle: L("Запись экрана"))
                requests.append { access.requestScreen() }
            }
            alert.beginSheetModal(for: window) { response in
                let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue - 1
                if requests.indices.contains(index) { requests[index]() }
            }
        }
    }
}

extension TextService {
    func makeSettings(in controller: ToolkitWindow) -> NSView {
        let toolkit = controller.toolkit
        let first = LayoutMenu(L("Первая раскладка"), choices: layouts.choices, current: layouts.first) { id in
            self.layouts.select(id, firstSlot: true)
            toolkit.changed()
        }
        let second = LayoutMenu(L("Вторая раскладка"), choices: layouts.choices, current: layouts.second) { id in
            self.layouts.select(id, firstSlot: false)
            toolkit.changed()
        }
        let pair = UI.line([first, UI.icon("arrow.left.arrow.right", size: 13, color: .secondaryLabelColor), second])
        let basic = UI.group([
            controller.alwaysAvailable(UI.row(L("Включить сервис"), help: "text", controls: [controller.serviceToggle(self)])),
            UI.row(L("Раскладки"), help: "text.layouts", controls: [pair])
        ])

        let example = layouts.example
        controller.suggestSample(example.input)
        let layoutHint = example.input.isEmpty ? L("По положению клавиш") : example.input + "  →  " + example.output
        let actions = TextCommand.allCases.map { command in
            let current = shortcut(command)
            let change = ActionButton(current.label) { [weak controller] in
                guard let window = controller?.window else { return }
                Recorder().present(in: window, title: command.title, current: current, toolkit: toolkit) { new in
                    self.setShortcut(new, for: command)
                }
            }
            change.setAccessibilityLabel(L("Изменить сочетание для команды «%@»", String(describing: command.title)))
            change.toolTip = L("Записать новое сочетание")
            change.font = .systemFont(ofSize: 15, weight: .medium)
            change.widthAnchor.constraint(greaterThanOrEqualToConstant: 94).isActive = true
            let toggle = Toggle(command.title, on: enabled(command)) { value in
                self.setEnabled(value, for: command)
                toolkit.changed()
            }
            toggle.isEnabled = toolkit.isActive(self)
            let busy = toolkit.shortcuts.unavailable.contains(current)
            let example = command == .layout ? layoutHint : L("привет  →  ПРИВЕТ")
            return UI.row(command.title, help: id + "." + command.rawValue, detail: busy ? L("Сочетание занято. Выберите другое.") : example,
                          controls: [change, toggle], height: 61)
        }
        let reset = ActionButton(L("По умолчанию")) {
            self.restoreShortcuts()
            toolkit.changed()
        }
        reset.controlSize = .small
        reset.isEnabled = TextCommand.allCases.contains { shortcut($0) != $0.defaultShortcut }
        let commands = UI.section(L("Сочетания клавиш"), UI.group(actions), help: "text.shortcuts", accessory: reset,
                                  note: L("Чтобы записать новое сочетание, нажмите на текущее."))
        let testNote: String
        if !toolkit.isActive(self) {
            testNote = L("Для проверки включите сервис.")
        } else if !bindings.contains(where: \.enabled) {
            testNote = L("Для проверки включите хотя бы одну команду.")
        } else {
            testNote = L("Выделите текст в поле, нажмите сочетание и отпустите клавиши.")
        }
        let test = UI.section(L("Проверка"), controller.sample, help: "text.test", note: testNote)
        let permissions = toolkit.authorized(self) ? [] : [controller.accessGroup(for: self)]
        return UI.column([basic] + permissions + [commands, test], spacing: 22)
    }
}

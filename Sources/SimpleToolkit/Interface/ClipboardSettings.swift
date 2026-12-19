import AppKit
import UniformTypeIdentifiers

private typealias UI = Controls

extension ClipboardService {
    func makeSettings(in controller: ToolkitWindow) -> NSView {
        let toolkit = controller.toolkit
        let current = shortcut
        let change = ActionButton(current.label) { [weak controller] in
            guard let window = controller?.window else { return }
            Recorder().present(in: window, title: L("Открыть историю буфера"), current: current, toolkit: toolkit) {
                self.shortcut = $0
            }
        }
        change.setAccessibilityLabel(L("Изменить сочетание для истории буфера"))
        change.font = .systemFont(ofSize: 15, weight: .medium)
        change.widthAnchor.constraint(greaterThanOrEqualToConstant: 94).isActive = true
        let busy = toolkit.shortcuts.unavailable.contains(current)
        let basic = UI.group([
            controller.alwaysAvailable(UI.row(L("Сохранять историю"), help: "clipboard", controls: [controller.serviceToggle(self)])),
            UI.row(L("Открыть историю"), help: "clipboard.shortcut", detail: busy ? L("Сочетание занято. Выберите другое.") : nil, controls: [change])
        ])
        var groups = [UI.column([basic, UI.column([UI.hint(L("История хранится на этом Mac. Обычная вставка ⌘V по-прежнему использует последнюю копию."))], inset: 3)], spacing: 8)]
        if !toolkit.authorized(self) { groups.insert(controller.accessGroup(for: self), at: 0) }

        let sizes = NSPopUpButton(frame: .zero, pullsDown: false)
        for size in Self.sizes {
            sizes.addItem(withTitle: size == 1024 ? L("1 ГиБ") : L("%@ МиБ", String(describing: size)))
            sizes.lastItem?.tag = size
        }
        sizes.selectItem(withTag: limit)
        sizes.setAccessibilityLabel(L("Максимальный размер истории"))
        sizes.target = self
        sizes.action = #selector(selectLimit(_:))
        let clear = ActionButton(L("Очистить…")) { [weak controller] in
            guard let window = controller?.window else { return }
            self.confirmClear(in: window)
        }
        clear.controlSize = .small
        let usage = UI.hint("")
        // A copy should not rebuild the page or interrupt an open size menu.
        onStatusChange = { [weak self, weak usage, weak clear, weak toolkit] in
            guard let self, let usage, let clear else { return }
            let used = self.hasEntries ? L("На диске ") + ByteCountFormatter.string(fromByteCount: Int64(self.diskUsage), countStyle: .binary) : L("Пока нет записей")
            usage.stringValue = self.warning ?? used
            clear.isEnabled = self.hasEntries && toolkit?.isActive(self) == true
        }
        onStatusChange?()
        groups.append(UI.section(L("Хранилище"), UI.group([
            UI.row(L("Максимальный размер"), help: "clipboard.limit", detailField: usage, controls: [sizes])
        ]), help: "clipboard.clear", accessory: clear, note: L("При заполнении удаляются самые старые записи. Файлы сохраняются как ссылки на оригиналы.")))

        let add = ActionButton(L("Добавить…")) { [weak controller] in
            guard let window = controller?.window else { return }
            let panel = NSOpenPanel()
            panel.title = L("Приложения без истории")
            panel.prompt = L("Добавить")
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            panel.allowedContentTypes = [.applicationBundle]
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            panel.beginSheetModal(for: window) { answer in
                guard answer == .OK else { return }
                for url in panel.urls {
                    guard let identifier = Bundle(url: url)?.bundleIdentifier else { continue }
                    self.ignored[identifier] = url.deletingPathExtension().lastPathComponent
                }
                controller?.render()
            }
        }
        add.controlSize = .small
        var rows: [NSView] = []
        for (bundle, name) in ignored.sorted(by: { $0.value.localizedStandardCompare($1.value) == .orderedAscending }) {
            let remove = ActionButton(L("Убрать")) { [weak controller] in
                self.ignored.removeValue(forKey: bundle)
                controller?.render()
            }
            remove.controlSize = .small
            let icon = NSImageView(image: Self.sourceIcon(bundle, fallback: "app"))
            icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
            rows.append(UI.row(name, icon: icon, controls: [remove]))
        }
        if rows.isEmpty { rows.append(UI.row(L("Нет исключений"))) }
        groups.append(UI.section(L("Не сохранять из приложений"), UI.group(rows), help: "clipboard.ignored", accessory: add,
                                 note: L("Копии с пометкой «Конфиденциально» пропускаются. Добавьте сюда приложения, где копируете пароли или личные данные.")))
        return UI.column(groups, spacing: 21)
    }

    @objc private func selectLimit(_ sender: NSPopUpButton) {
        limit = sender.selectedTag()
    }

    func confirmClear(in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = L("Очистить историю буфера?")
        alert.informativeText = L("Все сохранённые записи будут удалены безвозвратно. Текущий буфер и исходные файлы останутся на месте.")
        alert.addButton(withTitle: L("Отмена"))
        alert.addButton(withTitle: L("Очистить")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] answer in
            if answer == .alertSecondButtonReturn { self?.clear() }
        }
    }

    static func sourceIcon(_ bundle: String, fallback: String) -> NSImage {
        if !bundle.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: fallback, accessibilityDescription: nil) ?? NSImage()
    }
}

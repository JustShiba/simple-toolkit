import AppKit
import UniformTypeIdentifiers

private typealias UI = Controls

// Accessory apps may have no visible Edit menu. Keep the shortcuts local
// to this window and defer to a sheet or text field when it owns focus.
private final class ImageEditorWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        guard attachedSheet == nil else { return }
        performClose(sender)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, attachedSheet == nil,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if !event.isARepeat { cancelOperation(nil) }
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, attachedSheet == nil, !(firstResponder is NSTextView),
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              let editor = windowController as? ImageEditor else { return super.performKeyEquivalent(with: event) }
        switch event.keyCode {
        case 9:
            if !event.isARepeat { editor.paste(nil) }
        case 8:
            if !event.isARepeat { editor.copy(nil) }
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

@MainActor
final class ImageEditor: NSWindowController, NSWindowDelegate {
    private let defaults: UserDefaults
    private let worker = ImagePipeline()
    private let board: NSPasteboard
    private var files = [ImageInput]()
    private var crops = [String: ImageCrop]()
    private var copying = false
    private var index = 0
    private var current: ImagePreview?
    private var loading: Task<Void, Never>?
    private var estimate: Task<Void, Never>?
    private var exporting: Task<Void, Never>?
    private var outputFiles = [URL]()
    var onClose: (() -> Void)?

    private let canvas = CropCanvas(frame: .zero)
    private let titleField = UI.label(L("Изображения"), weight: .semibold)
    private let original = UI.label("", size: 12, color: .secondaryLabelColor)
    private let count = UI.label("", size: 12, color: .secondaryLabelColor)
    private let quality = NSSlider()
    private let percent = UI.label("", size: 12, color: .secondaryLabelColor)
    private let dimensions = UI.label("—", weight: .medium)
    private let bytes = UI.label("", size: 12, color: .secondaryLabelColor)
    private let status = UI.label("", size: 12, color: .secondaryLabelColor)
    private let aspect = NSPopUpButton()
    private let format = NSPopUpButton()
    private let size = NSPopUpButton()
    private let mode = NSSegmentedControl()
    private let cropHint = UI.hint("")
    private let formatHint = UI.hint("")
    private let outputLabel = UI.label("", size: 12, weight: .semibold)
    private let qualityGroup = NSStackView()
    private let resize = [0, -75, -50, -25, 3840, 2560, 1920, 1280, 1024, 800, 512, 256]
    private let icons = [16, 32, 48, 64, 128, 256]
    private var resizeChoice = 0
    private var iconChoice = 32
    private var selectedFormat: ImageFormat { ImageFormat.available[max(0, format.indexOfSelectedItem)] }
    private lazy var resetCrop = ActionButton(L("Сбросить")) { [weak self] in self?.setCrop(ImageRecipe.full, preset: 0) }
    private lazy var addButton = ActionButton(L("Добавить…")) { [weak self] in self?.choose() }
    private lazy var prev = ActionButton(L("Назад")) { [weak self] in self?.step(-1) }
    private lazy var next = ActionButton(L("Далее")) { [weak self] in self?.step(1) }
    private lazy var remove = ActionButton(L("Убрать")) { [weak self] in self?.removeCurrent() }
    private lazy var copyButton = ActionButton(L("Скопировать")) { [weak self] in self?.copy(nil) }
    private lazy var save = ActionButton(L("Экспортировать…")) { [weak self] in self?.saveOrCancel() }
    private lazy var reveal = ActionButton(L("В Finder")) { [weak self] in
        if let urls = self?.outputFiles { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    init(defaults: UserDefaults, board: NSPasteboard = .general) {
        self.board = board
        self.defaults = defaults
        let w = ImageEditorWindow(contentRect: CGRect(x: 0, y: 0, width: 870, height: 548),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.isRestorable = false
        w.title = L("Изображения")
        w.contentMinSize = CGSize(width: 740, height: 510)
        configure(w.contentView!)
        w.center()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private var remember: Bool { defaults.object(forKey: "image.remember") as? Bool ?? true }
    private var recipe: ImageRecipe {
        let choice = selectedFormat == .ico ? iconChoice : resizeChoice
        return ImageRecipe(format: selectedFormat, quality: quality.integerValue, maxSide: max(0, choice),
                           scalePercent: choice < 0 ? -choice : 100, crop: canvas.selection)
    }

    private var captions = [(NSTextField, String)]()
    private var captionHelp = [(SettingInfo, String)]()

    private func setting(_ key: String, _ help: String) -> NSView {
        let field = UI.label(L(key), weight: .medium)
        captions.append((field, key))
        field.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let info = SettingInfo(field.stringValue, "image." + help)
        captionHelp.append((info, key))
        return UI.line([field, info, UI.spacer()], spacing: 4)
    }

    private func localizeControls() {
        window?.title = L("Изображения")
        addButton.title = L("Добавить…")
        reveal.title = L("В Finder")
        prev.title = L("Назад")
        next.title = L("Далее")
        remove.title = L("Убрать")
        copyButton.toolTip = L("Скопировать текущее изображение в буфер обмена (⌘C)")
        for (info, key) in captionHelp { info.updateTitle(L(key)) }
        for (field, key) in captions { field.stringValue = L(key) }
        quality.setAccessibilityLabel(L("Качество"))
        aspect.setAccessibilityLabel(L("Обрезка"))
        size.setAccessibilityLabel(L("Размер на выходе"))
        resetCrop.title = L("Сбросить")
        mode.setLabel(L("Кадр"), forSegment: 0)
        mode.setLabel(L("Результат"), forSegment: 1)
        mode.setAccessibilityLabel(L("Просмотр"))
        format.setAccessibilityLabel(L("Формат"))
        canvas.setAccessibilityLabel(L("Изображение и область обрезки"))
        let oldFormat = format.indexOfSelectedItem, oldCrop = aspect.indexOfSelectedItem
        format.removeAllItems()
        format.addItems(withTitles: ImageFormat.available.map(\.title))
        format.selectItem(at: max(0, oldFormat))
        aspect.removeAllItems()
        aspect.addItems(withTitles: [L("Без обрезки"), L("Свободная"), L("Квадрат  1:1"), L("Альбом  4:3"), L("Экран  16:9"), L("Портрет  9:16")])
        for (button, symbol) in [(prev, "chevron.left"), (next, "chevron.right"), (remove, "minus.circle")] {
            button.toolTip = button.title
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: button.title)
            button.imagePosition = .imageOnly
            button.bezelStyle = .accessoryBarAction
        }
        remove.toolTip = L("Убрать из списка")
        aspect.selectItem(at: max(0, oldCrop))
    }

    func languageChanged() {
        localizeControls()
        if files.isEmpty { canvas.message = L("Перетащите изображения") }
        if let current {
            original.stringValue = Self.pixels(current.size) + "   ·   " + MacMetrics.bytes(Int64(current.bytes))
                + (current.multiple ? L("   ·   Только первый кадр") : "")
        }
        if exporting == nil { status.stringValue = "" }
        refresh()
    }

    private func configure(_ root: NSView) {
        mode.segmentCount = 2
        mode.selectedSegment = 0
        mode.trackingMode = .selectOne
        mode.target = self
        mode.action = #selector(switchPreviewMode)
        localizeControls()
        canvas.choose = { [weak self] in self?.choose() }
        canvas.drop = { [weak self] in self?.add($0) }
        canvas.changed = { [weak self] rect in self?.setCrop(rect) }
        canvas.reset = { [weak self] in self?.setCrop(ImageRecipe.full, preset: 0) }
        canvas.dragging = { [weak self] _ in
            guard let self, let current = self.current else { return }
            self.estimate?.cancel()
            self.bytes.stringValue = ""
            self.dimensions.stringValue = Self.pixels(self.recipe.outputSize(current.size))
        }
        aspect.target = self
        aspect.action = #selector(preset)
        quality.minValue = 1
        quality.maxValue = 100
        quality.isContinuous = true
        quality.integerValue = 82
        if remember {
            if let name = defaults.string(forKey: "image.output"),
               let value = ImageFormat(rawValue: name), let i = ImageFormat.available.firstIndex(of: value) {
                format.selectItem(at: i)
            }
            let saved = defaults.integer(forKey: "image.side")
            if resize.contains(saved) { resizeChoice = saved }
            let icon = defaults.integer(forKey: "image.iconSide")
            if icons.contains(icon) { iconChoice = icon }
            if let saved = defaults.object(forKey: "image.quality") as? Int { quality.integerValue = saved }
        }
        for control in [format, size, quality] as [NSControl] {
            control.target = self
            control.action = #selector(optionsChanged)
        }
        save.keyEquivalent = "\r"
        copyButton.toolTip = L("Скопировать текущее изображение в буфер обмена (⌘C)")
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyButton.imagePosition = .imageLeading
        addButton.keyEquivalent = "o"
        addButton.keyEquivalentModifierMask = .command
        let top = UI.line([addButton, titleField, prev, count, next, remove], spacing: 7)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleField.setContentCompressionResistancePriority(.init(210), for: .horizontal)
        titleField.lineBreakMode = .byTruncatingMiddle
        let previewHelp = SettingInfo(L("Просмотр"), "image.preview")
        captionHelp.append((previewHelp, "Просмотр"))
        let left = UI.column([top, canvas, UI.line([original, mode, previewHelp], spacing: 6)], spacing: 11)
        mode.setContentCompressionResistancePriority(.required, for: .horizontal)
        resetCrop.controlSize = .small
        resetCrop.bezelStyle = .accessoryBarAction
        size.autoenablesItems = false
        quality.setAccessibilityLabel(L("Качество"))
        percent.alignment = .right
        percent.setContentCompressionResistancePriority(.required, for: .horizontal)
        let qs = UI.column([UI.line([setting("Качество", "quality"), percent]), quality], spacing: 4)
        qualityGroup.orientation = .vertical
        qualityGroup.alignment = .leading
        qualityGroup.detachesHiddenViews = true
        qualityGroup.spacing = 12
        let encoding = UI.column([setting("Формат", "format"), format, formatHint], spacing: 5)
        for group in [encoding, qs] {
            qualityGroup.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: qualityGroup.widthAnchor).isActive = true
        }
        qualityContainer = qs
        func separator() -> NSBox { let line = NSBox(); line.boxType = .separator; return line }
        let right = UI.column([
            UI.column([UI.line([setting("Обрезка", "crop"), resetCrop]), aspect, cropHint], spacing: 5),
            separator(), qualityGroup,
            UI.column([setting("Размер на выходе", "size"), size], spacing: 5),
            separator(), UI.column([outputLabel, dimensions, bytes], spacing: 4)
        ], spacing: 12)
        let bottom = UI.line([status, reveal, copyButton, save])
        top.detachesHiddenViews = true
        bottom.detachesHiddenViews = true
        for v in [left, right, bottom] {
            root.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            left.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            left.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -12),
            right.topAnchor.constraint(equalTo: left.topAnchor, constant: 5),
            right.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 22),
            right.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            right.widthAnchor.constraint(equalToConstant: 238),
            right.bottomAnchor.constraint(lessThanOrEqualTo: bottom.topAnchor, constant: -8),
            bottom.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -15)
        ])
    }

    private var qualityContainer: NSView?

    private func choose() {
        guard let window, exporting == nil else { return }
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.image]
        dialog.allowsMultipleSelection = true
        dialog.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.add(dialog.urls) }
        }
    }

    func showHint(_ text: String) {
        status.stringValue = text
        status.toolTip = text
    }

    func add(_ urls: [URL]) {
        guard exporting == nil else { NSSound.beep(); return }
        var seen = Set(files.compactMap(\.url))
        let new = urls.filter { $0.isFileURL && seen.insert($0).inserted }
        if !new.isEmpty {
            index = files.count
            files.append(contentsOf: new.map(ImageInput.file))
        } else if let url = urls.first, let i = files.firstIndex(where: { $0.url == url }) { index = i }
        load()
    }

    @objc func paste(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, exporting == nil else { return }
        let types = board.types ?? []
        if types.contains(.fileURL) || types.contains(.init("NSFilenamesPboardType")) {
            let photos = ImageService.imageFiles(ImageService.files(board))
            if !photos.isEmpty { add(photos); return }
        }
        // Prefer PNG for transparency and avoid asking the source app to
        // produce a full-size TIFF when a compressed representation exists.
        let preferred: [NSPasteboard.PasteboardType] = [.png, .init(UTType.jpeg.identifier)]
        let other = types.filter { !preferred.contains($0) && UTType($0.rawValue)?.conforms(to: .image) == true }
        for type in preferred.filter({ types.contains($0) }) + other {
            if let data = board.data(forType: type), !data.isEmpty {
                addClipboard(data)
                return
            }
        }
        status.stringValue = L("В буфере обмена нет изображения")
    }

    func addClipboard(_ data: Data) {
        guard exporting == nil else { NSSound.beep(); return }
        if files.isEmpty, !remember || defaults.string(forKey: "image.output") == nil {
            format.selectItem(withTitle: ImageFormat.png.rawValue)
        }
        index = files.count
        files.append(.clipboard(data))
        load()
    }

    private func step(_ delta: Int) {
        guard exporting == nil, files.indices.contains(index + delta) else { return }
        index += delta
        load()
    }

    private func removeCurrent() {
        guard exporting == nil, files.indices.contains(index) else { return }
        crops[files.remove(at: index).id] = nil
        index = max(0, min(index, files.count - 1))
        load()
    }

    private func load() {
        loading?.cancel()
        estimate?.cancel()
        canvas.image = nil
        canvas.result = nil
        canvas.showsResult = false
        mode.selectedSegment = 0
        aspect.selectItem(at: 0)
        canvas.ratio = nil
        canvas.selection = ImageRecipe.full
        canvas.message = files.isEmpty ? L("Перетащите изображения") : L("Открытие…")
        current = nil
        original.stringValue = ""
        status.stringValue = ""
        refresh()
        guard !files.isEmpty else { return }
        let item = files[index]
        loading = Task { [worker, weak self] in
            do {
                let info = try await worker.preview(item)
                guard !Task.isCancelled, let self else { return }
                self.current = info
                self.canvas.image = NSImage(cgImage: info.image, size: info.size)
                self.original.stringValue = Self.pixels(info.size) + "   ·   " + MacMetrics.bytes(Int64(info.bytes))
                    + (info.multiple ? L("   ·   Только первый кадр") : "")
                let saved = self.crops[item.id] ?? ImageCrop()
                self.setCrop(saved.rect, preset: saved.preset)
            } catch {
                guard !Task.isCancelled else { return }
                self?.canvas.message = L("Файл не открывается")
                self?.status.stringValue = error.localizedDescription
            }
        }
    }

    private func setCrop(_ rect: CGRect, preset: Int? = nil) {
        guard !files.isEmpty else { return }
        status.stringValue = ""
        let previous = aspect.indexOfSelectedItem
        let choice = preset ?? (previous > 0 ? previous : (rect == ImageRecipe.full ? 0 : 1))
        let crop = ImageCrop(rect: rect, preset: choice)
        crops[files[index].id] = crop
        canvas.selection = rect
        canvas.ratio = current.flatMap { crop.ratio(in: $0.size) }
        window?.invalidateCursorRects(for: canvas)
        aspect.selectItem(at: choice)
        mode.selectedSegment = 0
        refresh()
    }

    @objc private func preset() {
        guard let source = current?.size else { return }
        var crop = ImageCrop(rect: canvas.selection)
        crop.select(aspect.indexOfSelectedItem, in: source)
        setCrop(crop.rect, preset: crop.preset)
    }

    @objc private func switchPreviewMode() {
        if canvas.result != nil {
            canvas.showsResult = mode.selectedSegment == 1
        } else {
            refresh()
        }
    }

    @objc private func optionsChanged(_ sender: NSControl) {
        if sender === size {
            if selectedFormat == .ico { iconChoice = size.selectedTag() }
            else { resizeChoice = size.selectedTag() }
        }
        status.stringValue = ""
        if remember {
            defaults.set(recipe.format.rawValue, forKey: "image.output")
            defaults.set(recipe.quality, forKey: "image.quality")
            defaults.set(resizeChoice, forKey: "image.side")
            defaults.set(iconChoice, forKey: "image.iconSide")
        }
        refresh()
    }
    private static func pixels(_ size: CGSize) -> String { L("%@ × %@ пикс.", String(describing: Int(size.width)), String(describing: Int(size.height))) }

    private func updateInspector(_ options: ImageRecipe) {
        let icon = options.format == .ico
        let side = current.map { options.rect(in: $0.size).size }
        let choice = icon ? iconChoice : resizeChoice
        let values = icon ? icons : resize
        let longest = side.map { Int(max($0.width, $0.height)) }
        let rows = values.filter { value in
            icon || files.count > 1 || value <= 0 || value == choice || value < (longest ?? Int.max)
        }
        let labels = rows.map { value -> String in
            if icon { return Self.pixels(CGSize(width: value, height: value)) }
            if value == 0 { return L("Без уменьшения") }
            if value < 0 { return "\(-value) %" }
            return L("До %@ пикс.", String(value))
        }
        if size.itemTitles != labels {
            size.removeAllItems()
            for (value, label) in zip(rows, labels) {
                size.addItem(withTitle: label)
                size.lastItem?.tag = value
            }
        }
        size.selectItem(withTag: choice)
        cropHint.stringValue = canvas.ratio == nil ? L("Выделите область мышью.") : L("Тяните за угол. Пропорции сохранятся.")
        if files.count > 1 { cropHint.stringValue = L("Рамка только для текущего файла.") }
        switch options.format {
        case .jpeg, .bmp: formatHint.stringValue = L("Прозрачные области станут белыми.")
        case .png, .webpLossless: formatHint.stringValue = L("Без потерь, с прозрачностью.")
        case .webp, .avif: formatHint.stringValue = L("Для сайтов. Меньше качество — меньше файл.")
        case .ico: formatHint.stringValue = L("Значок сайта с прозрачными полями.")
        case .gif: formatHint.stringValue = L("Один кадр, до 256 цветов.")
        case .heic: formatHint.stringValue = L("Компактный формат для фотографий.")
        case .tiff: formatHint.stringValue = L("Для печати и дальнейшей обработки.")
        }
        outputLabel.stringValue = files.count > 1 ? L("Результат для текущего файла") : L("Результат")
        qualityContainer?.isHidden = !options.format.lossy
        resetCrop.isEnabled = exporting == nil && current != nil && aspect.indexOfSelectedItem > 0
        mode.isEnabled = exporting == nil && current != nil
        canvas.showsResult = mode.selectedSegment == 1 && current != nil
    }

    private func refresh(estimateSize: Bool = true) {
        let busy = exporting != nil
        let options = recipe
        updateInspector(options)
        titleField.stringValue = files.isEmpty ? "" : files[index].name
        count.stringValue = files.isEmpty ? "" : L("%@ из %@", String(describing: index + 1), String(describing: files.count))
        prev.isHidden = files.count <= 1
        next.isHidden = files.count <= 1
        count.isHidden = files.count <= 1
        remove.isHidden = files.isEmpty
        prev.isEnabled = !busy && index > 0
        next.isEnabled = !busy && index + 1 < files.count
        remove.isEnabled = !busy && !files.isEmpty
        reveal.isHidden = outputFiles.isEmpty || busy
        canvas.canEdit = !busy
        for control in [format, size, addButton] as [NSControl] { control.isEnabled = !busy }
        aspect.isEnabled = !busy && current != nil
        percent.stringValue = options.format.lossy ? "\(options.quality) %" : "—"
        quality.isEnabled = !busy && options.format.lossy
        copyButton.isEnabled = !busy && current != nil
        save.isEnabled = busy || current != nil || files.count > 1
        copyButton.title = copying ? L("Копирование…") : L("Скопировать")
        save.title = busy ? L("Остановить") : (files.count > 1 ? L("Экспортировать все (%@)…", String(describing: files.count)) : L("Экспортировать…"))
        guard !busy && estimateSize else { return }
        estimate?.cancel()
        canvas.result = nil
        dimensions.stringValue = current.map { Self.pixels(options.outputSize($0.size)) } ?? "—"
        bytes.stringValue = ""
        guard let current else { return }
        let item = files[index]
        bytes.stringValue = L("Расчёт размера…")
        let showResult = canvas.showsResult
        if showResult { canvas.message = L("Обработка…") }
        estimate = Task { [weak self, worker] in
            do {
                try await Task.sleep(for: .milliseconds(showResult ? 140 : 350))
                let (n, image) = try await worker.inspect(item, recipe: options, showResult: showResult)
                guard !Task.isCancelled, let self else { return }
                if let image { self.canvas.result = NSImage(cgImage: image, size: options.outputSize(current.size)) }
                let delta = 100 * n / max(1, current.bytes) - 100
                self.bytes.stringValue = MacMetrics.bytes(Int64(n)) + "  (\(delta > 0 ? "+" : "")\(delta) %)"
            } catch {
                if !Task.isCancelled {
                    self?.bytes.stringValue = error.localizedDescription
                    if showResult { self?.canvas.message = error.localizedDescription }
                }
            }
        }
    }

    // The standard Edit → Copy action reaches this controller only when
    // a focused field or a sheet has not handled the command itself.
    @objc func copy(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, current != nil, exporting == nil,
              files.indices.contains(index) else { return }
        let item = files[index]
        let revision = board.changeCount
        copying = true
        status.stringValue = ""
        exporting = Task { [weak self, worker, recipe] in
            defer {
                if let self {
                    self.exporting = nil
                    self.copying = false
                    self.refresh(estimateSize: false)
                }
            }
            do {
                let payload = try await worker.clipboardPayload(item, recipe: recipe)
                try Task.checkCancellation()
                guard let self, let items = payload.pasteboardItems(temporary: false) else { return }
                guard self.board.changeCount == revision else {
                    self.status.stringValue = L("Буфер изменился. Повторите копирование.")
                    return
                }
                self.board.prepareForNewContents(with: .currentHostOnly)
                let ok = self.board.writeObjects(items)
                self.status.stringValue = ok ? L("Скопировано в буфер обмена") : L("Не удалось скопировать")
            } catch is CancellationError {
                self?.status.stringValue = L("Копирование отменено")
            } catch {
                self?.status.stringValue = error.localizedDescription
            }
        }
        refresh()
    }

    private func saveOrCancel() {
        if let exporting { exporting.cancel(); return }
        guard let window, !files.isEmpty else { return }
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.canCreateDirectories = true
        dialog.prompt = L("Сохранить копии")
        dialog.directoryURL = files[index].url?.deletingLastPathComponent()
        dialog.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = dialog.url { self?.export(to: url) }
        }
    }

    private func export(to folder: URL) {
        guard exporting == nil else { return }
        outputFiles.removeAll()
        exporting = Task { [weak self, worker, recipe, files, crops] in
            var failures = [String]()
            for (i, item) in files.enumerated() {
                if Task.isCancelled { break }
                self?.status.stringValue = L("Сохранение %@ из %@…", String(describing: i + 1), String(describing: files.count))
                var options = recipe
                options.crop = crops[item.id]?.rect ?? ImageRecipe.full
                do {
                    let result = try await worker.export(item, recipe: options, to: folder)
                    self?.outputFiles.append(result)
                } catch is CancellationError { break }
                catch { failures.append(item.name + " — " + error.localizedDescription) }
            }
            guard let self else { return }
            self.exporting = nil
            let summary = Task.isCancelled ? L("Остановлено. ") : ""
            self.status.stringValue = summary + L("Сохранено %@ из %@", String(describing: self.outputFiles.count), String(describing: files.count))
            self.refresh()
            if !failures.isEmpty, let window = self.window, window.isVisible {
                let alert = NSAlert()
                alert.messageText = L("Не удалось сохранить %@ из %@", String(describing: failures.count), String(describing: files.count))
                alert.informativeText = failures.prefix(5).joined(separator: "\n")
                await alert.beginSheetModal(for: window)
            }
        }
        refresh()
    }

    func windowWillClose(_ notification: Notification) {
        loading?.cancel()
        estimate?.cancel()
        exporting?.cancel()
        onClose?()
    }
}

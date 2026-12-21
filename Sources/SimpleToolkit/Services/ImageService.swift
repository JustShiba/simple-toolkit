import AppKit
import UniformTypeIdentifiers

@MainActor
final class ImageService: Utility {
    var openSettings: (() -> Void)?
    var willPresent: (() -> Void)?
    private var editor: ImageEditor?
    private var active = false
    var isPresenting: Bool { editor?.window?.isVisible == true }

    init(_ defaults: UserDefaults) {
        super.init(defaults, id: "image", title: "Изображения",
                   summary: "Обрезка, сжатие и конвертация файлов", symbol: "photo.on.rectangle")
    }

    override var bindings: [Binding] {
        [Binding(title: L("Открыть редактор"), shortcut: shortcut(Shortcut([.control, .option], key: 34)),
                 enabled: true) { [weak self] in self?.openShortcut() }]
    }

    static func imageFiles(_ urls: [URL]) -> [URL] {
        urls.filter { url in
            guard url.isFileURL, UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
            else { return false }
            return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        }
    }

    // Request just the selection, only in response to the global shortcut
    // with Finder in front. File names never become executable script text.
    private func openShortcut() {
        guard active else { return }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
        else { show(); return }
        let query = NSAppleScript(source: """
            with timeout of 4 seconds
                tell application id "com.apple.finder" to set chosenFiles to selection as alias list
                set paths to {}
                repeat with f in chosenFiles
                    set end of paths to POSIX path of (contents of f)
                end repeat
                return paths
            end timeout
            """)
        var error: NSDictionary?
        let selection = query?.executeAndReturnError(&error)
        var paths = [URL]()
        if let selection, selection.numberOfItems > 0 {
            for i in 1...selection.numberOfItems {
                if let path = selection.atIndex(i)?.stringValue { paths.append(URL(fileURLWithPath: path)) }
            }
        }
        let photos = Self.imageFiles(paths)
        open(photos)
        if error?[NSAppleScript.errorNumber] as? Int == -1743 {
            editor?.showHint(L("Разрешите доступ к Finder в разделе «Автоматизация» macOS."))
        } else if error != nil || (!paths.isEmpty && photos.isEmpty) {
            editor?.showHint(L("Выберите файлы изображений в Finder."))
        }
    }

    override func setRunning(_ enabled: Bool) {
        active = enabled
        if !enabled { editor?.close() }
    }

    @objc func show() { open([]) }
    func languageChanged() { editor?.languageChanged() }
    func hide() { editor?.window?.orderOut(nil) }

    func openFromHistory(_ clip: ClipPayload) {
        guard active else { return }
        if let bytes = clip.image {
            open([])
            editor?.addClipboard(bytes)
        } else {
            let photos = Self.imageFiles(clip.files)
            guard !photos.isEmpty else { NSSound.beep(); return }
            open(photos)
        }
    }

    private func open(_ urls: [URL]) {
        guard active else { openSettings?(); return }
        willPresent?()
        if editor == nil {
            let new = ImageEditor(defaults: defaults)
            new.onClose = { [weak self] in self?.editor = nil }
            editor = new
        }
        if editor?.window?.isMiniaturized == true { editor?.window?.deminiaturize(nil) }
        editor?.showWindow(nil)
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        if !urls.isEmpty { editor?.add(urls) }
    }

    static func files(_ board: NSPasteboard) -> [URL] {
        let legacy = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        if let paths = board.propertyList(forType: legacy) as? [String], !paths.isEmpty {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    @objc func editImages(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.imageFiles(Self.files(pboard))
        guard !urls.isEmpty else { error.pointee = L("Выберите файлы изображений в Finder.") as NSString; return }
        guard active else {
            openSettings?()
            error.pointee = L("Сначала включите сервис «Изображения» в Simple Toolkit.") as NSString
            return
        }
        open(urls)
    }

    override func makeSettings(in controller: ToolkitWindow) -> NSView {
        let button = ActionButton(L("Открыть…")) { [weak self] in self?.show() }
        return Controls.column([
            header(controller),
            Controls.section(L("Редактор"), Controls.group([
                shortcutRow(controller),
                Controls.row(L("Выбрать или перетащить файлы"), help: "image.files", controls: [button])
            ]), note: L("В Finder выделите изображения и нажмите правую кнопку мыши → Службы → Обработать изображения в Simple Toolkit.")),
            Controls.section(L("Экспорт"), Controls.group([
                toggle("remember", L("Запоминать формат, качество и размер"), default: true)
            ]), note: L("⌘C копирует обработанное изображение без сохранения файла. Для анимаций и многостраничных файлов используется первый кадр."))
        ], spacing: 20)
    }
}

import AppKit

@MainActor
final class ClipboardService: ToolkitService {
    let id = "clipboard"
    var title: String { L("История буфера") }
    var summary: String { L("Поиск и вставка ранее скопированных данных") }
    let symbol = "doc.on.clipboard"
    let needsAccessibility = true
    let needsClipboard = true
    static let defaultShortcut = Shortcut([.command, .shift], key: 9)
    static let sizes = [5, 10, 25, 50, 100, 250, 500, 1024]
    static let mib = 1024 * 1024

    private let defaults: UserDefaults
    private let editor: SelectionEditor
    private let board: NSPasteboard
    private let access: Access
    private let file: URL
    let store: ClipboardStore
    private var timer: Timer?
    private var revision = 0
    private var sleepReasons: Set<Notification.Name> = []
    private var lastWrite: Task<Void, Never>?
    private var picker: HistoryPicker?
    var isShowingHistory: Bool { picker != nil }
    func closeHistory() { picker?.dismiss() }
    var openPreferences: (() -> Void)?
    var imagesEnabled: (() -> Bool)?
    var editImage: ((ClipPayload, Bool) -> Void)?
    var onStatusChange: (() -> Void)?
    private(set) var warning: String?
    private(set) var hasEntries = false
    var running: Bool { timer != nil }

    init(defaults: UserDefaults, access: Access, editor: SelectionEditor, storageURL: URL? = nil,
         board: NSPasteboard = .general) {
        self.defaults = defaults
        self.editor = editor
        self.access = access
        self.board = board
        file = storageURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Simple Toolkit/Clipboard/history.sqlite3")
        store = ClipboardStore(file: file, capacity: Self.size(defaults) * Self.mib)
        editor.handleLocalCommand = { [weak self] command, layout in
            guard let picker = self?.picker else { return false }
            picker.convertQuery(using: command, layout: layout)
            return true
        }
        editor.onClipboardRestored = { [weak self] change in self?.revision = change }
        editor.beforeTemporaryCopy = { [weak self] in self?.checkForChanges() }
    }

    func refreshStorageStatus() {
        guard !running, FileManager.default.fileExists(atPath: file.path) else { return }
        enqueue { _ in }
    }

    func sessionChanged(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
             NSWorkspace.willSleepNotification:
            sleepReasons.insert(name)
        case NSWorkspace.screensDidWakeNotification:
            sleepReasons.remove(NSWorkspace.screensDidSleepNotification)
        case NSWorkspace.didWakeNotification:
            sleepReasons.remove(NSWorkspace.willSleepNotification)
        case NSWorkspace.sessionDidBecomeActiveNotification:
            sleepReasons.remove(NSWorkspace.sessionDidResignActiveNotification)
        default: return
        }
        if sleepReasons.isEmpty { access.refresh(screen: false) }
        setRunning(isEnabled)
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: "clipboard.enabled") }
        set { defaults.set(newValue, forKey: "clipboard.enabled") }
    }

    var shortcut: Shortcut {
        get {
            guard let data = defaults.data(forKey: "clipboard.shortcut"),
                  let saved = try? JSONDecoder().decode(Shortcut.self, from: data),
                  saved.validationError == nil else { return Self.defaultShortcut }
            return saved
        }
        set {
            guard newValue.validationError == nil else { return }
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "clipboard.shortcut")
        }
    }

    var bindings: [Binding] {
        [Binding(title: L("Открыть историю буфера"), shortcut: shortcut, enabled: true) { [weak self] in
            self?.showHistory()
        }]
    }

    var ignored: [String: String] {
        get { defaults.dictionary(forKey: "clipboard.ignored") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "clipboard.ignored") }
    }

    private static func size(_ defaults: UserDefaults) -> Int {
        let amount = defaults.integer(forKey: "clipboard.limit")
        return sizes.contains(amount) ? amount : 50
    }

    var limit: Int {
        get { Self.size(defaults) }
        set {
            guard Self.sizes.contains(newValue) else { return }
            defaults.set(newValue, forKey: "clipboard.limit")
            enqueue { store in try await store.setCapacity(newValue * Self.mib) }
        }
    }

    var diskUsage: Int {
        (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    func setRunning(_ enabled: Bool) {
        let run = enabled && isEnabled && access.trusted && access.canReadClipboard && sleepReasons.isEmpty
        guard run != running else { return }
        if !run {
            timer?.invalidate()
            timer = nil
            picker?.dismiss()
            return
        }
        // Never import a copy made before the user opted in, or while paused.
        revision = board.changeCount
        let capacity = limit * Self.mib
        enqueue { store in try await store.setCapacity(capacity) }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForChanges() }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func appLostFocus(_ app: NSRunningApplication) {
        // If Copy is immediately followed by switching apps, attribute it
        // before the next timer tick can misidentify the new foreground app.
        guard running else { return }
        checkForChanges(source: ClipSource(bundle: app.bundleIdentifier ?? "", name: app.localizedName ?? L("Неизвестно")))
    }

    func checkForChanges(source: ClipSource? = nil) {
        guard running, board.changeCount != revision, !editor.isTemporaryClipboard else { return }
        revision = board.changeCount
        access.refresh(screen: false)
        guard running, access.trusted, access.canReadClipboard else { return }
        let app = NSWorkspace.shared.frontmostApplication
        let origin = source ?? ClipSource(bundle: app?.bundleIdentifier ?? "", name: app?.localizedName ?? L("Неизвестно"))
        let copied = Date()
        let captured = ClipboardReader.capture(board, revision: revision, app: origin,
                                              ignored: Set(ignored.keys), budget: min(limit, 64) * Self.mib)
        // The first programmatic read can itself change the OS permission.
        access.refresh(screen: false)
        guard running, access.canReadClipboard, let (clip, source) = captured else { return }
        enqueue { store in
            _ = try await store.insert(clip, from: source, at: copied)
        }
    }

    /// Keep a user's Clear or Delete ordered after any pending large image.
    private func enqueue(_ work: @escaping @Sendable (ClipboardStore) async throws -> Void) {
        let previous = lastWrite
        lastWrite = Task { [weak self, store] in
            await previous?.value
            do {
                try await work(store)
                self?.hasEntries = try await store.hasEntries()
                self?.warning = nil
            } catch {
                self?.warning = L("Не удалось обновить историю. Проверьте свободное место и доступ к папке приложения.")
            }
            self?.onStatusChange?()
        }
    }

    func flush() async { await lastWrite?.value }

    func clear() {
        revision = board.changeCount
        enqueue { store in try await store.clear() }
    }

    func delete(_ id: Int64) {
        enqueue { store in try await store.delete(id) }
    }

    /// Copy the selected item. Text selections also re-enter history at the top,
    /// matching the clipboard order shown after a fresh copy.
    func copy(_ payload: ClipPayload, from source: ClipSource? = nil) -> Bool {
        access.refresh(screen: false)
        guard running, access.trusted, access.canReadClipboard,
              let items = payload.pasteboardItems(temporary: false) else { return false }
        checkForChanges()
        guard running else { return false }
        board.prepareForNewContents(with: .currentHostOnly)
        let success = board.writeObjects(items)
        revision = board.changeCount
        if success, let source {
            let copied = Date()
            enqueue { store in _ = try await store.insert(payload, from: source, at: copied) }
        }
        return success
    }

    func pasteCopiedHistory(to pid: pid_t) -> Bool {
        access.refresh(screen: false)
        guard running, access.trusted, access.canReadClipboard, board.changeCount == revision else { return false }
        return editor.pasteCopiedHistory(to: pid)
    }

    func showHistory() {
        if let picker {
            let active = picker.panel.isVisible && picker.panel.isKeyWindow && NSApp.isActive
            picker.dismiss(returnFocus: active)
            if active { return }
        }
        access.refresh(screen: false)
        guard running, access.trusted, access.canReadClipboard,
              let app = NSWorkspace.shared.frontmostApplication else { return }
        let window = HistoryPicker(service: self, destination: app) { [weak self] data in
            guard !app.isTerminated else { return false }
            return self?.paste(data, to: app.processIdentifier) ?? false
        }
        present(window, at: NSEvent.mouseLocation)
        // Request focus before potentially expensive pasteboard decoding.
        // The asynchronous first query waits for this write via flush().
        appLostFocus(app)
    }

    func present(_ window: HistoryPicker, at point: NSPoint) {
        picker?.dismiss()
        picker = window
        window.didClose = { [weak self, weak window] in
            if self?.picker === window { self?.picker = nil }
        }
        window.show(at: point)
    }

    func paste(_ payload: ClipPayload, to pid: pid_t) -> Bool {
        access.refresh(screen: false)
        guard running, access.trusted, access.canReadClipboard else { return false }
        checkForChanges()
        return running && editor.pasteHistory(payload, to: pid)
    }
}

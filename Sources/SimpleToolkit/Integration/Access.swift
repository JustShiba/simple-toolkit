import AppKit
import ApplicationServices
import ScreenCaptureKit
import ServiceManagement

@MainActor
final class Access {
    private(set) var trusted: Bool
    private(set) var requested: Bool
    private(set) var canReadClipboard: Bool
    private(set) var screen = false
    private let screenCheck: () -> Bool
    private let screenRequest: () -> Bool
    private let screenProbe: @MainActor () async -> Bool
    private(set) var pendingScreenRequest: Task<Void, Never>?
    private let openScreenSettings: () -> Void
    private let clipboardCheck: () -> Bool
    private let defaults: UserDefaults
    private let check: () -> Bool
    private var grantCheck: Timer?
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard, clipboardCheck: (() -> Bool)? = nil,
         screenCheck: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         screenRequest: @escaping () -> Bool = { CGRequestScreenCaptureAccess() },
         screenProbe: @escaping @MainActor () async -> Bool = {
             // Ask the same framework used by the ruler and window previews.
             // No stream is started and no image or window title is read.
             let sources = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
             return sources?.displays.isEmpty == false
         },
         openScreenSettings: @escaping () -> Void = {
             if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                 NSWorkspace.shared.open(url)
             }
         }, check: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.defaults = defaults
        self.screenCheck = screenCheck
        self.screenRequest = screenRequest
        self.screenProbe = screenProbe
        self.openScreenSettings = openScreenSettings
        self.screen = screenCheck()
        let readAccess = clipboardCheck ?? Self.clipboardAvailable
        self.clipboardCheck = readAccess
        canReadClipboard = readAccess()
        self.check = check
        trusted = check()
        requested = defaults.bool(forKey: "access.requested")
    }

    private static func clipboardAvailable() -> Bool {
        if #available(macOS 15.4, *) {
            switch NSPasteboard.general.accessBehavior {
            case .alwaysDeny, .ask: return false
            case .alwaysAllow, .default: return true
            @unknown default: return false
            }
        }
        return true
    }

    func requestScreen() {
        refresh()
        guard !screen, pendingScreenRequest == nil else { return }
        // A previous request may belong to a different build, or the user
        // may have removed the entry. Only macOS knows the current state.
        let granted = screenRequest()
        refresh()
        guard !screen else { return }
        if granted { watchSettings(); return }
        // Core Graphics may return false before macOS has registered the
        // current copy. Finish the explicit ScreenCaptureKit request before
        // opening the privacy pane, which otherwise may show an old list.
        pendingScreenRequest = Task { [weak self, screenProbe] in
            let available = await screenProbe()
            guard let self else { return }
            self.pendingScreenRequest = nil
            self.refresh()
            guard !self.screen else { return }
            if !available { self.openScreenSettings() }
            self.watchSettings()
        }
    }

    struct Report {
        let accessibility, postEvents, screen, displays: Bool
    }

    /// Run only at the user's request. Never prompt for a missing permission.
    func report(postCheck: () -> Bool = { CGPreflightPostEventAccess() }) async -> Report {
        refresh()
        let displays = screen ? await screenProbe() : false
        refresh()
        return Report(accessibility: trusted, postEvents: trusted && postCheck(),
                      screen: screen, displays: screen && displays)
    }

    func requestClipboard() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
            NSWorkspace.shared.open(url)
        }
        watchSettings()
    }

    func refresh(screen checkScreen: Bool = true) {
        let current = check()
        let clipboard = clipboardCheck()
        let allowed = checkScreen ? screenCheck() : screen
        guard current != trusted || clipboard != canReadClipboard || allowed != screen else { return }
        screen = allowed
        canReadClipboard = clipboard
        trusted = current
        onChange?()
    }

    func request() {
        refresh()
        guard !trusted else { return }
        let retry = requested
        requested = true
        defaults.set(true, forKey: "access.requested")
        let key = "AXTrustedCheckOptionPrompt"
        let granted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if retry && !granted {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        } else if !retry { onChange?() }
        watchSettings()
    }

    // React even when the user opens System Settings directly or switches
    // straight to an editor instead of returning to the toolkit.
    func watchSettings() {
        refresh()
        grantCheck?.invalidate()
        let deadline = Date().addingTimeInterval(90)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] timer in
            if Date() >= deadline { timer.invalidate() }
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.2
        grantCheck = timer
    }

    func settingsClosed() {
        grantCheck?.invalidate()
        grantCheck = nil
        refresh()
    }
}

@MainActor
enum Login {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static var wasLaunchedAtLogin: Bool {
        let current = NSAppleEventManager.shared().currentAppleEvent
        return current?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == AEKeyword(keyAELaunchedAsLogInItem)
    }

    static func change(to enable: Bool, in window: NSWindow) {
        do {
            if enable {
                if !needsApproval { try SMAppService.mainApp.register() }
                if needsApproval { SMAppService.openSystemSettingsLoginItems() }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = L("Не удалось изменить запуск при входе")
            alert.informativeText = L("Переместите Simple Toolkit в «Программы» и проверьте настройки объектов входа в macOS.")
            alert.beginSheetModal(for: window)
        }
    }
}

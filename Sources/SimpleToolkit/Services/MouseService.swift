import AppKit

@MainActor
final class MouseService: ToolkitService {
    let id = "mouse"
    var title: String { L("Мышь и трекпад") }
    var summary: String { L("Скорость указателя, направление и плавность прокрутки") }
    let symbol = "computermouse"
    let needsAccessibility = true
    let bindings: [Binding] = []
    let pointer: PointerSpeed
    let engine = ScrollEngine()
    private let defaults: UserDefaults
    private let canUseAccessibility: () -> Bool
    private var profiles = [InputSurface: ScrollProfile]()
    private var running = false
    private(set) var warning: String?
    var selected: InputSurface = .mouse

    init(defaults: UserDefaults, pointer: PointerSpeed = PointerSpeed(),
         canUseAccessibility: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.defaults = defaults
        self.pointer = pointer
        self.canUseAccessibility = canUseAccessibility
        for device in InputSurface.allCases {
            if let data = defaults.data(forKey: "mouse." + device.rawValue),
               let profile = try? JSONDecoder().decode(ScrollProfile.self, from: data) {
                profiles[device] = profile.validated(for: device)
            }
        }
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: "mouse.enabled") }
        set { defaults.set(newValue, forKey: "mouse.enabled") }
    }

    func profile(for device: InputSurface) -> ScrollProfile { profiles[device] ?? .defaults(for: device) }

    func edit(_ device: InputSurface, change: (inout ScrollProfile) -> Void) {
        var next = profile(for: device)
        let previous = next
        change(&next)
        next = next.validated(for: device)
        guard next != previous else { return }
        warning = nil
        if running && next.pointer != previous.pointer && !pointer.apply(next.pointer, to: device) {
            next.pointer = previous.pointer
            warning = L("Не удалось изменить скорость указателя. Проверьте подключение устройства.")
        }
        profiles[device] = next
        defaults.set(try? JSONEncoder().encode(next), forKey: "mouse." + device.rawValue)
        if running { updateScroll() }
    }

    func setRunning(_ enabled: Bool) {
        guard enabled, canUseAccessibility() else {
            running = false
            engine.stop()
            pointer.restore()
            return
        }
        guard !running else { return }
        running = enabled
        warning = nil
        for device in InputSurface.allCases {
            if !pointer.apply(profile(for: device).pointer, to: device) {
                warning = L("Не удалось настроить указатель. Проверьте подключение устройства.")
            }
        }
        updateScroll()
    }

    private func updateScroll() {
        guard engine.configure(mouse: profile(for: .mouse), trackpad: profile(for: .trackpad)) else {
            setRunning(false)
            isEnabled = false
            warning = L("Не удалось включить прокрутку. Проверьте «Универсальный доступ» в настройках macOS.")
            return
        }
    }
}

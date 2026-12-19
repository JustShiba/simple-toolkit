import AppKit
import IOKit.ps
import IOKit.pwr_mgt

struct PowerInfo {
    let level: Int
    let charging: Bool
    let plugged: Bool

    static func read() -> Self? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for item in list {
            guard let d = IOPSGetPowerSourceDescription(snapshot, item)?.takeUnretainedValue() as? [String: Any],
                  let current = d["Current Capacity"] as? Int, let max = d["Max Capacity"] as? Int, max > 0 else { continue }
            return Self(level: 100 * current / max, charging: d["Is Charging"] as? Bool == true,
                        plugged: d["Power Source State"] as? String == "AC Power")
        }
        return nil
    }
}

@MainActor
final class AwakeService: Utility {
    private var assertion: IOPMAssertionID = 0
    private var timer: Timer?
    private var powerSource: CFRunLoopSource?
    private(set) var end: Date?
    private var selected = false
    private var warning: String?
    var acquire: (Bool) -> IOPMAssertionID? = { display in
        var token: IOPMAssertionID = 0
        let type = display ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        guard IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                  L("Simple Toolkit — режим без сна") as CFString, &token) == kIOReturnSuccess else { return nil }
        return token
    }
    var release: (IOPMAssertionID) -> Void = { _ = IOPMAssertionRelease($0) }
    override var isEnabled: Bool {
        get { selected }
        set { selected = newValue; if !newValue { warning = nil } }
    }
    init(_ defaults: UserDefaults) {
        super.init(defaults, id: "awake", title: "Без сна", summary: "Не давать Mac засыпать во время работы", symbol: "cup.and.saucer")
    }
    var minutes: Int {
        let n = defaults.object(forKey: "awake.minutes") as? Int ?? 60
        return (0...1440).contains(n) ? n : 60
    }
    var status: String {
        if let warning { return warning }
        if let end { return L("До ") + DateFormatter.localizedString(from: end, dateStyle: .none, timeStyle: .short) }
        return assertion != 0 ? L("До выключения") : L("Начать сеанс")
    }
    override func setRunning(_ enabled: Bool) {
        if !enabled { stop(); return }
        guard assertion == 0 else { return }
        warning = nil
        guard !lowPower(PowerInfo.read()) else { finish(L("Недостаточно заряда")); return }
        guard let token = acquire(flag("display", true)) else { finish(L("macOS не разрешила запрет сна")); return }
        assertion = token
        if minutes > 0 {
            let duration = Double(minutes) * 60
            end = Date().addingTimeInterval(duration)
            let clock = Timer(timeInterval: duration, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(nil) }
            }
            timer = clock
            RunLoop.main.add(clock, forMode: .common)
        }
        if defaults.integer(forKey: "awake.limit") > 0,
           let source = IOPSNotificationCreateRunLoopSource({ pointer in
               guard let pointer else { return }
               MainActor.assumeIsolated { Unmanaged<AwakeService>.fromOpaque(pointer).takeUnretainedValue().check() }
           }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            powerSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    func lowPower(_ battery: PowerInfo?) -> Bool {
        guard let battery, !battery.plugged else { return false }
        let limit = defaults.integer(forKey: "awake.limit")
        return limit > 0 && battery.level <= limit
    }
    func check() {
        guard assertion != 0 else { return }
        if let end, end <= Date() { finish(nil) }
        else if lowPower(PowerInfo.read()) { finish(L("Сеанс завершён из-за низкого заряда")) }
    }
    private func stop() {
        if assertion != 0 { release(assertion); assertion = 0 }
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        powerSource = nil
        timer?.invalidate()
        timer = nil
        end = nil
    }
    private func finish(_ message: String?) {
        stop()
        selected = false
        warning = message
        DispatchQueue.main.async { [weak self] in self?.notify?() }
    }
    private func restart() {
        stop()
        notify?()
    }
    override func makeSettings(in controller: ToolkitWindow) -> NSView {
        let changed = { [weak self] in self?.restart() }
        return Controls.column([
            header(controller, title: status),
            Controls.section(L("Сеанс"), Controls.group([
                choice("minutes", L("Продолжительность"), [(15,L("15 минут")), (30,L("30 минут")), (60,L("1 час")), (120,L("2 часа")), (240,L("4 часа")), (480,L("8 часов")), (0,L("Без ограничения"))], initial: 60) { changed() },
                toggle("display", L("Оставлять экран включённым"), default: true) { changed() },
                choice("limit", L("Завершить при заряде"), [(0,L("Не учитывать")),(10,"10%"),(20,"20%"),(30,"30%"),(50,"50%")], initial: 0) { changed() }
            ]), note: L("Сеанс продолжается после закрытия окна. Изменение параметров запустит отсчёт заново. Закрытие крышки и ручной переход в сон по-прежнему работают."))
        ], spacing: 20)
    }
}

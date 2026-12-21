import AppKit

private typealias UI = Controls

private final class SpeedSlider: NSSlider {
    let update: (Int) -> Void

    init(_ title: String, value: Int, range: ClosedRange<Int>, step: Int, action: @escaping (Int) -> Void) {
        update = action
        super.init(frame: .zero)
        controlSize = .small
        minValue = Double(range.lowerBound)
        maxValue = Double(range.upperBound)
        integerValue = value
        self.step = step
        isContinuous = true
        setAccessibilityLabel(title)
        widthAnchor.constraint(equalToConstant: 142).isActive = true
        target = self
        self.action = #selector(moved)
    }
    private var step = 1
    required init?(coder: NSCoder) { fatalError() }

    @objc private func moved() {
        let n = Int(((doubleValue - minValue) / Double(step)).rounded())
        integerValue = Int(minValue) + n * step
        update(integerValue)
    }
}

private final class DevicePicker: NSSegmentedControl {
    private let select: (InputSurface) -> Void

    init(current: InputSurface, select: @escaping (InputSurface) -> Void) {
        self.select = select
        super.init(frame: .zero)
        segmentCount = 2
        trackingMode = .selectOne
        for (i, device) in InputSurface.allCases.enumerated() {
            setLabel(device.title, forSegment: i)
            setWidth(88, forSegment: i)
            if device == current { selectedSegment = i }
        }
        setAccessibilityLabel(L("Устройство"))
        target = self
        action = #selector(changed)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() {
        guard InputSurface.allCases.indices.contains(selectedSegment) else { return }
        select(InputSurface.allCases[selectedSegment])
    }
}

extension MouseService {
    func makeSettings(in controller: ToolkitWindow) -> NSView {
        let device = selected
        let p = profile(for: device)
        let picker = DevicePicker(current: device) { [weak controller] device in
            self.selected = device
            controller?.render()
        }
        let top = UI.line([picker, SettingInfo(L("Устройство"), "mouse.device"), UI.spacer(), controller.alwaysAvailable(UI.line([UI.label(L("Включить сервис")), SettingInfo(title, id), controller.serviceToggle(self)], spacing: 5))], spacing: 5)
        var sections: [NSView] = [top]
        if !controller.toolkit.authorized(self) { sections.append(controller.accessGroup(for: self)) }
        if let warning { sections.append(controller.alwaysAvailable(UI.hint(warning))) }
        if !controller.toolkit.isActive(self) {
            let natural = UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true
            let state = natural ? L("включена") : L("выключена")
            sections.append(controller.alwaysAvailable(UI.hint(L("Сейчас направление задаёт macOS. Естественная прокрутка ") + state + L(" для мыши и трекпада."))))
        }

        let save: ((inout ScrollProfile) -> Void) -> Void = { [weak controller] change in
            let previous = self.warning
            self.edit(device, change: change)
            if self.warning != previous || self.warning != nil { controller?.render() }
        }

        func number(_ title: String, _ help: String, _ path: WritableKeyPath<ScrollProfile, Int>,
                    _ range: ClosedRange<Int>, step: Int, unit: String, zero: String? = nil) -> NSView {
            func format(_ value: Int) -> String { value == 0 ? (zero ?? "0" + unit) : String(value) + unit }
            let value = p[keyPath: path]
            let text = UI.label(format(value), size: 12, color: .secondaryLabelColor)
            text.alignment = .right
            text.widthAnchor.constraint(equalToConstant: 56).isActive = true
            let slider = SpeedSlider(title, value: value, range: range, step: step) { [weak text] value in
                text?.stringValue = format(value)
                save { $0[keyPath: path] = value }
            }
            return UI.row(title, help: "mouse." + help, controls: [slider, text])
        }

        func toggle(_ title: String, _ help: String, _ path: WritableKeyPath<ScrollProfile, Bool>) -> NSView {
            let control = Toggle(title, on: p[keyPath: path]) { value in save { $0[keyPath: path] = value } }
            return UI.row(title, help: "mouse." + help, controls: [control])
        }

        let system = pointer.systemPercent(device)
        let cursor = UI.label(p.pointer.map { String($0) + "%" } ?? L("Авто"), size: 12, color: .secondaryLabelColor)
        cursor.alignment = .right
        cursor.widthAnchor.constraint(equalToConstant: 56).isActive = true
        let tracking = SpeedSlider(L("Скорость указателя"), value: p.pointer ?? system ?? 0, range: 0...100, step: 1) { [weak cursor] value in
            cursor?.stringValue = String(value) + "%"
            save { $0.pointer = value }
        }
        tracking.isEnabled = system != nil
        tracking.isContinuous = false
        tracking.toolTip = L("Чувствительность указателя в диапазоне macOS. Сброс возвращает исходную скорость.")
        let reset = ActionButton(L("Сбросить")) { [weak controller] in
            self.edit(device) { $0 = ScrollProfile() }
            controller?.render()
        }
        reset.controlSize = .small
        reset.toolTip = L("Вернуть системные настройки только для выбранного устройства")
        sections.append(UI.section(device.title, UI.group([
            UI.row(L("Скорость указателя"), help: "mouse.pointer", detail: system == nil ? L("Недоступно для этого устройства") : nil,
                   controls: [tracking, cursor])
        ]), help: "mouse.reset", accessory: reset))
        var rows = [number(L("Скорость прокрутки"), "speed", \.speed, 25...600, step: 5, unit: "%")]
        if device == .mouse {
            rows.append(number(L("Шаг колеса"), "step", \.step, 0...150, step: 5, unit: L(" пт"), zero: L("Авто")))
            rows.append(number(L("Плавность"), "smoothing", \.smoothing, 0...300, step: 5, unit: L(" мс"), zero: L("Выкл.")))
        } else {
            rows.append(number(L("Инерция"), "momentum", \.momentum, 0...200, step: 5, unit: "%", zero: L("Выкл.")))
        }
        rows.append(toggle(L("Реверс по вертикали"), "reverseVertical", \.reverseVertical))
        rows.append(toggle(L("Реверс по горизонтали"), "reverseHorizontal", \.reverseHorizontal))
        let help = device == .mouse
            ? L("«Быстрый профиль» задаёт шаг 35 пт, скорость 300% и плавность 115 мс. Это близко к Mos с параметрами 35, 3.00 и 3.90.")
            : L("Инерция задаёт прокрутку после отрыва пальцев. Сенсорные мыши с жестами могут использовать этот профиль.")
        let preset: ActionButton? = device == .mouse ? ActionButton(L("Быстрый профиль")) { [weak controller] in
            let profile = ScrollProfile.defaults(for: .mouse)
            self.edit(.mouse) {
                $0.speed = profile.speed
                $0.step = profile.step
                $0.smoothing = profile.smoothing
            }
            controller?.render()
        } : nil
        preset?.controlSize = .small
        preset?.toolTip = L("Применить профиль прокрутки, близкий к настройкам Mos")
        sections.append(UI.section(L("Прокрутка"), UI.group(rows), accessory: preset, note: help))
        return UI.column(sections, spacing: 17)
    }
}

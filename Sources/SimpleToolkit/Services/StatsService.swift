import AppKit

private final class LoadChart: NSView {
    var values: [Int] = [] { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 16, dy: 5)
        NSColor.secondaryLabelColor.withAlphaComponent(0.10).setFill()
        NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        let path = NSBezierPath()
        let points = values.count > 1 ? values : values + values
        for (i,n) in points.enumerated() {
            let pt = CGPoint(x: r.minX + 5 + CGFloat(i) / CGFloat(points.count - 1) * (r.width - 10),
                             y: r.minY + 4 + CGFloat(n) / 100 * (r.height - 8))
            if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
        }
        NSColor.controlAccentColor.setStroke()
        path.lineJoinStyle = .round
        path.lineWidth = 1.8
        path.stroke()
    }
}

// A single read-only view keeps menu selection and keyboard focus on
// the Settings command. Labels stay readable even in a disabled menu item.
private final class MonitorReadout: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private var y: CGFloat = 5
    let chart = LoadChart(frame: CGRect(x: 0, y: 0, width: 318, height: 54))
    private var fields: [String: NSTextField] = [:]

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 318, height: 1))
        field(L("Процессор"))
        chart.setFrameOrigin(NSPoint(x: 0, y: y))
        addSubview(chart)
        y += chart.frame.height
        for key in ["Графика", "Память", "Диск", "Нагрев", "Питание"] { field(L(key)) }
        separator()
        field(L("Получено"))
        field(L("Отправлено"))
        let devices = MacMetrics.accessories()
        if !devices.isEmpty { separator() }
        for (name, value) in devices.prefix(6) { field(name, value: value) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func separator() {
        let line = NSBox(frame: CGRect(x: 16, y: y + 6, width: 286, height: 1))
        line.boxType = .separator
        addSubview(line)
        y += 13
    }

    func field(_ name: String, value: String? = nil) {
        let label = Controls.label(name, size: 12, color: .secondaryLabelColor)
        let data = Controls.label(value ?? "—", size: 12, weight: .medium)
        data.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        data.alignment = .right
        let split: CGFloat = value == nil ? 126 : 206
        label.frame = CGRect(x: 16, y: y + 3, width: split - 20, height: 17)
        data.frame = CGRect(x: split, y: y + 3, width: 302 - split, height: 17)
        addSubview(label)
        addSubview(data)
        if value == nil { fields[name] = data }
        y += 23
        setFrameSize(NSSize(width: 318, height: y + 4))
    }

    func update(_ name: String, _ value: String) {
        if let field = fields[name], field.stringValue != value { field.stringValue = value }
    }
}

enum MenuMetric: Int, CaseIterable {
    // Keep the original stats.mode values for users upgrading from 1.6.
    case cpu = 0, gpu = 4, memory = 1, disk = 5, network = 2, battery = 3, world = 6

    var title: String {
        switch self {
        case .cpu: L("Процессор")
        case .gpu: L("Графика")
        case .memory: L("Память")
        case .disk: L("Диск")
        case .network: L("Сеть")
        case .battery: L("Аккумулятор")
        case .world: L("Мировые часы")
        }
    }
}

@MainActor
final class StatsService: Utility, NSMenuDelegate {
    private(set) var metrics: Set<MenuMetric>
    private var item: NSStatusItem?
    private var previous: HostCounters?
    private var timer: Timer?
    private var history = [Int]()
    private var showing = false
    private weak var readout: MonitorReadout?
    private var cpu = 0, down: Int64 = 0, up: Int64 = 0
    var openSettings: (() -> Void)?
    private let metricControls = NSHashTable<NSButton>.weakObjects()
    private weak var settingsWindow: ToolkitWindow?
    // City indices are persisted. Append new cities without reordering.
    private static let cities: [(name: String, code: String, zone: String)] = [
        ("Выкл.", "", ""), ("Лондон", "LON", "Europe/London"),
        ("Берлин", "BER", "Europe/Berlin"), ("Минск", "MSQ", "Europe/Minsk"),
        ("Москва", "MOW", "Europe/Moscow"), ("Дубай", "DXB", "Asia/Dubai"),
        ("Токио", "TYO", "Asia/Tokyo"), ("Сингапур", "SIN", "Asia/Singapore"),
        ("Нью-Йорк", "NYC", "America/New_York"), ("Лос-Анджелес", "LA", "America/Los_Angeles"),
        ("UTC", "UTC", "UTC"), ("Киев", "KYIV", "Europe/Kyiv")
    ]
    private var clockOnly: Bool { metrics == [.world] && !showing }
    private var interval: Int {
        let n = defaults.integer(forKey: "stats.interval")
        return [1,2,5,10,30].contains(n) ? n : 5
    }
    init(_ defaults: UserDefaults) {
        let saved = defaults.array(forKey: "stats.metrics") as? [Int] ?? []
        let valid = Set(saved.compactMap(MenuMetric.init(rawValue:)))
        let previous = MenuMetric(rawValue: defaults.integer(forKey: "stats.mode")) ?? .cpu
        metrics = valid.isEmpty ? [previous] : valid
        super.init(defaults, id: "stats", title: "Мониторинг Mac",
                   summary: "Нагрузка, память, диск, сеть и аккумулятор в строке меню", symbol: "chart.xyaxis.line")
    }
    func setMetric(_ metric: MenuMetric, enabled: Bool) {
        guard enabled != metrics.contains(metric), enabled || metrics.count > 1 else { return }
        if enabled { metrics.insert(metric) } else { metrics.remove(metric) }
        defaults.set(metrics.map(\.rawValue).sorted(), forKey: "stats.metrics")
        if item != nil {
            sample()
            schedule()
        }
    }

    override func setRunning(_ enabled: Bool) {
        guard enabled != (item != nil) else { return }
        if !enabled {
            timer?.invalidate()
            timer = nil
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            previous = nil
            history.removeAll()
            showing = false
            readout = nil
            return
        }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        status.button?.toolTip = title
        status.menu = makeMenu()
        item = status
        previous = clockOnly ? nil : HostCounters.sample()
        sample()
        schedule()
    }
    func languageChanged() {
        guard let item else { return }
        item.button?.toolTip = title
        sample()
    }

    private func schedule() {
        timer?.invalidate()
        guard item != nil else { return }
        // Each selectable interval divides a minute. Align one timer to
        // the next boundary so clocks roll over even with 30-second samples.
        let step = clockOnly ? 60.0 : Double(interval)
        let now = Date.timeIntervalSinceReferenceDate
        let first = Date(timeIntervalSinceReferenceDate: (floor(now / step) + 1) * step)
        let timer = Timer(fire: first, interval: step, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = metrics.contains(.world) ? 0.1 : step * 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    private func sample() {
        let times = clockReadings(at: Date())
        let clockText = times.map { $0.code + " " + $0.time }.joined(separator: "   ")
        if clockOnly {
            previous = nil
            if item?.button?.title != clockText { item?.button?.title = clockText }
            return
        }
        let now = HostCounters.sample()
        if previous == nil { previous = now }
        if let old = previous, now.time - old.time >= 0.15 {
            (cpu, down, up) = now.since(old)
            if history.count == 60 { history.removeFirst() }
            history.append(cpu)
            previous = now
        }
        let ram = metrics.contains(.memory) || showing ? MacMetrics.memory() : nil
        let power = metrics.contains(.battery) || showing ? PowerInfo.read() : nil
        let gpu = metrics.contains(.gpu) || showing ? MacMetrics.gpu() : nil
        let disk = metrics.contains(.disk) || showing ? MacMetrics.disk() : nil
        let title = MenuMetric.allCases.filter(metrics.contains).map { metric -> String in
            switch metric {
            case .world: return clockText
            case .cpu: return "CPU \(cpu)%"
            case .gpu: return gpu.map { "GPU \($0)%" } ?? "GPU —"
            case .memory: return "RAM \(ram?.percent ?? 0)%"
            case .disk: return disk.map { L("Диск") + " \($0.percent)%" } ?? L("Диск") + " —"
            case .network: return "↓" + MacMetrics.rate(down) + " ↑" + MacMetrics.rate(up)
            case .battery: return power.map { L("АКБ %@%%", String($0.level)) } ?? L("Питание · AC")
            }
        }.joined(separator: "   ")
        if item?.button?.title != title { item?.button?.title = title }
        guard showing, let ram else { return }
        readout?.chart.values = history
        func row(_ label: String, _ value: String) { readout?.update(label, value) }
        row(L("Процессор"), "\(cpu)%")
        row(L("Графика"), gpu.map { "\($0)%" } ?? L("Нет данных"))
        row(L("Память"), MacMetrics.bytes(ram.used) + " / " + MacMetrics.bytes(ram.total))
        row(L("Нагрев"), MacMetrics.thermal)
        row(L("Получено"), MacMetrics.rate(down))
        row(L("Отправлено"), MacMetrics.rate(up))
        row(L("Диск"), disk.map { MacMetrics.bytes($0.used) + " / " + MacMetrics.bytes($0.total) } ?? L("Нет данных"))
        row(L("Питание"), power.map { "\($0.level)% · " + ($0.charging ? L("Зарядка") : $0.plugged ? L("От сети") : L("Батарея")) } ?? L("От сети"))
        for clock in times { row(clock.name, clock.time) }
    }

    private var cityPair: (first: Int, second: Int) {
        let first = defaults.integer(forKey: "stats.first")
        let second = defaults.integer(forKey: "stats.second")
        func valid(_ i: Int) -> Bool { i > 0 && Self.cities.indices.contains(i) }
        let main = valid(first) ? first : valid(second) ? second : 10
        return (main, valid(second) && main != second ? second : 0)
    }

    func clockReadings(at date: Date) -> [(name: String, code: String, time: String)] {
        guard metrics.contains(.world) else { return [] }
        let pair = cityPair
        return [pair.first, pair.second].compactMap { i in
            guard i > 0 else { return nil }
            let city = Self.cities[i]
            guard let zone = TimeZone(identifier: city.zone) else { return nil }
            let local = Int(floor(date.timeIntervalSince1970)) + zone.secondsFromGMT(for: date)
            let day = (local % 86400 + 86400) % 86400
            return (L(city.name), city.code, String(format: "%02d:%02d", day / 3600, day / 60 % 60))
        }
    }

    private func cityPicker(first: Bool) -> NSView {
        let pair = cityPair
        let options: [(id: String, title: String)] = Self.cities.enumerated().compactMap { index, city in
            if first ? index == 0 : index == pair.first { return nil }
            return (String(index), L(city.name))
        }
        let title = first ? L("Первый город") : L("Второй город")
        let control = LayoutMenu(title, choices: options, current: String(first ? pair.first : pair.second)) { [weak self] id in
            guard let self, self.metrics.contains(.world), let i = Int(id) else { return }
            let old = self.cityPair
            let primary = first ? i : old.first
            let secondary = first ? (i == old.second ? old.first : old.second) : i
            self.defaults.set(primary, forKey: "stats.first")
            self.defaults.set(secondary, forKey: "stats.second")
            if self.item != nil { self.sample() }
            self.settingsWindow?.render()
        }
        control.isEnabled = metrics.contains(.world)
        return Controls.row(title, help: first ? "stats.first" : "stats.second", controls: [control])
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        let values = NSMenuItem()
        values.isEnabled = false
        menu.addItem(values)
        menu.addItem(.separator())
        let settings = menu.addItem(withTitle: L("Настройки мониторинга…"),
                                    action: #selector(openMonitorSettings(_:)), keyEquivalent: "")
        settings.target = self
        settings.isEnabled = true
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !showing, let values = menu.items.first else { return }
        let view = MonitorReadout()
        if metrics.contains(.world) {
            view.separator()
            for clock in clockReadings(at: Date()) { view.field(clock.name) }
        }
        values.view = view
        readout = view
        menu.items.last?.title = L("Настройки мониторинга…")
    }

    func menuWillOpen(_ menu: NSMenu) {
        showing = true
        if metrics == [.world] { schedule() }
        sample()
    }

    func menuDidClose(_ menu: NSMenu) {
        showing = false
        if clockOnly { schedule() }
    }

    @objc private func openMonitorSettings(_ sender: NSMenuItem) {
        // Wait for AppKit to finish restoring focus after menu tracking.
        DispatchQueue.main.async { [weak self] in self?.openSettings?() }
    }

    @objc private func toggleMetric(_ sender: NSButton) {
        guard let metric = MenuMetric(rawValue: sender.tag) else { return }
        setMetric(metric, enabled: sender.state == .on)
        if metric == .world { settingsWindow?.render(); return }
        for button in metricControls.allObjects { refreshMetricButton(button) }
    }

    private func refreshMetricButton(_ button: NSButton) {
        guard let metric = MenuMetric(rawValue: button.tag) else { return }
        let on = metrics.contains(metric)
        button.state = on ? .on : .off
        button.isEnabled = !on || metrics.count > 1
        button.toolTip = button.isEnabled ? nil : L("Выберите ещё один показатель, чтобы отключить этот.")
    }

    private func metricPicker() -> NSView {
        metricControls.removeAllObjects()
        let options = MenuMetric.allCases.map { metric in
            let check = NSButton(checkboxWithTitle: metric.title, target: self, action: #selector(toggleMetric(_:)))
            check.tag = metric.rawValue
            check.controlSize = .small
            check.font = .systemFont(ofSize: 12)
            metricControls.add(check)
            refreshMetricButton(check)
            return Controls.line([check, SettingInfo(metric.title, "stats." + String(describing: metric))], spacing: 2)
        }
        let rows: [[NSView]] = stride(from: 0, to: options.count, by: 3).map { offset in
            (0..<3).map { i in
                let index = offset + i
                return options.indices.contains(index) ? options[index] : NSGridCell.emptyContentView
            }
        }
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 16
        grid.rowSpacing = 12
        grid.xPlacement = .leading
        for i in 0..<3 { grid.column(at: i).width = 130 }
        let area = Controls.line([grid, Controls.spacer()])
        area.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        return area
    }

    override func makeSettings(in controller: ToolkitWindow) -> NSView {
        settingsWindow = controller
        let cities = Controls.section(L("Часы в панели"), Controls.group([
            cityPicker(first: true), cityPicker(first: false)
        ]))
        if !metrics.contains(.world) && controller.toolkit.isActive(self) { cities.alphaValue = 0.66 }
        return Controls.column([
            header(controller),
            Controls.section(L("Строка меню"), Controls.group([
                metricPicker(),
                choice("interval", L("Обновление"), [1,2,5,10,30].map { ($0,L("%@ с", String(describing: $0))) }, initial: 5) { [weak self] in self?.schedule() }
            ]), note: L("Нажмите на показатель, чтобы увидеть график процессора и сведения о системе. Частое обновление повышает расход энергии.")),
            cities
        ], spacing: 20)
    }
}

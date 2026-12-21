import AppKit
@preconcurrency import ScreenCaptureKit

private extension AXUIElement {
    func attr(_ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self,key as CFString,&result) == .success else { return nil }
        return result
    }
    func point() -> CGPoint? {
        guard let raw = attr(kAXPositionAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(raw as! AXValue,.cgPoint,&p) ? p : nil
    }
}

@MainActor
private struct WindowEntry {
    let source: SCWindow?
    let app: NSRunningApplication
    let name: String
    let document: WindowInventory.Document
    var title: String { document.title.isEmpty ? name : document.title }

    func control() -> AXUIElement? {
        let target = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(target,0.12)
        guard let list = target.attr(kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let named = list.filter { ($0.attr(kAXTitleAttribute) as? String ?? "") == document.title }
        if named.count == 1 { return named.first }
        let same = (named.isEmpty ? list : named).filter {
            guard let p = $0.point() else { return false }
            return abs(p.x-document.frame.minX) < 3 && abs(p.y-document.frame.minY) < 3
        }
        return same.count == 1 ? same.first : nil
    }
    func perform(_ action: Int) {
        if action == 4 { app.terminate(); return }
        let win = control()
        if action == 0 {
            app.unhide()
            if let win {
                AXUIElementSetAttributeValue(win,kAXMinimizedAttribute as CFString,kCFBooleanFalse)
            }
            if #available(macOS 14, *) { NSApp.yieldActivation(to:app) }
            app.activate(options: [])
            if let win {
                AXUIElementPerformAction(win,kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(win,kAXMainAttribute as CFString,kCFBooleanTrue)
            }
            return
        }
        guard let win else { NSSound.beep(); return }
        let result: AXError
        if action == 1 {
            guard let raw = win.attr(kAXCloseButtonAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { NSSound.beep(); return }
            result = AXUIElementPerformAction(raw as! AXUIElement,kAXPressAction as CFString)
        } else {
            let key = action == 2 ? kAXMinimizedAttribute : "AXFullScreen"
            let current = win.attr(key) as? Bool ?? false
            result = AXUIElementSetAttributeValue(win,key as CFString,current ? kCFBooleanFalse : kCFBooleanTrue)
        }
        if result != .success { NSSound.beep() }
    }
}

private final class WindowCard: NSView {
    let preview = NSImageView()
    var action: ((Int)->Void)?
    var selected = false { didSet { paint() } }
    private var hover = false
    init(frame: NSRect, entry: WindowEntry) {
        super.init(frame:frame)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 2
        let w = frame.width
        let caption = Controls.label(entry.title, size:12, weight:.medium)
        caption.frame = NSRect(x:10,y:8,width:w-20,height:17)
        caption.alignment = .center
        let app = Controls.label(entry.name,size:11,color:.secondaryLabelColor)
        app.frame = NSRect(x:10,y:frame.height-25,width:w-106,height:17)
        preview.frame = NSRect(x:8,y:30,width:w-16,height:frame.height-62)
        preview.imageScaling = .scaleProportionallyDown
        preview.image = entry.app.icon
        [caption,app,preview].forEach { addSubview($0) }
        let symbols = ["xmark.circle","minus.circle","arrow.up.left.and.arrow.down.right","power"]
        for (i,symbol) in symbols.enumerated() {
            let title = [L("Закрыть окно"),L("Свернуть или восстановить"),L("Во весь экран"),L("Завершить приложение")][i]
            let button = ActionButton("") { [weak self] in self?.action?(i+1) }
            button.frame = NSRect(x:w-93+CGFloat(i)*21,y:frame.height-27,width:20,height:21)
            button.isBordered = false
            button.image = NSImage(systemSymbolName:symbol,accessibilityDescription:title)
            button.toolTip = title
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(title)
            addSubview(button)
        }
        toolTip = entry.name + " · " + entry.title
        setAccessibilityLabel(toolTip)
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],owner:self,userInfo:nil))
        paint()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func paint() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hover || selected ? 0.1 : 0.045).cgColor
        layer?.borderColor = (selected || hover ? NSColor.controlAccentColor : NSColor.clear).cgColor
    }
    override func mouseEntered(with event:NSEvent) { hover = true; paint() }
    override func mouseExited(with event:NSEvent) { hover = false; paint() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }
    override func mouseDown(with event:NSEvent) { action?(0) }
    override func otherMouseDown(with event:NSEvent) { if event.buttonNumber == 2 { action?(1) } }
}

@MainActor
final class WindowService: Utility, NSSearchFieldDelegate, NSWindowDelegate {
    private var monitors = [Any]()
    private var hoverTask: Task<Void,Never>?
    private var load: Task<Void,Never>?
    private var thumbnails: Task<Void,Never>?
    private var panel: NSPanel?
    private var search: NSSearchField?
    private var entries = [WindowEntry]()
    private var results = [WindowEntry]()
    private var cards = [WindowCard]()
    private var selected = 0
    private var pageSize = 1
    private var anchor = CGPoint.zero
    private var previous: NSRunningApplication?
    private var switching = false
    private var released = false
    private var searching = false
    private var hold = Modifiers.option
    private var active = false
    private var hoverEnabled = false
    private var hoverDelay = 300
    private var sampling: Task<Void, Never>?
    private var hoverPID: pid_t?
    private var pendingTabs = 0
    var isSwitching: Bool { switching }

    init(_ defaults: UserDefaults) {
        super.init(defaults, id:"windows", title:"Окна и Dock", summary:"Миниатюры при наведении и переключение между окнами",
                   symbol:"macwindow.on.rectangle", accessibility:true, screen:true)
    }
    override var bindings: [Binding] {
        [Binding(title:L("Переключить окно"),shortcut:shortcut(Shortcut(.option,key:48)),enabled:true) { [weak self] in self?.cycle() }]
    }
    override func setRunning(_ enabled: Bool) {
        guard active != enabled else { return }
        active = enabled
        configureHover()
        if !enabled {
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors.removeAll()
            close()
            return
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved,.leftMouseDown,.rightMouseDown,.flagsChanged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching:mask, handler: { [weak self] in self?.observe($0) }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching:mask.union(.keyDown),handler:{ [weak self] e in
            guard let self else { return e }
            if e.type == .keyDown && self.switching && self.panel?.isKeyWindow == true {
                switch e.keyCode {
                case 53: self.close(returnFocus:true); return nil
                case 49 where !self.searching: self.searching = true; self.search?.placeholderString = L("Поиск окна или приложения"); return nil
                case 36,76: self.choose(); return nil
                case 123,126: self.advance(-1); return nil
                case 124,125,48: self.advance(e.modifierFlags.contains(.shift) ? -1 : 1); return nil
                default: break
                }
            } else { self.observe(e) }
            return e
        }) { monitors.append(m) }
    }

    private func configureHover() {
        hoverEnabled = active && flag("hover", true)
        hoverDelay = defaults.object(forKey: "windows.delay") as? Int ?? 300
        if !hoverEnabled { close() }
    }

    private func observe(_ event: NSEvent) {
        if event.type == .flagsChanged {
            if switching && !searching && Modifiers(event.modifierFlags).intersection(hold).isEmpty {
                released = true
                if !entries.isEmpty { choose() }
            }
            return
        }
        if event.type != .mouseMoved {
            if panel != nil && event.window !== panel { close() }
            return
        }
        guard !switching, hoverEnabled, sampling == nil else { return }
        // Sample the final pointer location even when the last movement was
        // inside the throttle interval. No timer remains after motion stops.
        sampling = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
            self?.sampling = nil
            self?.inspectPointer()
        }
    }

    private func inspectPointer() {
        guard !switching, hoverEnabled else { return }
        let p = NSEvent.mouseLocation
        if let panel, panel.frame.insetBy(dx:-10,dy:-10).contains(p) { return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) else { return }
        let frame = screen.frame
        let visible = screen.visibleFrame
        let edge = p.y <= max(frame.minY + 92,visible.minY + 20) ||
            p.x <= max(frame.minX + 92,visible.minX + 20) || p.x >= min(frame.maxX - 92,visible.maxX - 20)
        hoverTask?.cancel()
        if !edge {
            if hoverPID != nil { close() }
            return
        }
        let delay = hoverDelay
        hoverTask = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(max(80, min(1200, delay)))) } catch { return }
            guard let self, self.active, !self.switching else { return }
            let at = NSEvent.mouseLocation
            if self.panel?.frame.insetBy(dx:-10,dy:-10).contains(at) == true { return }
            guard let app = Self.dockApp(at) else { self.close(); return }
            if self.hoverPID == app.processIdentifier { return }
            self.close()
            self.hoverPID = app.processIdentifier
            self.anchor = at
            self.fetch(pid:app.processIdentifier)
        }
    }

    private static func dockApp(_ p: CGPoint) -> NSRunningApplication? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").first,
              let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let ax = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(ax,0.08)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(ax,Float(p.x),Float(top-p.y),&hit) == .success,
              let hit, hit.attr(kAXSubroleAttribute) as? String == "AXApplicationDockItem" else { return nil }
        let apps = NSWorkspace.shared.runningApplications
        if let url = hit.attr(kAXURLAttribute) as? URL {
            let path = url.standardizedFileURL.path
            if let exact = apps.first(where: { $0.bundleURL?.standardizedFileURL.path == path }) { return exact }
            if let bundle = Bundle(url: url)?.bundleIdentifier {
                let matches = apps.filter { $0.bundleIdentifier == bundle }
                if matches.count == 1 { return matches.first }
            }
        }
        guard let title = hit.attr(kAXTitleAttribute) as? String, !title.isEmpty else { return nil }
        let named = apps.filter { $0.localizedName == title }
        return named.count == 1 ? named.first : nil
    }

    private func cycle() {
        guard active else { return }
        if switching { advance(1); return }
        close()
        switching = true
        hold = bindings[0].shortcut.modifiers
        anchor = NSEvent.mouseLocation
        previous = NSWorkspace.shared.frontmostApplication
        fetch(pid:nil)
    }

    private func fetch(pid: pid_t?) {
        let hidden = flag("hidden",true)
        load = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:!hidden)
                guard let self, !Task.isCancelled, self.active else { return }
                let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []).compactMap { $0[kCGWindowNumber as String] as? UInt32 }
                var ranks: [UInt32:Int] = [:]
                for (i,n) in order.enumerated() { ranks[n] = i }
                let apps = Dictionary(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier,$0) },uniquingKeysWith: { first,_ in first })
                var grouped = [pid_t: [WindowInventory.Candidate]]()
                var sources = [CGWindowID: SCWindow]()
                for w in content.windows {
                    guard w.frame.width > 60, w.frame.height > 40,
                          let owner = w.owningApplication, pid == nil || owner.processID == pid,
                          let app = apps[owner.processID], app.activationPolicy == .regular || pid != nil else { continue }
                    grouped[owner.processID, default: []].append(.init(id: w.windowID, frame: w.frame,
                        title: w.title ?? "", visible: w.isOnScreen, requiresMatch: w.windowLayer != 0))
                    sources[w.windowID] = w
                }
                // ScreenCaptureKit may omit a window entirely. Keep the
                // corresponding AX action available even without a preview.
                for app in apps.values where (pid == nil ? app.activationPolicy == .regular : pid == app.processIdentifier) {
                    if grouped[app.processIdentifier] == nil && (hidden || !app.isHidden) {
                        grouped[app.processIdentifier] = []
                    }
                }
                let inventory = await WindowInventory.resolve(grouped, includeHidden: hidden)
                guard !Task.isCancelled, self.active else { return }
                var found = [WindowEntry]()
                for (id, selection) in inventory {
                    guard let app = apps[id], !app.isTerminated, hidden || !app.isHidden else { continue }
                    let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
                    for windowID in selection.ids {
                        guard let w = sources[windowID] else { continue }
                        found.append(WindowEntry(source: w, app: app, name: name,
                            document: .init(frame: w.frame, title: w.title ?? "")))
                    }
                    for document in selection.additional {
                        found.append(WindowEntry(source: nil, app: app, name: name, document: document))
                    }
                }
                self.entries = found.sorted {
                    let a = $0.source.flatMap { ranks[$0.windowID] } ?? Int.max
                    let b = $1.source.flatMap { ranks[$0.windowID] } ?? Int.max
                    if a != b { return a < b }
                    if $0.name != $1.name { return $0.name < $1.name }
                    return $0.title < $1.title
                }
                guard !self.entries.isEmpty else { self.close(); return }
                self.results = self.entries
                self.selected = (self.switching ? 1 + self.pendingTabs : 0) % self.results.count
                if self.switching && (self.released || Modifiers(NSEvent.modifierFlags).intersection(self.hold).isEmpty) {
                    self.choose()
                } else { self.present() }
            } catch {
                if !Task.isCancelled { self?.close() }
            }
        }
    }

    private func present() {
        let window: NSPanel = switching
            ? ToolPanel(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
            : NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.title = L("Окна")
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        let bg = NSVisualEffectView()
        bg.material = .menu
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 16
        bg.layer?.cornerCurve = .continuous
        bg.layer?.masksToBounds = true
        window.contentView = bg
        panel = window
        if switching {
            let field = NSSearchField()
            field.placeholderString = L("Пробел для поиска")
            field.delegate = self
            field.focusRingType = .none
            field.sendsSearchStringImmediately = true
            search = field
            bg.addSubview(field)
        }
        render()
        if switching {
            window.makeKeyAndOrderFront(nil)
            window.makeMain()
            if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps:true) }
            window.makeFirstResponder(search)
        } else { window.orderFrontRegardless() }
    }

    func controlTextDidChange(_ obj: Notification) {
        let query = search?.stringValue ?? ""
        results = entries.filter { query.isEmpty || ($0.name + " " + $0.title).localizedCaseInsensitiveContains(query) }
        selected = 0
        render()
    }

    private func render() {
        guard let panel, let surface = panel.contentView,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? .main else { return }
        let area = screen.visibleFrame.insetBy(dx:8,dy:8)
        let width: CGFloat = flag("small") ? 184 : 224
        let height = width * 0.60 + 56
        let columns = max(1,min(4,Int((area.width-12)/(width+6)),results.count))
        let rows = max(1,min(switching ? 2 : 1,Int((area.height-56)/(height+6)),(results.count+columns-1)/columns))
        pageSize = columns * rows
        let paging = results.count > pageSize
        let w = CGFloat(columns)*(width+6)+10
        let h = CGFloat(rows)*(height+6)+10+(switching ? 34 : 0)+(paging ? 29 : 0)
        let f = screen.frame
        var x = switching ? area.midX-w/2 : anchor.x-w/2
        var y = area.midY-h/2
        if !switching {
            let left = anchor.x-f.minX, right = f.maxX-anchor.x
            if anchor.y-f.minY < min(left,right) { y = max(area.minY,anchor.y+28) }
            else { x = left < right ? area.minX : area.maxX-w; y = anchor.y-h/2 }
        }
        panel.setFrame(NSRect(x:min(max(area.minX,x),area.maxX-w),y:min(max(area.minY,y),area.maxY-h),width:w,height:h),display:false)
        surface.subviews.filter { $0 !== search }.forEach { $0.removeFromSuperview() }
        search?.frame = NSRect(x:10,y:h-32,width:w-20,height:24)
        if results.isEmpty {
            let empty = Controls.hint(L("Нет подходящих окон"))
            empty.frame = NSRect(x:15,y:height/2,width:w-30,height:22)
            empty.alignment = .center
            surface.addSubview(empty)
        }
        if paging {
            let label = Controls.hint(L("%@ из %@", String(describing: selected / pageSize + 1), String(describing: (results.count+pageSize-1)/pageSize)))
            label.alignment = .center
            label.frame = NSRect(x:w/2-50,y:9,width:100,height:17)
            surface.addSubview(label)
            for i in [-1,1] {
                let button = ActionButton(i < 0 ? "‹" : "›") { [weak self] in
                    guard let self else { return }
                    let pages = (self.results.count + self.pageSize - 1) / self.pageSize
                    self.selected = ((self.selected/self.pageSize+i+pages)%pages)*self.pageSize
                    self.render()
                }
                button.frame = NSRect(x:w/2+CGFloat(i)*70-16,y:5,width:32,height:24)
                surface.addSubview(button)
            }
        }
        cards = []
        let start = selected/pageSize*pageSize
        let page = Array(results.dropFirst(start).prefix(pageSize))
        for (i,entry) in page.enumerated() {
            let rect = NSRect(x:8+CGFloat(i%columns)*(width+6),y:h-(switching ? 42 : 8)-height-CGFloat(i/columns)*(height+6),width:width,height:height)
            let card = WindowCard(frame:rect,entry:entry)
            card.selected = switching && selected == start+i
            card.action = { [weak self] action in self?.close(); entry.perform(action) }
            surface.addSubview(card)
            cards.append(card)
        }
        thumbnails?.cancel()
        guard page.contains(where: { $0.source != nil }) else { return }
        thumbnails = Task { [weak self] in
            repeat {
                for (i,entry) in page.enumerated() {
                    guard !Task.isCancelled else { return }
                    guard let source = entry.source,
                          let image = try? await ScreenGrab.thumbnail(source,width:Int(width*2)), !Task.isCancelled,
                          let self, self.cards.indices.contains(i) else { continue }
                    self.cards[i].preview.image = NSImage(cgImage:image,size:.zero)
                }
                guard self?.flag("live",true) == true else { return }
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            } while !Task.isCancelled
        }
    }

    private func advance(_ offset:Int) {
        guard !results.isEmpty else { pendingTabs += 1; return }
        let old = selected / pageSize
        selected = (selected + offset + results.count) % results.count
        if old != selected / pageSize { render() }
        else { for (index,card) in cards.enumerated() { card.selected = index == selected % pageSize } }
    }
    private func choose() {
        guard results.indices.contains(selected) else { close(returnFocus:true); return }
        let entry = results[selected]
        close()
        entry.perform(0)
    }
    func windowDidResignKey(_ notification: Notification) { if switching { close() } }
    func close(returnFocus:Bool = false) {
        sampling?.cancel()
        sampling = nil
        hoverTask?.cancel()
        load?.cancel()
        thumbnails?.cancel()
        hoverTask = nil
        load = nil
        thumbnails = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        search = nil
        entries = []
        results = []
        cards = []
        hoverPID = nil
        pendingTabs = 0
        switching = false
        released = false
        searching = false
        if returnFocus,let previous, !previous.isTerminated {
            if #available(macOS 14, *) { NSApp.yieldActivation(to:previous) }
            previous.activate(options:[])
        }
        previous = nil
    }
    override func makeSettings(in controller: ToolkitWindow) -> NSView {
        Controls.column([
            header(controller),
            Controls.section(L("Миниатюры"),Controls.group([
                toggle("hover",L("Показывать при наведении в Dock"),default:true) { [weak self] in self?.configureHover() },
                choice("delay",L("Задержка"),[(150,L("150 мс")),(300,L("300 мс")),(500,L("500 мс")),(800,L("800 мс"))],initial:300) { [weak self] in self?.configureHover() },
                toggle("hidden",L("Включать скрытые и свёрнутые окна"),default:true),
                toggle("small",L("Компактные миниатюры")),
                toggle("live",L("Обновлять раз в секунду"),default:true)
            ])),
            Controls.section(L("Переключатель"),Controls.group([shortcutRow(controller)]),
                             note:L("Удерживайте модификатор и выбирайте стрелками. Отпустите для перехода. Для поиска нажмите пробел, отпустите клавиши и введите запрос. Esc отменяет выбор."))
        ],spacing:17)
    }
}

import AppKit

@MainActor
final class RulerService: Utility, NSWindowDelegate {
    private var window: ToolPanel?
    var isPresenting: Bool { window != nil || task != nil }
    private var target: NSRunningApplication?
    private var task: Task<Void,Never>?
    private var active = false
    init(_ defaults: UserDefaults) {
        super.init(defaults, id: "ruler", title: "Экранная линейка",
                   summary: "Измерение в пикселях, лупа и пипетка", symbol: "ruler", screen: true)
    }
    override var bindings: [Binding] {
        [Binding(title: L("Измерить на экране"), shortcut: shortcut(Shortcut([.control,.option],key:15)), enabled: true) { [weak self] in self?.show() }]
    }
    override func setRunning(_ enabled: Bool) {
        active = enabled
        if !enabled { dismiss() }
    }
    @objc func show() {
        guard active else { return }
        if task != nil || window != nil { dismiss(); return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }
        target = NSWorkspace.shared.frontmostApplication
        task = Task { [weak self] in
            do {
                let pixels = try await ScreenGrab.screen(screen)
                guard let self, !Task.isCancelled, self.active, let map = PixelMap(pixels) else { return }
                self.task = nil
                let panel = ToolPanel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                panel.level = .screenSaver
                panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
                panel.isReleasedWhenClosed = false
                panel.acceptsMouseMovedEvents = true
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.delegate = self
                let view = RulerView(frame: NSRect(origin:.zero,size:screen.frame.size), map: map)
                view.snap = self.flag("snap",true)
                view.format = self.defaults.integer(forKey:"ruler.format")
                view.zoom = self.defaults.object(forKey:"ruler.zoom") as? Int ?? 9
                view.finish = { [weak self] value in
                    if let value {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(value, forType:.string)
                    }
                    self?.dismiss()
                }
                panel.contentView = view
                self.window = panel
                panel.setFrame(screen.frame, display: false)
                panel.makeKeyAndOrderFront(nil)
                panel.makeMain()
                panel.makeFirstResponder(view)
                view.move(to: view.convert(panel.mouseLocationOutsideOfEventStream, from:nil))
                if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps:true) }
            } catch {
                guard !Task.isCancelled else { return }
                self?.task = nil
                self?.target = nil
                let alert = NSAlert()
                alert.messageText = L("Не удалось получить изображение экрана")
                alert.informativeText = L("Проверьте доступ к записи экрана и перезапустите Simple Toolkit.")
                alert.runModal()
            }
        }
    }
    func windowDidResignKey(_ notification: Notification) { dismiss(returnFocus:false) }
    func dismiss(returnFocus: Bool = true) {
        task?.cancel()
        task = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        if returnFocus, let target, NSApp.isActive, target.processIdentifier != getpid() {
            if #available(macOS 14, *) { NSApp.yieldActivation(to: target) }
            target.activate(options: [])
        }
        target = nil
    }
    override func makeSettings(in controller: ToolkitWindow) -> NSView {
        let start = ActionButton(L("Измерить")) { [weak self] in self?.show() }
        start.isEnabled = active
        return Controls.column([
            header(controller),
            Controls.section(L("Измерение"), Controls.group([
                shortcutRow(controller),
                toggle("snap", L("Привязка к границам"), default: true),
                choice("zoom",L("Увеличение"),[(5,"5×"),(9,"9×"),(15,"15×")],initial:9),
                choice("format",L("Формат цвета"),[(0,"HEX"),(1,"RGB"),(2,"HSL")],initial:0)
            ]), accessory: start, note: L("Протяните рамку на снимке экрана. Потяните угол для уточнения. Shift временно отключает привязку, стрелки сдвигают точку на пиксель. C копирует цвет, Enter — размер, Esc — выход."))
        ], spacing: 18)
    }
}

final class ToolPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class RulerView: NSView {
    let map: PixelMap
    var snap = true
    var format = 0
    var zoom = 9
    var finish: ((String?) -> Void)?
    private var cursor = CGPoint.zero
    private var a: CGPoint?
    private var b: CGPoint?
    private var scale: CGFloat { CGFloat(map.image.width) / bounds.width }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    init(frame: NSRect, map: PixelMap) {
        self.map = map
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.crosshair) }
    func move(to pt: CGPoint, exact: Bool = false) {
        let p = CGPoint(x:min(max(0,(pt.x * scale).rounded()), CGFloat(map.image.width)),
                        y:min(max(0,(pt.y * scale).rounded()), CGFloat(map.image.height)))
        cursor = snap && !exact ? map.snap(p, radius:Int(5*scale)) : p
        needsDisplay = true
    }
    override func mouseMoved(with event: NSEvent) {
        move(to: convert(event.locationInWindow, from:nil), exact:event.modifierFlags.contains(.shift))
    }
    override func mouseDown(with event: NSEvent) {
        mouseMoved(with:event)
        if let a, let b, abs(a.x-cursor.x) < 10*scale, abs(a.y-cursor.y) < 10*scale { self.a = b }
        else if let b, abs(b.x-cursor.x) < 10*scale, abs(b.y-cursor.y) < 10*scale { }
        else { a = cursor }
        b = cursor
    }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with:event); b = cursor }
    override func mouseUp(with event: NSEvent) { mouseDragged(with:event) }
    override func rightMouseDown(with event: NSEvent) { finish?(nil) }
    private var dimensions: String? {
        guard let a, let b, a != b else { return nil }
        return "\(Int(abs(a.x-b.x))) × \(Int(abs(a.y-b.y))) px"
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: finish?(nil)
        case 8: finish?(map.color(cursor).format(format))
        case 36,76: finish?(dimensions ?? map.color(cursor).format(format))
        case 49: snap.toggle(); needsDisplay = true
        case 123...126:
            var next = b ?? cursor
            if event.keyCode == 123 { next.x -= 1 }
            if event.keyCode == 124 { next.x += 1 }
            if event.keyCode == 125 { next.y += 1 }
            if event.keyCode == 126 { next.y -= 1 }
            move(to:CGPoint(x:next.x/scale,y:next.y/scale),exact:true)
            if a != nil { b = cursor }
        default: break
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .none
        func drawImage(_ rect: CGRect) {
            ctx.saveGState()
            ctx.translateBy(x:rect.minX,y:rect.maxY)
            ctx.scaleBy(x:1,y:-1)
            ctx.draw(map.image, in:CGRect(origin:.zero,size:rect.size))
            ctx.restoreGState()
        }
        drawImage(bounds)
        let p = CGPoint(x:cursor.x/scale,y:cursor.y/scale)
        let line = NSBezierPath()
        line.move(to:.init(x:p.x,y:0)); line.line(to:.init(x:p.x,y:bounds.height))
        line.move(to:.init(x:0,y:p.y)); line.line(to:.init(x:bounds.width,y:p.y))
        NSColor.systemOrange.withAlphaComponent(0.85).setStroke()
        line.lineWidth = 1/scale
        line.stroke()
        if let a,let b {
            let frame = CGRect(x:min(a.x,b.x)/scale,y:min(a.y,b.y)/scale,width:abs(a.x-b.x)/scale,height:abs(a.y-b.y)/scale)
            NSColor.systemBlue.withAlphaComponent(0.13).setFill()
            frame.fill()
            NSColor.systemBlue.setStroke()
            NSBezierPath(rect:frame).stroke()
            for v in [a,b] {
                NSColor.white.setFill()
                let circle = NSBezierPath(ovalIn:CGRect(x:v.x/scale-4,y:v.y/scale-4,width:8,height:8))
                circle.fill()
                circle.stroke()
            }
        }
        let w: CGFloat = 216, h: CGFloat = 176
        let box = CGRect(x:p.x+w+26 < bounds.width ? p.x+18 : p.x-w-18,
                         y:p.y+h+26 < bounds.height ? p.y+18 : p.y-h-18,width:w,height:h)
        NSColor.black.withAlphaComponent(0.88).setFill()
        NSBezierPath(roundedRect:box,xRadius:14,yRadius:14).fill()
        let lens = box.insetBy(dx:10,dy:10).divided(atDistance:88, from:.minYEdge).slice
        let z = CGFloat(min(20,max(3,zoom)))
        ctx.saveGState()
        NSBezierPath(roundedRect:lens,xRadius:6,yRadius:6).addClip()
        drawImage(CGRect(x:lens.midX-(cursor.x+0.5)*z,y:lens.midY-(cursor.y+0.5)*z,
                         width:CGFloat(map.image.width)*z,height:CGFloat(map.image.height)*z))
        ctx.setLineWidth(0.5)
        ctx.setStrokeColor(NSColor.gray.withAlphaComponent(0.6).cgColor)
        for i in -24...24 {
            let d = (CGFloat(i)+0.5)*z
            ctx.move(to:CGPoint(x:lens.midX+d,y:lens.minY)); ctx.addLine(to:CGPoint(x:lens.midX+d,y:lens.maxY))
            ctx.move(to:CGPoint(x:lens.minX,y:lens.midY+d)); ctx.addLine(to:CGPoint(x:lens.maxX,y:lens.midY+d))
        }
        ctx.strokePath()
        ctx.setStrokeColor(NSColor.systemOrange.cgColor)
        ctx.stroke(CGRect(x:lens.midX-z/2,y:lens.midY-z/2,width:z,height:z),width:2)
        ctx.restoreGState()
        func label(_ value: String,_ y: CGFloat,_ size: CGFloat) {
            (value as NSString).draw(at:CGPoint(x:box.minX+12,y:box.minY+y),
                 withAttributes:[.font:NSFont.monospacedSystemFont(ofSize:size,weight:.medium),.foregroundColor:NSColor.white])
        }
        label(dimensions ?? "\(Int(cursor.x)), \(Int(cursor.y)) px",104,14)
        label(map.color(cursor).format(format),126,12)
        label(L("C Цвет   ↩ Размер   Esc Выход"),149,10.5)
    }
}

import AppKit

/// An event tap limited to scrolling. Leave native gestures intact; only
/// a physical wheel needs extra frames to interpolate between detents.
@MainActor
final class ScrollEngine {
    private static let stamp: Int64 = 0x53544B534352
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var motion = WheelMotion()
    private var origin = CGPoint.zero
    private var flags = CGEventFlags()
    private var clickCount: UInt32 = 0
    private var mouse = ScrollProfile()
    private var trackpad = ScrollProfile()
    private var horizontal = ScrollAxis()
    private var vertical = ScrollAxis()
    private var lastDevice: InputSurface?
    var running: Bool { port != nil }
    var animating: Bool { timer != nil }

    init(mouse: ScrollProfile = ScrollProfile(), trackpad: ScrollProfile = ScrollProfile()) {
        self.mouse = mouse.validated(for: .mouse)
        self.trackpad = trackpad.validated(for: .trackpad)
    }

    func configure(mouse: ScrollProfile, trackpad: ScrollProfile) -> Bool {
        cancelMotion()
        self.mouse = mouse
        self.trackpad = trackpad
        lastDevice = nil
        guard mouse.changesScroll || trackpad.changesScroll else { stop(); return true }
        if running { return true }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: 1 << CGEventType.scrollWheel.rawValue,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let engine = Unmanaged<ScrollEngine>.fromOpaque(context).takeUnretainedValue()
                let forward = MainActor.assumeIsolated {
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        engine.cancelMotion()
                        if let port = engine.port, AXIsProcessTrusted() { CGEvent.tapEnable(tap: port, enable: true) }
                        return true
                    }
                    guard engine.port != nil else { return true }
                    return type != .scrollWheel || engine.process(event)
                }
                return forward ? Unmanaged.passUnretained(event) : nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        self.source = source
        port = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else { stop(); return false }
        return true
    }

    func stop() {
        cancelMotion()
        let oldPort = port
        port = nil
        if let oldPort { CGEvent.tapEnable(tap: oldPort, enable: false) }
        if let source { CFRunLoopSourceInvalidate(source) }
        if let oldPort { CFMachPortInvalidate(oldPort) }
        source = nil
        mouse = ScrollProfile()
        trackpad = ScrollProfile()
        lastDevice = nil
        horizontal = ScrollAxis()
        vertical = ScrollAxis()
    }

    func cancelMotion() {
        timer?.invalidate()
        timer = nil
        motion = WheelMotion()
    }

    static func device(for event: CGEvent) -> InputSurface {
        let gesture = event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
        let inertia = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
        return gesture || inertia ? .trackpad : .mouse
    }

    /// Keep all three public representations in sync for different editors.
    private func adjust(_ event: CGEvent, profile: ScrollProfile) {
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
        let gain = Double(profile.speed) / 100 * (momentum ? Double(profile.momentum) / 100 : 1)
        func change(_ line: CGEventField, _ point: CGEventField, _ fixed: CGEventField, _ axis: inout ScrollAxis, reverse: Bool) {
            let factor = reverse ? -gain : gain
            guard factor != 1 else { return }
            let lines = Double(event.getIntegerValueField(line))
            let points = Double(event.getIntegerValueField(point))
            let precise = event.getDoubleValueField(fixed)
            event.setIntegerValueField(line, value: Int64((min(1e9, max(-1e9, lines)) * factor).rounded()))
            event.setDoubleValueField(fixed, value: precise * factor)
            // Writing either line field can recompute the pixel field.
            event.setIntegerValueField(point, value: Int64(axis.pixels(points, scale: factor)))
        }
        change(.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, &vertical, reverse: profile.reverseVertical)
        change(.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, &horizontal, reverse: profile.reverseHorizontal)
    }

    func process(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != Self.stamp else { return true }
        let device = Self.device(for: event)
        if lastDevice != device {
            horizontal = ScrollAxis()
            vertical = ScrollAxis()
            lastDevice = device
            cancelMotion()
        }
        let p = device == .mouse ? mouse : trackpad
        guard p.changesScroll, event.flags.intersection([.maskCommand, .maskControl]).isEmpty else {
            if timer != nil { cancelMotion() }
            return true
        }
        let wheel = device == .mouse && event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0
        guard wheel && (p.step != 0 || p.smoothing != 0 || p.speed != 100) else {
            if timer != nil { cancelMotion() }
            adjust(event, profile: p)
            return true
        }
        func distance(_ point: CGEventField, _ line: CGEventField, _ fixed: CGEventField) -> Double {
            let points = Double(event.getIntegerValueField(point))
            let precise = event.getDoubleValueField(fixed)
            let lines = precise != 0 ? precise : Double(event.getIntegerValueField(line))
            let value = points != 0 ? points : lines * 10
            guard value != 0, p.step > 0, abs(value) < Double(p.step) else { return value }
            return value < 0 ? -Double(p.step) : Double(p.step)
        }
        let dy = distance(.scrollWheelEventPointDeltaAxis1, .scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        let dx = distance(.scrollWheelEventPointDeltaAxis2, .scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
        guard dy != 0 || dx != 0 else { return true }
        let speed = Double(p.speed) / 100
        let delta = SIMD2(horizontal.pixels(dx, scale: p.reverseHorizontal ? -speed : speed),
                          vertical.pixels(dy, scale: p.reverseVertical ? -speed : speed))
        guard delta != .zero else { return false }
        if p.smoothing == 0 {
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64((Double(delta.y) / 10).rounded()))
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64((Double(delta.x) / 10).rounded()))
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(delta.y) / 10)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(delta.x) / 10)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta.y))
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(delta.x))
            return true
        }
        if flags != event.flags || abs(origin.x - event.location.x) + abs(origin.y - event.location.y) > 24 {
            cancelMotion()
        }
        flags = event.flags
        origin = event.location
        clickCount = Self.clicks
        motion.push(delta, milliseconds: p.smoothing, at: ProcessInfo.processInfo.systemUptime)
        if timer == nil {
            let rate = min(120, max(60, NSScreen.main?.maximumFramesPerSecond ?? 60))
            let timer = Timer(timeInterval: 1 / Double(rate), repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.advance() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        return false
    }

    private static var clicks: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
        &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
    }

    private func advance() {
        guard running, motion.active, Self.clicks == clickCount, let location = CGEvent(source: nil)?.location,
              abs(origin.x - location.x) + abs(origin.y - location.y) <= 24 else {
            cancelMotion()
            return
        }
        let delta = motion.next(at: ProcessInfo.processInfo.systemUptime)
        if delta != .zero, let frame = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                              wheelCount: 2, wheel1: delta.y, wheel2: delta.x, wheel3: 0) {
            frame.location = location
            frame.flags = flags
            frame.setIntegerValueField(.eventSourceUserData, value: Self.stamp)
            frame.post(tap: .cgSessionEventTap)
        }
        if !motion.active { cancelMotion() }
    }
}

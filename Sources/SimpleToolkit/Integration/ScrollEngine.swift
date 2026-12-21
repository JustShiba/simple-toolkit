import AppKit

/// An event tap limited to scrolling. Leave native gestures intact; only
/// a physical wheel needs extra frames to interpolate between detents.
@MainActor
final class ScrollEngine {
    private static let stamp: Int64 = 0x53544B534352
    private lazy var frameSource: CGEventSource? = {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.userData = ScrollEngine.stamp
        return source
    }()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var stopFrames: (() -> Void)?
    private var firstFrameTimeout: Timer?
    private var template: CGEvent?
    private let sendFrame: (CGEvent, pid_t) -> Void
    private var canSendFrames: Bool
    private var motion = WheelMotion()
    private var origin = CGPoint.zero
    private var targetPID: pid_t = 0
    private var flags = CGEventFlags()
    private var clickCount: UInt32 = 0
    private var mouse = ScrollProfile()
    private var trackpad = ScrollProfile()
    private var horizontal = ScrollAxis()
    private var vertical = ScrollAxis()
    private var lastDevice: InputSurface?
    var running: Bool { port != nil }
    var animating: Bool { stopFrames != nil }

    init(mouse: ScrollProfile = ScrollProfile(), trackpad: ScrollProfile = ScrollProfile(),
         sendFrame: ((CGEvent, pid_t) -> Void)? = nil) {
        self.sendFrame = sendFrame ?? { $0.postToPid($1) }
        canSendFrames = sendFrame != nil
        self.mouse = mouse.validated(for: .mouse)
        self.trackpad = trackpad.validated(for: .trackpad)
    }

    func configure(mouse: ScrollProfile, trackpad: ScrollProfile) -> Bool {
        cancelMotion()
        self.mouse = mouse
        self.trackpad = trackpad
        lastDevice = nil
        guard mouse.changesScroll || trackpad.changesScroll else { stop(); return true }
        canSendFrames = mouse.smoothing != 0 && CGPreflightPostEventAccess()
        if let port {
            if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
            return CGEvent.tapIsEnabled(tap: port)
        }
        // Wait for WindowServer to resolve the application and window under
        // the cursor. A session tap is too early to rely on that information.
        guard let tap = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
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
        canSendFrames = false
        mouse = ScrollProfile()
        trackpad = ScrollProfile()
        lastDevice = nil
        horizontal = ScrollAxis()
        vertical = ScrollAxis()
    }

    func cancelMotion() {
        firstFrameTimeout?.invalidate()
        firstFrameTimeout = nil
        stopFrames?()
        stopFrames = nil
        template = nil
        motion = WheelMotion()
        targetPID = 0
    }

    static func device(for event: CGEvent) -> InputSurface {
        let gesture = event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
        let inertia = event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
        // A driver can also count accelerated line-wheel events. Only a
        // continuous stream can identify a gesture by its count alone.
        let sequence = event.getIntegerValueField(.scrollWheelEventScrollCount) != 0
            && event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        return gesture || inertia || sequence ? .trackpad : .mouse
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
        // A driver or another event tap can replace the source tag. Never
        // animate a continuous scroll event emitted by this process again.
        if running, event.getIntegerValueField(.eventSourceUnixProcessID) == getpid(),
           event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 { return true }
        let device = Self.device(for: event)
        if lastDevice != device {
            horizontal = ScrollAxis()
            vertical = ScrollAxis()
            lastDevice = device
            cancelMotion()
        }
        let p = device == .mouse ? mouse : trackpad
        guard p.changesScroll, event.flags.intersection([.maskCommand, .maskControl]).isEmpty else {
            if animating { cancelMotion() }
            return true
        }
        let discrete = event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0
        guard device == .mouse && (p.step != 0 || p.smoothing != 0 || (discrete && p.speed != 100)) else {
            if animating { cancelMotion() }
            adjust(event, profile: p)
            return true
        }
        func distance(_ point: CGEventField, _ line: CGEventField, _ fixed: CGEventField) -> Double {
            let points = Double(event.getIntegerValueField(point))
            var value = points
            if value == 0 {
                let precise = event.getDoubleValueField(fixed)
                value = (precise != 0 ? precise : Double(event.getIntegerValueField(line))) * 10
            }
            // Some wheels report their notches in pixels. Once gestures have
            // been ruled out the minimum step applies to those wheels too.
            guard value != 0, abs(value) < Double(p.step) else { return value }
            return value < 0 ? -Double(p.step) : Double(p.step)
        }
        let dy = distance(.scrollWheelEventPointDeltaAxis1, .scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        let dx = distance(.scrollWheelEventPointDeltaAxis2, .scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
        guard dy != 0 || dx != 0 else { return true }
        let speed = Double(p.speed) / 100
        let delta = SIMD2(horizontal.pixels(dx, scale: p.reverseHorizontal ? -speed : speed),
                          vertical.pixels(dy, scale: p.reverseVertical ? -speed : speed))
        guard delta != .zero else { return false }
        let pid = pid_t(clamping: event.getIntegerValueField(.eventTargetUnixProcessID))
        // Never swallow a physical notch if the animation cannot be delivered.
        guard p.smoothing > 0, canSendFrames, pid > 0, let frameSource, let original = event.copy() else {
            if animating { cancelMotion() }
            Self.writePixels(delta, to: event)
            return true
        }
        if animating && (targetPID != pid || clickCount != Self.clicks || flags != event.flags || moved(from: event.location)) {
            cancelMotion()
        }
        targetPID = pid
        flags = event.flags
        origin = event.location
        // Deliver the start through the original system event. Only animate
        // the balance, using the original window and device annotations.
        func first(_ amount: Int32) -> Int32 {
            amount.signum() * min(6, max(1, abs(amount) / 24))
        }
        let start = SIMD2(first(delta.x), first(delta.y))
        Self.writePixels(start, to: event)
        let tail = delta &- start
        guard tail != .zero else { cancelMotion(); return true }
        // Setting eventSourceUserData on a copy can silently keep the
        // input's existing tag. Attach a dedicated tagged source instead.
        original.setSource(frameSource)
        original.flags = flags
        template = original
        motion.push(tail, milliseconds: p.smoothing, at: ProcessInfo.processInfo.systemUptime)
        if !animating {
            clickCount = Self.clicks
            startFrames()
        }
        return true
    }

    private static func writePixels(_ delta: SIMD2<Int32>, to event: CGEvent) {
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        // Readers use either line, fixed point or pixel deltas. Update the
        // pixel fields last because setting the other fields recomputes them.
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64((Double(delta.y) / 10).rounded(.awayFromZero)))
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64((Double(delta.x) / 10).rounded(.awayFromZero)))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(delta.y) / 10)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(delta.x) / 10)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta.y))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(delta.x))
    }

    private func startFrames() {
        // Quartz uses a top-left origin on the primary display.
        let screens = NSScreen.screens
        let point = NSPoint(x: origin.x, y: (screens.first?.frame.maxY ?? 0) - origin.y)
        let screen = screens.first { $0.frame.contains(point) } ?? screens.first
        let rate = min(240, max(60, screen?.maximumFramesPerSecond ?? 60))
        let interval = 1 / Double(rate)
        if #available(macOS 14, *), let screen {
            let link = screen.displayLink(target: self, selector: #selector(displayFrame(_:)))
            stopFrames = { link.invalidate() }
            link.add(to: .main, forMode: .common)
            // A sleeping or recently disconnected display may never tick.
            let timeout = Timer(timeInterval: max(0.05, 3 * interval), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.firstFrameTimeout != nil else { return }
                    self.firstFrameTimeout = nil
                    self.stopFrames?()
                    self.startTimer(interval: interval)
                    self.advance(interval: interval)
                }
            }
            firstFrameTimeout = timeout
            RunLoop.main.add(timeout, forMode: .common)
        } else {
            startTimer(interval: interval)
        }
    }

    private func startTimer(interval: Double) {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance(interval: interval) }
        }
        stopFrames = { timer.invalidate() }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static var clicks: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
        &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
    }

    private func moved(from location: CGPoint) -> Bool {
        abs(origin.x - location.x) + abs(origin.y - location.y) > 24
    }

    @available(macOS 14, *)
    @objc private func displayFrame(_ link: CADisplayLink) {
        firstFrameTimeout?.invalidate()
        firstFrameTimeout = nil
        let interval = link.targetTimestamp - link.timestamp
        advance(interval: interval > 0 ? interval : 1.0 / 60)
    }

    func advance(interval: Double, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard motion.active, let template, Self.clicks == clickCount else {
            cancelMotion()
            return
        }
        let delta = motion.next(at: now, frameInterval: interval)
        if delta != .zero, let frame = template.copy() {
            frame.timestamp = DispatchTime.now().uptimeNanoseconds
            Self.writePixels(delta, to: frame)
            sendFrame(frame, targetPID)
        }
        if !motion.active { cancelMotion() }
    }
}

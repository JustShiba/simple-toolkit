import AppKit
import Testing
@testable import SimpleToolkit

private func scroll(pixels: Bool = false, y: Int32 = 3, x: Int32 = 0, phase: Int64 = 0, momentum: Int64 = 0) -> CGEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: pixels ? .pixel : .line,
                        wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0)!
    event.flags = []
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
    return event
}

@Test @MainActor func mouseAndTrackpadProfilesAreIndependent() {
    let name = "mouse.tests." + UUID().uuidString
    let d = UserDefaults(suiteName: name)!
    defer { d.removePersistentDomain(forName: name) }
    let mouse = MouseService(defaults: d)
    #expect(!mouse.isEnabled && !mouse.engine.running && !mouse.engine.animating)
    mouse.edit(.mouse) { $0.step = 40; $0.speed = 125; $0.smoothing = 100; $0.reverseVertical = true }
    mouse.edit(.trackpad) { $0.speed = 80; $0.momentum = 45; $0.reverseHorizontal = true }
    #expect(!mouse.engine.running)
    let reopened = MouseService(defaults: d)
    #expect(reopened.profile(for: .mouse).step == 40)
    #expect(reopened.profile(for: .mouse).smoothing == 100)
    #expect(reopened.profile(for: .trackpad).step == 0)
    #expect(reopened.profile(for: .trackpad).reverseHorizontal)
    reopened.edit(.mouse) { $0 = ScrollProfile() }
    #expect(reopened.profile(for: .mouse) == ScrollProfile())
    #expect(reopened.profile(for: .trackpad).speed == 80)
    #expect(reopened.profile(for: .trackpad).momentum == 45)
}

@Test func scrollSpeedSupportsMosLikeBoostRange() {
    #expect(ScrollProfile(speed: 600).validated(for: .mouse).speed == 600)
    #expect(ScrollProfile(speed: 800).validated(for: .mouse).speed == 600)
    #expect(ScrollProfile.defaults(for: .mouse).speed == 300)
    #expect(ScrollProfile.defaults(for: .mouse).step == 35)
    #expect(ScrollProfile.defaults(for: .mouse).smoothing == 115)
    #expect(ScrollProfile.defaults(for: .trackpad) == ScrollProfile())
}

@Test @MainActor func smoothingOnlySchedulesFramesDuringWheelMovement() {
    let engine = ScrollEngine(mouse: .init(smoothing: 120), sendFrame: { _, _ in })
    #expect(!engine.animating)
    #expect(engine.process(scroll(pixels: true, phase: 2)))
    #expect(!engine.animating)
    let wheel = scroll()
    wheel.setIntegerValueField(.eventTargetUnixProcessID, value: 42)
    #expect(engine.process(wheel))
    #expect(engine.animating)
    engine.stop()
    #expect(!engine.running && !engine.animating)
}

@Test @MainActor func highResolutionWheelSmoothsButTrackpadSequencesKeepNativeMotion() {
    let engine = ScrollEngine(mouse: .defaults(for: .mouse), sendFrame: { _, _ in })
    defer { engine.stop() }
    let wheel = scroll(pixels: true, y: 1)
    wheel.setIntegerValueField(.eventTargetUnixProcessID, value: 42)
    #expect(engine.process(wheel))
    #expect(engine.animating)
    let gesture = scroll(pixels: true, y: -7)
    gesture.setIntegerValueField(.scrollWheelEventScrollCount, value: 2)
    #expect(engine.process(gesture))
    #expect(gesture.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -7)
    #expect(!engine.animating)
    let wheelBurst = scroll(y: 8)
    wheelBurst.setIntegerValueField(.scrollWheelEventScrollCount, value: 2)
    wheelBurst.setIntegerValueField(.eventTargetUnixProcessID, value: 42)
    #expect(engine.process(wheelBurst))
    #expect(engine.animating)
}

@Test @MainActor func smoothingWithoutAPostingTargetReturnsTheEntireWheelStep() throws {
    let profile = ScrollProfile(reverseVertical: true, step: 30, smoothing: 150)
    let unknownTarget = ScrollEngine(mouse: profile, sendFrame: { _, _ in Issue.record("No target") })
    let noPosting = ScrollEngine(mouse: profile)
    for engine in [unknownTarget, noPosting] {
        let wheel = scroll(y: 1)
        if engine === noPosting { wheel.setIntegerValueField(.eventTargetUnixProcessID, value: 42) }
        #expect(engine.process(wheel))
        let result = try #require(NSEvent(cgEvent: wheel))
        #expect(result.scrollingDeltaY == -30)
        #expect(!engine.animating)
    }
}

@Test @MainActor func reverseReachesAppKitOnTheFirstEventAndEveryAnimationFrame() throws {
    _ = NSApplication.shared
    for reverse in [true, false] {
        for (speed, step, smoothing) in [(100, 30, 150), (300, 35, 115)] {
            let profile = ScrollProfile(reverseVertical: reverse, speed: speed, step: step, smoothing: smoothing)
            var frames = [CGEvent]()
            let engine = ScrollEngine(mouse: profile) { event, pid in
                #expect(pid == 42)
                frames.append(event)
            }
            defer { engine.stop() }
            let wheel = scroll(y: 1, x: -1)
            wheel.location = CGPoint(x: 234, y: 567)
            // Mouse drivers can attach their own user data. The animation
            // must still recognize its frames when they reenter the tap.
            wheel.setIntegerValueField(.eventSourceUserData, value: 1234567099)
            wheel.setIntegerValueField(.eventTargetUnixProcessID, value: 42)
            let start = ProcessInfo.processInfo.systemUptime
            #expect(engine.process(wheel))
            let direction: CGFloat = reverse ? -1 : 1
            let first = try #require(NSEvent(cgEvent: wheel))
            #expect(first.scrollingDeltaY * direction > 0)
            #expect(first.scrollingDeltaX < 0)
            for tick in 1...150 where engine.animating {
                engine.advance(interval: 1 / 60, at: start + Double(tick) / 60)
            }
            #expect(!engine.animating && !frames.isEmpty)
            var y = first.scrollingDeltaY, x = first.scrollingDeltaX
            for frame in frames {
                let result = try #require(NSEvent(cgEvent: frame))
                #expect(result.scrollingDeltaY * direction > 0)
                #expect(frame.getIntegerValueField(.eventTargetUnixProcessID) == 42)
                #expect(frame.getIntegerValueField(.eventSourceUserData) != 1234567099)
                #expect(frame.location == wheel.location)
                #expect(engine.process(frame) && !engine.animating)
                y += result.scrollingDeltaY
                x += result.scrollingDeltaX
            }
            #expect(y == direction * CGFloat(step * speed / 100))
            #expect(x == -CGFloat(step * speed / 100))
        }
    }
}

@Test @MainActor func noScrollHookAtDefaultsOrWithoutAccess() {
    let name = "mouse.tests." + UUID().uuidString
    let d = UserDefaults(suiteName: name)!
    defer { d.removePersistentDomain(forName: name) }
    let access = Access(defaults: d, clipboardCheck: { false }, check: { false })
    let toolkit = Toolkit(defaults: d, access: access)
    toolkit.mouse.isEnabled = true
    #expect(!toolkit.isActive(toolkit.mouse))
    #expect(!toolkit.mouse.engine.running)
    toolkit.mouse.setRunning(true)
    #expect(!toolkit.mouse.engine.running)
    toolkit.mouse.setRunning(false)
}

@Test @MainActor func wheelStepAndReverseExemptZoomAndGestures() {
    let engine = ScrollEngine(mouse: .init(reverseVertical: true, speed: 150, step: 40))
    let wheel = scroll(x: -1)
    #expect(engine.process(wheel))
    #expect(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -60)
    #expect(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == -60)
    #expect(wheel.getIntegerValueField(.scrollWheelEventIsContinuous) == 1)
    let gesture = scroll(pixels: true, y: 27, phase: 2)
    #expect(engine.process(gesture))
    #expect(gesture.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 27)
    for flags: CGEventFlags in [.maskControl, .maskCommand] {
        let zoom = scroll()
        zoom.flags = flags
        #expect(engine.process(zoom))
        #expect(zoom.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 3)
    }
}

@Test @MainActor func wheelStepSetsMinimumWithoutClampingFastDeltas() {
    let engine = ScrollEngine(mouse: .init(speed: 100, step: 35))
    let belowStep = scroll(y: 3)
    let aboveStep = scroll(y: 8)
    #expect(engine.process(belowStep))
    #expect(belowStep.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 35)
    #expect(engine.process(aboveStep))
    #expect(aboveStep.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 80)
    let pixelWheel = scroll(pixels: true, y: -2)
    #expect(engine.process(pixelWheel))
    #expect(pixelWheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -35)
}

@Test @MainActor func momentumPreservesGestureBoundariesAndFractionalMotion() {
    let engine = ScrollEngine(trackpad: .init(reverseHorizontal: true, speed: 25, momentum: 0))
    var total: Int64 = 0
    for _ in 1...40 {
        let gesture = scroll(pixels: true, y: 1, x: 8, phase: 2)
        #expect(engine.process(gesture))
        #expect(gesture.getIntegerValueField(.scrollWheelEventScrollPhase) == 2)
        #expect(gesture.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == -2)
        total += gesture.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
    }
    #expect(total == 10)
    let momentum = scroll(pixels: true, y: 44, momentum: 2)
    #expect(engine.process(momentum))
    #expect(momentum.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 0)
    #expect(momentum.getIntegerValueField(.scrollWheelEventMomentumPhase) == 2)
}

@Test @MainActor func nativeWheelReverseUpdatesAllUnits() {
    let engine = ScrollEngine(mouse: .init(reverseVertical: true))
    let wheel = scroll(y: 2, x: -1)
    let points = wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
    let fixed = wheel.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
    #expect(engine.process(wheel))
    #expect(wheel.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -2)
    #expect(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -points)
    #expect(wheel.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == -fixed)
    #expect(wheel.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -1)
}

@Test func wheelMotionConservesDistanceAtDifferentFrameRates() {
    for rate in [30, 60, 120, 144] {
        var motion = WheelMotion()
        motion.push(.init(-40, 100), milliseconds: 180, at: 0)
        var total = SIMD2<Int32>.zero
        for index in 1...rate {
            total &+= motion.next(at: Double(index) / Double(rate), frameInterval: 1 / Double(rate))
        }
        #expect(total == SIMD2<Int32>(-40, 100))
        #expect(!motion.active)
        motion.push(.init(0, 60), milliseconds: 120, at: 1)
        motion.push(.init(0, -20), milliseconds: 120, at: 1.01)
        #expect(motion.next(at: 1.5).y == -20)
    }
}

@Test func fastWheelBuildsSpeedAndSettlesWithoutALateJump() {
    for hz in [60, 120, 144] {
        func frames(_ notches: Int) -> [Int32] {
            var motion = WheelMotion()
            var frames = [Int32]()
            for frame in 0..<(hz * 2) {
                if frame < notches * 2 && frame.isMultiple(of: 2) {
                    motion.push(.init(0, 105), milliseconds: 115, at: Double(frame) / Double(hz))
                }
                frames.append(motion.next(at: Double(frame + 1) / Double(hz), frameInterval: 1 / Double(hz)).y)
            }
            #expect(!motion.active)
            return frames
        }
        let single = frames(1)
        let burst = frames(10)
        #expect(single.reduce(0,+) == 105)
        #expect(burst.reduce(0,+) == 1050)
        #expect(single[0] > 0 && single[0] < single.max()!)
        // Same early response on high-refresh screens as at 60 Hz.
        #expect((65...73).contains(single.prefix(12).reduce(0,+)))
        #expect(burst.max()! > 3 * single.max()!)
        for sequence in [single, burst] {
            let moving = sequence.indices.filter { sequence[$0] != 0 }
            #expect(sequence.allSatisfy { $0 >= 0 })
            #expect(moving.last.map { sequence[$0] } == 1)
            #expect(moving.last == moving.count - 1)
        }
    }
}

@Test func wheelReversalCancelsOnlyTheReversedAxis() {
    var motion = WheelMotion()
    motion.push(.init(50, 105), milliseconds: 115, at: 0)
    let first = motion.next(at: 0.06)
    #expect(first.x > 0 && first.y > 0)
    motion.push(.init(0, -40), milliseconds: 115, at: 0.06)
    let reversed = motion.next(at: 0.08)
    #expect(reversed.y < 0)
    let remaining = motion.next(at: 2)
    #expect(first.x + reversed.x + remaining.x == 50)
    #expect(reversed.y + remaining.y == -40)
    #expect(!motion.active)
}

@Test @MainActor func pointerOverrideRestoresOnlyItsOwnChange() {
    var values: [InputSurface: Int] = [.mouse: 45_056, .trackpad: 65_536]
    let pointer = PointerSpeed(read: { values[$0] }, write: { values[$0] = $1; return true })
    #expect(pointer.apply(50, to: .mouse))
    #expect(values[.mouse] == 98_304)
    #expect(pointer.apply(70, to: .mouse))
    #expect(pointer.apply(90, to: .trackpad))
    values[.trackpad] = 77_777
    pointer.restore()
    #expect(values[.mouse] == 45_056)
    #expect(values[.trackpad] == 77_777)
}

@Test @MainActor func disabledEnginePassesBothAxesAndInertiaThrough() {
    let inverted = ScrollProfile(reverseVertical: true, reverseHorizontal: true, speed: 175)
    let engine = ScrollEngine(mouse: inverted, trackpad: inverted)
    let before = scroll(pixels: true, y: 40, x: -20, phase: 2)
    #expect(engine.process(before))
    #expect(before.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -70)
    #expect(before.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 35)
    engine.stop()
    engine.stop()
    for e in [scroll(x: -3), scroll(pixels: true, y: 25, x: -13, phase: 2),
              scroll(pixels: true, y: -16, x: 27, momentum: 2)] {
        let fields: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
            .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
            .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
            .scrollWheelEventMomentumPhase, .scrollWheelEventScrollPhase]
        let values = fields.map { e.getDoubleValueField($0) }
        #expect(engine.process(e))
        #expect(values == fields.map { e.getDoubleValueField($0) })
    }
    #expect(!engine.animating && !engine.running)
}

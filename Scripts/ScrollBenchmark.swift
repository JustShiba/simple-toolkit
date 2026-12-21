import AppKit

/// Isolated hot paths only. No global listener, posted events or device writes.
@main
@MainActor
struct ScrollBenchmark {
    static func main() {
        let n = 100_000
        func measure(_ label: String, _ operation: (Int) -> Int64) {
            var checksum: Int64 = 0
            let start = DispatchTime.now().uptimeNanoseconds
            for i in 0..<n { checksum &+= operation(i) }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            print(label, n, "iterations,", elapsed / UInt64(n), "ns/iteration, checksum", checksum)
        }
        let profile = ScrollProfile(reverseVertical: true, reverseHorizontal: true)
        let engine = ScrollEngine(mouse: profile, trackpad: profile)
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 3, wheel2: 1, wheel3: 0)!
        let gesture = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 7, wheel2: -4, wheel3: 0)!
        gesture.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
        for (name, event) in [("wheel", wheel), ("gesture", gesture)] {
            event.flags = []
            measure(name) { _ in
                precondition(engine.process(event))
                return abs(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            }
        }
        var curve = WheelMotion()
        measure("smoothing, 120 Hz") { i in
            let time = Double(i) / 120
            if i % 12 == 0 { curve.push(.init(0, 60), milliseconds: 120, at: time) }
            return Int64(curve.next(at: time + 1 / 120, frameInterval: 1.0 / 120).y)
        }
        precondition(!engine.running)
    }
}

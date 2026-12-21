import Foundation

enum InputSurface: String, CaseIterable {
    case mouse, trackpad
    var title: String { self == .mouse ? L("Мышь") : L("Трекпад") }
}

struct ScrollProfile: Equatable, Codable {
    var reverseVertical = false
    var reverseHorizontal = false
    var speed = 100
    var step = 0
    var smoothing = 0
    var momentum = 100
    // Nil leaves the hardware driver's own acceleration untouched.
    var pointer: Int?

    static func defaults(for device: InputSurface) -> Self {
        guard device == .mouse else { return Self() }
        // Mos-like wheel normalization and short interpolation make a single
        // notch travel farther while keeping rapid wheel input responsive.
        return Self(speed: 300, step: 35, smoothing: 115)
    }

    var changesScroll: Bool {
        reverseVertical || reverseHorizontal || speed != 100 || step != 0 || smoothing != 0 || momentum != 100
    }

    func validated(for device: InputSurface) -> Self {
        var p = self
        p.speed = max(25, min(600, speed))
        p.step = device == .mouse ? max(0, min(150, step)) : 0
        p.smoothing = max(0, min(300, smoothing))
        p.momentum = device == .trackpad ? max(0, min(200, momentum)) : 100
        p.pointer = pointer.map { max(0, min(100, $0)) }
        return p
    }
}

struct ScrollAxis {
    private var fraction = 0.0

    mutating func pixels(_ delta: Double, scale: Double) -> Int32 {
        guard delta != 0 else { return 0 }
        let value = min(100_000, max(-100_000, delta * scale + fraction))
        let output = value.rounded(.toNearestOrEven)
        fraction = value - output
        return Int32(output)
    }
}

/// Two exponential stages, integrated over the actual time between frames.
/// The first accumulates successive notches, the second smooths changes in
/// velocity. Both store distance left, so quantization never feeds back.
struct WheelMotion {
    private var input = SIMD2<Double>.zero
    private var remaining = SIMD2<Double>.zero
    private var lastTime = 0.0
    private var duration = 0.0
    var active: Bool { remaining != .zero }

    mutating func push(_ delta: SIMD2<Int32>, milliseconds: Int, at now: Double) {
        if !active { lastTime = now }
        duration = Double(max(1, milliseconds)) / 1000
        for axis in 0..<2 where delta[axis] != 0 {
            let value = Double(delta[axis])
            if remaining[axis] * value < 0 {
                input[axis] = 0
                remaining[axis] = 0
            }
            input[axis] += value
            remaining[axis] += value
        }
    }

    mutating func next(at now: Double, frameInterval: Double = 1.0 / 60) -> SIMD2<Int32> {
        guard active, now > lastTime else { return .zero }
        // The slider is calibrated at 60 Hz. Keep the same ramp in frames on
        // faster displays, accounting for missed frames using elapsed time.
        let rateScale = 1 / min(1, max(0.25, 60 * frameInterval))
        let elapsed = (now - lastTime) * rateScale / duration
        lastTime = now
        // A 71 ms velocity filter at the 115 ms preset matches the reference
        // ramp without buffering the first frame. Scale both stages together.
        let ratio = 0.62
        let travel = exp(-elapsed)
        let velocity = exp(-elapsed / ratio)
        let previous = remaining
        remaining = previous * velocity + input * ((travel - velocity) / (1 - ratio))
        input *= travel
        var output = SIMD2<Int32>.zero
        for axis in 0..<2 {
            // Once past peak speed, finish at one pixel per frame instead of
            // waiting several frames to emit each of the last few pixels.
            let left = remaining[axis]
            if abs(left) >= 1, abs(left) > abs(input[axis]) * (1 + ratio),
               abs(previous[axis] - left) < 1 {
                remaining[axis] = previous[axis] - (left > 0 ? 1 : -1)
                input[axis] *= remaining[axis] / left
            }
            // Quantize only the difference between whole positions.
            // Never save up a jump to send after the movement has settled.
            output[axis] = Int32(clamping: Int(previous[axis]) - Int(remaining[axis]))
            if abs(remaining[axis]) < 1 {
                remaining[axis] = 0
                input[axis] = 0
            }
        }
        return output
    }
}

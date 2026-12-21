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

/// Time-based decay. Keep subpixel movement until it adds up to a pixel,
/// and flush the remainder at the deadline, even after a late display frame.
struct WheelMotion {
    private var remaining = SIMD2<Double>.zero
    private var lastTime = 0.0
    private var duration = 0.0
    private var deadline = 0.0
    var active: Bool { remaining != .zero }

    mutating func push(_ delta: SIMD2<Int32>, milliseconds: Int, at now: Double) {
        if !active || now >= deadline { remaining = .zero; lastTime = now }
        duration = Double(max(1, milliseconds)) / 1000
        // Keep the frame stream alive until the interpolation tail is nearly gone.
        deadline = now + 5 * duration
        for axis in 0..<2 where delta[axis] != 0 {
            let value = Double(delta[axis])
            if remaining[axis] * value < 0 { remaining[axis] = 0 }
            remaining[axis] += value
        }
    }

    mutating func next(at now: Double) -> SIMD2<Int32> {
        guard active else { return .zero }
        let amount = now >= deadline ? 1 : 1 - exp(-max(0, now - lastTime) / duration)
        lastTime = now
        var output = SIMD2<Int32>.zero
        for axis in 0..<2 {
            output[axis] = Int32(clamping: Int((amount * remaining[axis]).rounded()))
            remaining[axis] -= Double(output[axis])
        }
        return output
    }
}

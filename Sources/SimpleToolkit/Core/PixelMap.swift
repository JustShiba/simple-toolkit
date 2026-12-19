import AppKit

struct PixelColor: Equatable {
    let r: Int, g: Int, b: Int
    var hex: String { String(format: "#%02X%02X%02X", r,g,b) }
    var rgb: String { "rgb(\(r), \(g), \(b))" }
    var hsl: String {
        let r = Double(r)/255, g = Double(g)/255, b = Double(b)/255
        let hi = max(r,g,b), lo = min(r,g,b), delta = hi - lo
        let light = (hi + lo) / 2
        let sat = delta == 0 ? 0 : delta / (1 - abs(2 * light - 1))
        var hue = 0.0
        if delta != 0 {
            if hi == r { hue = (g - b) / delta }
            else if hi == g { hue = 2 + (b - r) / delta }
            else { hue = 4 + (r - g) / delta }
        }
        let degrees = (Int((hue * 60).rounded()) + 360) % 360
        return "hsl(\(degrees), \(Int((sat*100).rounded()))%, \(Int((light*100).rounded()))%)"
    }
    func format(_ index: Int) -> String { index == 2 ? hsl : index == 1 ? rgb : hex }
}

final class PixelMap {
    let image: CGImage
    private let context: CGContext
    private let pixels: UnsafeMutablePointer<UInt8>
    init?(_ source: CGImage) {
        guard let ctx = CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
                                  bytesPerRow: source.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard let snapshot = ctx.makeImage() else { return nil }
        context = ctx
        image = snapshot
        pixels = data.assumingMemoryBound(to: UInt8.self)
    }
    func color(_ point: CGPoint) -> PixelColor {
        let x = min(image.width - 1, max(0, Int(point.x)))
        let y = min(image.height - 1, max(0, Int(point.y)))
        let offset = 4 * (y * image.width + x)
        return PixelColor(r: Int(pixels[offset]), g: Int(pixels[offset+1]), b: Int(pixels[offset+2]))
    }

    /// Probe a narrow cross, keeping work independent of screen resolution.
    func snap(_ point: CGPoint, radius: Int) -> CGPoint {
        func edge(horizontal: Bool) -> CGFloat {
            let at = Int(horizontal ? point.x : point.y)
            let limit = horizontal ? image.width : image.height
            var best = Double(at), score = 0.0
            func pixel(_ i: Int, _ offset: Int) -> PixelColor {
                color(horizontal ? CGPoint(x: CGFloat(i), y: point.y + CGFloat(offset))
                                 : CGPoint(x: point.x + CGFloat(offset), y: CGFloat(i)))
            }
            for i in (at-radius)...(at+radius) where i > 0 && i < limit {
                var contrast = 0
                for j in -1...1 {
                    let a = pixel(i-1,j), b = pixel(i,j)
                    contrast += (j == 0 ? 2 : 1) * max(abs(a.r-b.r),abs(a.g-b.g),abs(a.b-b.b))
                }
                let rank = Double(contrast) / (1 + Double(abs(i-at)) * 0.4)
                if contrast >= 96 && rank > score { best = Double(i); score = rank }
            }
            return best
        }
        return CGPoint(x: edge(horizontal: true), y: edge(horizontal: false))
    }
}

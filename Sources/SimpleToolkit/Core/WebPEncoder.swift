import Accelerate
import CWebP
import CoreGraphics
import Foundation

enum WebPEncoder {
    static func encode(_ image: CGImage, quality: Int, lossless: Bool) throws -> Data {
        let w = image.width, h = image.height
        guard max(w, h) <= 16_383 else { throw PhotoError.tooLarge }
        let stride = w * 4
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: stride,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else { throw PhotoError.encoding }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Core Graphics stores premultiplied color. WebP expects straight RGBA.
        var input = vImage_Buffer(data: pixels, height: UInt(h), width: UInt(w), rowBytes: stride)
        var output = input
        guard vImageUnpremultiplyData_RGBA8888(&input, &output, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        else { throw PhotoError.encoding }
        try Task.checkCancellation()
        var encoded: UnsafeMutablePointer<UInt8>?
        let length = withExtendedLifetime(context) {
            let rgba = pixels.assumingMemoryBound(to: UInt8.self)
            return lossless
                ? WebPEncodeLosslessRGBA(rgba, Int32(w), Int32(h), Int32(stride), &encoded)
                : WebPEncodeRGBA(rgba, Int32(w), Int32(h), Int32(stride), Float(quality), &encoded)
        }
        guard let encoded, length > 0 else { throw PhotoError.encoding }
        return Data(bytesNoCopy: encoded, count: length, deallocator: .custom { pointer, _ in WebPFree(pointer) })
    }
}

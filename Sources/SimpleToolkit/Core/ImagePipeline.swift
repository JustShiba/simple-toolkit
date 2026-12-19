import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ImageFormat: String, CaseIterable, Sendable {
    case jpeg = "JPEG", png = "PNG", webp = "WebP", webpLossless = "WebP Lossless", avif = "AVIF"
    case ico = "ICO", heic = "HEIC", tiff = "TIFF", gif = "GIF", bmp = "BMP"
    var title: String {
        switch self {
        case .webpLossless: L("WebP без потерь")
        case .ico: "ICO · favicon"
        default: rawValue
        }
    }
    var identifier: String {
        switch self {
        case .jpeg: UTType.jpeg.identifier
        case .png: UTType.png.identifier
        case .webp, .webpLossless: UTType.webP.identifier
        case .ico: UTType.ico.identifier
        case .heic: UTType.heic.identifier
        case .avif: "public.avif"
        case .tiff: UTType.tiff.identifier
        case .gif: UTType.gif.identifier
        case .bmp: UTType.bmp.identifier
        }
    }
    var suffix: String { self == .jpeg ? "jpg" : self == .webpLossless ? "webp" : rawValue.lowercased() }
    var lossy: Bool { self == .jpeg || self == .heic || self == .avif || self == .webp }
    var flattensAlpha: Bool { self == .jpeg || self == .bmp }
    static let available: [Self] = {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return allCases.filter { $0 == .webp || $0 == .webpLossless || types.contains($0.identifier) }
    }()
}

struct ImageCrop: Sendable {
    var rect = ImageRecipe.full
    var preset = 0

    func ratio(in size: CGSize) -> CGFloat? {
        let ratios: [CGFloat] = [1, 4/3, 16/9, 9/16]
        guard ratios.indices.contains(preset - 2) else { return nil }
        return ratios[preset - 2] * size.height / size.width
    }

    mutating func select(_ index: Int, in size: CGSize) {
        preset = index
        if index == 0 { rect = ImageRecipe.full; return }
        guard let ratio = ratio(in: size) else { return }
        let w = min(1, ratio), h = min(1, 1 / ratio)
        rect = CGRect(x: min(1-w, max(0, rect.midX-w/2)), y: min(1-h, max(0, rect.midY-h/2)), width: w, height: h)
    }

    static func drag(from anchor: CGPoint, to p: CGPoint, ratio: CGFloat?) -> CGRect {
        let dx = p.x - anchor.x, dy = p.y - anchor.y
        guard let ratio else {
            return CGRect(origin: anchor, size: CGSize(width: dx, height: dy)).standardized
        }
        let boundX = dx < 0 ? anchor.x : 1 - anchor.x
        let boundY = dy < 0 ? anchor.y : 1 - anchor.y
        let width = min(max(abs(dx), abs(dy) * ratio), boundX, boundY * ratio)
        let height = width / ratio
        return CGRect(x: dx < 0 ? anchor.x - width : anchor.x,
                      y: dy < 0 ? anchor.y - height : anchor.y, width: width, height: height)
    }
}

struct ImageRecipe: Sendable {
    var format: ImageFormat = .jpeg
    var quality = 82
    var maxSide = 0
    var scalePercent = 100
    var crop = full
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    func rect(in size: CGSize) -> CGRect {
        let box = CGRect(origin: .zero, size: size)
        let r = crop.standardized.intersection(Self.full)
        guard !r.isEmpty else { return box }
        let x = min(size.width - 1, (size.width * r.minX).rounded())
        let y = min(size.height - 1, (size.height * r.minY).rounded())
        return CGRect(x: x, y: y, width: max(1, (size.width * r.maxX).rounded() - x),
                      height: max(1, (size.height * r.maxY).rounded() - y))
    }
    func outputSize(_ size: CGSize) -> CGSize {
        if format == .ico {
            let side = [16, 32, 48, 64, 128, 256].contains(maxSide) ? maxSide : 256
            return CGSize(width: side, height: side)
        }
        return contentSize(size)
    }
    func contentSize(_ size: CGSize) -> CGSize {
        let s = rect(in: size).size
        if format == .ico {
            let ratio = min(1, outputSize(size).width / max(s.width, s.height))
            return CGSize(width: max(1, (s.width * ratio).rounded()), height: max(1, (s.height * ratio).rounded()))
        }
        let scale = CGFloat(min(100, max(1, scalePercent))) / 100
        let ratio = maxSide > 0 ? min(scale, CGFloat(maxSide) / max(s.width, s.height)) : scale
        return CGSize(width: max(1, (s.width * ratio).rounded()), height: max(1, (s.height * ratio).rounded()))
    }
}

struct ImagePreview: Sendable {
    let image: CGImage
    let size: CGSize
    let bytes: Int
    let multiple: Bool
}

enum PhotoError: LocalizedError {
    case unreadable, tooLarge, encoding
    var errorDescription: String? {
        switch self {
        case .unreadable: L("Не удалось открыть изображение.")
        case .tooLarge: L("Слишком много пикселей. Уменьшите длинную сторону.")
        case .encoding: L("Не удалось сохранить. Выберите другой формат.")
        }
    }
}

// Keep the encoded bytes of a history entry in memory. Its ID is independent
// of the database row, which may be evicted while the editor is open.
enum ImageInput: Sendable {
    case file(URL)
    case clipboard(Data, id: UUID = UUID())

    var id: String {
        switch self {
        case .file(let url): url.absoluteString
        case .clipboard(_, let id): id.uuidString
        }
    }
    var url: URL? {
        if case .file(let url) = self { return url }
        return nil
    }
    var name: String { url?.lastPathComponent ?? L("Изображение из буфера") }
    var baseName: String { url?.deletingPathExtension().lastPathComponent ?? name }
}

// One worker for previews and sequential exports. Never retain all decoded files in a batch.
actor ImagePipeline {
    private struct Source {
        let source: CGImageSource
        let size: CGSize
        init(_ item: ImageInput) throws {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            let raw: CGImageSource?
            switch item {
            case .file(let url):
                guard url.isFileURL else { throw PhotoError.unreadable }
                raw = CGImageSourceCreateWithURL(url as CFURL, options)
            case .clipboard(let data, _):
                raw = CGImageSourceCreateWithData(data as CFData, options)
            }
            guard let file = raw, let meta = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
                  let w = meta[kCGImagePropertyPixelWidth] as? Int, let h = meta[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, w <= 1_000_000, h <= 1_000_000 else { throw PhotoError.unreadable }
            source = file
            let swapped = (meta[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            size = CGSize(width: swapped ? h : w, height: swapped ? w : h)
        }
        func decode(_ limit: Int) throws -> CGImage {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw PhotoError.unreadable
            }
            return image
        }
    }

    func preview(_ item: ImageInput) throws -> ImagePreview {
        try Task.checkCancellation()
        return try autoreleasepool {
            let input = try Source(item)
            let bytes: Int
            switch item {
            case .file(let url): bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            case .clipboard(let data, _): bytes = data.count
            }
            return ImagePreview(image: try input.decode(1600), size: input.size, bytes: bytes,
                                multiple: CGImageSourceGetCount(input.source) > 1)
        }
    }

    private func render(_ item: ImageInput, _ recipe: ImageRecipe) throws -> Data {
        try Task.checkCancellation()
        let input = try Source(item)
        let output = recipe.outputSize(input.size)
        let original = recipe.rect(in: input.size)
        let content = recipe.contentSize(input.size)
        let ratio = min(1, max(content.width / original.width, content.height / original.height))
        let limit = ceil(max(input.size.width, input.size.height) * ratio)
        guard input.size.width * input.size.height * ratio * ratio <= 64_000_000, limit <= 65_535 else {
            throw PhotoError.tooLarge
        }
        let decoded = try input.decode(Int(limit))
        try Task.checkCancellation()
        let actual = CGSize(width: decoded.width, height: decoded.height)
        guard var image = decoded.cropping(to: recipe.rect(in: actual)) else { throw PhotoError.unreadable }
        let opaque = recipe.format.flattensAlpha
        let hasAlpha = ![CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        if (opaque && hasAlpha) || image.width != Int(output.width) || image.height != Int(output.height) {
            let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
            guard let context = CGContext(data: nil, width: Int(output.width), height: Int(output.height),
                                          bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue) else {
                throw PhotoError.encoding
            }
            let bounds = CGRect(origin: .zero, size: output)
            if opaque { context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(bounds) }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: floor((output.width - content.width) / 2),
                                           y: floor((output.height - content.height) / 2),
                                           width: content.width, height: content.height))
            guard let scaled = context.makeImage() else { throw PhotoError.encoding }
            image = scaled
        }
        if recipe.format == .webp || recipe.format == .webpLossless {
            return try WebPEncoder.encode(image, quality: recipe.quality, lossless: recipe.format == .webpLossless)
        }
        let bytes = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(bytes, recipe.format.identifier as CFString, 1, nil) else {
            throw PhotoError.encoding
        }
        var options: [CFString: Any] = [:]
        if recipe.format.lossy {
            options[kCGImageDestinationLossyCompressionQuality] = Double(max(1, min(100, recipe.quality))) / 100
        }
        try Task.checkCancellation()
        CGImageDestinationAddImage(writer, image, options as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw PhotoError.encoding }
        return bytes as Data
    }

    func byteCount(_ item: ImageInput, recipe: ImageRecipe) throws -> Int {
        try autoreleasepool { try render(item, recipe).count }
    }

    func inspect(_ item: ImageInput, recipe: ImageRecipe, showResult: Bool) throws -> (Int, CGImage?) {
        try autoreleasepool {
            let data = try render(item, recipe)
            try Task.checkCancellation()
            let image = showResult ? try Source(.clipboard(data)).decode(1600) : nil
            return (data.count, image)
        }
    }

    func clipboardPayload(_ item: ImageInput, recipe: ImageRecipe) throws -> ClipPayload {
        try autoreleasepool {
            let data = try render(item, recipe)
            var flavors = [ClipPayload.Flavor(type: recipe.format.identifier, data: data)]
            // Some paste targets only accept PNG. Decode the actual compressed
            // result so those apps see the same crop, quality and transparency.
            if recipe.format != .png {
                try Task.checkCancellation()
                let source = try Source(.clipboard(data))
                let png = NSMutableData()
                if let writer = CGImageDestinationCreateWithData(png, ImageFormat.png.identifier as CFString, 1, nil),
                   let image = CGImageSourceCreateImageAtIndex(source.source, 0, nil) {
                    CGImageDestinationAddImage(writer, image, nil)
                    if CGImageDestinationFinalize(writer) {
                        flavors.append(.init(type: ImageFormat.png.identifier, data: png as Data))
                    }
                }
            }
            return ClipPayload(items: [flavors])
        }
    }

    func export(_ item: ImageInput, recipe: ImageRecipe, to folder: URL) throws -> URL {
        try autoreleasepool {
            let data = try render(item, recipe)
            let base = item.baseName
            var number = 1
            while true {
                try Task.checkCancellation()
                let name = number == 1 ? base : "\(base) \(number)"
                let destination = folder.appendingPathComponent(name).appendingPathExtension(recipe.format.suffix)
                do {
                    try data.write(to: destination, options: .withoutOverwriting)
                    return destination
                } catch CocoaError.fileWriteFileExists { number += 1 }
            }
        }
    }
}

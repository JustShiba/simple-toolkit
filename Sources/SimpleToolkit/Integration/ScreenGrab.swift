import AppKit
@preconcurrency import ScreenCaptureKit

@MainActor
enum ScreenGrab {
    static func screen(_ screen: NSScreen) async throws -> CGImage {
        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        else { throw CocoaError(.fileReadUnknown) }
        if #available(macOS 14, *) {
            let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = all.displays.first(where: { $0.displayID == id }) else { throw CocoaError(.fileReadUnknown) }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = Int(screen.frame.width * screen.backingScaleFactor)
            config.height = Int(screen.frame.height * screen.backingScaleFactor)
            config.showsCursor = false
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } else {
            guard let image = CGDisplayCreateImage(id) else { throw CocoaError(.fileReadUnknown) }
            return image
        }
    }

    static func thumbnail(_ window: SCWindow, width: Int) async throws -> CGImage? {
        if #available(macOS 14, *) {
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.width = width
            config.height = Int(min(560, max(2, Double(width) * window.frame.height / max(1,window.frame.width))))
            config.scalesToFit = true
            config.preservesAspectRatio = true
            config.ignoreShadowsSingleWindow = true
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config)
        } else {
            guard let full = CGWindowListCreateImage(.null, .optionIncludingWindow, window.windowID, [.boundsIgnoreFraming, .nominalResolution]) else { return nil }
            let height = max(1, min(600, full.height * width / full.width))
            let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(full, in: CGRect(x: 0, y: 0, width: width, height: height))
            return ctx?.makeImage()
        }
    }
}

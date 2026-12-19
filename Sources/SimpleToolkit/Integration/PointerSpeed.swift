import Foundation
import IOKit.hidsystem

/// Session-only HID settings. Do not edit global defaults. If another tool
/// or System Settings changes a value while active, leave that change intact.
@MainActor
final class PointerSpeed {
    typealias Read = (InputSurface) -> Int?
    typealias Write = (InputSurface, Int) -> Bool
    private let read: Read
    private let write: Write
    private var overrides: [InputSurface: (before: Int, applied: Int)] = [:]

    init(read: Read? = nil, write: Write? = nil) {
        self.read = read ?? { device in
            Self.withDriver(device) { handle, name in
                var result: Unmanaged<CFTypeRef>?
                guard IOHIDCopyCFTypeParameter(handle, name, &result) == KERN_SUCCESS else { return nil }
                return (result?.takeRetainedValue() as? NSNumber)?.intValue
            }
        }
        self.write = write ?? { device, value in
            Self.withDriver(device) { handle, name in
                IOHIDSetCFTypeParameter(handle, name, NSNumber(value: value)) == KERN_SUCCESS
            } ?? false
        }
    }

    private static func withDriver<T>(_ device: InputSurface, _ operation: (io_connect_t, CFString) -> T?) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var handle: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &handle) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(handle) }
        let name = device == .mouse ? "HIDMouseAcceleration" : "HIDTrackpadAcceleration"
        return operation(handle, name as CFString)
    }

    // The driver stores pointer acceleration in signed 16.16 fixed point.
    private let maximum = 3 * 65536
    func systemPercent(_ device: InputSurface) -> Int? {
        guard let value = overrides[device]?.before ?? read(device) else { return nil }
        return min(100, max(0, Int((100 * Double(value) / Double(maximum)).rounded())))
    }

    @discardableResult
    func apply(_ percent: Int?, to device: InputSurface) -> Bool {
        guard let percent else {
            guard let saved = overrides[device] else { return true }
            guard let current = read(device) else { return false }
            if current == saved.applied && !write(device, saved.before) { return false }
            overrides[device] = nil
            return true
        }
        let target = maximum * max(0, min(100, percent)) / 100
        guard let current = read(device) else { return false }
        let saved = overrides[device]
        let original = saved?.applied == current ? saved?.before ?? current : current
        guard current == target || write(device, target) else { return false }
        overrides[device] = (original, target)
        return true
    }

    func restore() {
        for device in InputSurface.allCases { apply(nil, to: device) }
    }
}

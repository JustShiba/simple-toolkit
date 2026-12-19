import AppKit
import IOKit

struct HostCounters: Sendable {
    let ticks: [UInt32]
    let incoming: UInt64
    let outgoing: UInt64
    let time: Double

    static func sample() -> Self {
        var load = host_cpu_load_info()
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: load) / 4)
        _ = withUnsafeMutablePointer(to: &load) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        let t = load.cpu_ticks
        var head: UnsafeMutablePointer<ifaddrs>?
        var input: UInt64 = 0, output: UInt64 = 0
        if getifaddrs(&head) == 0 {
            defer { freeifaddrs(head) }
            var next = head
            while let node = next {
                let info = node.pointee
                next = info.ifa_next
                guard info.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
                      info.ifa_flags & UInt32(IFF_UP) != 0, let data = info.ifa_data else { continue }
                let name = String(cString: info.ifa_name)
                guard name.hasPrefix("en") || name.hasPrefix("ppp") else { continue }
                let link = data.assumingMemoryBound(to: if_data.self).pointee
                input += UInt64(link.ifi_ibytes)
                output += UInt64(link.ifi_obytes)
            }
        }
        return Self(ticks: [t.0,t.1,t.2,t.3], incoming: input, outgoing: output, time: ProcessInfo.processInfo.systemUptime)
    }

    func since(_ old: Self) -> (cpu: Int, down: Int64, up: Int64) {
        let d = zip(ticks, old.ticks).map { Double($0 &- $1) }
        let all = d.reduce(0,+)
        let busy = all == 0 ? 0 : Int((100 * (1 - d[2] / all)).rounded())
        func rate(_ a: UInt64, _ b: UInt64) -> Int64 {
            let bytes = a >= b ? a - b : UInt64(UInt32(truncatingIfNeeded: a) &- UInt32(truncatingIfNeeded: b))
            guard time > old.time, Double(bytes) / (time - old.time) < 20e9 else { return 0 }
            return Int64(Double(bytes) / (time - old.time))
        }
        return (busy, rate(incoming, old.incoming), rate(outgoing, old.outgoing))
    }
}

enum MacMetrics {
    static func memory() -> (percent: Int, used: Int64, total: Int64) {
        var info = vm_statistics64()
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        _ = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        let pages = Int64(info.active_count) + Int64(info.wire_count) + Int64(info.compressor_page_count)
        let used = min(total, pages * Int64(getpagesize()))
        return (Int(100 * used / max(1,total)), used, total)
    }
    static func disk() -> (percent: Int, used: Int64, total: Int64)? {
        guard let fs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
              let total = (fs[.systemSize] as? NSNumber)?.int64Value, total > 0,
              let free = (fs[.systemFreeSize] as? NSNumber)?.int64Value else { return nil }
        let used = min(total, max(0, total - free))
        return (Int(Double(used) / Double(total) * 100), used, total)
    }
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
    static func rate(_ value: Int64) -> String {
        if value < 1024 { return L("%@ Б/с", String(describing: value)) }
        if value < 1048576 { return L("%@ КБ/с", String(describing: value / 1024)) }
        return String(format: L("%.1f МБ/с"), Double(value) / 1048576)
    }
    static func registry(_ type: String, _ block: (io_object_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(type), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while true {
            let node = IOIteratorNext(iterator)
            guard node != 0 else { break }
            block(node)
            IOObjectRelease(node)
        }
    }
    static func value(_ node: io_object_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(node, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    static func gpu() -> Int? {
        var result: Int?
        registry("IOAccelerator") { node in
            guard let metrics = value(node, "PerformanceStatistics") as? [String: Any],
                  let n = (metrics["Device Utilization %"] ?? metrics["GPU Activity(%)"]) as? NSNumber else { return }
            result = min(100, max(result ?? 0, n.intValue))
        }
        return result
    }
    static func accessories() -> [(String,String)] {
        var results: [String:String] = [:]
        registry("IOHIDDevice") { node in
            guard let transport = value(node,"Transport") as? String, transport.contains("Bluetooth"),
                  let product = value(node, "Product") as? String else { return }
            if let level = value(node,"BatteryPercent") as? Int { results[product] = "\(level)%" }
            else if results[product] == nil { results[product] = "Bluetooth" }
        }
        return results.sorted { $0.key < $1.key }.map { ($0.key,$0.value) }
    }
    static var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: L("В норме")
        case .fair: L("Умеренный")
        case .serious: L("Высокий")
        case .critical: L("Критический")
        @unknown default: "—"
        }
    }
}

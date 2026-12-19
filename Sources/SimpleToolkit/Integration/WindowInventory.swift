import ApplicationServices
import Foundation

/// WindowServer includes invisible toolbars, notification panels and other
/// backing windows. Ask the owner only when the capture list is ambiguous.
struct WindowInventory: Sendable {
    struct Candidate: Sendable {
        let id: CGWindowID
        let frame: CGRect
        let title: String
        let visible: Bool
    }

    struct Document: Sendable {
        let frame: CGRect
        let title: String
    }

    static func select(_ candidates: [Candidate], documents: [Document]?) -> Set<CGWindowID> {
        guard let documents else {
            // An unresponsive application should still be reachable.
            return Set(candidates.filter {
                $0.visible || (!$0.title.isEmpty && $0.frame.height >= 100)
            }.map(\.id))
        }
        var available = documents
        var kept = Set<CGWindowID>()
        // Prefer visible matches over stale offscreen surfaces. Consume each
        // actual window once even if two documents have identical titles.
        for candidate in candidates.sorted(by: { $0.visible && !$1.visible }) {
            let frame = candidate.frame
            let matches = available.indices.filter {
                let other = available[$0].frame
                return abs(frame.minX - other.minX) < 4 && abs(frame.minY - other.minY) < 4 &&
                    abs(frame.width - other.width) < 4 && abs(frame.height - other.height) < 4
            }
            let named = matches.first { available[$0].title == candidate.title }
            if let index = named ?? matches.first {
                available.remove(at: index)
                kept.insert(candidate.id)
            } else if candidate.visible && !candidate.title.isEmpty && frame.height >= 100 {
                // Capture and accessibility snapshots can straddle a resize.
                kept.insert(candidate.id)
            }
        }
        return kept
    }

    static func resolve(_ groups: [pid_t: [Candidate]]) async -> Set<CGWindowID> {
        await withTaskGroup(of: Set<CGWindowID>.self) { tasks in
            var result = Set<CGWindowID>()
            for (pid, windows) in groups {
                if windows.allSatisfy({ $0.visible && !$0.title.isEmpty && $0.frame.height >= 100 }) {
                    result.formUnion(windows.map(\.id))
                } else {
                    tasks.addTask {
                        guard !Task.isCancelled else { return [] }
                        return select(windows, documents: read(pid))
                    }
                }
            }
            for await ids in tasks { result.formUnion(ids) }
            return result
        }
    }

    private static func read(_ pid: pid_t) -> [Document]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return nil }
        let keys = [kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute, kAXSubroleAttribute] as CFArray
        var documents = [Document]()
        for window in windows {
            guard !Task.isCancelled else { return nil }
            AXUIElementSetMessagingTimeout(window, 0.06)
            var reply: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(window, keys, [], &reply) == .success,
                  let values = reply as? [AnyObject], values.count == 4,
                  CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID()
            else { return nil }
            if values[3] as? String == kAXFloatingWindowSubrole { continue }
            var p = CGPoint.zero
            var s = CGSize.zero
            guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &p),
                  AXValueGetValue(values[1] as! AXValue, .cgSize, &s) else { return nil }
            documents.append(Document(frame: CGRect(origin: p, size: s), title: values[2] as? String ?? ""))
        }
        return documents
    }
}

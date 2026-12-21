import ApplicationServices
import Foundation

/// WindowServer includes invisible toolbars, notification panels and other
/// backing windows. An app can also expose real windows without a thumbnail.
struct WindowInventory: Sendable {
    struct Candidate: Sendable {
        let id: CGWindowID
        let frame: CGRect
        let title: String
        let visible: Bool
        var requiresMatch = false
    }

    struct Document: Sendable {
        let frame: CGRect
        let title: String
        var minimized = false
    }

    struct Selection: Sendable {
        var ids = Set<CGWindowID>()
        var additional = [Document]()
    }

    static func select(_ candidates: [Candidate], documents: [Document]?, includeHidden: Bool = true) -> Selection {
        var selection = Selection()
        var available = documents ?? []
        // Prefer visible matches over stale offscreen surfaces. Consume each
        // actual window once even if two documents have identical titles.
        let ordered = candidates.sorted {
            if $0.requiresMatch != $1.requiresMatch { return !$0.requiresMatch }
            return $0.visible && !$1.visible
        }
        for candidate in ordered {
            let frame = candidate.frame
            let matches = available.indices.filter {
                let other = available[$0].frame
                return abs(frame.minX - other.minX) < 4 && abs(frame.minY - other.minY) < 4 &&
                    abs(frame.width - other.width) < 4 && abs(frame.height - other.height) < 4
            }
            let named = matches.first { available[$0].title == candidate.title }
            // ScreenCaptureKit and Accessibility snapshots can straddle a
            // resize, and some apps report different title bar insets.
            let resized = available.indices.first {
                guard frame.height >= 100, !candidate.requiresMatch else { return false }
                let other = available[$0]
                if !candidate.title.isEmpty && candidate.title == other.title { return true }
                return abs(frame.midX - other.frame.midX) < 24 && abs(frame.midY - other.frame.midY) < 48 &&
                    abs(frame.width - other.frame.width) < 48 && abs(frame.height - other.frame.height) < 96
            }
            if let index = named ?? matches.first ?? resized {
                available.remove(at: index)
                selection.ids.insert(candidate.id)
            } else if !candidate.requiresMatch && frame.height >= 100 &&
                        (candidate.visible || (documents == nil && !candidate.title.isEmpty)) {
                // Borderless windows may have neither a title nor an AX match.
                selection.ids.insert(candidate.id)
            }
        }
        selection.additional = available.filter {
            $0.frame.width > 60 && $0.frame.height > 40 && (includeHidden || !$0.minimized)
        }
        return selection
    }

    static func resolve(_ groups: [pid_t: [Candidate]], includeHidden: Bool) async -> [pid_t: Selection] {
        await withTaskGroup(of: (pid_t, Selection).self) { tasks in
            var result = [pid_t: Selection]()
            for (pid, windows) in groups {
                if !includeHidden && !windows.isEmpty && windows.allSatisfy({ !$0.requiresMatch && $0.visible && $0.frame.height >= 100 }) {
                    result[pid] = Selection(ids: Set(windows.map(\.id)))
                } else {
                    tasks.addTask {
                        guard !Task.isCancelled else { return (pid, Selection()) }
                        return (pid, select(windows, documents: read(pid), includeHidden: includeHidden))
                    }
                }
            }
            for await (pid, selection) in tasks { result[pid] = selection }
            return result
        }
    }

    private static func read(_ pid: pid_t) -> [Document]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return nil }
        let keys = [kAXPositionAttribute, kAXSizeAttribute, kAXTitleAttribute,
                    kAXSubroleAttribute, kAXMinimizedAttribute] as CFArray
        var documents = [Document]()
        for window in windows {
            guard !Task.isCancelled else { return nil }
            AXUIElementSetMessagingTimeout(window, 0.06)
            var reply: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(window, keys, [], &reply) == .success,
                  let values = reply as? [AnyObject], values.count == 5,
                  CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID()
            else { continue }
            if values[3] as? String == kAXFloatingWindowSubrole { continue }
            var p = CGPoint.zero
            var s = CGSize.zero
            guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &p),
                  AXValueGetValue(values[1] as! AXValue, .cgSize, &s) else { continue }
            documents.append(Document(frame: CGRect(origin: p, size: s), title: values[2] as? String ?? "",
                                      minimized: values[4] as? Bool ?? false))
        }
        return documents
    }
}

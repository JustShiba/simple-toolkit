/// Each pair represents the same physical key, with the same Shift state.
struct LayoutPair: Sendable {
    private let forward: [Character: Character]
    private let backward: [Character: Character]
    let preferSecond: Bool

    init(_ pairs: [(Character, Character)], preferSecond: Bool = false) {
        forward = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        backward = Dictionary(pairs.map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        self.preferSecond = preferSecond
    }

    func convert(_ text: String) -> String {
        // Unique letters tell us which way to map punctuation. Mixed texts
        // still convert letters from both scripts, preserving unknown glyphs.
        var balance = 0
        for char in text where char.isLetter {
            if forward[char] != nil { balance += 1 }
            if backward[char] != nil { balance -= 1 }
        }
        let reverse = balance < 0 || (balance == 0 && preferSecond)
        let primary = reverse ? backward : forward
        let secondary = reverse ? forward : backward
        var output = ""
        output.reserveCapacity(text.utf8.count)
        for char in text {
            output.append(primary[char] ?? secondary[char] ?? char)
        }
        return output
    }
}

enum TextCommand: String, CaseIterable, Sendable {
    case layout, letterCase

    var title: String {
        switch self {
        case .layout: L("Сменить раскладку")
        case .letterCase: L("Изменить регистр")
        }
    }

    var defaultShortcut: Shortcut {
        switch self {
        case .layout: Shortcut([.control, .option, .command])
        case .letterCase: Shortcut([.shift, .option, .command])
        }
    }

    func apply(to text: String, layout: LayoutPair) -> String {
        switch self {
        case .layout: return layout.convert(text)
        case .letterCase:
            let upper = text.uppercased()
            return text == upper ? text.lowercased() : upper
        }
    }
}

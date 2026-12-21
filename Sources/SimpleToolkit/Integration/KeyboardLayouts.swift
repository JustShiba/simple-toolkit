import Carbon.HIToolbox
import Foundation

/// Read the system's actual key maps. No input source is installed, selected,
/// or enabled by the app. Input methods without a key map are not offered.
@MainActor
final class KeyboardLayouts {
    struct Choice {
        let id: String
        let title: String
        let source: TISInputSource
    }

    private static var names: [String: String] { [
        "ABC": L("Английская (ABC)"), "US": L("Английская (США)"), "British": L("Британская"),
        "Russian": L("Русская (Mac)"), "RussianWin": L("Русская (ПК)"),
        "Russian-Phonetic": L("Русская (фонетическая)"), "Byelorussian": L("Белорусская"),
        "Ukrainian-PC": L("Украинская"), "Ukrainian": L("Украинская (старая)"),
        "German": L("Немецкая"), "French": L("Французская"), "Spanish-ISO": L("Испанская"),
        "PolishPro": L("Польская"), "Kazakh": L("Казахская"), "Hebrew": L("Иврит"),
        "Italian-Pro": L("Итальянская"), "Estonian": L("Эстонская")
    ] }
    private let defaults: UserDefaults
    private(set) var choices: [Choice] = []
    private(set) var first = "ABC"
    private(set) var second = "Russian"

    init(defaults: UserDefaults) {
        self.defaults = defaults
        reload()
    }

    func reload() {
        let preferred = Self.sources(all: false).compactMap(Self.sourceID)
        let builtins = ["ABC", "Russian", "RussianWin", "Byelorussian", "Ukrainian-PC",
                        "German", "French", "Spanish-ISO", "Hebrew", "Kazakh"]
        let savedFirst = defaults.string(forKey: "text.firstLayout")
        let savedSecond = defaults.string(forKey: "text.secondLayout")
        let wanted = Set(preferred + builtins + [savedFirst, savedSecond].compactMap { $0 })
        let names = Self.names
        choices = Self.sources(all: true).compactMap { source in
            guard let id = Self.sourceID(source), wanted.contains(id),
                  TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) != nil else { return nil }
            let title = names[id] ?? Self.string(source, kTISPropertyLocalizedName) ?? id
            return Choice(id: id, title: title, source: source)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let available = Set(choices.map(\.id))
        let english = preferred.first { ["ABC", "US", "British"].contains($0) } ?? "ABC"
        let russian = preferred.first { ["Russian", "RussianWin"].contains($0) } ?? "Russian"
        first = [savedFirst, english, "ABC"].compactMap { $0 }.first(where: available.contains) ?? "ABC"
        second = [savedSecond, russian, "Russian", "ABC"].compactMap { $0 }
            .first { $0 != first && available.contains($0) } ?? "Russian"
    }

    func select(_ id: String, firstSlot: Bool) {
        guard choices.contains(where: { $0.id == id }) else { return }
        if firstSlot {
            if id == second { second = first }
            first = id
        } else {
            if id == first { first = second }
            second = id
        }
        defaults.set(first, forKey: "text.firstLayout")
        defaults.set(second, forKey: "text.secondLayout")
    }

    var example: (input: String, output: String) {
        let map = currentPair()
        let examples = ["Russian": "привет", "RussianWin": "привет", "Byelorussian": "прывітанне",
                        "Ukrainian-PC": "привіт", "Hebrew": "שלום", "German": "zwei", "French": "azur"]
        for language in [second, first] {
            if let word = examples[language] {
                let input = map.convert(word)
                if input != word, map.convert(input) == word { return (input, word) }
            }
        }
        for input in ["ghbdtn", "hello", "qwerty", "zyx", "[]"] {
            let output = map.convert(input)
            if output != input { return (input, output) }
        }
        return ("", "")
    }

    func currentPair() -> LayoutPair {
        guard let a = choices.first(where: { $0.id == first }),
              let b = choices.first(where: { $0.id == second }) else { return LayoutPair([]) }
        let active = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        let reverse = active.flatMap(Self.sourceID) == second
        let keysA = Self.characters(a.source)
        let keysB = Self.characters(b.source)
        let pairs = zip(keysA, keysB).compactMap { x, y -> (Character, Character)? in
            guard let x, let y else { return nil }
            return (x, y)
        }
        return LayoutPair(pairs, preferSecond: reverse)
    }

    private static func sources(all: Bool) -> [TISInputSource] {
        TISCreateInputSourceList(nil, all)?.takeRetainedValue() as? [TISInputSource] ?? []
    }

    private nonisolated static func sourceID(_ source: TISInputSource) -> String? {
        string(source, kTISPropertyInputSourceID)?.replacingOccurrences(of: "com.apple.keylayout.", with: "")
    }

    private nonisolated static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private static let keyCodes = (UInt16(0)...50).filter { ![10, 36, 48, 49].contains($0) } + [10]

    // Use the layout's Command layer. Dvorak and Dvorak–QWERTY ⌘ use
    // different physical keys even though both normally type Dvorak.
    static func commandKey(_ fallback: UInt16, in source: TISInputSource) -> UInt16 {
        guard fallback == kVK_ANSI_V || fallback == kVK_ANSI_C else { return fallback }
        let letter: Character = fallback == kVK_ANSI_V ? "v" : "c"
        let map = characters(source, modifiers: [UInt32(cmdKey >> 8)])
        guard let index = map.firstIndex(of: letter) else { return fallback }
        return keyCodes[index]
    }

    private static func characters(_ source: TISInputSource,
                                   modifiers: [UInt32] = [0, UInt32(shiftKey >> 8)]) -> [Character?] {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [] }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return [] }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let keyboard = UInt32(LMGetKbdType())
        var result: [Character?] = []
        var buffer = [UniChar](repeating: 0, count: 8)
        for flags in modifiers {
            // Prefer the ANSI grave key to the additional ISO section key
            // when both produce ё on Russian – PC.
            for code in Self.keyCodes {
                var state: UInt32 = 0
                var count = 0
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), flags, keyboard,
                    UInt32(kUCKeyTranslateNoDeadKeysMask), &state, buffer.count, &count, &buffer)
                let value = String(utf16CodeUnits: buffer, count: count)
                // Russian – PC exposes Latin Ë on the ANSI tilde key in some SDKs.
                let normalized = value == "Ë" && sourceID(source) == "RussianWin" ? "Ё" : value
                result.append(status == noErr && normalized.count == 1 ? normalized.first : nil)
            }
        }
        return result
    }
}

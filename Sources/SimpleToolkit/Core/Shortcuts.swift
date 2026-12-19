struct Modifiers: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt8
    static let control = Self(rawValue: 1)
    static let option = Self(rawValue: 2)
    static let shift = Self(rawValue: 4)
    static let command = Self(rawValue: 8)
    static let all: Self = [.control, .option, .shift, .command]

    var symbols: String {
        [(Self.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .compactMap { contains($0.0) ? $0.1 : nil }.joined(separator: " ")
    }
}

struct Shortcut: Codable, Hashable, Sendable {
    let modifiers: Modifiers
    let key: UInt16?

    init(_ modifiers: Modifiers, key: UInt16? = nil) {
        self.modifiers = modifiers
        self.key = key
    }

    var label: String {
        guard let key else { return modifiers.symbols }
        return modifiers.symbols + " " + (Self.names[key] ?? "?")
    }

    var validationError: String? {
        guard modifiers.isSubset(of: .all) else { return L("Выберите другие клавиши.") }
        guard let key else {
            return modifiers.rawValue.nonzeroBitCount >= 2 ? nil : L("Нажмите хотя бы две клавиши-модификатора.")
        }
        guard Self.names[key] != nil else { return L("Выберите другую клавишу.") }
        guard !modifiers.intersection([.option, .command, .control]).isEmpty else {
            return L("Добавьте Control, Option или Command.")
        }
        if modifiers == .command {
            return L("Добавьте ещё один модификатор, чтобы сохранить команды приложений.")
        }
        return nil
    }

    // Hardware key codes keep a shortcut in the same place after a layout change.
    private static let names: [UInt16: String] = [
        0:"A", 1:"S", 2:"D", 3:"F", 4:"H", 5:"G", 6:"Z", 7:"X", 8:"C", 9:"V",
        11:"B", 12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T", 18:"1", 19:"2",
        20:"3", 21:"4", 22:"6", 23:"5", 24:"=", 25:"9", 26:"7", 27:"−", 28:"8",
        29:"0", 30:"]", 31:"O", 32:"U", 33:"[", 34:"I", 35:"P", 36:"↩", 37:"L",
        38:"J", 39:"'", 40:"K", 41:";", 42:"\\", 43:",", 44:"/", 45:"N", 46:"M",
        47:".", 48:"Tab", 49:"Space", 50:"`", 51:"⌫", 65:".", 67:"*", 69:"+", 75:"/", 76:"⌤",
        78:"−", 81:"=", 82:"0", 83:"1", 84:"2", 85:"3", 86:"4", 87:"5", 88:"6",
        89:"7", 91:"8", 92:"9", 96:"F5", 97:"F6", 98:"F7", 99:"F3", 100:"F8",
        101:"F9", 103:"F11", 105:"F13", 107:"F14", 109:"F10", 111:"F12",
        113:"F15", 115:"↖", 116:"⇞", 117:"⌦", 118:"F4", 119:"↘", 120:"F2",
        121:"⇟", 122:"F1", 123:"←", 124:"→", 125:"↓", 126:"↑"
    ]
}

/// A modifier shortcut fires only after *all* keys are up. The counter comes
/// from the Window Server. We never need the contents of global key events.
struct ModifierGesture {
    private var peak: Modifiers = []
    private var previous: Modifiers = []
    private var releasing = false
    private var invalid = false
    private var startedAt = 0.0
    private var startCounter: UInt32 = 0

    mutating func cancel() {
        if !previous.isEmpty { invalid = true }
    }

    mutating func update(_ flags: Modifiers, time: Double, inputCounter: UInt32) -> Modifiers? {
        if flags.isEmpty {
            defer { self = Self() }
            guard !invalid, !peak.isEmpty, startCounter == inputCounter,
                  time >= startedAt, time - startedAt < 2 else { return nil }
            return peak
        }
        if previous.isEmpty {
            startedAt = time
            startCounter = inputCounter
        }
        if !previous.subtracting(flags).isEmpty { releasing = true }
        if releasing && !flags.subtracting(previous).isEmpty { invalid = true }
        peak.formUnion(flags)
        previous = flags
        return nil
    }
}

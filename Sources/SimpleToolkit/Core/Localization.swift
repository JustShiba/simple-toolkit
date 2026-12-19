import Foundation
import os

enum AppLanguage: String, CaseIterable, Sendable {
    case system, en, ru, uk

    var title: String {
        switch self {
        case .system: L("Системный")
        case .en: "English"
        case .ru: "Русский"
        case .uk: "Українська"
        }
    }

    // Only the primary OS language counts, even if a supported language
    // appears farther down the preferred list.
    func resolved(preferred: [String] = Locale.preferredLanguages) -> Self {
        guard self == .system else { return self }
        guard let first = preferred.first else { return .en }
        switch first.lowercased().prefix(while: { $0 != "-" && $0 != "_" }) {
        case "ru": return .ru
        case "uk": return .uk
        default: return .en
        }
    }
}

enum Localization {
    private static let selected = OSAllocatedUnfairLock(initialState: AppLanguage.system.resolved())
    static var current: AppLanguage { selected.withLock { $0 } }

    static func use(_ language: AppLanguage) {
        let value = language.resolved()
        selected.withLock { $0 = value }
    }

    static let bundles: [AppLanguage: Bundle] = {
        #if SWIFT_PACKAGE
        let resources = Bundle.module.resourceURL!
        #elseif TOOLKIT_PREVIEW
        let resources = URL(fileURLWithPath: "Sources/SimpleToolkit/Resources", isDirectory: true)
        #else
        let resources = Bundle.main.resourceURL!
        #endif
        var result = [AppLanguage: Bundle]()
        for language in AppLanguage.allCases where language != .system {
            result[language] = Bundle(url: resources.appendingPathComponent(language.rawValue + ".lproj"))
        }
        return result
    }()
}

func L(_ key: String, _ arguments: String...) -> String {
    let bundle = Localization.bundles[Localization.current] ?? Localization.bundles[.en]
    let value = bundle?.localizedString(forKey: key, value: nil, table: nil) ?? key
    return arguments.isEmpty ? value : String(format: value, arguments: arguments)
}

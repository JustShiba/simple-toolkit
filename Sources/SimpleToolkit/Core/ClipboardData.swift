import Foundation
import UniformTypeIdentifiers

struct ClipSource: Sendable, Equatable, Codable {
    let bundle: String
    let name: String
}

enum ClipKind: Int, Sendable {
    case text, link, image, files, document, other

    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "link"
        case .image: "photo"
        case .files: "doc.on.doc"
        case .document: "doc.richtext"
        case .other: "doc"
        }
    }

    var title: String {
        switch self {
        case .text: L("Текст")
        case .link: L("Ссылка")
        case .image: L("Изображение")
        case .files: L("Файлы")
        case .document: L("Документ")
        case .other: L("Другой формат")
        }
    }
}

struct ClipRow: Identifiable, Sendable {
    let id: Int64
    let source: ClipSource
    let copied: Date
    let kind: ClipKind
    let title: String
    let bytes: Int

    var canEditImage: Bool {
        if kind == .image { return true }
        guard kind == .files else { return false }
        let name = [" и ещё ", " and ", " і ще "].reduce(title) { $0.components(separatedBy: $1).first ?? $0 }
        return UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true
    }
}

struct ClipPayload: Codable, Equatable, Sendable {
    struct Flavor: Codable, Equatable, Sendable {
        let type: String
        let data: Data

        var isImage: Bool { UTType(type)?.conforms(to: .image) == true }
    }
    let items: [[Flavor]]

    var files: [URL] {
        items.compactMap { item in
            guard let raw = item.first(where: { $0.type == UTType.fileURL.identifier }),
                  let file = URL(dataRepresentation: raw.data, relativeTo: nil), file.isFileURL else { return nil }
            return file
        }
    }

    var image: Data? {
        guard let item = items.first else { return nil }
        return item.first(where: { $0.isImage })?.data
    }

    var plain: String {
        items.compactMap { item -> String? in
            for type in [UTType.utf8PlainText, .url, .utf16PlainText, .plainText] {
                if let flavor = item.first(where: { $0.type == type.identifier }),
                   let value = String(data: flavor.data, encoding: type == .utf16PlainText ? .utf16 : .utf8) {
                    return value
                }
            }
            return nil
        }.joined(separator: "\n")
    }

    var formatNames: String {
        (items.first ?? []).map { UTType($0.type)?.localizedDescription ?? $0.type }.joined(separator: "\n")
    }

    func describe() -> (kind: ClipKind, title: String, searchable: String) {
        let paths = files
        if let file = paths.first {
            let name = file.lastPathComponent + (paths.count > 1 ? L(" и ещё %@", String(describing: paths.count - 1)) : "")
            return (.files, name, paths.map(\.path).joined(separator: "\n"))
        }
        let text = plain
        if !text.isEmpty {
            let short = String(text.prefix(200)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let link = short.lowercased().hasPrefix("https://") || short.lowercased().hasPrefix("http://")
                || items.first?.contains(where: { $0.type == UTType.url.identifier }) == true
            return (link ? .link : .text, short.isEmpty ? L("Пробельные символы") : short, text)
        }
        if let format = items.first?.first(where: { $0.isImage }) {
            let title = L("Изображение · ") + (UTType(format.type)?.preferredFilenameExtension?.uppercased() ?? L("Фото"))
            return (.image, title, title)
        }
        let document = items.first?.contains { ["public.rtf", "com.adobe.pdf", "com.apple.flat-rtfd", "public.html"].contains($0.type) } == true
        let label = formatNames.split(separator: "\n").first.map(String.init) ?? L("Данные")
        return (document ? .document : .other, label, formatNames)
    }
}

import Foundation

/// A file or folder picked for batch renaming. Any kind of file, not only video.
public struct RenameItem: Sendable, Identifiable, Hashable {
    public let id: UUID
    public var path: String
    public var isDirectory: Bool
    public var modified: Date?

    public init(id: UUID = UUID(), path: String, isDirectory: Bool = false, modified: Date? = nil) {
        self.id = id
        self.path = path
        self.isDirectory = isDirectory
        self.modified = modified
    }
}

/// One step of a batch rename. Steps run top to bottom, each on the result of the one
/// before. They change the name without its extension; the extension is always kept.
public struct RenameMethod: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable, CaseIterable {
        case template
        case replace
        case add
        case remove
        case number
        case changeCase
        case cleanup
    }

    public enum Place: String, Sendable {
        case start
        case end
        case index
    }

    public enum CaseStyle: String, Sendable {
        case upper
        case lower
        case title
    }

    public var id = UUID()
    public var kind: Kind
    public var isEnabled = true

    /// `template`: the whole new name, built from tags such as `<Name>` and `<Inc Nr:001>`.
    public var template = "<Name>"
    /// `replace`
    public var find = ""
    public var replacement = ""
    public var useRegex = false
    public var caseSensitive = false
    /// `add`: the text; `place` and `index` say where. `number` uses `place` too.
    public var text = ""
    public var place = Place.start
    public var index = 0
    /// `remove`: `count` characters from the 1-based position `from`, counted from the end when `fromEnd`.
    public var from = 1
    public var count = 1
    public var fromEnd = false
    /// `number`
    public var start = 1
    public var step = 1
    public var digits = 2
    public var separator = " "
    /// `changeCase`
    public var caseStyle = CaseStyle.title
    /// `cleanup`
    public var dots = true
    public var underscores = true
    public var spaces = true

    public init(_ kind: Kind) {
        self.kind = kind
        if kind == .number { place = .end }
    }
}

/// What happens to each item once it has its new name.
public enum RenameAction: Sendable, Hashable {
    case rename
    /// Move into this folder under the new name.
    case move(to: String)
    /// Copy into this folder under the new name; the original stays.
    case copy(to: String)
}

public struct RenamePreview: Sendable, Identifiable {
    public var item: RenameItem
    public var newName: String
    public var target: String
    /// False when executing would change nothing.
    public var isChanged: Bool
    /// Why this item cannot be executed as planned.
    public var problem: String?

    public var id: UUID { item.id }
    public var isRunnable: Bool { isChanged && problem == nil }
}

public enum RenameEngine {
    struct Problem: Error {
        var message: String
    }

    /// The new name of `item`, the `position`-th (0-based) of the batch.
    public static func name(for item: RenameItem, at position: Int, methods: [RenameMethod]) -> (name: String, problem: String?) {
        let original = PathUtil.name(item.path)
        let parts = item.isDirectory ? (stem: original, ext: "") : PathUtil.splitExtension(original)
        var stem = parts.stem
        do {
            for method in methods where method.isEnabled {
                stem = try apply(method, to: stem, item: item, ext: parts.ext, position: position)
            }
        } catch let problem as Problem {
            return (original, problem.message)
        } catch {
            return (original, error.localizedDescription)
        }
        let name = parts.ext.isEmpty ? stem : "\(stem).\(parts.ext)"
        return (name, validate(stem: stem, name: name))
    }

    private static func validate(stem: String, name: String) -> String? {
        if stem.trimmingCharacters(in: .whitespaces).isEmpty { return "名字是空的" }
        if name.contains("/") || name.contains(":") { return "名字里不能有 / 或 :" }
        if name.hasPrefix(".") { return "名字不能以点开头" }
        if name.utf8.count > 255 { return "名字太长" }
        return nil
    }

    private static func apply(_ method: RenameMethod, to stem: String, item: RenameItem, ext: String, position: Int) throws -> String {
        switch method.kind {
        case .template:
            return try render(method.template, stem: stem, item: item, ext: ext, position: position)

        case .replace:
            guard !method.find.isEmpty else { return stem }
            if method.useRegex {
                let options: NSRegularExpression.Options = method.caseSensitive ? [] : [.caseInsensitive]
                guard let regex = try? NSRegularExpression(pattern: method.find, options: options) else {
                    throw Problem(message: "正则表达式写得不对")
                }
                let range = NSRange(stem.startIndex..., in: stem)
                return regex.stringByReplacingMatches(in: stem, range: range, withTemplate: method.replacement)
            }
            return stem.replacingOccurrences(
                of: method.find, with: method.replacement, options: method.caseSensitive ? [] : [.caseInsensitive])

        case .add:
            guard !method.text.isEmpty else { return stem }
            switch method.place {
            case .start: return method.text + stem
            case .end: return stem + method.text
            case .index:
                var characters = Array(stem)
                characters.insert(contentsOf: method.text, at: min(max(method.index, 0), characters.count))
                return String(characters)
            }

        case .remove:
            var characters = Array(stem)
            let count = max(method.count, 0)
            let offset = max(method.from, 1) - 1
            guard count > 0, offset < characters.count else { return stem }
            if method.fromEnd {
                let upper = characters.count - offset
                characters.removeSubrange(max(upper - count, 0)..<upper)
            } else {
                characters.removeSubrange(offset..<min(offset + count, characters.count))
            }
            return String(characters)

        case .number:
            let number = pad(method.start + position * method.step, digits: method.digits)
            return method.place == .start ? number + method.separator + stem : stem + method.separator + number

        case .changeCase:
            switch method.caseStyle {
            case .upper: return stem.uppercased()
            case .lower: return stem.lowercased()
            case .title: return stem.capitalized
            }

        case .cleanup:
            var result = stem
            if method.dots { result = result.replacingOccurrences(of: ".", with: " ") }
            if method.underscores { result = result.replacingOccurrences(of: "_", with: " ") }
            if method.spaces {
                result = result.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            }
            return result
        }
    }

    private static func pad(_ number: Int, digits: Int) -> String {
        let text = String(abs(number))
        let padded = String(repeating: "0", count: max(digits - text.count, 0)) + text
        return number < 0 ? "-" + padded : padded
    }

    private static let tag = try! NSRegularExpression(pattern: "<([^<>]*)>")

    /// Tags, case-insensitive: `<Name>`, `<Ext>`, `<Folder>`, `<Year>`, `<Month>`, `<Day>` (the
    /// file's modification date) and `<Inc Nr:001>` (a counter starting at 1, three digits).
    private static func render(_ template: String, stem: String, item: RenameItem, ext: String, position: Int) throws -> String {
        var output = ""
        var cursor = template.startIndex
        for match in tag.matches(in: template, range: NSRange(template.startIndex..., in: template)) {
            guard let whole = Range(match.range, in: template), let inner = Range(match.range(at: 1), in: template) else { continue }
            output += template[cursor..<whole.lowerBound]
            output += try value(of: String(template[inner]), stem: stem, item: item, ext: ext, position: position)
            cursor = whole.upperBound
        }
        output += template[cursor...]
        return output
    }

    private static func value(of tag: String, stem: String, item: RenameItem, ext: String, position: Int) throws -> String {
        let key = tag.trimmingCharacters(in: .whitespaces).lowercased()
        switch key {
        case "name": return stem
        case "ext": return ext
        case "folder": return PathUtil.name(PathUtil.parent(item.path))
        case "year", "month", "day":
            guard let date = item.modified else { throw Problem(message: "读不到文件日期") }
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
            switch key {
            case "year": return pad(parts.year ?? 0, digits: 4)
            case "month": return pad(parts.month ?? 0, digits: 2)
            default: return pad(parts.day ?? 0, digits: 2)
            }
        default:
            if key.hasPrefix("inc nr") {
                let seed = key.dropFirst("inc nr".count).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                if seed.isEmpty { return String(1 + position) }
                guard let start = Int(seed) else { throw Problem(message: "<\(tag)> 冒号后面要写数字") }
                return pad(start + position, digits: seed.count)
            }
            throw Problem(message: "不认识的标签 <\(tag)>")
        }
    }

    /// Names and targets for the whole batch, with everything that would stop an item:
    /// a bad name, two items landing on the same name, or a name that is already taken.
    public static func preview(
        _ items: [RenameItem], methods: [RenameMethod], action: RenameAction,
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [RenamePreview] {
        var previews: [RenamePreview] = items.enumerated().map { position, item in
            let (name, problem) = name(for: item, at: position, methods: methods)
            let folder: String
            switch action {
            case .rename: folder = PathUtil.parent(item.path)
            case .move(let to), .copy(let to): folder = to
            }
            let target = PathUtil.join(folder, name)
            return RenamePreview(item: item, newName: name, target: target, isChanged: target != item.path, problem: problem)
        }

        var seen: [String: Int] = [:]
        for preview in previews where preview.isChanged {
            seen[key(preview.target), default: 0] += 1
        }
        for index in previews.indices where previews[index].isRunnable {
            let preview = previews[index]
            if seen[key(preview.target), default: 0] > 1 {
                previews[index].problem = "和另一项重名"
                continue
            }
            // A change of case only is the same item on a case-insensitive disk.
            let caseOnly = action == .rename && PathUtil.sameIgnoringCase(preview.item.path, preview.target)
            if !caseOnly, exists(preview.target) {
                previews[index].problem = "已有同名文件，不会覆盖"
            }
        }
        return previews
    }

    private static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    public static func operation(for preview: RenamePreview, action: RenameAction) -> Operation {
        switch action {
        case .rename, .move: .move(from: preview.item.path, to: preview.target)
        case .copy: .copy(from: preview.item.path, to: preview.target)
        }
    }
}

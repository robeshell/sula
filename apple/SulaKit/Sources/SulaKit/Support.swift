import Foundation

/// Thin wrapper over NSRegularExpression that works with `String` ranges.
struct Rx: @unchecked Sendable {
    struct Match {
        let source: String
        let ranges: [Range<String.Index>?]

        var range: Range<String.Index> { ranges[0]! }
        func group(_ index: Int) -> String? {
            guard index < ranges.count, let range = ranges[index] else { return nil }
            return String(source[range])
        }
        func int(_ index: Int) -> Int? { group(index).flatMap { Int($0) } }
    }

    private let regex: NSRegularExpression

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        // Patterns are compile-time constants; a bad one is a programming error.
        regex = try! NSRegularExpression(pattern: pattern, options: options)
    }

    func matches(in source: String) -> [Match] {
        let whole = NSRange(source.startIndex..., in: source)
        return regex.matches(in: source, range: whole).map { result in
            Match(
                source: source,
                ranges: (0..<result.numberOfRanges).map { Range(result.range(at: $0), in: source) }
            )
        }
    }

    func first(in source: String) -> Match? {
        let whole = NSRange(source.startIndex..., in: source)
        guard let result = regex.firstMatch(in: source, range: whole) else { return nil }
        return Match(
            source: source,
            ranges: (0..<result.numberOfRanges).map { Range(result.range(at: $0), in: source) }
        )
    }

    func isMatch(_ source: String) -> Bool { first(in: source) != nil }

    func replacing(in source: String, with template: String) -> String {
        let whole = NSRange(source.startIndex..., in: source)
        return regex.stringByReplacingMatches(in: source, range: whole, withTemplate: template)
    }
}

/// Paths are plain absolute strings joined with "/": the same shape on every platform
/// the kit runs on, and cheap to store in the undo journal.
public enum PathUtil {
    public static func join(_ base: String, _ name: String) -> String {
        base.hasSuffix("/") ? base + name : base + "/" + name
    }

    public static func parent(_ path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    public static func name(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    /// `"a.b.mkv"` → `("a.b", "mkv")`; no extension → `(name, "")`.
    public static func splitExtension(_ name: String) -> (stem: String, ext: String) {
        let ext = (name as NSString).pathExtension
        if ext.isEmpty { return (name, "") }
        return ((name as NSString).deletingPathExtension, ext)
    }

    /// Name equality that ignores NFC/NFD differences (APFS and SMB disagree on them).
    public static func same(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping == b.precomposedStringWithCanonicalMapping
    }

    public static func sameIgnoringCase(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping.lowercased()
            == b.precomposedStringWithCanonicalMapping.lowercased()
    }
}

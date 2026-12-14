import Foundation

/// What the user said about files the built-in rules got wrong: "this is not a film" and
/// "keep this". Words are remembered between runs; single files last until the app quits.
public struct Rules: Sendable, Equatable {
    /// A file whose name contains one of these is a leftover.
    public var junkWords: [String]
    /// A file whose name contains one of these is never a leftover.
    public var keepWords: [String]
    /// Single files, by path.
    public var junkPaths: Set<String>
    public var keepPaths: Set<String>
    /// Folders the user said are one show, or films each, by path. Until the app quits.
    public var kinds: [String: MediaKind]

    public init(
        junkWords: [String] = [], keepWords: [String] = [], junkPaths: Set<String> = [], keepPaths: Set<String> = [],
        kinds: [String: MediaKind] = [:]
    ) {
        self.kinds = kinds
        self.junkWords = junkWords
        self.keepWords = keepWords
        self.junkPaths = junkPaths
        self.keepPaths = keepPaths
    }

    public var isEmpty: Bool { junkWords.isEmpty && keepWords.isEmpty && junkPaths.isEmpty && keepPaths.isEmpty }

    /// The things to organize in a tree, read the way the user said.
    public func units(in root: DirNode, rootIsContainer: Bool = false) -> [MediaUnit] {
        Classifier.units(in: pruned(root), rootIsContainer: rootIsContainer, forced: kinds)
    }

    /// The user's "keep this" wins over everything, their own "not a film" included.
    public func keeps(_ path: String) -> Bool {
        keepPaths.contains(path) || Self.matches(PathUtil.name(path), keepWords)
    }

    public func isJunk(_ path: String) -> Bool {
        if keeps(path) { return false }
        return junkPaths.contains(path) || Self.matches(PathUtil.name(path), junkWords)
    }

    /// The tree without the files the user called leftovers, so they are not read as
    /// films, episodes or anything belonging to one.
    public func pruned(_ node: DirNode) -> DirNode {
        if junkWords.isEmpty, junkPaths.isEmpty { return node }
        var out = node
        out.files = node.files.filter { !isJunk(PathUtil.join(node.path, $0.name)) }
        out.dirs = node.dirs.map(pruned)
        return out
    }

    private static func matches(_ name: String, _ words: [String]) -> Bool {
        let name = fold(name)
        return words.contains { !$0.isEmpty && name.contains(fold($0)) }
    }

    private static func fold(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// The word worth remembering from a file's name: the release site in it. A web
    /// address (`HDBTHD.com`), else the site's name from a leading `【…】` or `[…]`.
    /// Nil when the name has neither, so nothing broad is remembered by guesswork.
    public static func suggestion(for fileName: String) -> String? {
        let stem = PathUtil.splitExtension(fileName).stem
        if let m = rxSite.first(in: stem), let host = m.group(1) { return host }
        if let m = rxLeadBracket.first(in: stem), let inner = m.group(1)?.trimmingCharacters(in: .whitespaces),
            (2...20).contains(inner.count), !inner.allSatisfy({ $0.isNumber })
        {
            return inner
        }
        return nil
    }

    private static let rxSite = Rx(
        #"(?:www\.)?((?:[A-Za-z0-9\-]{2,}\.)+(?:com|net|org|cc|tv|me|io|co|cn|top|vip|xyz|info|club|site|la|in|to))(?![A-Za-z0-9])"#,
        .caseInsensitive)
    private static let rxLeadBracket = Rx(#"^[\[【]([^\]】]+)[\]】]"#)
}

import Foundation

/// A file left behind by a download that has no use in a media library.
public struct Leftover: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable, CaseIterable {
        case torrent
        case link
        case advert
        case sample
        /// A file the user called a leftover themselves.
        case marked
    }

    public var path: String
    public var size: Int64
    public var kind: Kind

    public var id: String { path }
}

/// Finds leftovers inside movie and show folders. It only points them out: nothing is
/// selected for the user, and removing them is a separate, confirmed step.
public enum Cleanup {
    public static func leftovers(in root: DirNode, rootIsContainer: Bool = false, rules: Rules = Rules()) -> [Leftover] {
        var seen = Set<String>()
        var found: [Leftover] = []
        var nodes: [String: DirNode] = [:]
        func index(_ node: DirNode) {
            nodes[node.path] = node
            node.dirs.forEach(index)
        }
        index(root)
        // A loose movie shares its folder with other things, so only real unit folders are looked at.
        for unit in rules.units(in: root, rootIsContainer: rootIsContainer) where unit.looseFile == nil {
            guard seen.insert(unit.node.path).inserted else { continue }
            collect(nodes[unit.node.path] ?? unit.node, inSampleFolder: false, rules: rules, into: &found)
        }
        // Folders with no video left in them and nothing but leftovers, such as a season
        // folder a merge moved the episodes out of: cleaning them up empties them.
        func spare(_ node: DirNode, isRoot: Bool) {
            if seen.contains(node.path) { return }
            if !(isRoot && rootIsContainer), let junk = onlyLeftovers(node, rules: rules) {
                found += junk
                return
            }
            node.dirs.forEach { spare($0, isRoot: false) }
        }
        spare(root, isRoot: true)
        // What the user called a leftover is one wherever it sits, a shared folder included.
        if !rules.isEmpty {
            var listed = Set(found.map(\.path))
            func named(_ node: DirNode) {
                for file in node.files {
                    let path = PathUtil.join(node.path, file.name)
                    if rules.isJunk(path), listed.insert(path).inserted {
                        found.append(Leftover(path: path, size: file.size, kind: .marked))
                    }
                }
                node.dirs.forEach(named)
            }
            named(root)
        }
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Every file under the folder when all of them are leftovers, else nil.
    private static func onlyLeftovers(_ node: DirNode, rules: Rules) -> [Leftover]? {
        var found: [Leftover] = []
        func walk(_ node: DirNode) -> Bool {
            for file in node.files {
                let path = PathUtil.join(node.path, file.name)
                guard let kind = rules.isJunk(path) ? .marked : rules.keeps(path) ? nil : kind(of: file) else { return false }
                found.append(Leftover(path: path, size: file.size, kind: kind))
            }
            return node.dirs.allSatisfy(walk)
        }
        return walk(node) && !found.isEmpty ? found : nil
    }

    /// The folders that hold nothing once the `removed` files are gone, deepest first.
    /// Folders that were empty to begin with are the user's and are not listed.
    public static func emptiedFolders(removing removed: Set<String>, in root: DirNode, includeRoot: Bool) -> [String] {
        var out: [String] = []
        func walk(_ node: DirNode) -> (empty: Bool, touched: Bool) {
            var empty = true
            var touched = false
            for file in node.files {
                if removed.contains(PathUtil.join(node.path, file.name)) { touched = true } else { empty = false }
            }
            for dir in node.dirs {
                let inner = walk(dir)
                empty = empty && inner.empty
                touched = touched || inner.touched
            }
            if empty, touched, includeRoot || node.path != root.path { out.append(node.path) }
            return (empty, touched)
        }
        _ = walk(root)
        return out
    }

    private static func collect(_ node: DirNode, inSampleFolder: Bool, rules: Rules, into found: inout [Leftover]) {
        let mains = Classifier.mainVideos(in: node.files.filter { !rules.isJunk(PathUtil.join(node.path, $0.name)) })
        let videoStems = mains.map { PathUtil.splitExtension($0.name).stem }
        let largest = mains.map(\.size).max() ?? 0
        for file in node.files {
            let path = PathUtil.join(node.path, file.name)
            if rules.keeps(path) { continue }
            let kind = rules.isJunk(path)
                ? .marked : kind(of: file, videoStems: videoStems, inSampleFolder: inSampleFolder, largestVideo: largest)
            if let kind { found.append(Leftover(path: path, size: file.size, kind: kind)) }
        }
        for dir in node.dirs {
            let isSample = sampleFolders.contains(dir.name.lowercased())
            // Extras, featurettes and the like are the user's; only sample folders are looked into.
            if Classifier.isExtrasFolder(dir.name), !isSample { continue }
            collect(dir, inSampleFolder: inSampleFolder || isSample, rules: rules, into: &found)
        }
    }

    static func kind(
        of file: FileEntry, videoStems: [String] = [], inSampleFolder: Bool = false, largestVideo: Int64 = 0
    ) -> Leftover.Kind? {
        let (stem, rawExt) = PathUtil.splitExtension(file.name)
        let ext = rawExt.lowercased()
        if ext == "torrent" { return .torrent }
        if linkExtensions.contains(ext) { return .link }
        if Classifier.isVideo(file.name) {
            // A clip hundreds of times smaller than the film beside it is the release site's advert.
            if Classifier.isDwarfed(file, largest: largestVideo) { return saysAdvert(file.name) ? .advert : .sample }
            return inSampleFolder || !Classifier.isMainVideo(file) ? .sample : nil
        }
        guard advertExtensions.contains(ext) else { return nil }
        // Artwork and anything named after a video belongs to the library, whatever it is called.
        let name = stem.precomposedStringWithCompatibilityMapping.lowercased()
        if artworkNames.contains(name) || name.hasSuffix("-poster") || name.hasSuffix("-fanart") || name.hasSuffix("-thumb") {
            return nil
        }
        if videoStems.contains(where: { stem.hasPrefix($0) }) { return nil }
        return advertWords.contains(where: name.contains) ? .advert : nil
    }

    static func saysAdvert(_ fileName: String) -> Bool {
        let name = fileName.precomposedStringWithCompatibilityMapping.lowercased()
        return advertWords.contains(where: name.contains)
    }

    private static let sampleFolders: Set<String> = ["sample", "samples"]
    private static let linkExtensions: Set<String> = ["url", "website", "webloc", "lnk"]
    private static let advertExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "bmp", "webp", "txt", "html", "htm", "mht", "doc", "docx"]
    private static let artworkNames: Set<String> = [
        "poster", "folder", "cover", "fanart", "backdrop", "banner", "thumb", "logo", "clearart", "clearlogo",
        "landscape", "disc",
    ]
    private static let advertWords = [
        "www.", "请访问", "最新地址", "最新网址", "发布页", "发布站", "更多资源", "更多电影", "更多精彩", "更多高清", "扫码", "二维码",
        "公众号", "关注微信", "微信号", "广告", "下载必看", "防失联", "免费电影", "高清电影", "电影天堂",
        "rarbg", "yts.", "yify", "torrentgalaxy", "downloaded from", "visit us",
    ]
}

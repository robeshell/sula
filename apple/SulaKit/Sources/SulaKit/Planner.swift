import Foundation

public struct PlanResult: Sendable {
    public var operations: [Operation] = []
    public var notes: [String] = []
    public var conflict: String?
    public var targetPath: String
}

/// Turns a unit and its matched title into the list of disk changes. Pure: it reads the
/// scan snapshot and asks `exists` only about the one path outside it (the new folder).
public enum Planner {
    /// True when names, NFO and poster are all in place, judged from names alone.
    public static func isOrganized(_ unit: MediaUnit) -> Bool {
        let files = unit.node.files
        switch unit.kind {
        case .movie:
            guard unit.looseFile == nil, let video = unit.videos.first else { return false }
            let stem = PathUtil.splitExtension(video.name).stem
            return Naming.rxOrganizedFolder.isMatch(unit.node.name) && PathUtil.same(stem, unit.node.name)
                && hasNFO(files, names: ["movie", stem]) && hasImage(files, bases: posterNames, stem: stem)
        case .show:
            guard hasNFO(files, names: ["tvshow"]), hasImage(files, bases: posterNames, stem: nil) else { return false }
            if unit.keepLayout { return true }
            guard Naming.rxOrganizedFolder.isMatch(unit.node.name) else { return false }
            return unit.videos.allSatisfy { video in
                PathUtil.parent(video.dir) == unit.node.path
                    && Naming.rxOrganizedSeason.isMatch(PathUtil.name(video.dir))
                    && Naming.rxOrganizedEpisode.isMatch(PathUtil.splitExtension(video.name).stem)
            }
        }
    }

    public static func plan(
        _ unit: MediaUnit, details: TitleDetails, episodes: [EpisodeInfo] = [], exists: (String) -> Bool
    ) -> PlanResult {
        switch unit.kind {
        case .movie:
            unit.looseFile == nil
                ? planMovieFolder(unit, details, exists) : planLooseMovie(unit, details, exists)
        case .show:
            planShow(unit, details, episodes, exists)
        }
    }

    // MARK: - Movies

    private static func planMovieFolder(_ unit: MediaUnit, _ details: TitleDetails, _ exists: (String) -> Bool) -> PlanResult {
        let dir = unit.node.path
        let name = Naming.folderName(title: details.title, year: details.year)
        let newDir = PathUtil.join(PathUtil.parent(dir), name)
        let video = unit.videos[0]
        let (stem, ext) = PathUtil.splitExtension(video.name)
        var result = PlanResult(targetPath: PathUtil.join(newDir, "\(name).\(ext)"))

        let renameDir = !PathUtil.same(unit.node.name, name)
        if renameDir, !PathUtil.sameIgnoringCase(unit.node.name, name), exists(newDir) {
            result.conflict = "已存在同名文件夹「\(name)」"
            return result
        }

        for file in unit.node.files {
            guard let newName = renamed(file.name, video: video.name, stem: stem, to: name, dashSuffix: true),
                !PathUtil.same(newName, file.name)
            else { continue }
            if unit.node.files.contains(where: { $0.name != file.name && PathUtil.sameIgnoringCase($0.name, newName) }) {
                result.notes.append("「\(newName)」已存在，「\(file.name)」保持原名")
                continue
            }
            result.operations.append(.move(from: PathUtil.join(dir, file.name), to: PathUtil.join(dir, newName)))
        }
        if renameDir {
            result.operations.append(.move(from: dir, to: newDir))
            if unit.isScanRoot { result.notes.append("会重命名你选择的文件夹本身") }
        }

        if !hasNFO(unit.node.files, names: ["movie", stem]) {
            result.operations.append(.writeText(path: PathUtil.join(newDir, "\(name).nfo"), content: NFO.render(details)))
        }
        addArtwork(&result, details: details, files: unit.node.files, stem: stem, into: newDir)
        return result
    }

    private static func planLooseMovie(_ unit: MediaUnit, _ details: TitleDetails, _ exists: (String) -> Bool) -> PlanResult {
        let container = unit.node.path
        let name = Naming.folderName(title: details.title, year: details.year)
        let newDir = PathUtil.join(container, name)
        let video = unit.videos[0]
        let (stem, ext) = PathUtil.splitExtension(video.name)
        var result = PlanResult(targetPath: PathUtil.join(newDir, "\(name).\(ext)"))

        if exists(newDir) {
            result.conflict = "已存在同名文件夹「\(name)」"
            return result
        }
        result.operations.append(.createDirectory(newDir))
        // Only files named after this video move with it; the folder is shared with other titles.
        let companions = unit.node.files.filter { $0.name == video.name || $0.name.hasPrefix(stem + ".") }
        for file in companions {
            guard let newName = renamed(file.name, video: video.name, stem: stem, to: name, dashSuffix: false) else { continue }
            result.operations.append(.move(from: PathUtil.join(container, file.name), to: PathUtil.join(newDir, newName)))
        }
        if !hasNFO(companions, names: [stem]) {
            result.operations.append(.writeText(path: PathUtil.join(newDir, "\(name).nfo"), content: NFO.render(details)))
        }
        addArtwork(&result, details: details, files: [], stem: nil, into: newDir)
        return result
    }

    /// The new name of a file that belongs to the video (`stem.zh.srt`, `stem.nfo`,
    /// `stem-poster.jpg`), or nil when the file is unrelated.
    private static func renamed(_ file: String, video: String, stem: String, to name: String, dashSuffix: Bool) -> String? {
        if file == video { return "\(name).\(PathUtil.splitExtension(video).ext)" }
        if Classifier.isVideo(file) { return nil }
        if file.hasPrefix(stem + ".") || (dashSuffix && file.hasPrefix(stem + "-")) {
            return name + file.dropFirst(stem.count)
        }
        return nil
    }

    // MARK: - Shows

    private static func planShow(
        _ unit: MediaUnit, _ details: TitleDetails, _ episodes: [EpisodeInfo], _ exists: (String) -> Bool
    ) -> PlanResult {
        let dir = unit.node.path
        let name = unit.keepLayout ? unit.node.name : Naming.folderName(title: details.title, year: details.year)
        let newDir = PathUtil.join(PathUtil.parent(dir), name)
        var result = PlanResult(targetPath: newDir)

        let renameDir = !PathUtil.same(unit.node.name, name)
        if renameDir, !PathUtil.sameIgnoringCase(unit.node.name, name), exists(newDir) {
            result.conflict = "已存在同名文件夹「\(name)」"
            return result
        }

        if !unit.keepLayout {
            planEpisodes(unit, details, episodes, into: &result)
        }
        if renameDir {
            result.operations.append(.move(from: dir, to: newDir))
            if unit.isScanRoot { result.notes.append("会重命名你选择的文件夹本身") }
        }
        if !hasNFO(unit.node.files, names: ["tvshow"]) {
            result.operations.append(.writeText(path: PathUtil.join(newDir, "tvshow.nfo"), content: NFO.render(details)))
        }
        addArtwork(&result, details: details, files: unit.node.files, stem: nil, into: newDir)
        return result
    }

    private static func planEpisodes(
        _ unit: MediaUnit, _ details: TitleDetails, _ episodes: [EpisodeInfo], into result: inout PlanResult
    ) {
        let dir = unit.node.path
        let titles = Dictionary(episodes.map { (EpisodeKey(season: $0.season, episode: $0.episode), $0.title) }) { a, _ in a }

        var nodes: [String: DirNode] = [:]
        func index(_ node: DirNode) {
            nodes[node.path] = node
            node.dirs.forEach(index)
        }
        index(unit.node)

        // Folder renames planned so far: paths below a renamed folder are addressed by its new name.
        var renames: [(from: String, to: String)] = []
        func current(_ path: String) -> String {
            for rename in renames {
                if path == rename.from { return rename.to }
                if path.hasPrefix(rename.from + "/") { return rename.to + path.dropFirst(rename.from.count) }
            }
            return path
        }

        var occupied = Set<String>()
        func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
        func collect(_ node: DirNode) {
            for file in node.files { occupied.insert(key(PathUtil.join(node.path, file.name))) }
            node.dirs.forEach(collect)
        }
        collect(unit.node)
        func rekeyOccupied(from: String, to: String) {
            let prefix = key(from) + "/"
            occupied = Set(occupied.map { $0.hasPrefix(prefix) ? key(to) + "/" + $0.dropFirst(prefix.count) : $0 })
        }

        var seasonDirs: [Int: String] = [:]
        func seasonDir(_ season: Int) -> String {
            if let known = seasonDirs[season] { return known }
            let targetName = Naming.seasonFolder(season)
            let target = PathUtil.join(dir, targetName)
            let existing =
                unit.node.dirs.first { PathUtil.sameIgnoringCase($0.name, targetName) }
                ?? unit.node.dirs.first { node in
                    Classifier.seasonNumber(ofFolder: node.name) == season
                        && !renames.contains { $0.from == node.path }
                }
            if let existing {
                if !PathUtil.same(existing.name, targetName) {
                    result.operations.append(.move(from: existing.path, to: target))
                    renames.append((existing.path, target))
                    rekeyOccupied(from: existing.path, to: target)
                }
            } else {
                result.operations.append(.createDirectory(target))
            }
            seasonDirs[season] = target
            return target
        }

        var used = Set<EpisodeKey>()
        var emptied = Set<String>()
        var unnumbered = 0
        let ordered = unit.videos.sorted {
            ($0.season ?? .max, $0.episode ?? .max, $0.name) < ($1.season ?? .max, $1.episode ?? .max, $1.name)
        }

        for video in ordered {
            guard let season = video.season, let episode = video.episode else {
                unnumbered += 1
                continue
            }
            let episodeKey = EpisodeKey(season: season, episode: episode)
            guard used.insert(episodeKey).inserted else {
                result.notes.append("「\(video.name)」与另一个文件是同一集，保持原样")
                continue
            }
            let targetDir = seasonDir(season)
            let (stem, _) = PathUtil.splitExtension(video.name)
            let newStem = Naming.episodeStem(show: details.title, season: season, episode: episode, title: titles[episodeKey])

            let related = (nodes[video.dir]?.files ?? []).filter { file in
                file.name == video.name || (file.name.hasPrefix(stem + ".") && !Classifier.isVideo(file.name))
            }
            for file in related {
                let from = PathUtil.join(current(video.dir), file.name)
                let to = PathUtil.join(targetDir, newStem + file.name.dropFirst(stem.count))
                if PathUtil.same(from, to) { continue }
                if key(from) != key(to), occupied.contains(key(to)) {
                    result.notes.append("「\(PathUtil.name(to))」已存在，「\(file.name)」保持原样")
                    continue
                }
                result.operations.append(.move(from: from, to: to))
                occupied.remove(key(from))
                occupied.insert(key(to))
                if current(video.dir) != targetDir, video.dir != dir { emptied.insert(current(video.dir)) }
            }
        }

        for path in emptied.sorted(by: { $0.count > $1.count }) where !seasonDirs.values.contains(path) {
            result.operations.append(.removeEmptyDirectory(path))
        }
        if unnumbered > 0 {
            result.notes.append("\(unnumbered) 个视频没有识别出集数，保持原样")
        }
    }

    private struct EpisodeKey: Hashable {
        var season: Int
        var episode: Int
    }

    // MARK: - Existing metadata

    private static let posterNames = ["poster", "folder", "cover"]
    private static let fanartNames = ["fanart", "backdrop"]
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp"]

    static func hasNFO(_ files: [FileEntry], names: [String]) -> Bool {
        files.contains { file in
            file.size > 0 && names.contains { PathUtil.sameIgnoringCase(file.name, "\($0).nfo") }
        }
    }

    static func hasImage(_ files: [FileEntry], bases: [String], stem: String?) -> Bool {
        files.contains { file in
            let (name, ext) = PathUtil.splitExtension(file.name)
            guard file.size > 0, imageExtensions.contains(ext.lowercased()) else { return false }
            if bases.contains(name.lowercased()) { return true }
            guard let stem else { return false }
            return bases.contains { PathUtil.sameIgnoringCase(name, "\(stem)-\($0)") }
        }
    }

    /// Adds poster and backdrop downloads only where the folder has none.
    private static func addArtwork(_ result: inout PlanResult, details: TitleDetails, files: [FileEntry], stem: String?, into dir: String) {
        if let url = details.posterURL, !hasImage(files, bases: posterNames, stem: stem) {
            result.operations.append(.download(url: url, path: PathUtil.join(dir, "poster.\(imageExtension(url))")))
        }
        if let url = details.backdropURL, !hasImage(files, bases: fanartNames, stem: stem) {
            result.operations.append(.download(url: url, path: PathUtil.join(dir, "fanart.\(imageExtension(url))")))
        }
    }

    private static func imageExtension(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        return imageExtensions.contains(ext) ? ext : "jpg"
    }
}

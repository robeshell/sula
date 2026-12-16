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
    /// True when names, NFO and artwork are all in place, judged from names alone.
    public static func isOrganized(_ unit: MediaUnit) -> Bool {
        isSettled(unit) && missingEpisodeArt(unit).isEmpty
    }

    /// The NFO and artwork an organized folder holds, as paths: what organizing it again
    /// sets aside so they can be written anew. Only names Sula itself writes or reads as
    /// "already there"; a loose film has none of its own.
    public static func metadata(in unit: MediaUnit) -> [String] {
        guard unit.looseFile == nil else { return [] }
        let art = Set(posterNames + fanartNames)
        var found: [String] = []
        func walk(_ node: DirNode) {
            for file in node.files {
                let (name, ext) = PathUtil.splitExtension(file.name)
                let lower = name.lowercased()
                let isNFO = ext.lowercased() == "nfo"
                let isArt = imageExtensions.contains(ext.lowercased())
                    && (art.contains(lower) || lower.hasSuffix("-poster") || lower.hasSuffix("-fanart") || lower.hasSuffix("-thumb"))
                if isNFO || isArt { found.append(PathUtil.join(node.path, file.name)) }
            }
            node.dirs.forEach(walk)
        }
        walk(unit.node)
        return found
    }

    /// True when names, NFO and the main poster are in place. A settled show is never
    /// renamed; at most it gets the season posters and episode stills it lacks.
    public static func isSettled(_ unit: MediaUnit) -> Bool {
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
        let keep = unit.keepLayout || isSettled(unit)
        let name = keep ? unit.node.name : Naming.folderName(title: details.title, year: details.year)
        let newDir = PathUtil.join(PathUtil.parent(dir), name)
        var result = PlanResult(targetPath: newDir)

        let renameDir = !PathUtil.same(unit.node.name, name)
        if renameDir, !PathUtil.sameIgnoringCase(unit.node.name, name), exists(newDir) {
            result.conflict = "已存在同名文件夹「\(name)」"
            return result
        }

        // Loose episodes with no folder of their show yet: it is made first.
        if unit.isNew { result.operations.append(.createDirectory(dir)) }
        var artwork: [Operation] = []
        if keep {
            for gap in missingEpisodeArt(unit) {
                let found = episodes.first { $0.season == gap.season && (gap.episode == nil || $0.episode == gap.episode) }
                guard let url = gap.episode == nil ? found?.seasonPosterURL : found?.stillURL else { continue }
                artwork.append(.download(url: url, path: "\(gap.path).\(imageExtension(url))"))
            }
        } else {
            artwork = planEpisodes(unit, details, episodes, into: &result).map { operation in
                // Downloads run after the show folder has its new name.
                guard case .download(let url, let path) = operation else { return operation }
                return .download(url: url, path: newDir + path.dropFirst(dir.count))
            }
        }
        if renameDir {
            result.operations.append(.move(from: dir, to: newDir))
            if unit.isScanRoot { result.notes.append("会重命名你选择的文件夹本身") }
        }
        if !hasNFO(unit.node.files, names: ["tvshow"]) {
            result.operations.append(.writeText(path: PathUtil.join(newDir, "tvshow.nfo"), content: NFO.render(details)))
        }
        addArtwork(&result, details: details, files: unit.node.files, stem: nil, into: newDir)
        result.operations += artwork
        return result
    }

    /// Plans the episode moves and returns the season poster and episode still downloads
    /// that are missing, addressed below the show folder's current path.
    private static func planEpisodes(
        _ unit: MediaUnit, _ details: TitleDetails, _ episodes: [EpisodeInfo], into result: inout PlanResult
    ) -> [Operation] {
        let dir = unit.node.path
        let known = Dictionary(episodes.map { (EpisodeKey(season: $0.season, episode: $0.episode), $0) }) { a, _ in a }
        let titles = known.mapValues(\.title)
        var placed: [(episode: EpisodeKey, dir: String, stem: String)] = []
        /// Each episode's video where it ends up, for the subtitles that are kept apart from it.
        var landed: [(video: VideoFile, dir: String, stem: String)] = []
        var companions = Set<String>()
        if let note = AbsoluteNumbering.note(unit.videos) { result.notes.append(note) }

        var nodes: [String: DirNode] = [:]
        func index(_ node: DirNode) {
            nodes[node.path] = node
            node.dirs.forEach(index)
        }
        index(unit.node)
        unit.parts.forEach(index)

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
        unit.parts.forEach(collect)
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
        // In listing order within an episode, so a merged show keeps the copy its own folder has.
        let ordered = unit.videos.enumerated().sorted {
            ($0.element.season ?? .max, $0.element.episode ?? .max, $0.offset)
                < ($1.element.season ?? .max, $1.element.episode ?? .max, $1.offset)
        }.map(\.element)

        for video in ordered {
            guard let season = video.season, let episode = video.episode else {
                unnumbered += 1
                continue
            }
            let episodeKey = EpisodeKey(season: season, episode: episode)
            if unit.keptVideos.contains(video.path) {
                used.insert(episodeKey)
                continue
            }
            guard used.insert(episodeKey).inserted else {
                result.notes.append("「\(video.name)」与另一个文件是同一集，保持原样")
                continue
            }
            let targetDir = seasonDir(season)
            let (stem, _) = PathUtil.splitExtension(video.name)
            let newStem = Naming.episodeStem(show: details.title, season: season, episode: episode, title: titles[episodeKey])

            let related = (nodes[video.dir]?.files ?? []).filter { file in
                file.name == video.name
                    || ((file.name.hasPrefix(stem + ".") || file.name.hasPrefix(stem + "-thumb."))
                        && !Classifier.isVideo(file.name))
            }
            for file in related {
                companions.insert(key(PathUtil.join(video.dir, file.name)))
                let from = PathUtil.join(current(video.dir), file.name)
                let to = PathUtil.join(targetDir, newStem + file.name.dropFirst(stem.count))
                if PathUtil.same(from, to) {
                    if file.name == video.name {
                        placed.append((episodeKey, targetDir, newStem))
                        landed.append((video, targetDir, newStem))
                    }
                    continue
                }
                if key(from) != key(to), occupied.contains(key(to)) {
                    result.notes.append("「\(PathUtil.name(to))」已存在，「\(file.name)」保持原样")
                    continue
                }
                result.operations.append(.move(from: from, to: to))
                if file.name == video.name {
                    placed.append((episodeKey, targetDir, newStem))
                    landed.append((video, targetDir, newStem))
                }
                occupied.remove(key(from))
                occupied.insert(key(to))
                if current(video.dir) != targetDir, video.dir != dir { emptied.insert(current(video.dir)) }
            }
        }

        // Subtitles in their own folder, or named by the episode only, go beside their video.
        var subtitles: [(dir: String, file: FileEntry)] = []
        func gather(_ node: DirNode) {
            for file in node.files where Subtitles.isSubtitle(file.name) {
                if !companions.contains(key(PathUtil.join(node.path, file.name))) { subtitles.append((node.path, file)) }
            }
            for sub in node.dirs where !Classifier.isExtrasFolder(sub.name) || Classifier.isSpecialsFolder(sub.name) {
                gather(sub)
            }
        }
        gather(unit.node)
        unit.parts.forEach(gather)
        func namedAfter(_ stem: String, _ video: VideoFile) -> Bool {
            let videoStem = PathUtil.splitExtension(video.name).stem
            return stem == videoStem || stem.hasPrefix(videoStem + ".")
        }
        func onlySeason(_ items: [(video: VideoFile, dir: String, stem: String)]) -> Int? {
            let seasons = Set(items.compactMap(\.video.season))
            return seasons.count == 1 ? seasons.first : nil
        }
        var subtitled = 0
        for (subDir, file) in subtitles {
            let (stem, ext) = PathUtil.splitExtension(file.name)
            let parsed = FileNameParser.parseEpisode(Subtitles.base(file.name))
            // Its season: from its name, the videos beside it or around its `Subs` folder,
            // the folder names, or the only season there is.
            let around = subDir == dir ? subDir : PathUtil.parent(subDir)
            let season =
                parsed.season ?? onlySeason(landed.filter { $0.video.dir == subDir })
                ?? onlySeason(landed.filter { $0.video.dir == around })
                ?? Classifier.seasonNumber(ofFolder: PathUtil.name(subDir))
                ?? (subDir == dir ? nil : Classifier.seasonNumber(ofFolder: PathUtil.name(around)))
                ?? onlySeason(landed)
            var matches = landed.filter { namedAfter(stem, $0.video) }
            if matches.isEmpty, let number = parsed.episode {
                // Numbered across the run, like the videos it belongs with.
                if parsed.season == nil { matches = landed.filter { $0.video.absoluteEpisode == number } }
                if matches.count != 1 {
                    matches = landed.filter { $0.video.episode == number && (season == nil || $0.video.season == season) }
                }
            }
            guard matches.count == 1, let target = matches.first else { continue }
            let videoStem = PathUtil.splitExtension(target.video.name).stem
            let name =
                namedAfter(stem, target.video)
                ? target.stem + file.name.dropFirst(videoStem.count)
                : target.stem + (Subtitles.language(file.name).map { ".\($0)" } ?? "") + ".\(ext)"
            let from = PathUtil.join(current(subDir), file.name)
            let to = PathUtil.join(target.dir, name)
            if PathUtil.same(from, to) { continue }
            if key(from) != key(to), occupied.contains(key(to)) {
                result.notes.append("「\(name)」已存在，字幕「\(file.name)」保持原样")
                continue
            }
            result.operations.append(.move(from: from, to: to))
            occupied.remove(key(from))
            occupied.insert(key(to))
            subtitled += 1
            if subDir != dir, current(subDir) != target.dir { emptied.insert(current(subDir)) }
        }
        if subtitled > 0 { result.notes.append("把 \(subtitled) 个单独放的字幕配到了对应的集") }

        // Merged folders: their episodes moved out, so each goes once nothing is left in it.
        let movedFrom = Set(result.operations.compactMap { operation -> String? in
            if case .move(let from, _) = operation { return key(from) }
            return nil
        })
        for part in unit.parts where !unit.sharedDirs.contains(part.path) {
            var left: [FileEntry] = []
            func walk(_ node: DirNode) {
                emptied.insert(node.path)
                left += node.files.filter { !movedFrom.contains(key(PathUtil.join(node.path, $0.name))) }
                node.dirs.forEach(walk)
            }
            walk(part)
            if left.isEmpty { continue }
            if left.allSatisfy({ Cleanup.kind(of: $0) != nil }) {
                result.notes.append("「\(part.name)」里只剩 \(left.count) 个下载残留，在「残留」里清掉后这个文件夹会一起删掉")
            } else {
                result.notes.append("「\(part.name)」里还有 \(left.count) 个别的文件，这个文件夹会留着")
            }
        }

        // A shared folder the loose files came from is the user's, empty or not.
        emptied.subtract(unit.sharedDirs)
        for path in emptied.sorted(by: { $0.count > $1.count }) where !seasonDirs.values.contains(path) {
            result.operations.append(.removeEmptyDirectory(path))
        }
        if unnumbered > 0 {
            result.notes.append("\(unnumbered) 个视频没有识别出集数，保持原样")
        }

        func hasImage(_ dir: String, _ names: [String]) -> Bool {
            names.contains { name in imageExtensions.contains { occupied.contains(key(PathUtil.join(dir, "\(name).\($0)"))) } }
        }
        var artwork: [Operation] = []
        for (season, seasonDir) in seasonDirs.sorted(by: { $0.key < $1.key }) {
            guard let url = episodes.first(where: { $0.season == season && $0.seasonPosterURL != nil })?.seasonPosterURL
            else { continue }
            let names = seasonPosterNames(season)
            if hasImage(dir, names) || hasImage(seasonDir, posterNames) { continue }
            artwork.append(.download(url: url, path: PathUtil.join(dir, "\(names[0]).\(imageExtension(url))")))
        }
        for item in placed {
            guard let url = known[item.episode]?.stillURL, !hasImage(item.dir, ["\(item.stem)-thumb"]) else { continue }
            artwork.append(.download(url: url, path: PathUtil.join(item.dir, "\(item.stem)-thumb.\(imageExtension(url))")))
        }
        return artwork
    }

    /// A season poster (`episode` nil) or episode still that is not on disk; `path` has no extension.
    struct ArtGap: Hashable {
        var season: Int
        var episode: Int?
        var path: String
    }

    /// What a show lacks with its files where they are now. Season posters are only
    /// expected for seasons in their own folder: a show folder's poster covers the rest.
    static func missingEpisodeArt(_ unit: MediaUnit) -> [ArtGap] {
        guard unit.kind == .show else { return [] }
        let root = unit.node
        var nodes: [String: DirNode] = [:]
        func index(_ node: DirNode) {
            nodes[node.path] = node
            node.dirs.forEach(index)
        }
        index(root)

        var posters: [ArtGap] = []
        var stills: [ArtGap] = []
        var seasons = Set<Int>()
        var seen = Set<EpisodeKey>()
        let ordered = unit.videos.sorted { ($0.season ?? 0, $0.episode ?? 0, $0.name) < ($1.season ?? 0, $1.episode ?? 0, $1.name) }
        for video in ordered {
            guard let season = video.season, let episode = video.episode,
                seen.insert(EpisodeKey(season: season, episode: episode)).inserted
            else { continue }
            let files = nodes[video.dir]?.files ?? []
            if video.dir != root.path, seasons.insert(season).inserted {
                let names = seasonPosterNames(season)
                if !hasImage(root.files, bases: names, stem: nil), !hasImage(files, bases: posterNames, stem: nil) {
                    posters.append(ArtGap(season: season, episode: nil, path: PathUtil.join(root.path, names[0])))
                }
            }
            let stem = PathUtil.splitExtension(video.name).stem
            let hasStill = files.contains { file in
                let (name, ext) = PathUtil.splitExtension(file.name)
                return file.size > 0 && imageExtensions.contains(ext.lowercased()) && PathUtil.sameIgnoringCase(name, "\(stem)-thumb")
            }
            if !hasStill {
                stills.append(ArtGap(season: season, episode: episode, path: PathUtil.join(video.dir, "\(stem)-thumb")))
            }
        }
        return posters + stills
    }

    private static func seasonPosterNames(_ season: Int) -> [String] {
        season == 0 ? ["season-specials-poster"] : [String(format: "season%02d-poster", season), "season\(season)-poster"]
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

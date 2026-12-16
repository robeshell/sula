import Foundation

/// Splits a scanned tree into the things to organize: show folders, movie folders and
/// loose movie files. Pure: works on the snapshot only.
public enum Classifier {
    /// - Parameter rootIsContainer: the picked folder holds several things (Downloads, a
    ///   share root, the parent of a single dropped file), so it is never a unit itself.
    /// - Parameter forced: folders the user said what they are, by path: `.show` makes the
    ///   folder one show whatever its files are called, `.movie` makes each video in it a
    ///   film of its own. The user's word beats every rule here.
    public static func units(in root: DirNode, rootIsContainer: Bool = false, forced: [String: MediaKind] = [:]) -> [MediaUnit] {
        var out: [MediaUnit] = []
        visit(root, depth: 0, isRoot: true, rootIsContainer: rootIsContainer, forced: forced, into: &out)
        return out
    }

    private static func visit(
        _ node: DirNode, depth: Int, isRoot: Bool, rootIsContainer: Bool, forced: [String: MediaKind], into out: inout [MediaUnit]
    ) {
        let subdirs = node.dirs.filter { !isExtrasFolder($0.name) }
        let videos = mainVideos(in: node.files)
        let videoSubdirs = subdirs.filter(containsVideo)
        let mayBeUnit = !(isRoot && rootIsContainer)
        let said = forced[node.path]

        if said == .show, mayBeUnit, !videos.isEmpty || !videoSubdirs.isEmpty {
            out.append(showUnit(node, isRoot: isRoot))
            return
        }
        if mayBeUnit, said != .movie {
            if videoSubdirs.contains(where: isSeasonFolder) || looksLikeEpisodes(videos, folder: node.name) {
                out.append(showUnit(node, isRoot: isRoot))
                return
            }
            // A download that wraps one show's seasons, each in a folder of its own
            // (`Show.S01-S04/Show.S01`, `…/Show.S02`): the wrapper is the show.
            if videos.isEmpty, let title = seasonPackTitle(node, subdirs: videoSubdirs) {
                var unit = showUnit(node, isRoot: isRoot)
                unit.query = title
                out.append(unit)
                return
            }
        }
        if mayBeUnit, videos.count == 1, videoSubdirs.isEmpty {
            out.append(movieUnit(node, video: videos[0], loose: false, isRoot: isRoot))
            return
        }
        for video in videos {
            // A lone file that names its season and episode is an episode, wherever it sits.
            out.append((said == .movie ? nil : looseEpisodeUnit(node, video: video)) ?? movieUnit(node, video: video, loose: true, isRoot: false))
        }
        guard depth < 5 else { return }
        for dir in videoSubdirs {
            visit(dir, depth: depth + 1, isRoot: false, rootIsContainer: false, forced: forced, into: &out)
        }
    }

    /// The same unit read as the other kind, for when the names misled the rules: a show
    /// whose only file has no episode number looks like a movie, and the other way round.
    /// Nil when the files cannot be that kind.
    public static func reclassified(_ unit: MediaUnit, as kind: MediaKind) -> MediaUnit? {
        if unit.kind == kind { return unit }
        // A loose file stays loose: a film of its own, or an episode if its name has a number.
        if let file = unit.looseFile {
            let other = kind == .movie
                ? movieUnit(unit.node, video: file, loose: true, isRoot: false)
                : looseEpisodeUnit(unit.node, video: file, numbered: false)
            return other.map {
                MediaUnit(
                    id: unit.id, kind: $0.kind, node: $0.node, looseFile: file, videos: $0.videos, query: $0.query,
                    keepLayout: false, isScanRoot: false)
            }
        }
        let other: MediaUnit
        switch kind {
        case .show:
            other = showUnit(unit.node, isRoot: unit.isScanRoot)
        case .movie:
            let videos = mainVideos(in: unit.node.files)
            guard videos.count == 1, unit.videos.count == 1 else { return nil }
            other = movieUnit(unit.node, video: videos[0], loose: false, isRoot: unit.isScanRoot)
        }
        return MediaUnit(
            id: unit.id, kind: other.kind, node: other.node, looseFile: nil, videos: other.videos,
            query: other.query, keepLayout: other.keepLayout, isScanRoot: other.isScanRoot)
    }

    /// The title the folder's subfolders share, when each is a run of episodes of the same
    /// show and the folder itself is named for it. A folder named for something else
    /// (`TV`, `Downloads`) only holds them and is left alone.
    private static func seasonPackTitle(_ node: DirNode, subdirs: [DirNode]) -> ParsedName? {
        guard subdirs.count >= 2, subdirs.count == node.dirs.filter(containsVideo).count else { return nil }
        var title: ParsedName?
        for sub in subdirs {
            guard sub.dirs.allSatisfy({ !containsVideo($0) }), looksLikeEpisodes(mainVideos(in: sub.files), folder: sub.name) else { return nil }
            let query = showUnit(sub, isRoot: false).query
            guard !query.title.isEmpty else { return nil }
            if let known = title {
                guard fold(known.title) == fold(query.title) else { return nil }
                if known.year == nil { title?.year = query.year }
            } else {
                title = query
            }
        }
        guard let title, fold(node.name).contains(fold(title.title)) else { return nil }
        return title
    }

    private static func fold(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    // MARK: - Units

    private static func movieUnit(_ node: DirNode, video: FileEntry, loose: Bool, isRoot: Bool) -> MediaUnit {
        let fromFile = FileNameParser.parseTitle(video.name)
        var query = fromFile
        if !loose {
            let fromFolder = FileNameParser.parseTitle(node.name)
            if !fromFolder.title.isEmpty, fromFolder.year != nil || fromFile.year == nil {
                query = fromFolder
            }
        }
        query.season = nil
        query.episode = nil
        return MediaUnit(
            id: UUID(), kind: .movie, node: node, looseFile: loose ? video : nil,
            videos: [VideoFile(dir: node.path, name: video.name)], query: query,
            keepLayout: false, isScanRoot: isRoot)
    }

    /// One episode file in a shared folder, with the files named after it.
    /// - Parameter numbered: only when the name carries both season and episode (`S02E04`);
    ///   otherwise a bare episode number is enough, for when the user says it is a show.
    static func looseEpisodeUnit(_ node: DirNode, video: FileEntry, numbered: Bool = true) -> MediaUnit? {
        var parsed = FileNameParser.parseTitle(video.name)
        if parsed.episode == nil, !numbered { parsed = FileNameParser.parseEpisode(video.name) }
        guard let episode = parsed.episode, !numbered || parsed.season != nil, !parsed.title.isEmpty else { return nil }
        let stem = PathUtil.splitExtension(video.name).stem
        let own = DirNode(path: node.path, files: node.files.filter { $0.name == video.name || $0.name.hasPrefix(stem + ".") })
        return MediaUnit(
            id: UUID(), kind: .show, node: own, looseFile: video,
            videos: [
                VideoFile(
                    dir: node.path, name: video.name, season: parsed.season ?? 1, episode: episode,
                    seasonInName: parsed.season != nil)
            ],
            query: ParsedName(title: parsed.title, year: parsed.year), keepLayout: false, isScanRoot: false)
    }

    static func showUnit(_ node: DirNode, isRoot: Bool) -> MediaUnit {
        var folder = FileNameParser.parseTitle(node.name)
        if folder.season == nil, let suffix = FileNameParser.showSeasonSuffix(folder.title) {
            folder.title = suffix.base
            folder.season = suffix.season
        }
        var videos: [VideoFile] = []

        func collect(_ dir: DirNode, season dirSeason: Int?) {
            let mains = mainVideos(in: dir.files)
            // Names that only make sense together: `001.mp4`, `01 标题.mp4`.
            let run = NumberRun.episodes(in: mains.map(\.name), filmsToo: true) ?? [:]
            for file in mains {
                var parsed = FileNameParser.parseEpisode(file.name)
                if parsed.episode == nil { parsed.episode = run[file.name] }
                let season = parsed.season ?? dirSeason ?? folder.season ?? (parsed.episode != nil ? 1 : nil)
                videos.append(
                    VideoFile(
                        dir: dir.path, name: file.name, season: season, episode: parsed.episode,
                        seasonInName: parsed.season != nil))
            }
            // Inside a show, `SP` and `OVA` folders hold specials, not extras.
            for sub in dir.dirs where !isExtrasFolder(sub.name) || isSpecialsFolder(sub.name) {
                // `Show.S02.1080p` names its season too, though not as a plain `Season 2`.
                collect(sub, season: seasonNumber(ofFolder: sub.name) ?? FileNameParser.parseTitle(sub.name).season ?? dirSeason)
            }
        }
        collect(node, season: nil)

        var query = ParsedName(title: folder.title, year: folder.year)
        if query.title.isEmpty, let first = videos.first {
            let parsed = FileNameParser.parseEpisode(first.name)
            query = ParsedName(title: parsed.title, year: parsed.year)
        }
        let keepLayout = rxKeptSeasonFolder.isMatch(node.name) && !node.name.contains(".") && !node.name.contains("[")
        return MediaUnit(
            id: UUID(), kind: .show, node: node, looseFile: nil, videos: videos, query: query,
            keepLayout: keepLayout, isScanRoot: isRoot)
    }

    // MARK: - Rules

    static func isVideo(_ name: String) -> Bool {
        FileNameParser.videoExtensions.contains(PathUtil.splitExtension(name).ext.lowercased())
    }

    static func isMainVideo(_ file: FileEntry) -> Bool {
        guard isVideo(file.name) else { return false }
        let isSample = file.name.lowercased().contains("sample") && file.size < 300 * 1024 * 1024
        return !isSample
    }

    /// The folder's real videos: not samples, and not the tiny clips a release site drops
    /// beside the film (`【更多高清电影请访问 www…】.mp4`, a few hundred KB next to 9 GB).
    static func mainVideos(in files: [FileEntry]) -> [FileEntry] {
        let videos = files.filter(isMainVideo)
        let largest = videos.map(\.size).max() ?? 0
        return videos.filter { !isDwarfed($0, largest: largest) }
    }

    /// Too small to be a film or an episode next to the folder's largest video. Episodes
    /// of one show are close in size; an advert clip is hundreds of times smaller.
    static func isDwarfed(_ file: FileEntry, largest: Int64) -> Bool {
        guard file.size > 0, file.size < 100 * 1024 * 1024 else { return false }
        if file.size * 50 < largest { return true }
        return file.size * 10 < largest && Cleanup.saysAdvert(file.name)
    }

    static func isExtrasFolder(_ name: String) -> Bool {
        extrasFolders.contains(name.lowercased())
    }

    private static let extrasFolders: Set<String> = [
        "extras", "extra", "featurettes", "sample", "samples", "trailers", "bonus", "behind the scenes",
        "deleted scenes", "interviews", "scans", "cds", "sp", "sps", "bdmv", "certificate", "花絮", "特典",
        "映像特典",
    ]

    /// `Season 1`, `S01`, `第一季` → the season; `Specials`, `SP`, `OVA`, `特别篇` → 0.
    public static func seasonNumber(ofFolder name: String) -> Int? {
        if isSpecialsFolder(name) { return 0 }
        if let value = rxSeasonFolder.first(in: name)?.int(1) { return value }
        if let text = rxCnSeasonFolder.first(in: name)?.group(1) {
            return Int(text) ?? FileNameParser.chineseNumeral(text)
        }
        return nil
    }

    static func isSpecialsFolder(_ name: String) -> Bool {
        specialsFolders.contains(name.lowercased())
    }

    private static let specialsFolders: Set<String> = [
        "specials", "special", "sp", "sps", "ova", "ovas", "oad", "oads", "特别篇", "番外", "番外篇",
    ]

    /// A subfolder that makes its parent a show. Specials alone do not: a film's folder
    /// often has an `SP` or `OVA` folder beside it.
    private static func isSeasonFolder(_ node: DirNode) -> Bool {
        guard let season = seasonNumber(ofFolder: node.name) else { return false }
        return season > 0 || node.name.lowercased() == "specials"
    }

    private static func containsVideo(_ node: DirNode) -> Bool {
        !mainVideos(in: node.files).isEmpty
            || node.dirs.contains { !isExtrasFolder($0.name) && containsVideo($0) }
    }

    /// A single file counts only with an explicit `S01E02`. Several files count when at
    /// least half carry an episode number; bare trailing numbers (`Show 05`) are accepted
    /// only without a year, so `Toy Story 2 (1999)` stays a movie.
    ///
    /// Names that say nothing alone (`001.mp4`, `01 标题.mp4`) count when the folder's files
    /// form a numbered run; a title with a small plain number (`哈利波特2`) is a film series
    /// unless the folder itself says episodes (`全12集`).
    private static func looksLikeEpisodes(_ videos: [FileEntry], folder: String) -> Bool {
        if videos.isEmpty { return false }
        if videos.count == 1 {
            let parsed = FileNameParser.parseTitle(videos[0].name)
            return parsed.season != nil && parsed.episode != nil
        }
        let numbered = videos.filter { file in
            if FileNameParser.parseTitle(file.name).episode != nil { return true }
            let loose = FileNameParser.parseEpisode(file.name)
            return loose.episode != nil && loose.year == nil
        }
        if numbered.count >= 2, numbered.count * 2 >= videos.count { return true }
        let saysEpisodes = FileNameParser.episodeCount(in: folder) != nil
        return NumberRun.episodes(in: videos.map(\.name), filmsToo: saysEpisodes) != nil
    }

    private static let rxSeasonFolder = Rx(#"^(?:Season|S)\s*(\d{1,2})$"#, .caseInsensitive)
    private static let rxCnSeasonFolder = Rx(#"^第\s*(\d{1,2}|[一二三四五六七八九十]+)\s*季$"#)
    private static let rxKeptSeasonFolder = Rx(#"^.+?\s*第\s*(?:\d{1,2}|[一二三四五六七八九十]+)\s*季$"#)
}

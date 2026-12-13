import Foundation

/// What an organized folder already says about itself: the NFO and poster written when it
/// was organized (by Sula or a media server). Read when the unit is shown, never stored.
public struct LocalInfo: Sendable, Equatable {
    public var title = ""
    public var originalTitle = ""
    public var year: Int?
    public var premiered: String?
    public var plot = ""
    public var rating: Double?
    public var genres: [String] = []
    public var tmdbID: Int?
    /// The poster image beside the NFO, when there is one.
    public var poster: String?

    public init() {}

    public var isEmpty: Bool { title.isEmpty && plot.isEmpty && poster == nil }
}

public enum LocalInfoReader {
    /// Reads the unit's NFO and finds its poster. Nil when the folder has neither.
    public static func read(_ unit: MediaUnit) -> LocalInfo? {
        let dir = unit.node.path
        let stem = (unit.looseFile ?? unit.videos.first.map { FileEntry(name: $0.name, size: 0) })
            .map { PathUtil.splitExtension($0.name).stem }
        var info = nfo(for: unit, stem: stem).flatMap { name in
            (try? Data(contentsOf: URL(fileURLWithPath: PathUtil.join(dir, name)))).flatMap(parse)
        } ?? LocalInfo()
        info.poster = poster(in: unit.node.files, stem: stem, loose: unit.looseFile != nil).map { PathUtil.join(dir, $0) }
        return info.isEmpty ? nil : info
    }

    /// The NFO's file name: `tvshow.nfo` for a show; for a film the one named after its
    /// video, else `movie.nfo`, else the folder's only NFO.
    static func nfo(for unit: MediaUnit, stem: String?) -> String? {
        let nfos = unit.node.files.filter { $0.size > 0 && PathUtil.splitExtension($0.name).ext.lowercased() == "nfo" }
        func named(_ base: String) -> String? {
            nfos.first { PathUtil.sameIgnoringCase(PathUtil.splitExtension($0.name).stem, base) }?.name
        }
        switch unit.kind {
        case .show:
            return named("tvshow")
        case .movie:
            if let stem, let own = named(stem) { return own }
            if unit.looseFile != nil { return nil }
            return named("movie") ?? named(unit.node.name) ?? (nfos.count == 1 ? nfos[0].name : nil)
        }
    }

    static func poster(in files: [FileEntry], stem: String?, loose: Bool) -> String? {
        let images = files.filter { file in
            file.size > 0 && ["jpg", "jpeg", "png", "webp"].contains(PathUtil.splitExtension(file.name).ext.lowercased())
        }
        func named(_ base: String) -> String? {
            images.first { PathUtil.sameIgnoringCase(PathUtil.splitExtension($0.name).stem, base) }?.name
        }
        if let stem, let own = named("\(stem)-poster") { return own }
        // A loose film shares its folder: the folder's poster is not its own.
        if loose { return nil }
        return named("poster") ?? named("folder") ?? named("cover")
    }

    /// The fields of a Kodi/Jellyfin NFO that say what the title is.
    static func parse(_ data: Data) -> LocalInfo? {
        let reader = NFOParser()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() else { return nil }
        return reader.info.isEmpty ? nil : reader.info
    }
}

private final class NFOParser: NSObject, XMLParserDelegate {
    var info = LocalInfo()
    private var path: [String] = []
    private var text = ""
    private var uniqueType: String?

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String] = [:]
    ) {
        path.append(name.lowercased())
        text = ""
        if name.lowercased() == "uniqueid" { uniqueType = attributes["type"]?.lowercased() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        text += String(decoding: block, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = path.last ?? ""
        // Only the title's own fields: an episode list or actor names can nest the same tags.
        let depth = path.count
        switch (tag, depth) {
        case ("title", 2): info.title = value
        case ("originaltitle", 2): info.originalTitle = value
        case ("year", 2): info.year = Int(value)
        case ("premiered", 2), ("aired", 2): if info.premiered == nil, !value.isEmpty { info.premiered = value }
        case ("plot", 2), ("outline", 2): if info.plot.isEmpty { info.plot = value }
        case ("genre", 2): if !value.isEmpty { info.genres.append(value) }
        case ("tmdbid", 2): info.tmdbID = info.tmdbID ?? Int(value)
        case ("uniqueid", 2): if uniqueType == "tmdb" { info.tmdbID = Int(value) ?? info.tmdbID }
        case ("rating", 2): info.rating = info.rating ?? Double(value)
        case ("value", _) where path.contains("ratings"): info.rating = info.rating ?? Double(value)
        default: break
        }
        if info.year == nil, let premiered = info.premiered { info.year = Int(premiered.prefix(4)) }
        path.removeLast()
        text = ""
    }
}

/// How much of a show the folders hold, counted from the files.
public struct ShowCount: Sendable, Equatable {
    public var seasons: Int
    public var episodes: Int
    public var specials: Int

    private struct Key: Hashable {
        var season: Int
        var episode: Int
    }

    public init(_ videos: [VideoFile]) {
        let numbered = Set(videos.compactMap { video -> Key? in
            guard let season = video.season, let episode = video.episode else { return nil }
            return Key(season: season, episode: episode)
        })
        seasons = Set(numbered.filter { $0.season > 0 }.map(\.season)).count
        episodes = numbered.filter { $0.season > 0 }.count
        specials = numbered.filter { $0.season == 0 }.count
    }

    /// `3 季 · 36 集 · 3 个特别篇`; nil when no file has an episode number.
    public var text: String? {
        var parts: [String] = []
        if seasons > 0 { parts.append("\(seasons) 季") }
        if episodes > 0 { parts.append("\(episodes) 集") }
        if specials > 0 { parts.append("\(specials) 个特别篇") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

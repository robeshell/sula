import Foundation

public struct FileEntry: Sendable, Hashable {
    public var name: String
    public var size: Int64

    public init(name: String, size: Int64 = 0) {
        self.name = name
        self.size = size
    }
}

/// A read-only snapshot of one directory. Everything after the scan works on this tree,
/// so classification and planning never touch the disk.
public struct DirNode: Sendable {
    public var path: String
    public var files: [FileEntry]
    public var dirs: [DirNode]

    public init(path: String, files: [FileEntry] = [], dirs: [DirNode] = []) {
        self.path = path
        self.files = files
        self.dirs = dirs
    }

    public var name: String { PathUtil.name(path) }
}

public enum MediaKind: String, Sendable, Codable {
    case movie
    case show
}

public struct VideoFile: Sendable, Hashable {
    /// Absolute path of the directory holding the file.
    public var dir: String
    public var name: String
    public var season: Int?
    public var episode: Int?
    /// The file's own name gave the season, so its numbers are not counted across seasons.
    public var seasonInName = false
    /// The number the name gave when it counted across the whole run, before it was
    /// turned into `season` and `episode`.
    public var absoluteEpisode: Int?

    public var path: String { PathUtil.join(dir, name) }
}

/// One thing to organize: a movie folder, a loose movie file, or a show folder.
public struct MediaUnit: Identifiable, Sendable {
    public let id: UUID
    public var kind: MediaKind
    /// The unit's own folder; for a loose movie file, the folder that contains it.
    public var node: DirNode
    /// Set when the unit is one file sitting directly in a shared folder: a film, or an
    /// episode that says so in its name (`Show.S02E04.mkv`). `node` is then that folder,
    /// holding only the file and what is named after it.
    public var looseFile: FileEntry?
    public var videos: [VideoFile]
    /// Title and year guessed from the names, used to search.
    public var query: ParsedName
    /// `中文名 第 N 季` folders keep their name and layout; only missing metadata is added.
    public var keepLayout: Bool
    /// The unit is the folder the user picked, so organizing renames that folder itself.
    public var isScanRoot: Bool
    /// Other folders holding more of the same show, merged into this one: their episodes
    /// move into `node`, and each is removed once nothing is left in it.
    public var parts: [DirNode] = []
    /// The show's folder does not exist yet: loose episodes are gathered into a new one.
    public var isNew = false
    /// Episodes of a folder that was already in order when others joined it, by path:
    /// they keep the names they have.
    public var keptVideos: Set<String> = []
    /// Shared folders some of `parts` are loose files in. Never removed, however empty.
    public var sharedDirs: Set<String> = []

    public var path: String {
        looseFile.map { PathUtil.join(node.path, $0.name) } ?? node.path
    }
}

public struct Candidate: Identifiable, Sendable, Hashable {
    public var id: Int
    public var kind: MediaKind
    public var title: String
    public var originalTitle: String
    public var year: Int?
    public var overview: String
    /// TMDB image path of the poster, when the title has one.
    public var posterPath: String?

    public init(
        id: Int, kind: MediaKind, title: String, originalTitle: String = "", year: Int? = nil, overview: String = "",
        posterPath: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.overview = overview
        self.posterPath = posterPath
    }

    /// The poster scaled to one of TMDB's widths (92, 154, 185, 342, 500, 780).
    public func posterURL(width: Int) -> URL? {
        guard let posterPath, !posterPath.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w\(width)\(posterPath)")
    }
}

public struct TitleDetails: Sendable, Hashable {
    public var tmdbID: Int
    public var imdbID: String?
    public var kind: MediaKind
    public var title: String
    public var originalTitle: String
    public var year: Int?
    public var overview: String
    public var tagline: String
    public var rating: Double?
    public var votes: Int?
    public var genres: [String]
    public var studios: [String]
    public var premiered: String?
    public var posterURL: URL?
    public var backdropURL: URL?
    /// A show's episode count per season number, as TMDB lists them.
    public var seasons: [Int: Int] = [:]

    public init(
        tmdbID: Int, imdbID: String? = nil, kind: MediaKind, title: String, originalTitle: String = "",
        year: Int? = nil, overview: String = "", tagline: String = "", rating: Double? = nil, votes: Int? = nil,
        genres: [String] = [], studios: [String] = [], premiered: String? = nil, posterURL: URL? = nil,
        backdropURL: URL? = nil, seasons: [Int: Int] = [:]
    ) {
        self.seasons = seasons
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.kind = kind
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.overview = overview
        self.tagline = tagline
        self.rating = rating
        self.votes = votes
        self.genres = genres
        self.studios = studios
        self.premiered = premiered
        self.posterURL = posterURL
        self.backdropURL = backdropURL
    }
}

public struct EpisodeInfo: Sendable, Hashable {
    public var season: Int
    public var episode: Int
    public var title: String
    /// A frame from the episode, saved next to it as `<episode>-thumb.jpg`.
    public var stillURL: URL?
    /// The poster of the season this episode belongs to; the same on every episode of it.
    public var seasonPosterURL: URL?

    public init(season: Int, episode: Int, title: String, stillURL: URL? = nil, seasonPosterURL: URL? = nil) {
        self.season = season
        self.episode = episode
        self.title = title
        self.stillURL = stillURL
        self.seasonPosterURL = seasonPosterURL
    }
}

/// A single change to the disk. A plan is a list of these and nothing else, so what the
/// user reviews is exactly what gets executed.
public enum Operation: Sendable, Hashable {
    case createDirectory(String)
    case move(from: String, to: String)
    /// Copies a file or folder; never replaces anything already at `to`.
    case copy(from: String, to: String)
    /// Moves a file to the Trash: a leftover the user ticked, or the old NFO and artwork
    /// of a folder the user asked to organize again. Never something a plan adds by itself.
    case trash(String)
    case writeText(path: String, content: String)
    case download(url: URL, path: String)
    /// Removes a folder left empty by the moves; skipped when anything is still inside.
    case removeEmptyDirectory(String)
}

public struct UnitPlan: Identifiable, Sendable {
    public enum Status: Sendable, Equatable {
        case pending
        /// Already organized; nothing to do.
        case done
        case ready
        /// A match was picked but not with confidence; the user should confirm it.
        case uncertain
        case unmatched
        case conflict(String)
        case failed(String)
    }

    public var unit: MediaUnit
    public var status: Status
    public var match: Candidate?
    public var candidates: [Candidate]
    public var operations: [Operation]
    public var notes: [String]
    /// Where the unit ends up; nil until a plan exists.
    public var targetPath: String?
    /// What the agent said about this unit, when it was asked.
    public var advice: Advice?
    /// The plans this one was merged from, one per folder, kept so they can be split apart again.
    public var mergedFrom: [UnitPlan] = []
    /// The match is the search's best guess, not a sure find: worth asking the agent about.
    public var guessed = false

    public var id: UUID { unit.id }

    public init(
        unit: MediaUnit, status: Status, match: Candidate? = nil, candidates: [Candidate] = [],
        operations: [Operation] = [], notes: [String] = [], targetPath: String? = nil
    ) {
        self.unit = unit
        self.status = status
        self.match = match
        self.candidates = candidates
        self.operations = operations
        self.notes = notes
        self.targetPath = targetPath
    }

    /// The rules could not settle this one, so the agent may be asked.
    public var wantsAdvice: Bool {
        // A merged plan is uncertain because merging moves files between folders; the
        // agent is asked only when the title itself was a guess.
        (status == .uncertain || status == .unmatched) && advice == nil && (mergedFrom.isEmpty || guessed)
    }

    public var isExecutable: Bool {
        (status == .ready || status == .uncertain) && !operations.isEmpty
    }

    /// Where `path` is once this plan has run: every move of the item itself or of a
    /// folder above it carries it along, in the order the moves run.
    public func pathAfterRun(_ path: String) -> String {
        operations.reduce(path) { current, operation in
            guard case .move(let from, let to) = operation else { return current }
            if current == from { return to }
            if current.hasPrefix(from + "/") { return to + current.dropFirst(from.count) }
            return current
        }
    }
}

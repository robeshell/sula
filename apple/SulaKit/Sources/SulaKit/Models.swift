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

    public var path: String { PathUtil.join(dir, name) }
}

/// One thing to organize: a movie folder, a loose movie file, or a show folder.
public struct MediaUnit: Identifiable, Sendable {
    public let id: UUID
    public var kind: MediaKind
    /// The unit's own folder; for a loose movie file, the folder that contains it.
    public var node: DirNode
    /// Set when the movie is a file sitting directly in a shared folder.
    public var looseFile: FileEntry?
    public var videos: [VideoFile]
    /// Title and year guessed from the names, used to search.
    public var query: ParsedName
    /// `中文名 第 N 季` folders keep their name and layout; only missing metadata is added.
    public var keepLayout: Bool
    /// The unit is the folder the user picked, so organizing renames that folder itself.
    public var isScanRoot: Bool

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

    public init(id: Int, kind: MediaKind, title: String, originalTitle: String = "", year: Int? = nil, overview: String = "") {
        self.id = id
        self.kind = kind
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.overview = overview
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

    public init(
        tmdbID: Int, imdbID: String? = nil, kind: MediaKind, title: String, originalTitle: String = "",
        year: Int? = nil, overview: String = "", tagline: String = "", rating: Double? = nil, votes: Int? = nil,
        genres: [String] = [], studios: [String] = [], premiered: String? = nil, posterURL: URL? = nil,
        backdropURL: URL? = nil
    ) {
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

    public init(season: Int, episode: Int, title: String) {
        self.season = season
        self.episode = episode
        self.title = title
    }
}

/// A single change to the disk. A plan is a list of these and nothing else, so what the
/// user reviews is exactly what gets executed.
public enum Operation: Sendable, Hashable {
    case createDirectory(String)
    case move(from: String, to: String)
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

    public var isExecutable: Bool {
        (status == .ready || status == .uncertain) && !operations.isEmpty
    }
}

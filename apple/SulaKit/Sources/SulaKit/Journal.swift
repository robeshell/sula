import Foundation

/// One change that was actually made, in the order it happened. Undo walks these backwards.
public struct JournalEntry: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case moved
        case createdDirectory
        case createdFile
        case removedDirectory
        /// A file moved to the Trash: `from` is where it was, `path` where it is now.
        /// `from` is nil when the system did not say where the file went.
        case trashed
    }

    public var kind: Kind
    /// For `moved`: where the item was before.
    public var from: String?
    /// The path the change left behind (or, for `removedDirectory`, the folder that was removed).
    public var path: String
}

public struct Journal: Codable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var root: String
    /// The other folders that were open with `root`, when several were opened together.
    public var otherRoots: [String]?
    public var entries: [JournalEntry]
    public var undone: Bool
    /// True for a batch rename: its folder is not one the organize list had open.
    public var batch: Bool?

    /// Every folder that was open for the run.
    public var roots: [String] { [root] + (otherRoots ?? []) }

    public init(
        id: UUID = UUID(), date: Date = Date(), root: String, otherRoots: [String]? = nil, entries: [JournalEntry] = [],
        undone: Bool = false, batch: Bool? = nil
    ) {
        self.id = id
        self.date = date
        self.root = root
        self.otherRoots = otherRoots
        self.entries = entries
        self.undone = undone
        self.batch = batch
    }
}

/// Journals are small JSON files, one per run, in the app's own support folder.
public struct JournalStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var standard: JournalStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return JournalStore(directory: base.appendingPathComponent("Sula/Journal", isDirectory: true))
    }

    public func save(_ journal: Journal) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(journal).write(to: url(for: journal), options: .atomic)
    }

    /// The most recent run that changed something.
    /// - Parameter pending: only runs that were not undone: the next one undo takes back.
    /// - Parameter batch: only batch renames, or only the other runs; nil for either.
    public func latest(pending: Bool = false, batch: Bool? = nil) -> Journal? {
        all().map(\.journal)
            .filter { !$0.entries.isEmpty && !(pending && $0.undone) }
            .filter { batch == nil || ($0.batch == true) == batch }
            .max { $0.date < $1.date }
    }

    /// Deletes all but the newest records. They are only for undo, which works from the newest back.
    public func prune(keeping count: Int = 30) {
        let old = all().sorted { $0.journal.date > $1.journal.date }.dropFirst(count)
        for record in old { try? FileManager.default.removeItem(at: record.file) }
    }

    private func all() -> [(file: URL, journal: Journal)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            (try? decoder.decode(Journal.self, from: Data(contentsOf: file))).map { (file, $0) }
        }
    }

    private func url(for journal: Journal) -> URL {
        directory.appendingPathComponent("\(journal.id.uuidString).json")
    }
}

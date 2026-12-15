import Darwin
import Foundation

public enum FileOpError: Error, LocalizedError, Equatable {
    case sourceMissing(String)
    case targetExists(String)
    case crossVolume(String)
    case system(String)

    public var errorDescription: String? {
        switch self {
        case .sourceMissing(let path): "「\(PathUtil.name(path))」已经不在原来的位置"
        case .targetExists(let path): "「\(PathUtil.name(path))」已存在，没有覆盖"
        case .crossVolume(let path): "「\(PathUtil.name(path))」的目标在另一个磁盘上，不做跨盘移动"
        case .system(let message): message
        }
    }
}

/// Runs confirmed plans and can take the last run back. It only renames, creates folders
/// and writes new files: it never overwrites and never deletes anything permanently.
public struct Executor: Sendable {
    public struct UnitResult: Sendable, Identifiable {
        public var id: UUID
        public var error: String?
        public var warnings: [String] = []

        public var succeeded: Bool { error == nil }
    }

    /// A group of operations that succeeds or fails together, reported under one id.
    public struct Step: Sendable {
        public var id: UUID
        public var operations: [Operation]

        public init(id: UUID, operations: [Operation]) {
            self.id = id
            self.operations = operations
        }
    }

    public struct UndoResult: Sendable {
        public var journal: Journal
        public var problems: [String]
        /// Things that went as intended but not to the Trash: files set aside in `shelfName`.
        public var notes: [String] = []
    }

    private let store: JournalStore
    private let fetch: @Sendable (URL) async throws -> Data
    private let trash: @Sendable (URL) throws -> Void
    private let discard: @Sendable (URL) throws -> URL?
    private let shelve: @Sendable (URL, Date) throws -> URL

    /// Where files go on a disk with no Trash, such as a network share: a hidden folder at
    /// the top of that disk, one subfolder per run, each file under its own path.
    public static let shelfName = ".Sula 回收站"

    /// - Parameter discard: moves a file to the Trash and says where it ended up.
    /// - Parameter shelve: for a disk with no Trash, moves the file into `shelfName` on
    ///   the same disk instead, for the run that started at the given time.
    public init(
        store: JournalStore = .standard,
        fetch: @escaping @Sendable (URL) async throws -> Data = { try await URLSession.shared.data(from: $0).0 },
        trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        discard: @escaping @Sendable (URL) throws -> URL? = { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            return result as URL?
        },
        shelve: @escaping @Sendable (URL, Date) throws -> URL = Executor.shelveOnItsDisk
    ) {
        self.discard = discard
        self.shelve = shelve
        self.store = store
        self.fetch = fetch
        self.trash = trash
    }

    /// Executes the plans in order. A failed step stops that unit only; what already
    /// happened stays in the journal so the whole run can be undone.
    public func run(
        _ plans: [UnitPlan], root: String, otherRoots: [String] = [],
        progress: @Sendable (UnitResult) async -> Void = { _ in }
    ) async -> (journal: Journal, results: [UnitResult]) {
        await run(
            steps: plans.map { Step(id: $0.id, operations: $0.operations) }, root: root, otherRoots: otherRoots,
            progress: progress)
    }

    public func run(
        steps: [Step], root: String, otherRoots: [String] = [], batch: Bool = false,
        progress: @Sendable (UnitResult) async -> Void = { _ in }
    ) async -> (journal: Journal, results: [UnitResult]) {
        var journal = Journal(root: root, otherRoots: otherRoots.isEmpty ? nil : otherRoots, batch: batch ? true : nil)
        var results: [UnitResult] = []

        for plan in steps {
            // Stopped by the user: what is done stays done and on record, the rest is not started.
            if Task.isCancelled { break }
            var result = UnitResult(id: plan.id)
            let mark = journal.entries.count
            for operation in plan.operations {
                do {
                    try await apply(operation, journal: &journal, warnings: &result.warnings)
                } catch {
                    result.error = error.localizedDescription
                    break
                }
            }
            // A unit that stopped half way is put back, so the folder is not left with
            // some names new and some old. What could not be put back stays on record.
            if result.error != nil, journal.entries.count > mark {
                let back = revert(Array(journal.entries[mark...]), date: journal.date)
                journal.entries.removeSubrange(mark...)
                journal.entries += back.kept
                if back.kept.isEmpty {
                    result.warnings.append("这一项已经做了的改动都退回了")
                } else {
                    result.warnings += back.problems
                }
            }
            // Saved after every unit, so a crash mid-run still leaves an undoable record.
            if !journal.entries.isEmpty {
                do {
                    try store.save(journal)
                } catch {
                    result.warnings.append("撤销记录没有保存成功：\(error.localizedDescription)")
                }
            }
            results.append(result)
            await progress(result)
        }
        return (journal, results)
    }

    private func apply(_ operation: Operation, journal: inout Journal, warnings: inout [String]) async throws {
        let files = FileManager.default
        switch operation {
        case .createDirectory(let path):
            if FileOps.isDirectory(path) { return }
            try FileOps.makeDirectory(path)
            journal.entries.append(JournalEntry(kind: .createdDirectory, path: path))

        case .move(let from, let to):
            try FileOps.rename(from, to)
            journal.entries.append(JournalEntry(kind: .moved, from: from, path: to))

        case .copy(let from, let to):
            guard files.fileExists(atPath: from) else { throw FileOpError.sourceMissing(from) }
            if files.fileExists(atPath: to) { throw FileOpError.targetExists(to) }
            do {
                try files.copyItem(atPath: from, toPath: to)
            } catch {
                throw FileOpError.system("「\(PathUtil.name(from))」复制失败：\(error.localizedDescription)")
            }
            // Recorded as a new file, so undo moves the copy to the Trash and leaves the original.
            journal.entries.append(JournalEntry(kind: .createdFile, path: to))

        case .trash(let path):
            guard files.fileExists(atPath: path) else { throw FileOpError.sourceMissing(path) }
            let url = URL(fileURLWithPath: path)
            do {
                let landed = try discard(url)
                journal.entries.append(JournalEntry(kind: .trashed, from: landed == nil ? nil : path, path: landed?.path ?? path))
            } catch {
                // No Trash on this disk (network shares): set it aside on the same disk instead.
                do {
                    let landed = try shelve(url, journal.date)
                    journal.entries.append(JournalEntry(kind: .trashed, from: path, path: landed.path))
                    warnings.append("「\(PathUtil.name(path))」所在的盘没有废纸篓，放进了盘上的「\(Self.shelfName)」")
                } catch {
                    throw FileOpError.system("「\(PathUtil.name(path))」无法移到废纸篓：\(error.localizedDescription)，没有动它")
                }
            }

        case .writeText(let path, let content):
            if files.fileExists(atPath: path) {
                warnings.append("「\(PathUtil.name(path))」已存在，没有覆盖")
                return
            }
            try Data(content.utf8).write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
            journal.entries.append(JournalEntry(kind: .createdFile, path: path))

        case .download(let url, let path):
            if files.fileExists(atPath: path) { return }
            // A missing image never fails the unit: the names and NFO are what matter.
            do {
                let data = try await fetch(url)
                try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
                journal.entries.append(JournalEntry(kind: .createdFile, path: path))
            } catch {
                warnings.append("「\(PathUtil.name(path))」没有下载成功")
            }

        case .removeEmptyDirectory(let path):
            if rmdir(path) == 0 {
                journal.entries.append(JournalEntry(kind: .removedDirectory, path: path))
            }
        }
    }

    /// Takes the entries back, newest first. `kept` are the ones still in place.
    private func revert(_ entries: [JournalEntry], date: Date) -> (problems: [String], shelved: Int, kept: [JournalEntry]) {
        let files = FileManager.default
        var problems: [String] = []
        var kept: [JournalEntry] = []
        var shelved = 0

        for entry in entries.reversed() {
            let name = PathUtil.name(entry.path)
            switch entry.kind {
            case .moved:
                guard let from = entry.from else { continue }
                do {
                    try FileOps.rename(entry.path, from)
                } catch {
                    kept.insert(entry, at: 0)
                    problems.append("「\(name)」没有改回去：\(error.localizedDescription)")
                }
            case .createdFile:
                guard files.fileExists(atPath: entry.path) else { continue }
                do {
                    try trash(URL(fileURLWithPath: entry.path))
                } catch {
                    // No Trash on this disk: set it aside there, as a run does, so the
                    // place is free for what the run had moved away.
                    do {
                        _ = try shelve(URL(fileURLWithPath: entry.path), date)
                        shelved += 1
                    } catch {
                        kept.insert(entry, at: 0)
                        problems.append("「\(name)」无法移到废纸篓，保留在原处")
                    }
                }
            case .createdDirectory:
                if rmdir(entry.path) != 0, files.fileExists(atPath: entry.path) {
                    kept.insert(entry, at: 0)
                    problems.append("文件夹「\(name)」里还有内容，保留在原处")
                }
            case .trashed:
                guard let from = entry.from else {
                    kept.insert(entry, at: 0)
                    problems.append("「\(name)」在废纸篓里，需要手动放回")
                    continue
                }
                do {
                    try FileOps.rename(entry.path, from)
                } catch {
                    kept.insert(entry, at: 0)
                    problems.append("「\(PathUtil.name(from))」没有从废纸篓放回：\(error.localizedDescription)")
                }
            case .removedDirectory:
                if !FileOps.isDirectory(entry.path) {
                    try? FileOps.makeDirectory(entry.path)
                }
            }
        }
        return (problems, shelved, kept)
    }

    /// Takes a run back, newest change first. Anything that no longer looks the way the
    /// run left it is left alone and reported.
    public func undo(_ journal: Journal) -> UndoResult {
        let back = revert(journal.entries, date: journal.date)
        var problems = back.problems
        let shelved = back.shelved

        var updated = journal
        updated.undone = true
        do {
            try store.save(updated)
        } catch {
            problems.append("撤销记录没有更新：\(error.localizedDescription)")
        }
        let notes = shelved == 0 ? [] : ["当时新写入的 \(shelved) 个文件所在的盘没有废纸篓，放进了盘上的「\(Self.shelfName)」"]
        return UndoResult(journal: updated, problems: problems, notes: notes)
    }
}

extension Executor {
    /// Moves a file into `shelfName` at the top of its own disk, keeping the path it had
    /// there below a folder named for the run, and never over another file.
    public static func shelveOnItsDisk(_ url: URL, _ date: Date) throws -> URL {
        guard let volume = try url.resourceValues(forKeys: [.volumeURLKey]).volume else {
            throw FileOpError.system("找不到「\(url.lastPathComponent)」所在的盘")
        }
        return try shelve(url, date, top: volume.standardizedFileURL.path)
    }

    /// The shelf on the disk a folder is on, when something was ever set aside there.
    public static func shelf(onDiskOf url: URL) -> URL? {
        guard let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume else { return nil }
        let shelf = volume.appendingPathComponent(shelfName, isDirectory: true)
        return FileManager.default.fileExists(atPath: shelf.path) ? shelf : nil
    }

    static func shelve(_ url: URL, _ date: Date, top: String) throws -> URL {
        let path = url.standardizedFileURL.path
        let below = path.hasPrefix(top + "/") ? String(path.dropFirst(top.count + 1)) : url.lastPathComponent
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let run = PathUtil.join(PathUtil.join(top, shelfName), formatter.string(from: date))
        var target = PathUtil.join(run, below)
        let (stem, ext) = PathUtil.splitExtension(target)
        var copy = 2
        while FileManager.default.fileExists(atPath: target) {
            target = "\(stem) \(copy)" + (ext.isEmpty ? "" : ".\(ext)")
            copy += 1
        }
        do {
            try FileManager.default.createDirectory(
                atPath: PathUtil.parent(target), withIntermediateDirectories: true)
        } catch {
            throw FileOpError.system("无法在盘上建立「\(shelfName)」：\(error.localizedDescription)")
        }
        try FileOps.rename(path, target)
        return URL(fileURLWithPath: target)
    }
}

enum FileOps {
    static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func makeDirectory(_ path: String) throws {
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        } catch {
            throw FileOpError.system("无法创建文件夹「\(PathUtil.name(path))」：\(error.localizedDescription)")
        }
    }

    /// Why a rename did not happen, reason first: a card shows only the start of it.
    /// A share refuses to rename a folder while something has a file in it open.
    static func renameFailure(_ from: String, _ code: Int32) -> String {
        let name = "「\(PathUtil.name(from))」"
        guard [EACCES, EPERM, EBUSY].contains(code) else {
            return "改名失败（\(String(cString: strerror(code)))）：\(name)"
        }
        if isDirectory(from) {
            return "文件夹改名被拒绝，里面可能有文件正被别的程序使用（比如还在做种的下载器）。停掉它，重新读取后再整理一次：\(name)"
        }
        return "改名被拒绝，文件可能正被别的程序使用，或者没有修改权限：\(name)"
    }

    /// Renames within one volume and never replaces an existing item. A case-only rename
    /// (`movie` → `Movie`) is the same item on a case-insensitive volume and is allowed.
    static func rename(_ from: String, _ to: String) throws {
        var source = stat()
        guard lstat(from, &source) == 0 else { throw FileOpError.sourceMissing(from) }
        var target = stat()
        let targetExists = lstat(to, &target) == 0
        let sameItem = targetExists && source.st_dev == target.st_dev && source.st_ino == target.st_ino

        if targetExists, !sameItem { throw FileOpError.targetExists(to) }
        if !sameItem {
            // Atomic "fail if it exists", where the volume supports it.
            if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
            let code = errno
            switch code {
            case EEXIST: throw FileOpError.targetExists(to)
            case EXDEV: throw FileOpError.crossVolume(to)
            case ENOTSUP, EINVAL: break
            default: throw FileOpError.system(renameFailure(from, code))
            }
        }
        guard Darwin.rename(from, to) == 0 else {
            let code = errno
            if code == EXDEV { throw FileOpError.crossVolume(to) }
            throw FileOpError.system(renameFailure(from, code))
        }
    }
}

import Foundation
import Testing

@testable import SulaKit

@Suite struct CleanupTests {
    private func big(_ name: String) -> FileEntry { FileEntry(name: name, size: 2 << 30) }

    @Test func pointsOutLeftoversAndLeavesTheLibraryAlone() {
        let movie = DirNode(
            path: "/lib/Movie.2020.1080p",
            files: [
                big("Movie.2020.1080p.mkv"), FileEntry(name: "Movie.2020.1080p.srt", size: 9),
                FileEntry(name: "Movie.2020.1080p.torrent", size: 9), FileEntry(name: "更多资源.url", size: 1),
                FileEntry(name: "www.example.com.jpg", size: 9), FileEntry(name: "最新地址发布页.txt", size: 9),
                FileEntry(name: "poster.jpg", size: 9), FileEntry(name: "Movie.2020.1080p-poster.jpg", size: 9),
                FileEntry(name: "movie.nfo", size: 9), FileEntry(name: "readme.txt", size: 9),
                FileEntry(name: "Movie.sample.mkv", size: 5 << 20),
            ],
            dirs: [
                DirNode(path: "/lib/Movie.2020.1080p/Sample", files: [FileEntry(name: "clip.mkv", size: 5 << 20)]),
                DirNode(path: "/lib/Movie.2020.1080p/Extras", files: [big("making of.mkv"), FileEntry(name: "x.torrent", size: 1)]),
            ])
        let root = DirNode(path: "/lib", files: [big("Loose.2019.mkv"), FileEntry(name: "Loose.2019.torrent", size: 1)], dirs: [movie])
        let found = Cleanup.leftovers(in: root, rootIsContainer: true)
        #expect(Dictionary(uniqueKeysWithValues: found.map { (PathUtil.name($0.path), $0.kind) }) == [
            "Movie.2020.1080p.torrent": .torrent, "更多资源.url": .link, "www.example.com.jpg": .advert,
            "最新地址发布页.txt": .advert, "Movie.sample.mkv": .sample, "clip.mkv": .sample,
        ])
    }

    @Test func foldersWithOnlyLeftoversAreFoundAndEmptiedAfterwards() {
        // What a merge leaves of a season folder: its torrent, nothing else.
        let season = DirNode(path: "/anime/Show S02", files: [FileEntry(name: "a.torrent", size: 9)])
        #expect(Cleanup.leftovers(in: season).map(\.path) == ["/anime/Show S02/a.torrent"])
        #expect(Cleanup.emptiedFolders(removing: ["/anime/Show S02/a.torrent"], in: season, includeRoot: true) == ["/anime/Show S02"])
        #expect(Cleanup.emptiedFolders(removing: ["/anime/Show S02/a.torrent"], in: season, includeRoot: false).isEmpty)

        let anime = DirNode(
            path: "/anime", files: [FileEntry(name: "loose.torrent", size: 1)],
            dirs: [
                DirNode(path: "/anime/Show S03", files: [FileEntry(name: "b.torrent", size: 9)],
                        dirs: [DirNode(path: "/anime/Show S03/links", files: [FileEntry(name: "site.url", size: 1)])]),
                DirNode(path: "/anime/Notes", files: [FileEntry(name: "b.torrent", size: 9), FileEntry(name: "notes.txt", size: 9)]),
                DirNode(path: "/anime/Empty"),
            ])
        // A container's own files and a folder with anything else in it are left out.
        #expect(Cleanup.leftovers(in: anime, rootIsContainer: true).map(\.path) == [
            "/anime/Show S03/b.torrent", "/anime/Show S03/links/site.url",
        ])
        let removed: Set<String> = ["/anime/Show S03/b.torrent", "/anime/Show S03/links/site.url", "/anime/Notes/b.torrent"]
        // Deepest first; a folder that was already empty is not the cleanup's to remove.
        #expect(Cleanup.emptiedFolders(removing: removed, in: anime, includeRoot: false) == [
            "/anime/Show S03/links", "/anime/Show S03",
        ])
    }

    @Test func aVideoNamedLikeAnAdvertKeepsItsCompanions() {
        let files = [big("www.site.com.Movie.2020.mkv")]
        let stems = ["www.site.com.Movie.2020"]
        #expect(Cleanup.kind(of: FileEntry(name: "www.site.com.Movie.2020.jpg", size: 9), videoStems: stems) == nil)
        #expect(Cleanup.kind(of: files[0], videoStems: stems) == nil)
    }

    @Test func trashedFilesComeBackOnUndo() async throws {
        let box = try Sandbox()
        try box.add("lib/Movie (2020)/Movie (2020).mkv")
        try box.add("lib/Movie (2020)/a.torrent")
        let bin = box.url("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executor = Executor(
            store: JournalStore(directory: box.url("journal")),
            discard: { url in
                let target = bin.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: target)
                return target
            })
        let torrent = box.url("lib/Movie (2020)/a.torrent").path
        let run = await executor.run(
            steps: [
                Executor.Step(id: UUID(), operations: [.trash(torrent)]),
                Executor.Step(id: UUID(), operations: [.trash(box.url("lib/gone.url").path)]),
            ], root: box.url("lib").path)
        #expect(run.results.map(\.succeeded) == [true, false])
        #expect(box.listing("lib") == ["Movie (2020)", "Movie (2020)/Movie (2020).mkv"])
        #expect(box.listing("bin") == ["a.torrent"])

        #expect(executor.undo(run.journal).problems.isEmpty)
        #expect(box.listing("lib") == ["Movie (2020)", "Movie (2020)/Movie (2020).mkv", "Movie (2020)/a.torrent"])
    }

    @Test func noTrashAndNoShelfMeansTheFileStays() async throws {
        let box = try Sandbox()
        try box.add("lib/a.torrent")
        struct NoTrash: Error {}
        let executor = Executor(
            store: JournalStore(directory: box.url("journal")), discard: { _ in throw NoTrash() },
            shelve: { _, _ in throw NoTrash() })
        let run = await executor.run(steps: [Executor.Step(id: UUID(), operations: [.trash(box.url("lib/a.torrent").path)])], root: box.url("lib").path)
        #expect(run.results[0].error?.contains("没有动它") == true)
        #expect(run.journal.entries.isEmpty)
        #expect(box.listing("lib") == ["a.torrent"])
    }

    @Test func withoutATrashFilesAreSetAsideOnTheirDiskAndComeBack() async throws {
        let box = try Sandbox()
        try box.add("lib/Show S02/a.torrent")
        try box.add("lib/Show S03/a.torrent")
        struct NoTrash: Error {}
        let shelf = box.url("shelf").path
        let executor = Executor(
            store: JournalStore(directory: box.url("journal")), discard: { _ in throw NoTrash() },
            shelve: { url, _ in
                // The real one works from the disk's top; here the sandbox stands in for it.
                let below = url.path.components(separatedBy: "/lib/").last!
                let target = URL(fileURLWithPath: shelf).appendingPathComponent(below)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: target)
                return target
            })
        let lib = box.url("lib").path
        let run = await executor.run(
            steps: [
                Executor.Step(id: UUID(), operations: [.trash(lib + "/Show S02/a.torrent")]),
                Executor.Step(id: UUID(), operations: [.trash(lib + "/Show S03/a.torrent")]),
                Executor.Step(id: UUID(), operations: [.removeEmptyDirectory(lib + "/Show S02"), .removeEmptyDirectory(lib + "/Show S03")]),
            ], root: lib)
        #expect(run.results.allSatisfy { $0.error == nil })
        #expect(run.results[0].warnings == ["「a.torrent」所在的盘没有废纸篓，放进了盘上的「.Sula 回收站」"])
        #expect(box.listing("lib").isEmpty)
        #expect(box.listing("shelf") == ["Show S02", "Show S02/a.torrent", "Show S03", "Show S03/a.torrent"])

        #expect(executor.undo(run.journal).problems.isEmpty)
        #expect(box.listing("lib") == ["Show S02", "Show S02/a.torrent", "Show S03", "Show S03/a.torrent"])
    }

    @Test func theShelfKeepsThePathAndNeverOverwrites() throws {
        let box = try Sandbox()
        try box.add("lib/Show/a.torrent")
        let date = Date(timeIntervalSince1970: 0)
        // The sandbox stands in for the disk's top folder.
        let top = box.root.path
        let first = try Executor.shelve(box.url("lib/Show/a.torrent"), date, top: top)
        try box.add("lib/Show/a.torrent")
        let second = try Executor.shelve(box.url("lib/Show/a.torrent"), date, top: top)
        #expect(first.path.hasPrefix(top + "/.Sula 回收站/"))
        #expect(first.path.hasSuffix("/lib/Show/a.torrent"))
        #expect(second.path.hasSuffix("/lib/Show/a 2.torrent"))
        #expect(box.listing("lib") == ["Show"])
    }
}

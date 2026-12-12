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

    @Test func noTrashMeansTheFileStays() async throws {
        let box = try Sandbox()
        try box.add("lib/a.torrent")
        struct NoTrash: Error {}
        let executor = Executor(store: JournalStore(directory: box.url("journal")), discard: { _ in throw NoTrash() })
        let run = await executor.run(steps: [Executor.Step(id: UUID(), operations: [.trash(box.url("lib/a.torrent").path)])], root: box.url("lib").path)
        #expect(run.results[0].error?.contains("没有动它") == true)
        #expect(run.journal.entries.isEmpty)
        #expect(box.listing("lib") == ["a.torrent"])
    }
}

import Foundation
import Testing

@testable import SulaKit

private let oppenheimer = TitleDetails(
    tmdbID: 872585, kind: .movie, title: "奥本海默", originalTitle: "Oppenheimer", year: 2023,
    posterURL: URL(string: "https://image.example/p.jpg"), backdropURL: URL(string: "https://image.example/b.jpg"))
private let other = TitleDetails(
    tmdbID: 9, kind: .movie, title: "另一部", originalTitle: "Another", year: 2001,
    posterURL: URL(string: "https://image.example/p2.jpg"))

private let organized = Classifier.units(
    in: node(
        "/lib/奥本海默 (2023)",
        files: ["奥本海默 (2023).mkv", "奥本海默 (2023).nfo", "奥本海默 (2023).zh.srt", "poster.jpg", "fanart.jpg", "notes.txt"]))[0]

private let organizer = Organizer(provider: FakeProvider(titles: ["奥本海默": oppenheimer, "另一部": other])) { _ in false }

@Test func anOrganizedFolderNeedsNothingUntilAskedAgain() async {
    #expect(Planner.isOrganized(organized))
    let plan = await organizer.resolve(organized)
    #expect(plan.status == .done)
    #expect(plan.operations.isEmpty)
}

@Test func organizingAgainSetsTheOldMetadataAsideAndWritesItAnew() async {
    let plan = await organizer.resolve(organized, refresh: true)
    #expect(plan.status == .ready)
    #expect(plan.operations == [
        .trash("/lib/奥本海默 (2023)/fanart.jpg"),
        .trash("/lib/奥本海默 (2023)/poster.jpg"),
        .trash("/lib/奥本海默 (2023)/奥本海默 (2023).nfo"),
        .writeText(path: "/lib/奥本海默 (2023)/奥本海默 (2023).nfo", content: NFO.render(oppenheimer)),
        .download(url: oppenheimer.posterURL!, path: "/lib/奥本海默 (2023)/poster.jpg"),
        .download(url: oppenheimer.backdropURL!, path: "/lib/奥本海默 (2023)/fanart.jpg"),
    ])
    // The plan still describes the folder as it is, old files included.
    #expect(plan.unit.node.files.count == 6)
}

@Test func anotherTitleRenamesAndReplacesTheMetadata() async {
    let choice = Candidate(id: 9, kind: .movie, title: "另一部", originalTitle: "Another", year: 2001)
    let plan = await organizer.resolve(organized, choice: choice, refresh: true)
    #expect(plan.operations.prefix(3).allSatisfy { if case .trash = $0 { true } else { false } })
    #expect(plan.operations.contains(.move(from: "/lib/奥本海默 (2023)", to: "/lib/另一部 (2001)")))
    #expect(plan.operations.contains(.writeText(path: "/lib/另一部 (2001)/另一部 (2001).nfo", content: NFO.render(other))))
    #expect(plan.operations.contains(.download(url: other.posterURL!, path: "/lib/另一部 (2001)/poster.jpg")))
    // The subtitle is the user's and moves along; the note is left alone.
    #expect(plan.operations.contains(
        .move(from: "/lib/奥本海默 (2023)/奥本海默 (2023).zh.srt", to: "/lib/奥本海默 (2023)/另一部 (2001).zh.srt")))
    #expect(!plan.operations.contains { if case .trash(let path) = $0 { path.hasSuffix("notes.txt") || path.hasSuffix(".srt") } else { false } })
}

@Test func onDiskTheOldFilesComeBackOnUndo() async throws {
    let box = try Sandbox()
    try FileManager.default.createDirectory(at: box.url("lib"), withIntermediateDirectories: true)
    for name in ["电影 (2020).mkv", "poster.jpg"] { try box.add("lib/电影 (2020)/\(name)", "old") }
    try box.add("lib/电影 (2020)/电影 (2020).nfo", "old nfo")
    let before = box.listing("lib")
    let folder = box.url("lib/电影 (2020)").path
    let details = TitleDetails(tmdbID: 1, kind: .movie, title: "电影", originalTitle: "", year: 2020)
    let unit = Classifier.units(in: try Scanner.scan(box.url("lib/电影 (2020)")))[0]
    let plan = await Organizer(provider: FakeProvider(titles: ["电影": details])) { _ in false }.resolve(unit, refresh: true)
    #expect(plan.status == .ready)

    let bin = box.url(".trash")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let executor = Executor(
        store: JournalStore(directory: box.url(".journal")),
        discard: { url in
            let target = bin.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        })
    let run = await executor.run([plan], root: folder)
    #expect(run.results.filter { !$0.succeeded }.isEmpty)
    let written = try String(contentsOf: box.url("lib/电影 (2020)/电影 (2020).nfo"), encoding: .utf8)
    #expect(written == NFO.render(details))
    #expect(!FileManager.default.fileExists(atPath: box.url("lib/电影 (2020)/poster.jpg").path))

    _ = executor.undo(run.journal)
    #expect(box.listing("lib") == before)
    let restored = try String(contentsOf: box.url("lib/电影 (2020)/电影 (2020).nfo"), encoding: .utf8)
    #expect(restored == "old nfo")
}

@Test func withoutATrashUndoStillBringsTheOldFilesBack() async throws {
    let box = try Sandbox()
    try box.add("lib/电影 (2020)/电影 (2020).mkv", "old")
    try box.add("lib/电影 (2020)/电影 (2020).nfo", "old nfo")
    let before = box.listing("lib")
    let folder = box.url("lib/电影 (2020)").path
    let details = TitleDetails(tmdbID: 1, kind: .movie, title: "电影", originalTitle: "", year: 2020)
    let unit = Classifier.units(in: try Scanner.scan(box.url("lib/电影 (2020)")))[0]
    let plan = await Organizer(provider: FakeProvider(titles: ["电影": details])) { _ in false }.resolve(unit, refresh: true)

    // A network share: nothing can go to the Trash, in the run or in its undo.
    struct NoTrash: Error {}
    let shelf = box.url("shelf")
    try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: true)
    let executor = Executor(
        store: JournalStore(directory: box.url(".journal")),
        trash: { _ in throw NoTrash() }, discard: { _ in throw NoTrash() },
        shelve: { url, _ in
            let target = shelf.appendingPathComponent("\(UUID().uuidString) \(url.lastPathComponent)")
            try FileManager.default.moveItem(at: url, to: target)
            return target
        })
    let run = await executor.run([plan], root: folder)
    #expect(run.results.filter { !$0.succeeded }.isEmpty)

    let undone = executor.undo(run.journal)
    #expect(undone.problems.isEmpty)
    #expect(undone.notes.count == 1)
    #expect(box.listing("lib") == before)
    let restored = try String(contentsOf: box.url("lib/电影 (2020)/电影 (2020).nfo"), encoding: .utf8)
    #expect(restored == "old nfo")
    // The NFO the run wrote was set aside, not left in the way and not deleted.
    #expect(box.listing("shelf").count == 1)
}

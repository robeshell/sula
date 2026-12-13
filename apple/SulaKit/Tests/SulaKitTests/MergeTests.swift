import Foundation
import Testing

@testable import SulaKit

@Suite struct MergeTests {
    let provider = FakeProvider(
        titles: ["某剧": TitleDetails(tmdbID: 9, kind: .show, title: "某剧", originalTitle: "Some Drama", year: 2020)])

    @Test func seasonsInSeparateFoldersBecomeOneShowAndComeBackOnUndo() async throws {
        let box = try Sandbox()
        try box.add("lib/某剧.S01/某剧.S01E01.mkv")
        try box.add("lib/某剧.S01/某剧.S01E02.mkv")
        try box.add("lib/某剧.S01/SPs/某剧.SP01.mkv")
        try box.add("lib/某剧.S02/某剧.S02E01.mkv")
        try box.add("lib/某剧.S02/某剧.S02E01.chs.srt")
        try box.add("lib/某剧.S02/readme.txt")
        try box.add("lib/某剧 第三季/[Group] 某剧 - 01 [1080p].mkv")
        let before = box.listing("lib")

        let organizer = Organizer(provider: provider)
        var plans: [UnitPlan] = []
        for unit in Classifier.units(in: try Scanner.scan(box.url("lib")), rootIsContainer: true) {
            plans.append(await organizer.resolve(unit))
        }
        #expect(plans.count == 3)

        let groups = organizer.mergeGroups(plans)
        #expect(groups.map(\.count) == [3])
        let merged = try #require(await organizer.merge(groups[0]))
        #expect(merged.status == .uncertain)
        #expect(merged.mergedFrom.count == 3)
        // The scanner may report the temporary folder as /private/var/…: compare the end.
        #expect(merged.targetPath?.hasSuffix("/lib/某剧 (2020)") == true)
        #expect(merged.notes.contains("「某剧.S02」里还有 1 个别的文件，这个文件夹会留着"))
        #expect(!merged.wantsAdvice)

        let executor = Executor(store: JournalStore(directory: box.url("journal")), fetch: { _ in Data() })
        let run = await executor.run([merged], root: box.url("lib").path)
        #expect(run.results.filter { !$0.succeeded }.isEmpty)
        #expect(box.listing("lib") == [
            "某剧 (2020)",
            "某剧 (2020)/Season 00",
            "某剧 (2020)/Season 00/某剧 - S00E01.mkv",
            "某剧 (2020)/Season 01",
            "某剧 (2020)/Season 01/某剧 - S01E01.mkv",
            "某剧 (2020)/Season 01/某剧 - S01E02.mkv",
            "某剧 (2020)/Season 02",
            "某剧 (2020)/Season 02/某剧 - S02E01.chs.srt",
            "某剧 (2020)/Season 02/某剧 - S02E01.mkv",
            "某剧 (2020)/Season 03",
            "某剧 (2020)/Season 03/某剧 - S03E01.mkv",
            "某剧 (2020)/tvshow.nfo",
            "某剧.S02",
            "某剧.S02/readme.txt",
        ])

        let undo = executor.undo(run.journal)
        #expect(undo.problems.isEmpty)
        #expect(box.listing("lib") == before)
    }

    @Test func newEpisodesJoinTheShowAlreadyBesideThem() async throws {
        let existing = node("/lib/某剧 (2020)", files: ["poster.jpg", "tvshow.nfo"], dirs: [
            node("/lib/某剧 (2020)/Season 01", files: ["某剧 - S01E01.mkv"]),
        ])
        let organizer = Organizer(
            provider: provider, exists: { $0 == existing.path }, scan: { $0 == existing.path ? existing : nil })
        let unit = Classifier.units(in: node("/lib/某剧.S01E02", files: ["某剧.S01E02.mkv"]))[0]
        let plan = await organizer.resolve(unit)
        #expect(plan.status == .conflict("已存在同名文件夹「某剧 (2020)」"))

        let groups = organizer.mergeGroups([plan])
        #expect(groups.count == 1)
        let merged = try #require(await organizer.merge(groups[0]))
        #expect(merged.status == .uncertain)
        #expect(merged.notes.first == "并入已有的「某剧 (2020)」")
        #expect(merged.operations == [
            .move(from: "/lib/某剧.S01E02/某剧.S01E02.mkv", to: "/lib/某剧 (2020)/Season 01/某剧 - S01E02.mkv"),
            .removeEmptyDirectory("/lib/某剧.S01E02"),
        ])
    }

    @Test func plansKeptApartAndOtherTitlesAreNotMerged() async {
        let root = node("/lib", dirs: [
            node("/lib/某剧.S01", files: ["某剧.S01E01.mkv"]),
            node("/lib/某剧.S02", files: ["某剧.S02E01.mkv"]),
        ])
        let organizer = Organizer(provider: provider, exists: { _ in false })
        var plans: [UnitPlan] = []
        for unit in Classifier.units(in: root, rootIsContainer: true) {
            plans.append(await organizer.resolve(unit))
        }
        #expect(organizer.mergeGroups(plans).count == 1)
        #expect(organizer.mergeGroups(plans, keepApart: [plans[1].id]).isEmpty)
        // Nothing beside the folder to join: a single plan is not a group.
        #expect(organizer.mergeGroups([plans[0]]).isEmpty)
    }

    @Test func specialsFoldersAreSeasonZeroOnlyInsideAShow() {
        #expect(Classifier.seasonNumber(ofFolder: "SPs") == 0)
        #expect(Classifier.seasonNumber(ofFolder: "OVA") == 0)
        #expect(Classifier.seasonNumber(ofFolder: "特别篇") == 0)
        let film = node("/lib/Movie.2020", files: ["Movie.2020.mkv"], dirs: [
            node("/lib/Movie.2020/SPs", files: ["Movie.SP01.mkv"]),
        ])
        let units = Classifier.units(in: node("/lib", dirs: [film]), rootIsContainer: true)
        #expect(units.map(\.kind) == [.movie])
    }

    @Test func showFoldersReadOrdinalAndRomanSeasons() {
        #expect(FileNameParser.showSeasonSuffix("某剧 2nd Season")! == ("某剧", 2))
        #expect(FileNameParser.showSeasonSuffix("某剧 Ⅱ")! == ("某剧", 2))
        #expect(FileNameParser.showSeasonSuffix("Show III")! == ("Show", 3))
        #expect(FileNameParser.showSeasonSuffix("Show") == nil)
        let unit = Classifier.units(in: node("/lib/某剧 Ⅱ", files: ["某剧 Ⅱ - 01.mkv", "某剧 Ⅱ - 02.mkv"]))[0]
        #expect(unit.kind == .show)
        #expect(unit.query.title == "某剧")
        #expect(unit.videos.map(\.season) == [2, 2])
    }
}

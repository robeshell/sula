import Foundation
import Testing

@testable import SulaKit

struct FakeProvider: MetadataProvider {
    var titles: [String: TitleDetails] = [:]
    var episodes: [EpisodeInfo] = []

    func search(_ query: String, year: Int?, kind: MediaKind) async throws -> [Candidate] {
        guard let details = titles[query], details.kind == kind else { return [] }
        if let year, let actual = details.year, abs(year - actual) > 1 { return [] }
        return [Candidate(id: details.tmdbID, kind: kind, title: details.title, originalTitle: details.originalTitle, year: details.year)]
    }

    func details(id: Int, kind: MediaKind) async throws -> TitleDetails {
        titles.values.first { $0.tmdbID == id }!
    }

    func episodes(showID: Int, season: Int) async throws -> [EpisodeInfo] {
        episodes.filter { $0.season == season }
    }
}

/// A scratch folder on disk, removed when the test ends.
final class Sandbox {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sula-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    func add(_ path: String, _ content: String = "x") throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
    }

    /// Every file and folder below `folder`, as sorted relative paths.
    func listing(_ folder: String) -> [String] {
        let base = url(folder).path
        let found = FileManager.default.enumerator(atPath: base)?.compactMap { $0 as? String } ?? []
        return found.sorted()
    }
}

func node(_ path: String, files: [String] = [], dirs: [DirNode] = []) -> DirNode {
    // Sorted by name, the way the scanner returns them.
    DirNode(path: path, files: files.sorted().map { FileEntry(name: $0, size: 1) }, dirs: dirs.sorted { $0.path < $1.path })
}

@Suite struct ClassifierTests {
    @Test func separatesShowsMovieFoldersAndLooseFiles() {
        let root = node("/lib", files: ["Arrival.2016.mkv", "notes.txt"], dirs: [
            node("/lib/Oppenheimer.2023.1080p", files: ["Oppenheimer.2023.1080p.mkv", "sample.txt"]),
            node("/lib/Some.Show.S01", files: ["Some.Show.S01E01.mkv", "Some.Show.S01E02.mkv"]),
            node("/lib/Other Show", dirs: [
                node("/lib/Other Show/Season 2", files: ["Other Show 01.mkv", "Other Show 02.mkv"]),
                node("/lib/Other Show/Extras", files: ["making-of.mkv"]),
            ]),
            node("/lib/docs", files: ["readme.md"]),
        ])
        let units = Classifier.units(in: root)
        #expect(units.map(\.path) == [
            "/lib/Arrival.2016.mkv", "/lib/Oppenheimer.2023.1080p", "/lib/Other Show", "/lib/Some.Show.S01",
        ])
        #expect(units.map(\.kind) == [.movie, .movie, .show, .show])
        #expect(units[0].looseFile != nil)
        #expect(units[1].query == ParsedName(title: "Oppenheimer", year: 2023))

        let other = units[2]
        #expect(other.videos.map(\.season) == [2, 2])
        #expect(other.videos.map(\.episode) == [1, 2])
        #expect(units[3].query.title == "Some Show")
    }

    @Test func pickedFolderIsAUnitOnlyWhenItHoldsOneTitle() {
        let single = node("/x/Movie.2020", files: ["Movie.2020.mkv"])
        #expect(Classifier.units(in: single).first?.isScanRoot == true)
        #expect(Classifier.units(in: single).first?.looseFile == nil)

        // Downloads with one video in it: the video is organized, the folder is left alone.
        let shared = Classifier.units(in: single, rootIsContainer: true)
        #expect(shared.count == 1)
        #expect(shared[0].looseFile?.name == "Movie.2020.mkv")
        #expect(shared[0].isScanRoot == false)
    }

    @Test func sequelsWithYearsAreMoviesNotEpisodes() {
        let root = node("/lib", files: ["Toy Story 1 (1995).mkv", "Toy Story 2 (1999).mkv", "Toy Story 3 (2010).mkv"])
        #expect(Classifier.units(in: root).map(\.kind) == [.movie, .movie, .movie])
    }

    @Test func chineseSeasonFolderKeepsItsLayout() {
        let unit = Classifier.units(in: node("/lib/IT狂人 第 1 季", files: ["IT狂人.S01E01.mkv", "IT狂人.S01E02.mkv"]))[0]
        #expect(unit.keepLayout)
        #expect(unit.query.title == "IT狂人")
    }
}

@Suite struct PlannerTests {
    let movie = TitleDetails(
        tmdbID: 872585, kind: .movie, title: "奥本海默", originalTitle: "Oppenheimer", year: 2023,
        posterURL: URL(string: "https://image.example/p.jpg"), backdropURL: URL(string: "https://image.example/b.jpg"))
    let show = TitleDetails(tmdbID: 7, kind: .show, title: "某剧", originalTitle: "Some Show", year: 2020)

    @Test func movieFolderIsRenamedAndFilledIn() {
        let unit = Classifier.units(in: node("/lib", dirs: [
            node("/lib/Oppenheimer.2023", files: [
                "Oppenheimer.2023.mkv", "Oppenheimer.2023.chs.srt", "Oppenheimer.2023-poster.jpg", "other.txt",
            ])
        ]))[0]
        let plan = Planner.plan(unit, details: movie) { _ in false }
        #expect(plan.conflict == nil)
        #expect(plan.targetPath == "/lib/奥本海默 (2023)/奥本海默 (2023).mkv")
        #expect(plan.operations == [
            .move(from: "/lib/Oppenheimer.2023/Oppenheimer.2023-poster.jpg", to: "/lib/Oppenheimer.2023/奥本海默 (2023)-poster.jpg"),
            .move(from: "/lib/Oppenheimer.2023/Oppenheimer.2023.chs.srt", to: "/lib/Oppenheimer.2023/奥本海默 (2023).chs.srt"),
            .move(from: "/lib/Oppenheimer.2023/Oppenheimer.2023.mkv", to: "/lib/Oppenheimer.2023/奥本海默 (2023).mkv"),
            .move(from: "/lib/Oppenheimer.2023", to: "/lib/奥本海默 (2023)"),
            .writeText(path: "/lib/奥本海默 (2023)/奥本海默 (2023).nfo", content: NFO.render(movie)),
            // The existing poster is kept; only the missing backdrop is fetched.
            .download(url: movie.backdropURL!, path: "/lib/奥本海默 (2023)/fanart.jpg"),
        ])
    }

    @Test func existingTargetFolderIsAConflict() {
        let unit = Classifier.units(in: node("/lib", dirs: [node("/lib/Oppenheimer.2023", files: ["a.mkv"])]))[0]
        let plan = Planner.plan(unit, details: movie) { $0 == "/lib/奥本海默 (2023)" }
        #expect(plan.conflict != nil)
        #expect(plan.operations.isEmpty)
    }

    @Test func organizedUnitsNeedNothing() {
        let done = Classifier.units(in: node("/lib/奥本海默 (2023)", files: ["奥本海默 (2023).mkv", "奥本海默 (2023).nfo", "poster.jpg"]))[0]
        #expect(Planner.isOrganized(done))
        let missingPoster = Classifier.units(in: node("/lib/奥本海默 (2023)", files: ["奥本海默 (2023).mkv", "奥本海默 (2023).nfo"]))[0]
        #expect(!Planner.isOrganized(missingPoster))
        // Named correctly already: only the poster and backdrop are added.
        let plan = Planner.plan(missingPoster, details: movie) { _ in true }
        #expect(plan.conflict == nil)
        #expect(plan.operations.count == 2)
    }

    @Test func episodesMoveIntoSeasonFolders() {
        let unit = Classifier.units(in: node("/lib", dirs: [
            node("/lib/Some.Show", dirs: [
                node("/lib/Some.Show/S01", files: ["Some.Show.S01E01.mkv", "Some.Show.S01E01.ass", "Some.Show.S01E02.mkv"]),
                node("/lib/Some.Show/Season 02", files: ["Some.Show.S02E01.mkv", "bonus.mkv"]),
            ])
        ]))[0]
        let episodes = [EpisodeInfo(season: 1, episode: 1, title: "开端"), EpisodeInfo(season: 1, episode: 2, title: "第 2 集")]
        let plan = Planner.plan(unit, details: show, episodes: episodes) { _ in false }
        #expect(plan.operations == [
            .move(from: "/lib/Some.Show/S01", to: "/lib/Some.Show/Season 01"),
            .move(from: "/lib/Some.Show/Season 01/Some.Show.S01E01.ass", to: "/lib/Some.Show/Season 01/某剧 - S01E01 - 开端.ass"),
            .move(from: "/lib/Some.Show/Season 01/Some.Show.S01E01.mkv", to: "/lib/Some.Show/Season 01/某剧 - S01E01 - 开端.mkv"),
            .move(from: "/lib/Some.Show/Season 01/Some.Show.S01E02.mkv", to: "/lib/Some.Show/Season 01/某剧 - S01E02.mkv"),
            .move(from: "/lib/Some.Show/Season 02/Some.Show.S02E01.mkv", to: "/lib/Some.Show/Season 02/某剧 - S02E01.mkv"),
            .move(from: "/lib/Some.Show", to: "/lib/某剧 (2020)"),
            .writeText(path: "/lib/某剧 (2020)/tvshow.nfo", content: NFO.render(show)),
        ])
        #expect(plan.notes == ["1 个视频没有识别出集数，保持原样"])
    }

    @Test func seasonPostersAndEpisodeStillsFillGaps() {
        let unit = Classifier.units(in: node("/lib", dirs: [
            node("/lib/Some.Show", files: ["season02-poster.jpg"], dirs: [
                node("/lib/Some.Show/S01", files: ["Some.Show.S01E01.mkv", "Some.Show.S01E01-thumb.jpg", "Some.Show.S01E02.mkv"]),
                node("/lib/Some.Show/Season 02", files: ["Some.Show.S02E01.mkv"]),
            ])
        ]))[0]
        let poster = URL(string: "https://image.example/s.jpg")!
        let still = URL(string: "https://image.example/e.png")!
        let episodes = [
            EpisodeInfo(season: 1, episode: 1, title: "开端", stillURL: still, seasonPosterURL: poster),
            EpisodeInfo(season: 1, episode: 2, title: "回声", stillURL: still, seasonPosterURL: poster),
            EpisodeInfo(season: 2, episode: 1, title: "归来", seasonPosterURL: poster),
        ]
        let plan = Planner.plan(unit, details: show, episodes: episodes) { _ in false }
        let downloads = plan.operations.filter { if case .download = $0 { true } else { false } }
        #expect(downloads == [
            .download(url: poster, path: "/lib/某剧 (2020)/season01-poster.jpg"),
            .download(url: still, path: "/lib/某剧 (2020)/Season 01/某剧 - S01E02 - 回声-thumb.png"),
        ])
        #expect(plan.operations.contains(.move(
            from: "/lib/Some.Show/Season 01/Some.Show.S01E01-thumb.jpg",
            to: "/lib/Some.Show/Season 01/某剧 - S01E01 - 开端-thumb.jpg")))
        #expect(plan.operations.last == downloads.last)
    }

    @Test func settledShowsOnlyGetMissingArtwork() {
        let poster = URL(string: "https://image.example/s.jpg")!
        let still = URL(string: "https://image.example/e.jpg")!
        let episodes = [
            EpisodeInfo(season: 1, episode: 1, title: "换了标题", stillURL: still, seasonPosterURL: poster),
            EpisodeInfo(season: 1, episode: 2, title: "回声", stillURL: still, seasonPosterURL: poster),
        ]
        // Already organized under a name TMDB no longer uses: nothing is renamed.
        let settled = Classifier.units(in: node("/lib", dirs: [
            node("/lib/旧名 (2020)", files: ["tvshow.nfo", "poster.jpg"], dirs: [
                node("/lib/旧名 (2020)/Season 01", files: [
                    "旧名 - S01E01 - 开端.mkv", "旧名 - S01E01 - 开端-thumb.jpg", "旧名 - S01E02 - 回声.mkv",
                ])
            ])
        ]))[0]
        #expect(!Planner.isOrganized(settled))
        #expect(Planner.plan(settled, details: show, episodes: episodes) { _ in false }.operations == [
            .download(url: poster, path: "/lib/旧名 (2020)/season01-poster.jpg"),
            .download(url: still, path: "/lib/旧名 (2020)/Season 01/旧名 - S01E02 - 回声-thumb.jpg"),
        ])
        // TMDB has nothing to add: the plan is empty, so the unit counts as done.
        #expect(Planner.plan(settled, details: show, episodes: []) { _ in false }.operations.isEmpty)

        let complete = Classifier.units(in: node("/lib", dirs: [
            node("/lib/某剧 (2020)", files: ["tvshow.nfo", "poster.jpg", "season01-poster.jpg"], dirs: [
                node("/lib/某剧 (2020)/Season 01", files: ["某剧 - S01E01 - 开端.mkv", "某剧 - S01E01 - 开端-thumb.jpg"])
            ])
        ]))[0]
        #expect(Planner.isOrganized(complete))

        // A kept season folder: stills next to the files as they are named, no season poster.
        let kept = Classifier.units(in: node("/lib/IT狂人 第 1 季", files: ["IT狂人.S01E01.mkv", "tvshow.nfo", "poster.jpg"]))[0]
        #expect(Planner.plan(kept, details: show, episodes: episodes) { _ in false }.operations == [
            .download(url: still, path: "/lib/IT狂人 第 1 季/IT狂人.S01E01-thumb.jpg")
        ])
    }

    @Test func keptSeasonFolderOnlyGetsMetadata() {
        let unit = Classifier.units(in: node("/lib/IT狂人 第 1 季", files: ["IT狂人.S01E01.mkv", "IT狂人.S01E02.mkv"]))[0]
        let plan = Planner.plan(unit, details: show) { _ in false }
        #expect(plan.operations == [.writeText(path: "/lib/IT狂人 第 1 季/tvshow.nfo", content: NFO.render(show))])
    }
}

@Suite struct KindTests {
    let provider = FakeProvider(
        titles: ["不良执念清除师": TitleDetails(tmdbID: 7, kind: .show, title: "不良执念清除师", originalTitle: "不良執念清除師", year: 2023)],
        episodes: [EpisodeInfo(season: 1, episode: 1, title: "第 1 集")])

    @Test func aShowThatLooksLikeAMovieIsFoundAndOfferedAsAShow() async throws {
        let unit = Classifier.units(in: node("/lib", dirs: [node("/lib/不良执念清除师", files: ["不良执念清除师.EP01.mkv"])]))[0]
        #expect(unit.kind == .movie)
        let organizer = Organizer(provider: provider) { _ in false }
        #expect(try await organizer.search("不良执念清除师", kind: .movie).map(\.kind) == [.show])

        let plan = await organizer.resolve(unit)
        #expect(plan.unit.kind == .show)
        #expect(plan.unit.id == unit.id)
        #expect(plan.status == .uncertain)
        #expect(plan.operations.contains(.writeText(path: "/lib/不良执念清除师 (2023)/tvshow.nfo", content: NFO.render(provider.titles["不良执念清除师"]!))))
    }

    @Test func aLooseFileCannotBecomeAShow() async {
        let unit = Classifier.units(in: node("/lib", files: ["不良执念清除师.mkv", "Other.2020.mkv"]), rootIsContainer: true)[0]
        let pick = Candidate(id: 7, kind: .show, title: "不良执念清除师", originalTitle: "", year: 2023)
        let plan = await Organizer(provider: provider) { _ in false }.resolve(unit, choice: pick)
        #expect(plan.status == .conflict("这里的文件没法按剧集整理"))
        #expect(plan.operations.isEmpty)
    }
}

@Suite struct PathAfterRunTests {
    @Test func followsFileAndFolderMovesInOrder() {
        let unit = Classifier.units(in: node("/lib", dirs: [node("/lib/Old.2020", files: ["Old.2020.mkv"])]))[0]
        let plan = UnitPlan(unit: unit, status: .ready, operations: [
            .move(from: "/lib/Old.2020/Old.2020.mkv", to: "/lib/Old.2020/新 (2020).mkv"),
            .move(from: "/lib/Old.2020", to: "/lib/新 (2020)"),
            .writeText(path: "/lib/新 (2020)/新 (2020).nfo", content: ""),
        ])
        #expect(plan.pathAfterRun("/lib/Old.2020/Old.2020.mkv") == "/lib/新 (2020)/新 (2020).mkv")
        #expect(plan.pathAfterRun("/lib/Old.2020") == "/lib/新 (2020)")
        // A sibling whose name only starts the same is not inside the moved folder.
        #expect(plan.pathAfterRun("/lib/Old.2020x/a.mkv") == "/lib/Old.2020x/a.mkv")
    }
}

private struct FakeAdvisor: Advisor {
    var advice: Advice
    func advise(_ request: AdviceRequest) async throws -> Advice { advice }
}

@Suite struct LooseEpisodeTests {
    let provider = FakeProvider(titles: [
        "Some Show": TitleDetails(tmdbID: 3, kind: .show, title: "某剧", originalTitle: "Some Show", year: 2020)
    ])
    let shared = node("/dl", files: ["Some.Show.S02E04.mkv", "Some.Show.S02E04.zh.srt", "Some.Show.S02E05.mkv", "A.Film.2019.mkv"])

    @Test func aLoneFileThatNamesItsEpisodeIsAnEpisode() {
        let units = Classifier.units(in: shared, rootIsContainer: true)
        #expect(units.map(\.kind) == [.movie, .show, .show])
        let episode = units[1]
        #expect(episode.looseFile?.name == "Some.Show.S02E04.mkv")
        #expect(episode.videos.map(\.episode) == [4])
        #expect(episode.node.files.map(\.name) == ["Some.Show.S02E04.mkv", "Some.Show.S02E04.zh.srt"])
        // The user's word still wins.
        #expect(Classifier.units(in: shared, rootIsContainer: true, forced: ["/dl": .movie]).allSatisfy { $0.kind == .movie })
    }

    @Test func itGoesIntoANewFolderOfItsShow() async {
        let episode = Classifier.units(in: shared, rootIsContainer: true)[1]
        let plan = await Organizer(provider: provider, exists: { _ in false }).resolve(episode)
        #expect(plan.status == .ready)
        #expect(plan.targetPath == "/dl/某剧 (2020)")
        #expect(Array(plan.operations.prefix(4)) == [
            .createDirectory("/dl/某剧 (2020)"),
            .createDirectory("/dl/某剧 (2020)/Season 02"),
            .move(from: "/dl/Some.Show.S02E04.mkv", to: "/dl/某剧 (2020)/Season 02/某剧 - S02E04.mkv"),
            .move(from: "/dl/Some.Show.S02E04.zh.srt", to: "/dl/某剧 (2020)/Season 02/某剧 - S02E04.zh.srt"),
        ])
        // The shared folder is never removed, and nothing else in it is touched.
        #expect(!plan.operations.contains(.removeEmptyDirectory("/dl")))
        #expect(!plan.operations.contains { if case .move(let from, _) = $0 { from.contains("Film") || from.contains("E05") } else { false } })
    }

    @Test func itJoinsTheFolderThatIsAlreadyThereAndWaitsForAYes() async {
        let existing = node("/dl/某剧 (2020)", files: ["tvshow.nfo", "poster.jpg"], dirs: [
            node("/dl/某剧 (2020)/Season 01", files: ["某剧 - S01E01.mkv"])
        ])
        let organizer = Organizer(
            provider: provider, exists: { $0 == "/dl/某剧 (2020)" }, scan: { $0 == "/dl/某剧 (2020)" ? existing : nil })
        let episode = Classifier.units(in: shared, rootIsContainer: true)[1]
        let plan = await organizer.resolve(episode)
        #expect(plan.status == .uncertain)
        #expect(plan.notes.contains("并入已有的「某剧 (2020)」"))
        #expect(plan.operations.contains(.move(from: "/dl/Some.Show.S02E04.mkv", to: "/dl/某剧 (2020)/Season 02/某剧 - S02E04.mkv")))
        #expect(!plan.operations.contains(.createDirectory("/dl/某剧 (2020)")))
    }

    @Test func aFolderThatCannotBeReadIsSaidSoAndItsEpisodesKeepTheirNames() async {
        let episode = Classifier.units(in: shared, rootIsContainer: true)[1]
        // There, but it cannot be listed.
        let blind = Organizer(provider: provider, exists: { $0 == "/dl/某剧 (2020)" }, scan: { _ in nil })
        let blocked = await blind.resolve(episode)
        #expect({ if case .conflict(let why) = blocked.status { why.hasPrefix("已有的「某剧 (2020)」读不出来") } else { false } }())
        #expect(blocked.operations.isEmpty)

        // Readable: what is in order there is not renamed, whatever TMDB calls it today.
        let existing = node("/dl/某剧 (2020)", files: ["tvshow.nfo", "poster.jpg"], dirs: [
            node("/dl/某剧 (2020)/Season 01", files: ["某剧 - S01E01 - 旧标题.mkv"])
        ])
        let organizer = Organizer(
            provider: provider, exists: { $0 == "/dl/某剧 (2020)" }, scan: { $0 == "/dl/某剧 (2020)" ? existing : nil })
        let plan = await organizer.resolve(episode)
        #expect(!plan.operations.contains { if case .move(let from, _) = $0 { from.contains("旧标题") } else { false } })
    }

    @Test func aMergedGuessIsAskedAboutOnceAndMovesTogether() async {
        // The search finds two shows by this name and guesses the first; the files are the second.
        struct Twins: MetadataProvider {
            func search(_ query: String, year: Int?, kind: MediaKind) async throws -> [Candidate] {
                guard kind == .show else { return [] }
                return [Candidate(id: 1, kind: .show, title: "别的剧", year: 2024), Candidate(id: 2, kind: .show, title: "某剧", year: 2016)]
            }
            func details(id: Int, kind: MediaKind) async throws -> TitleDetails {
                TitleDetails(tmdbID: id, kind: .show, title: id == 1 ? "别的剧" : "某剧", originalTitle: "", year: id == 1 ? 2024 : 2016)
            }
            func episodes(showID: Int, season: Int) async throws -> [EpisodeInfo] { [] }
        }
        let existing = node("/dl/某剧 (2016)", files: ["tvshow.nfo", "poster.jpg"], dirs: [
            node("/dl/某剧 (2016)/Season 01", files: ["某剧 - S01E01 - 开端.mkv"])
        ])
        let tree = node("/dl", files: ["Some.Show.S02E04.mkv", "Some.Show.S02E05.mkv"], dirs: [
            node("/dl/Some.Show.S02E01-03", files: ["Some.Show.S02E01.mkv", "Some.Show.S02E02.mkv"])
        ])
        let advisor = FakeAdvisor(advice: Advice(tmdbID: 2, reason: "是 2016 年那部的第二季"))
        let organizer = Organizer(
            provider: Twins(), advisor: advisor, exists: { $0 == "/dl/某剧 (2016)" }, scan: { $0 == "/dl/某剧 (2016)" ? existing : nil })
        var plans: [UnitPlan] = []
        for unit in Classifier.units(in: tree, rootIsContainer: true) { plans.append(await organizer.resolve(unit)) }
        #expect(plans.allSatisfy { $0.match?.id == 1 && $0.guessed })

        let merged = await organizer.merge(organizer.mergeGroups(plans)[0])!
        #expect(merged.wantsAdvice)
        #expect(AdviceRequest(merged).fileNames.count == 4)

        let advised = await organizer.advise(merged)
        #expect(advised.id == merged.id)
        #expect(advised.match?.id == 2)
        #expect(advised.status == .uncertain)
        #expect(advised.unit.node.path == "/dl/某剧 (2016)")
        #expect(advised.mergedFrom.count == 3)
        #expect(advised.operations.contains(.move(from: "/dl/Some.Show.S02E04.mkv", to: "/dl/某剧 (2016)/Season 02/某剧 - S02E04.mkv")))
        #expect(!advised.wantsAdvice)
    }

    @Test func looseEpisodesAndAFolderOfTheSameShowBecomeOne() async {
        let tree = node("/dl", files: ["Some.Show.S02E04.mkv", "Some.Show.S02E05.mkv"], dirs: [
            node("/dl/Some.Show.S02E01-03", files: ["Some.Show.S02E01.mkv", "Some.Show.S02E02.mkv"])
        ])
        let organizer = Organizer(provider: provider, exists: { _ in false })
        var plans: [UnitPlan] = []
        for unit in Classifier.units(in: tree, rootIsContainer: true) { plans.append(await organizer.resolve(unit)) }
        #expect(plans.count == 3)
        let groups = organizer.mergeGroups(plans)
        #expect(groups.map(\.count) == [3])
        let merged = await organizer.merge(groups[0])
        #expect(merged?.status == .uncertain)
        let moves = merged?.operations.compactMap { operation -> String? in
            if case .move(_, let to) = operation { return to } else { return nil }
        }
        // The folder is the home; the loose files move in, then it takes the show's name.
        #expect(moves?.contains("/dl/Some.Show.S02E01-03/Season 02/某剧 - S02E04.mkv") == true)
        #expect(moves?.contains("/dl/Some.Show.S02E01-03/Season 02/某剧 - S02E05.mkv") == true)
        #expect(moves?.last == "/dl/某剧 (2020)")
        #expect(merged?.operations.contains(.removeEmptyDirectory("/dl")) == false)
    }
}

@Suite struct SeasonPackTests {
    static let outer = "/tv/【最新电影下载，尽在2kandy.com】屌丝男士1-4季全.Diors.Man.S01-S04.HDTV.1080P.国语中字"
    static func season(_ n: Int, _ files: [String]) -> DirNode {
        node("\(outer)/【最新电影下载，尽在2kandy.com】屌丝男士\(n)季全.Diors.Man.S0\(n).HDTV.1080P.国语中字", files: files)
    }
    let pack = node(outer, files: ["AC43.torrent"], dirs: [
        season(1, ["【最新电影下载，尽在2kandy.com】屌丝男士第1季.第1集.Diors.Man.S01.E01.1080P..mp4", "【最新电影下载，尽在2kandy.com】屌丝男士第1季.第2集.Diors.Man.S01.E02.1080P..mp4"]),
        season(2, ["【最新电影下载，尽在2kandy.com】屌丝男士第2季.第1集.Diors.Man.S02.E01.1080P..mp4", "【最新电影下载，尽在2kandy.com】屌丝男士第2季.第2集.Diors.Man.S02.E02.1080P..mp4"]),
    ])

    @Test func aFolderThatWrapsOneShowsSeasonsIsTheShow() async {
        let units = Classifier.units(in: pack)
        #expect(units.count == 1)
        #expect(units[0].node.path == Self.outer)
        #expect(units[0].videos.map(\.season) == [1, 1, 2, 2])

        let title = units[0].query.title
        let provider = FakeProvider(titles: [title: TitleDetails(tmdbID: 9, kind: .show, title: "屌丝男士", originalTitle: "", year: 2012)])
        let plan = await Organizer(provider: provider, exists: { _ in false }).resolve(units[0])
        // The wrapper itself takes the show's name: nothing is left one level down.
        #expect(plan.operations.contains(.move(from: Self.outer, to: "/tv/屌丝男士 (2012)")))
        #expect(plan.operations.contains(.createDirectory("\(Self.outer)/Season 01")))
        #expect(plan.operations.filter { if case .removeEmptyDirectory = $0 { true } else { false } }.count == 2)
    }

    @Test func aFolderNamedForSomethingElseOnlyHoldsThem() {
        let shelf = node("/tv/新下载", dirs: [
            node("/tv/新下载/Some.Show.S01", files: ["Some.Show.S01E01.mkv", "Some.Show.S01E02.mkv"]),
            node("/tv/新下载/Some.Show.S02", files: ["Some.Show.S02E01.mkv", "Some.Show.S02E02.mkv"]),
        ])
        #expect(Classifier.units(in: shelf).count == 2)
    }
}

@Suite struct OwnRecordTests {
    @Test func anOrganizedFolderIsLookedUpByItsOwnID() async {
        // A search by the folder's name would land on the 2020 title; its NFO says 77.
        let provider = FakeProvider(titles: [
            "旧名": TitleDetails(tmdbID: 5, kind: .show, title: "旧名", originalTitle: "", year: 2020),
            "别的": TitleDetails(tmdbID: 77, kind: .show, title: "它自己", originalTitle: "", year: 2020),
        ])
        let settled = Classifier.units(in: node("/lib", dirs: [
            node("/lib/旧名 (2020)", files: ["tvshow.nfo", "poster.jpg"], dirs: [
                node("/lib/旧名 (2020)/Season 01", files: ["旧名 - S01E01 - 开端.mkv"])
            ])
        ]))[0]
        let own = await Organizer(provider: provider, exists: { _ in false }, localID: { _ in 77 }).resolve(settled)
        #expect(own.match?.id == 77)
        let none = await Organizer(provider: provider, exists: { _ in false }, localID: { _ in nil }).resolve(settled)
        #expect(none.match?.id == 5)
    }

    @Test func theSameNamesAreAskedAboutOnce() async throws {
        final class Counter: @unchecked Sendable { var calls = 0 }
        struct Counting: Advisor {
            let counter: Counter
            func advise(_ request: AdviceRequest) async throws -> Advice {
                counter.calls += 1
                return Advice(title: "某剧", reason: "看文件名")
            }
        }
        let counter = Counter()
        let advisor = RememberingAdvisor(Counting(counter: counter), memory: AdviceMemory())
        let unit = Classifier.units(in: node("/lib", dirs: [node("/lib/x", files: ["x.S01E01.mkv"])]))[0]
        let request = AdviceRequest(UnitPlan(unit: unit, status: .unmatched))
        _ = try await advisor.advise(request)
        let again = try await advisor.advise(request)
        #expect(counter.calls == 1)
        #expect(again.reason == "看文件名")
    }
}

@Suite struct AdvisorTests {
    let provider = FakeProvider(
        titles: [
            "Some Show": TitleDetails(tmdbID: 3, kind: .show, title: "某剧", originalTitle: "Some Show", year: 2020),
            "Dark": TitleDetails(tmdbID: 9, kind: .show, title: "暗黑", originalTitle: "Dark", year: 2017),
        ],
        episodes: [])

    private func unmatched() async -> UnitPlan {
        let unit = Classifier.units(in: node("/lib", dirs: [node("/lib/dk.s01.x265", files: ["dk.s01e01.mkv"])]))[0]
        return await Organizer(provider: provider) { _ in false }.resolve(unit)
    }

    @Test func aSuggestedTitleIsLookedUpAndStillNeedsConfirming() async {
        let plan = await unmatched()
        #expect(plan.status == .unmatched)
        let advisor = FakeAdvisor(advice: Advice(title: "Dark", year: 2017, reason: "dk 是 Dark 的缩写"))
        let advised = await Organizer(provider: provider, advisor: advisor) { _ in false }.advise(plan)
        #expect(advised.match?.id == 9)
        #expect(advised.status == .uncertain)
        #expect(advised.advice?.reason == "dk 是 Dark 的缩写")
        #expect(advised.advice?.pickedMatch == true)
        #expect(!advised.operations.isEmpty)
        #expect(!advised.wantsAdvice)
    }

    @Test func aTitleThatFitsSeveralIsNotAPick() async {
        struct Twins: MetadataProvider {
            func search(_ query: String, year: Int?, kind: MediaKind) async throws -> [Candidate] {
                guard query == "Some Show", kind == .show else { return [] }
                return [2020, 2011].map {
                    Candidate(id: $0, kind: .show, title: "某剧", originalTitle: "Some Show", year: $0)
                }
            }
            func details(id: Int, kind: MediaKind) async throws -> TitleDetails {
                TitleDetails(tmdbID: id, kind: .show, title: "某剧", originalTitle: "Some Show", year: id)
            }
            func episodes(showID: Int, season: Int) async throws -> [EpisodeInfo] { [] }
        }
        let unit = Classifier.units(in: node("/lib", dirs: [node("/lib/Some Show", files: ["Some.Show.S01E01.mkv"])]))[0]
        let plan = await Organizer(provider: Twins()) { _ in false }.resolve(unit)
        #expect(plan.status == .uncertain)

        // The agent names no candidate and only repeats the title: that settles nothing.
        let unsure = FakeAdvisor(advice: Advice(title: "Some Show", reason: "分不清是哪一年的"))
        let advised = await Organizer(provider: Twins(), advisor: unsure) { _ in false }.advise(plan)
        #expect(advised.advice?.pickedMatch == false)
        #expect(advised.advice?.reason == "分不清是哪一年的")
        #expect(advised.match?.id == plan.match?.id)
        #expect(!advised.wantsAdvice)

        // Naming one of the candidates is a pick.
        let sure = FakeAdvisor(advice: Advice(tmdbID: 2011, title: "Some Show", reason: "是 2011 年的"))
        let picked = await Organizer(provider: Twins(), advisor: sure) { _ in false }.advise(plan)
        #expect(picked.advice?.pickedMatch == true)
        #expect(picked.match?.id == 2011)
    }

    @Test func anUnknownTitleOrAFailureLeavesThePlanAlone() async {
        let plan = await unmatched()
        let lost = await Organizer(provider: provider, advisor: FakeAdvisor(advice: Advice(tmdbID: 404, title: "Nothing Like It")))
            { _ in false }.advise(plan)
        #expect(lost.status == .unmatched)
        #expect(lost.operations.isEmpty)

        struct Broken: Advisor {
            func advise(_ request: AdviceRequest) async throws -> Advice { throw AdvisorError.failed("连不上") }
        }
        let failed = await Organizer(provider: provider, advisor: Broken()) { _ in false }.advise(plan)
        #expect(failed.status == .unmatched)
        #expect(failed.advice?.isError == true)
    }

    @Test func readsTheAnswerOutOfAChatReply() throws {
        func reply(_ content: String) -> Data {
            try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": content]]]])
        }
        let plain = #"{"tmdb_id":null,"title":"Dark","year":2017,"reason":"缩写"}"#
        #expect(try ChatAdvisor.parse(reply(plain)) == Advice(title: "Dark", year: 2017, reason: "缩写"))
        let fenced = "好的：\n```json\n{\"tmdb_id\":9,\"title\":\"Dark\",\"year\":null,\"reason\":\"\"}\n```"
        #expect(try ChatAdvisor.parse(reply(fenced)) == Advice(tmdbID: 9, title: "Dark"))
        #expect(throws: AdvisorError.failed("bad key")) { try ChatAdvisor.parse(Data(#"{"error":{"message":"bad key"}}"#.utf8)) }
        #expect(throws: AdvisorError.unreadable) { try ChatAdvisor.parse(reply("我不知道")) }
        #expect(throws: AdvisorError.unreadable) { try ChatAdvisor.parse(Data("not json".utf8)) }
    }

    @Test func theServiceOnlyGetsNames() async throws {
        let plan = await unmatched()
        let seen = Seen()
        let service = AIService(endpoint: "https://ai.example/v1/", model: "some-model", key: "secret")
        let advisor = ChatAdvisor(service) { request in
            await seen.set(request)
            let body = #"{"choices":[{"message":{"content":"{\"tmdb_id\":null,\"title\":\"\",\"year\":null,\"reason\":\"看不出来\"}"}}]}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(try await advisor.advise(AdviceRequest(plan)).reason == "看不出来")
        let request = try #require(await seen.request)
        #expect(request.url?.absoluteString == "https://ai.example/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        let sent = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(sent["model"] as? String == "some-model")
        let prompt = try #require((sent["messages"] as? [[String: Any]])?.first?["content"] as? String)
        #expect(prompt.contains("dk.s01e01.mkv"))
        #expect(!prompt.contains("/lib"))
    }

    @Test func aRefusalSaysWhatIsWrongAndABadAddressIsNotCalled() async throws {
        let refusing = ChatAdvisor(AIService(endpoint: "https://ai.example", model: "m", key: "k")) { request in
            (Data(#"{"error":{"message":"Invalid API key"}}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: AdvisorError.failed("AI 服务不认这个密钥：Invalid API key")) { try await refusing.check() }
        #expect(AIService(endpoint: "ai.example", model: "m").url == nil)
        #expect(AIService(endpoint: "https://ai.example", model: "").url == nil)
        #expect(AIService(endpoint: "http://localhost:11434/v1", model: "m").url?.absoluteString == "http://localhost:11434/v1/chat/completions")
    }
}

private actor Seen {
    var request: URLRequest?
    func set(_ value: URLRequest) { request = value }
}

@Suite struct ExecutorTests {
    let provider = FakeProvider(
        titles: [
            "Oppenheimer": TitleDetails(
                tmdbID: 1, kind: .movie, title: "奥本海默", originalTitle: "Oppenheimer", year: 2023,
                posterURL: URL(string: "https://image.example/p1.jpg"), backdropURL: URL(string: "https://image.example/b1.jpg")),
            "Arrival": TitleDetails(tmdbID: 2, kind: .movie, title: "降临", originalTitle: "Arrival", year: 2016),
            "Some Show": TitleDetails(tmdbID: 3, kind: .show, title: "某剧", originalTitle: "Some Show", year: 2020),
        ],
        episodes: [EpisodeInfo(season: 1, episode: 1, title: "开端")])

    @Test func organizesARealFolderAndUndoesIt() async throws {
        let box = try Sandbox()
        try box.add("lib/Oppenheimer.2023.1080p.BluRay.x264-GRP/Oppenheimer.2023.1080p.BluRay.x264-GRP.mkv")
        try box.add("lib/Oppenheimer.2023.1080p.BluRay.x264-GRP/Oppenheimer.2023.1080p.BluRay.x264-GRP.chs.srt")
        try box.add("lib/Oppenheimer.2023.1080p.BluRay.x264-GRP/readme.txt")
        try box.add("lib/Arrival.2016.mkv")
        try box.add("lib/Arrival.2016.zh.srt")
        try box.add("lib/Some.Show.S01/Some.Show.S01E01.1080p.mkv")
        try box.add("lib/Some.Show.S01/Some.Show.S01E02.1080p.mkv")
        try box.add("lib/Some.Show.S01/Some.Show.S01E02.1080p.ass")
        try box.add("lib/暗黑 (2017)/Season 01/暗黑 - S01E01 - 秘密.mkv")
        try box.add("lib/暗黑 (2017)/tvshow.nfo")
        try box.add("lib/暗黑 (2017)/poster.jpg")
        let before = box.listing("lib")

        let units = Classifier.units(in: try Scanner.scan(box.url("lib")))
        #expect(units.count == 4)

        let organizer = Organizer(provider: provider)
        var plans: [UnitPlan] = []
        for unit in units {
            let initial = Organizer.initialPlan(unit)
            plans.append(initial.status == .done ? initial : await organizer.resolve(unit))
        }
        // 暗黑 is in order and unknown to the fake: it stays done rather than unmatched.
        let statuses = Dictionary(uniqueKeysWithValues: plans.map { ($0.unit.node.name + ($0.unit.looseFile?.name ?? ""), $0.status) })
        #expect(statuses == [
            "libArrival.2016.mkv": .ready, "Oppenheimer.2023.1080p.BluRay.x264-GRP": .ready,
            "Some.Show.S01": .ready, "暗黑 (2017)": .done,
        ])

        let trashed = box.url("trash")
        try FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: true)
        let executor = Executor(
            store: JournalStore(directory: box.url("journal")),
            fetch: { _ in Data("image".utf8) },
            trash: { try FileManager.default.moveItem(at: $0, to: trashed.appendingPathComponent(UUID().uuidString)) })

        let run = await executor.run(plans.filter(\.isExecutable), root: box.url("lib").path)
        #expect(run.results.filter { !$0.succeeded }.isEmpty)
        #expect(run.results.flatMap(\.warnings).isEmpty)
        #expect(box.listing("lib") == [
            "某剧 (2020)",
            "某剧 (2020)/Season 01",
            "某剧 (2020)/Season 01/某剧 - S01E01 - 开端.mkv",
            "某剧 (2020)/Season 01/某剧 - S01E02.ass",
            "某剧 (2020)/Season 01/某剧 - S01E02.mkv",
            "某剧 (2020)/tvshow.nfo",
            "奥本海默 (2023)",
            "奥本海默 (2023)/fanart.jpg",
            "奥本海默 (2023)/poster.jpg",
            "奥本海默 (2023)/readme.txt",
            "奥本海默 (2023)/奥本海默 (2023).chs.srt",
            "奥本海默 (2023)/奥本海默 (2023).mkv",
            "奥本海默 (2023)/奥本海默 (2023).nfo",
            "暗黑 (2017)",
            "暗黑 (2017)/Season 01",
            "暗黑 (2017)/Season 01/暗黑 - S01E01 - 秘密.mkv",
            "暗黑 (2017)/poster.jpg",
            "暗黑 (2017)/tvshow.nfo",
            "降临 (2016)",
            "降临 (2016)/降临 (2016).mkv",
            "降临 (2016)/降临 (2016).nfo",
            "降临 (2016)/降临 (2016).zh.srt",
        ].sorted())
        let nfo = try String(contentsOf: box.url("lib/降临 (2016)/降临 (2016).nfo"), encoding: .utf8)
        #expect(nfo.contains("<tmdbid>2</tmdbid>"))

        // A second scan finds everything in place.
        let again = Classifier.units(in: try Scanner.scan(box.url("lib")))
        #expect(again.count == 4)
        // The fake has no artwork: two still lack a poster, and 暗黑 lacks its episode still.
        #expect(Set(again.filter { !Planner.isOrganized($0) }.map(\.node.name)) == ["降临 (2016)", "某剧 (2020)", "暗黑 (2017)"])

        let store = JournalStore(directory: box.url("journal"))
        let journal = try #require(store.latest())
        #expect(journal.id == run.journal.id)
        let undo = executor.undo(journal)
        #expect(undo.problems.isEmpty)
        #expect(box.listing("lib") == before)
        #expect(store.latest()?.undone == true)
    }

    @Test func neverOverwritesAndReportsTheFailure() async throws {
        let box = try Sandbox()
        try box.add("lib/a.mkv", "source")
        try box.add("lib/b.mkv", "existing")
        let unit = Classifier.units(in: try Scanner.scan(box.url("lib")), rootIsContainer: true)[0]
        let lib = box.url("lib").path
        let plan = UnitPlan(unit: unit, status: .ready, operations: [.move(from: "\(lib)/a.mkv", to: "\(lib)/b.mkv")])

        let executor = Executor(store: JournalStore(directory: box.url("journal")), fetch: { _ in Data() })
        let run = await executor.run([plan], root: lib)
        #expect(run.results[0].error != nil)
        #expect(run.journal.entries.isEmpty)
        #expect(try String(contentsOf: box.url("lib/b.mkv"), encoding: .utf8) == "existing")
        #expect(try String(contentsOf: box.url("lib/a.mkv"), encoding: .utf8) == "source")
    }

    @Test func undoLeavesChangedItemsAlone() async throws {
        let box = try Sandbox()
        try box.add("lib/a.mkv")
        let lib = box.url("lib").path
        let unit = Classifier.units(in: try Scanner.scan(box.url("lib")), rootIsContainer: true)[0]
        let plan = UnitPlan(unit: unit, status: .ready, operations: [.move(from: "\(lib)/a.mkv", to: "\(lib)/b.mkv")])
        let executor = Executor(store: JournalStore(directory: box.url("journal")), fetch: { _ in Data() })
        let run = await executor.run([plan], root: lib)

        // Someone put a new file where the old one was: undo must not replace it.
        try box.add("lib/a.mkv", "new")
        let undo = executor.undo(run.journal)
        #expect(undo.problems.count == 1)
        #expect(try String(contentsOf: box.url("lib/a.mkv"), encoding: .utf8) == "new")
        #expect(FileManager.default.fileExists(atPath: "\(lib)/b.mkv"))
    }
}

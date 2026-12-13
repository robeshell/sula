import Foundation
import Testing

@testable import SulaKit

@Suite struct AbsoluteNumberingTests {
    private func videos(season: Int, _ numbers: ClosedRange<Int>) -> [VideoFile] {
        numbers.map { VideoFile(dir: "/a", name: "\($0).mkv", season: season, episode: $0) }
    }

    private func places(_ videos: [VideoFile]) -> [String] {
        videos.map { "\($0.season ?? -1)x\($0.episode ?? -1)" }
    }

    @Test func numbersPastASeasonCountOnIntoTheNext() {
        let run = AbsoluteNumbering.renumber(videos(season: 1, 12...14), seasons: [0: 2, 1: 12, 2: 12])
        #expect(places(run) == ["1x12", "2x1", "2x2"])
        #expect(run.map(\.absoluteEpisode) == [12, 13, 14])
        #expect(
            AbsoluteNumbering.note(run)
                == "文件按总集数编号，按 TMDB 每季集数换算：总第 12 集是第 1 季第 12 集；总第 13–14 集是第 2 季第 1–2 集")
        // Already turned: nothing changes a second time.
        #expect(places(AbsoluteNumbering.renumber(run, seasons: [1: 12, 2: 12])) == places(run))
    }

    @Test func aSeasonFolderNumberedFromTheStartOfTheRun() {
        // `某番 第二季` holding 13–24.
        let run = AbsoluteNumbering.renumber(videos(season: 2, 13...24), seasons: [1: 12, 2: 12])
        #expect(places(run).first == "2x1")
        #expect(places(run).last == "2x12")
    }

    @Test func leavesNumbersThatDoNotFitAlone() {
        // TMDB behind on a season still airing: 1–13 in season 2 would put 1–12 back in season 1.
        let airing = videos(season: 2, 1...13)
        #expect(places(AbsoluteNumbering.renumber(airing, seasons: [1: 12, 2: 12])) == places(airing))
        // Past the last episode TMDB knows of.
        let beyond = videos(season: 1, 20...30)
        #expect(places(AbsoluteNumbering.renumber(beyond, seasons: [1: 12, 2: 12])) == places(beyond))
        // A season the name gave stays as it is.
        var named = videos(season: 1, 13...13)
        named[0].seasonInName = true
        #expect(places(AbsoluteNumbering.renumber(named, seasons: [1: 12, 2: 12])) == ["1x13"])
        // One long season on TMDB: nothing to turn.
        let long = videos(season: 1, 100...101)
        #expect(places(AbsoluteNumbering.renumber(long, seasons: [1: 1000])) == places(long))
    }
}

@Suite struct SubtitleTests {
    @Test func readsTheLanguageFromGroupTags() {
        #expect(Subtitles.language("[Group] Show - 03 [1080p].chs.ass") == "zh")
        #expect(Subtitles.language("[Group] Show - 03 [CHT].ass") == "zh-Hant")
        #expect(Subtitles.language("Show - 03 [简体].srt") == "zh")
        #expect(Subtitles.language("Show - 03 繁体中文.srt") == "zh-Hant")
        #expect(Subtitles.language("Show.S01E03.jpn.srt") == "ja")
        #expect(Subtitles.language("Show.S01E03.eng.srt") == "en")
        #expect(Subtitles.language("Show.S01E03.srt") == nil)
        #expect(Subtitles.base("Show - 03.chs.ass") == "Show - 03")
        #expect(Subtitles.base("Show.S01E03.srt") == "Show.S01E03")
    }

    private let provider = FakeProvider(
        titles: [
            "某番": TitleDetails(tmdbID: 9, kind: .show, title: "某番", year: 2020, seasons: [1: 12, 2: 12]),
        ],
        episodes: [
            EpisodeInfo(season: 2, episode: 1, title: "出发"), EpisodeInfo(season: 2, episode: 2, title: "回来"),
        ])

    @Test func runNumbersAndTheirSubtitlesLandInTheRightSeason() async throws {
        let show = node(
            "/anime/某番", files: ["[Group] 某番 - 13 [1080p].mkv", "[Group] 某番 - 14 [1080p].mkv"],
            dirs: [
                node(
                    "/anime/某番/Subs",
                    files: ["[Group] 某番 - 13 [1080p].chs.ass", "[Group] 某番 - 13 [CHT].ass", "[Group] 某番 - 14 [简体].ass"]),
            ])
        let organizer = Organizer(provider: provider, exists: { _ in false })
        let unit = try #require(Classifier.units(in: show).first)
        let plan = await organizer.resolve(unit)
        // A guess from TMDB's season lengths: the user confirms it.
        #expect(plan.status == .uncertain)
        #expect(plan.notes.contains("文件按总集数编号，按 TMDB 每季集数换算：总第 13–14 集是第 2 季第 1–2 集"))
        #expect(plan.notes.contains("把 3 个单独放的字幕配到了对应的集"))
        let season = "/anime/某番/Season 02"
        let moves = plan.operations.compactMap { operation -> String? in
            guard case .move(let from, let to) = operation else { return nil }
            return "\(PathUtil.name(from)) → \(to.replacingOccurrences(of: season + "/", with: ""))"
        }
        #expect(moves == [
            "[Group] 某番 - 13 [1080p].mkv → 某番 - S02E01 - 出发.mkv",
            "[Group] 某番 - 14 [1080p].mkv → 某番 - S02E02 - 回来.mkv",
            "[Group] 某番 - 13 [1080p].chs.ass → 某番 - S02E01 - 出发.chs.ass",
            "[Group] 某番 - 13 [CHT].ass → 某番 - S02E01 - 出发.zh-Hant.ass",
            "[Group] 某番 - 14 [简体].ass → 某番 - S02E02 - 回来.zh.ass",
            "某番 → /anime/某番 (2020)",
        ])
        #expect(plan.operations.contains(.removeEmptyDirectory("/anime/某番/Subs")))

        // Picking the title confirms the numbers too.
        let picked = await organizer.resolve(plan.unit, choice: try #require(plan.match))
        #expect(picked.status == .ready)
        #expect(picked.operations == plan.operations)
    }

    @Test func aSubtitleForTwoPossibleEpisodesStaysWhereItIs() async throws {
        let show = node(
            "/tv/某番",
            dirs: [
                node("/tv/某番/S1", files: ["某番.S01E01.mkv"]), node("/tv/某番/S2", files: ["某番.S02E01.mkv"]),
                node("/tv/某番/字幕", files: ["01.srt"]),
            ])
        let organizer = Organizer(provider: provider, exists: { _ in false })
        let plan = await organizer.resolve(try #require(Classifier.units(in: show).first))
        #expect(!plan.operations.contains { operation in
            if case .move(let from, _) = operation { return from.hasSuffix("01.srt") }
            return false
        })
    }
}

@Suite struct TMDBSeasonsTests {
    @Test func showDetailsCarryEachSeasonsEpisodeCount() async throws {
        let body = """
            {"id": 9, "name": "某番", "first_air_date": "2020-04-01",
             "seasons": [{"season_number": 0, "episode_count": 2}, {"season_number": 1, "episode_count": 12},
                         {"season_number": 2, "episode_count": 13}]}
            """
        let client = TMDBClient(key: "k") { request in
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let details = try await client.details(id: 9, kind: .show)
        #expect(details.seasons == [0: 2, 1: 12, 2: 13])
        #expect(details.year == 2020)
    }
}

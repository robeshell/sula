import Foundation
import Testing

@testable import SulaKit

/// Runs the cross-platform cases in `spec/filename-cases.json`.
@Suite struct FileNameParserTests {
    struct Spec: Decodable {
        struct Case: Decodable {
            var name: String
            var mode: String
            var title: String
            var year: Int?
            var season: Int?
            var episode: Int?
            var group: String?
        }
        var cases: [Case]
    }

    static func loadSpec() throws -> Spec {
        // …/apple/SulaKit/Tests/SulaKitTests/ParsingTests.swift → repository root
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("spec/filename-cases.json"))
        return try JSONDecoder().decode(Spec.self, from: data)
    }

    @Test func sharedCases() throws {
        let spec = try Self.loadSpec()
        #expect(spec.cases.count > 30)
        for item in spec.cases {
            let parsed = item.mode == "episode"
                ? FileNameParser.parseEpisode(item.name) : FileNameParser.parseTitle(item.name)
            let expected = ParsedName(
                title: item.title, year: item.year, season: item.season, episode: item.episode, group: item.group)
            #expect(parsed == expected, "\(item.name)")
        }
    }

    @Test func seasonSuffixes() {
        #expect(FileNameParser.seasonSuffix("IT狂人 第 1 季")?.season == 1)
        #expect(FileNameParser.seasonSuffix("某剧 第十二季")?.season == 12)
        #expect(FileNameParser.seasonSuffix("Show S3")?.base == "Show")
        #expect(FileNameParser.seasonSuffix("Show") == nil)
    }
}

@Suite struct NamingTests {
    @Test func namesFollowTheConvention() {
        #expect(Naming.folderName(title: "奥本海默", year: 2023) == "奥本海默 (2023)")
        #expect(Naming.folderName(title: "碟中谍7：致命清算", year: nil) == "碟中谍7：致命清算")
        #expect(Naming.sanitize("Face/Off: What?") == "Face／Off： What？")
        #expect(Naming.seasonFolder(1) == "Season 01")
        #expect(Naming.episodeStem(show: "某剧", season: 1, episode: 2, title: "开端") == "某剧 - S01E02 - 开端")
        #expect(Naming.episodeStem(show: "某剧", season: 1, episode: 2, title: "第 2 集") == "某剧 - S01E02")
        #expect(Naming.episodeStem(show: "某剧", season: 1, episode: 2, title: nil) == "某剧 - S01E02")
    }

    @Test func nfoCarriesTitleAndTMDBID() {
        let xml = NFO.render(
            TitleDetails(tmdbID: 872585, imdbID: "tt15398776", kind: .movie, title: "奥本海默 & <他>", year: 2023, rating: 8.1))
        #expect(xml.contains("<movie>"))
        #expect(xml.contains("<title>奥本海默 &amp; &lt;他&gt;</title>"))
        #expect(xml.contains("<tmdbid>872585</tmdbid>"))
        #expect(xml.contains(#"<uniqueid type="tmdb" default="true">872585</uniqueid>"#))
        #expect(xml.contains(#"<uniqueid type="imdb" default="false">tt15398776</uniqueid>"#))
        #expect(NFO.render(TitleDetails(tmdbID: 1, kind: .show, title: "某剧")).contains("<tvshow>"))
    }
}

@Suite struct MatcherTests {
    @Test func confidentOnlyWhenTitleAndYearAgree() {
        let found = [
            Candidate(id: 1, kind: .movie, title: "沙丘", originalTitle: "Dune", year: 1984),
            Candidate(id: 2, kind: .movie, title: "沙丘", originalTitle: "Dune", year: 2021),
        ]
        let withYear = Matcher.rank(found, title: "Dune", year: 2021)
        #expect(withYear.best?.id == 2)
        #expect(withYear.confident)

        // Same title twice and no year to tell them apart: a guess, not a match.
        let withoutYear = Matcher.rank(found, title: "Dune", year: nil)
        #expect(withoutYear.best?.id == 1)
        #expect(!withoutYear.confident)

        let wrongTitle = Matcher.rank(found, title: "Dune Part Two", year: 2021)
        #expect(!wrongTitle.confident)
    }

    @Test func mixedTitlesAreSearchedInParts() {
        #expect(Matcher.queryVariants("奥本海默 Oppenheimer") == ["奥本海默 Oppenheimer", "奥本海默", "Oppenheimer"])
        #expect(Matcher.queryVariants("Oppenheimer") == ["Oppenheimer"])
        #expect(Matcher.normalize("Wall·E：The Movie") == Matcher.normalize("wall e the movie"))
    }
}

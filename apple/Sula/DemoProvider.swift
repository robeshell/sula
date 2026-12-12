#if DEBUG
import Foundation
import SulaKit

/// Canned answers for looking at the interface without a TMDB key.
/// Debug builds only, and only when launched with `-demo`.
struct DemoProvider: MetadataProvider {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-demo")

    private static let titles: [String: [TitleDetails]] = [
        "Oppenheimer": [TitleDetails(tmdbID: 872585, imdbID: "tt15398776", kind: .movie, title: "奥本海默", originalTitle: "Oppenheimer", year: 2023)],
        "Arrival": [TitleDetails(tmdbID: 329865, kind: .movie, title: "降临", originalTitle: "Arrival", year: 2016)],
        "IT狂人": [TitleDetails(tmdbID: 2490, kind: .show, title: "IT狂人", originalTitle: "The IT Crowd", year: 2006)],
        "Some Show": [
            TitleDetails(tmdbID: 1001, kind: .show, title: "某剧", originalTitle: "Some Show", year: 2020),
            TitleDetails(tmdbID: 1002, kind: .show, title: "某剧", originalTitle: "Some Show", year: 2011),
        ],
    ]

    func search(_ query: String, year: Int?, kind: MediaKind) async throws -> [Candidate] {
        try await Task.sleep(for: .milliseconds(500))
        return (Self.titles[query] ?? []).filter { $0.kind == kind }.map {
            Candidate(id: $0.tmdbID, kind: kind, title: $0.title, originalTitle: $0.originalTitle, year: $0.year)
        }
    }

    func details(id: Int, kind: MediaKind) async throws -> TitleDetails {
        Self.titles.values.joined().first { $0.tmdbID == id }!
    }

    func episodes(showID: Int, season: Int) async throws -> [EpisodeInfo] {
        [EpisodeInfo(season: season, episode: 1, title: "开端"), EpisodeInfo(season: season, episode: 2, title: "回声")]
    }
}
#endif

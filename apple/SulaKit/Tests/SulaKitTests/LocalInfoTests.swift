import Foundation
import Testing

@testable import SulaKit

@Suite struct LocalInfoTests {
    private let details = TitleDetails(
        tmdbID: 66875, kind: .show, title: "悠哉日常大王", originalTitle: "のんのんびより", year: 2013,
        overview: "在全校只有 5 个学生的旭丘分校 & 她们的日常。", rating: 8.1, votes: 120, genres: ["动画", "喜剧"],
        premiered: "2013-10-07")

    @Test func readsBackTheNFOSulaWrites() throws {
        let info = try #require(LocalInfoReader.parse(Data(NFO.render(details).utf8)))
        #expect(info.title == "悠哉日常大王")
        #expect(info.originalTitle == "のんのんびより")
        #expect(info.year == 2013)
        #expect(info.premiered == "2013-10-07")
        #expect(info.plot == "在全校只有 5 个学生的旭丘分校 & 她们的日常。")
        #expect(info.rating == 8.1)
        #expect(info.genres == ["动画", "喜剧"])
        #expect(info.tmdbID == 66875)
    }

    @Test func readsAMediaServersNFOAndIgnoresNestedTitles() throws {
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <movie>
              <title>奥本海默</title>
              <rating>8.4</rating>
              <premiered>2023-07-21</premiered>
              <outline><![CDATA[原子弹之父。]]></outline>
              <actor><name>基里安·墨菲</name><role>奥本海默</role></actor>
              <set><title>不是片名</title></set>
              <uniqueid type="imdb">tt15398776</uniqueid>
              <uniqueid type="tmdb">872585</uniqueid>
            </movie>
            """
        let info = try #require(LocalInfoReader.parse(Data(xml.utf8)))
        #expect(info.title == "奥本海默")
        #expect(info.year == 2023)
        #expect(info.plot == "原子弹之父。")
        #expect(info.rating == 8.4)
        #expect(info.tmdbID == 872585)
        #expect(LocalInfoReader.parse(Data("not xml".utf8)) == nil)
    }

    @Test func findsTheFolderNFOAndPosterOnDisk() throws {
        let box = try Sandbox()
        try box.add("anime/悠哉日常大王 (2013)/tvshow.nfo", NFO.render(details))
        try box.add("anime/悠哉日常大王 (2013)/poster.jpg")
        try box.add("anime/悠哉日常大王 (2013)/season01-poster.jpg")
        try box.add("anime/悠哉日常大王 (2013)/Season 01/悠哉日常大王 - S01E01.mkv")
        let unit = try #require(Classifier.units(in: try Scanner.scan(box.url("anime/悠哉日常大王 (2013)"))).first)
        let info = try #require(LocalInfoReader.read(unit))
        #expect(info.title == "悠哉日常大王")
        #expect(info.poster?.hasSuffix("/悠哉日常大王 (2013)/poster.jpg") == true)
    }

    @Test func aFilmUsesItsOwnNFOAndPoster() {
        let files = ["Movie (2020).mkv", "Movie (2020).nfo", "Movie (2020)-poster.jpg", "poster.jpg", "other.nfo"]
        let unit = Classifier.units(in: node("/lib/Movie (2020)", files: files))[0]
        #expect(LocalInfoReader.nfo(for: unit, stem: "Movie (2020)") == "Movie (2020).nfo")
        let entries = files.map { FileEntry(name: $0, size: 1) }
        #expect(LocalInfoReader.poster(in: entries, stem: "Movie (2020)", loose: false) == "Movie (2020)-poster.jpg")
        // A loose film never takes the shared folder's poster.
        #expect(LocalInfoReader.poster(in: [FileEntry(name: "poster.jpg", size: 1)], stem: "A", loose: true) == nil)
    }

    @Test func countsSeasonsEpisodesAndSpecials() {
        var videos: [VideoFile] = (1...12).flatMap { episode -> [VideoFile] in
            (1...3).map { VideoFile(dir: "/s", name: "\($0)-\(episode).mkv", season: $0, episode: episode) }
        }
        videos += (1...3).map { VideoFile(dir: "/s", name: "sp\($0).mkv", season: 0, episode: $0) }
        // The same episode twice, and a file with no number, count once and not at all.
        videos.append(VideoFile(dir: "/t", name: "copy.mkv", season: 1, episode: 1))
        videos.append(VideoFile(dir: "/t", name: "extra.mkv", season: nil, episode: nil))
        #expect(ShowCount(videos).text == "3 季 · 36 集 · 3 个特别篇")
        #expect(ShowCount([]).text == nil)
    }
}

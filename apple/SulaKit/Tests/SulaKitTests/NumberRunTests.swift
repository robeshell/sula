import Testing

@testable import SulaKit

private func folder(_ name: String, _ files: [String], subs: [(String, [String])] = []) -> DirNode {
    func entries(_ names: [String]) -> [FileEntry] { names.map { FileEntry(name: $0, size: 900_000_000) } }
    return DirNode(
        path: "/r/" + name, files: entries(files),
        dirs: subs.map { DirNode(path: "/r/\(name)/\($0.0)", files: entries($0.1)) })
}

private func episodes(_ unit: MediaUnit) -> [Int?] { unit.videos.map(\.episode) }

@Test func bareNumbersAreEpisodesOfOneShow() {
    let units = Classifier.units(in: folder("1990.樱桃小丸子.142集", (1...142).map { String(format: "%03d.mp4", $0) }))
    #expect(units.count == 1)
    #expect(units[0].kind == .show)
    #expect(units[0].query == ParsedName(title: "樱桃小丸子", year: 1990))
    #expect(episodes(units[0]) == (1...142).map { $0 })
    #expect(units[0].videos.allSatisfy { $0.season == 1 })
}

@Test(arguments: [
    ["1.mp4", "2.mp4", "3.mp4"],
    ["01 开学了.mp4", "02 运动会.mp4", "03 暑假.mp4"],
    ["01.开学了.mp4", "02.运动会.mp4", "03.暑假.mp4"],
    ["小丸子01.mp4", "小丸子02.mp4", "小丸子03.mp4"],
    ["小丸子 1集.mp4", "小丸子 2集.mp4", "小丸子 3集.mp4"],
])
func namesThatOnlyMakeSenseTogether(files: [String]) {
    let units = Classifier.units(in: folder("某剧", files))
    #expect(units.count == 1)
    #expect(units.first?.kind == .show)
    #expect(units.first.map(episodes) == [1, 2, 3])
}

@Test func bareNumbersInsideSeasonFolders() {
    let units = Classifier.units(
        in: folder("某剧", [], subs: [("第一季", ["01.mp4", "02.mp4"]), ("第二季", ["01.mp4", "02.mp4"])]))
    #expect(units.count == 1)
    #expect(units[0].videos.map(\.season) == [1, 1, 2, 2])
    #expect(episodes(units[0]) == [1, 2, 1, 2])
}

@Test(arguments: [
    ["Toy Story (1995).mkv", "Toy Story 2 (1999).mkv", "Toy Story 3 (2010).mkv"],
    ["哈利波特1.mkv", "哈利波特2.mkv", "哈利波特3.mkv"],
    ["Some Film CD1.avi", "Some Film CD2.avi"],
    ["Film.2010.1080p.mkv", "Film.2010.2160p.mkv"],
    ["720p.mkv", "1080p.mkv"],
    ["2001.mkv", "2010.mkv"],
    ["某电影 上.mp4", "某电影 下.mp4"],
])
func filmSeriesStayFilms(files: [String]) {
    let units = Classifier.units(in: folder("合集", files))
    #expect(units.count == files.count)
    #expect(units.allSatisfy { $0.kind == .movie })
}

@Test func theFolderSayingEpisodesSettlesAPlainNumber() {
    let units = Classifier.units(in: folder("某剧 全3集", ["某剧1.mp4", "某剧2.mp4", "某剧3.mp4"]))
    #expect(units.count == 1)
    #expect(units.first?.kind == .show)
}

@Test(arguments: [
    ("1990.樱桃小丸子.142集", "樱桃小丸子", 142),
    ("樱桃小丸子 全142集", "樱桃小丸子", 142),
    ("某剧.全40集.1080p", "某剧", 40),
    ("某剧 1-40集", "某剧", 40),
    ("[国漫] 某剧 更新至12集", "某剧", 12),
])
func episodeCountsAreNotPartOfTheTitle(name: String, title: String, count: Int) {
    #expect(FileNameParser.parseTitle(name).title == title)
    #expect(FileNameParser.episodeCount(in: name) == count)
}

@Test func aRunNeedsDistinctNumbersCloseTogether() {
    #expect(NumberRun.episodes(in: ["01.mp4", "02.mp4", "note.mp4"]) == nil)
    #expect(NumberRun.episodes(in: ["01.mp4", "90.mp4"]) == nil)
    #expect(NumberRun.episodes(in: ["51.mp4", "52.mp4", "54.mp4"]) == ["51.mp4": 51, "52.mp4": 52, "54.mp4": 54])
}

@Test func advertClipsBesideAFilmAreLeftoversNotFilms() {
    let name = "【高清影视之家发布 www.HDBTHD.com】春宵苦短,少女前进吧！[简繁英字幕].The.Night.is.Short.Walk.on.Girl.2017.1080p.BluRay.DDP5.1.x265-MOMOHD"
    let film = "The.Night.is.Short.Walk.on.Girl.2017.1080p.BluRay.DDP5.1.x265-MOMOHD.mkv"
    let node = DirNode(
        path: "/r/" + name,
        files: [
            FileEntry(name: "AFAF.torrent", size: 26_000),
            FileEntry(name: "【更多无水印蓝光电影请访问 www.HDBTHD.com】.DOC", size: 289_000),
            FileEntry(name: "【更多无水印蓝光原盘请访问 www.HDBTHD.com】.MP4", size: 289_000),
            FileEntry(name: "【更多无水印高清电影请访问 www.HDBTHD.com】.MKV", size: 622_000),
            FileEntry(name: film, size: 9_100_000_000),
        ])
    let units = Classifier.units(in: node)
    #expect(units.count == 1)
    #expect(units.first?.kind == .movie)
    #expect(units.first?.looseFile == nil)
    #expect(units.first?.videos.map(\.name) == [film])
    #expect(units.first?.query.year == 2017)
    let kinds = Cleanup.leftovers(in: node).map(\.kind)
    #expect(kinds.count == 4)
    #expect(kinds.filter { $0 == .advert }.count == 3)
    #expect(kinds.filter { $0 == .torrent }.count == 1)
}

@Test func shortEpisodesAreNotMistakenForAdverts() {
    let files = [FileEntry(name: "Show 01.mkv", size: 40_000_000), FileEntry(name: "Show 02.mkv", size: 45_000_000),
        FileEntry(name: "Show 03.mkv", size: 400_000_000)]
    #expect(Classifier.mainVideos(in: files).count == 3)
}

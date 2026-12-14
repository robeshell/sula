import Testing

@testable import SulaKit

private func file(_ name: String, _ size: Int64 = 900_000_000) -> FileEntry { FileEntry(name: name, size: size) }

@Test(arguments: [
    ("【更多无水印高清电影请访问 www.HDBTHD.com】【更多】.MKV", "HDBTHD.com"),
    ("[电影天堂www.dytt89.com]某片.mp4", "dytt89.com"),
    ("【某某字幕组】宣传片.mp4", "某某字幕组"),
    ("Trailer.mp4", nil),
    ("[01] Pilot.mkv", nil),
    ("Mr.Robot.S01E01.mkv", nil),
])
func theSiteInANameIsWhatGetsRemembered(name: String, word: String?) {
    #expect(Rules.suggestion(for: name) == word)
}

/// Two clips big enough to pass for films: only the user can say they are not.
private let shared = DirNode(
    path: "/r/Film.2010.1080p",
    files: [file("Film.2010.1080p.mkv", 4_000_000_000), file("[somesite.tv] promo.mp4", 700_000_000), file("readme.nfo", 100)])

@Test func aFileCalledNotAFilmStopsBeingOne() {
    #expect(Classifier.units(in: shared).count == 2)

    for rules in [Rules(junkPaths: ["/r/Film.2010.1080p/[somesite.tv] promo.mp4"]), Rules(junkWords: ["SomeSite.tv"])] {
        let units = Classifier.units(in: rules.pruned(shared))
        #expect(units.count == 1)
        #expect(units.first?.looseFile == nil)
        #expect(Cleanup.leftovers(in: shared, rules: rules).map(\.path) == ["/r/Film.2010.1080p/[somesite.tv] promo.mp4"])
    }
}

@Test func aNamedLeftoverIsListedEvenInASharedFolder() {
    let downloads = DirNode(path: "/r/Downloads", files: [file("A (2001).mkv"), file("B (2002).mkv"), file("somesite.tv.mp4")])
    let rules = Rules(junkWords: ["somesite.tv"])
    #expect(Cleanup.leftovers(in: downloads, rootIsContainer: true).isEmpty)
    #expect(Cleanup.leftovers(in: downloads, rootIsContainer: true, rules: rules).map(\.path) == ["/r/Downloads/somesite.tv.mp4"])
    #expect(Classifier.units(in: rules.pruned(downloads), rootIsContainer: true).count == 2)
}

@Test func keepingWinsOverEveryOtherRule() {
    let node = DirNode(path: "/r/Film (2010)", files: [file("Film (2010).mkv"), file("x.torrent", 100), file("www.site.com.txt", 100)])
    #expect(Cleanup.leftovers(in: node).count == 2)
    #expect(Cleanup.leftovers(in: node, rules: Rules(keepPaths: ["/r/Film (2010)/x.torrent"])).map(\.kind) == [.advert])
    #expect(Cleanup.leftovers(in: node, rules: Rules(junkWords: ["site.com"], keepWords: ["site.com"])).map(\.kind) == [.torrent])
}

@Test func theUserCanSayAFolderIsOneShowOrFilmsEach() {
    // A small plain number after a title reads as a film series; only the user knows better.
    let folder = DirNode(path: "/r/某短剧", files: [file("某短剧1.mp4"), file("某短剧2.mp4"), file("某短剧3.mp4")])
    #expect(Classifier.units(in: folder).map(\.kind) == [.movie, .movie, .movie])

    let asShow = Rules(kinds: ["/r/某短剧": .show]).units(in: folder)
    #expect(asShow.count == 1)
    #expect(asShow.first?.kind == .show)
    #expect(asShow.first?.videos.map(\.episode) == [1, 2, 3])

    // And the reverse: numbered files that are films each.
    let numbered = DirNode(path: "/r/合集", files: [file("01 第一部.mp4"), file("02 第二部.mp4")])
    #expect(Classifier.units(in: numbered).map(\.kind) == [.show])
    #expect(Rules(kinds: ["/r/合集": .movie]).units(in: numbered).map(\.kind) == [.movie, .movie])
}

@Test func aSharedFolderIsNeverOneShowWhateverIsSaid() {
    let downloads = DirNode(path: "/r/Downloads", files: [file("A (2001).mkv"), file("B (2002).mkv")])
    let units = Rules(kinds: ["/r/Downloads": .show]).units(in: downloads, rootIsContainer: true)
    #expect(units.map(\.kind) == [.movie, .movie])
}

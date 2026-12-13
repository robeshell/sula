import Foundation

/// Anime is often numbered across its whole run: the second season starts at 13 or 25.
/// TMDB counts per season, so such numbers are turned into a season and an episode with
/// its episode counts.
enum AbsoluteNumbering {
    /// The videos with run-wide numbers turned into season and episode. A group is the
    /// files of one season whose names did not give that season; it is renumbered only
    /// when one of its numbers is past the season's last episode, and only when every
    /// file of it then lands in that season or a later one.
    static func renumber(_ videos: [VideoFile], seasons: [Int: Int]) -> [VideoFile] {
        let runs = seasons.filter { $0.key >= 1 && $0.value > 0 }.sorted { $0.key < $1.key }
        guard !runs.isEmpty else { return videos }
        func locate(_ number: Int) -> (season: Int, episode: Int)? {
            var before = 0
            for (season, count) in runs {
                if number <= before + count { return (season, number - before) }
                before += count
            }
            return nil
        }

        let open = videos.indices.filter { index in
            let video = videos[index]
            return !video.seasonInName && video.absoluteEpisode == nil && video.episode != nil && (video.season ?? 0) >= 1
        }
        var out = videos
        for (season, indices) in Dictionary(grouping: open, by: { videos[$0].season ?? 0 }) {
            guard let count = seasons[season], count > 0,
                indices.contains(where: { (videos[$0].episode ?? 0) > count })
            else { continue }
            let places = indices.map { videos[$0].episode.flatMap(locate) }
            guard places.allSatisfy({ ($0?.season ?? 0) >= season }) else { continue }
            for (index, place) in zip(indices, places) {
                guard let place else { continue }
                out[index].absoluteEpisode = out[index].episode
                out[index].season = place.season
                out[index].episode = place.episode
            }
        }
        return out
    }

    /// Says which numbers were turned into which season, one range per season.
    static func note(_ videos: [VideoFile]) -> String? {
        let moved = videos.filter { $0.absoluteEpisode != nil && $0.season != nil && $0.episode != nil }
        guard !moved.isEmpty else { return nil }
        let parts = Dictionary(grouping: moved, by: { $0.season ?? 0 }).sorted { $0.key < $1.key }.map { season, files in
            let from = files.compactMap(\.absoluteEpisode)
            let to = files.compactMap(\.episode)
            return "总第 \(range(from)) 集是第 \(season) 季第 \(range(to)) 集"
        }
        return "文件按总集数编号，按 TMDB 每季集数换算：" + parts.joined(separator: "；")
    }

    private static func range(_ numbers: [Int]) -> String {
        guard let low = numbers.min(), let high = numbers.max() else { return "" }
        return low == high ? "\(low)" : "\(low)–\(high)"
    }
}

/// Subtitles kept apart from their videos: in a `Subs` folder, or downloaded on their
/// own and named only by the episode.
enum Subtitles {
    static let extensions: Set<String> = ["srt", "ass", "ssa", "sub", "idx", "vtt", "sup", "smi"]

    static func isSubtitle(_ name: String) -> Bool {
        extensions.contains(PathUtil.splitExtension(name).ext.lowercased())
    }

    /// The name without its extension and the language tag before it
    /// (`Show - 03.chs.ass` → `Show - 03`), for reading the episode from.
    static func base(_ name: String) -> String {
        var (stem, _) = PathUtil.splitExtension(name)
        let (rest, tag) = PathUtil.splitExtension(stem)
        if !rest.isEmpty, tags.contains(tag.lowercased()) { stem = rest }
        return stem
    }

    /// The language as media players read it from a subtitle's name, from the tags
    /// download groups use: `chs`, `简体`, `[CHT]`, `.jpn`.
    static func language(_ name: String) -> String? {
        let lower = name.lowercased()
        let words = Set(lower.split(whereSeparator: { !$0.isLetter && $0 != "-" }).map(String.init))
        if lower.contains("繁") || !words.isDisjoint(with: ["cht", "tc", "big5", "zh-tw", "zh-hk", "zh-hant"]) {
            return "zh-Hant"
        }
        if lower.contains("简") || lower.contains("中文") || lower.contains("中字")
            || !words.isDisjoint(with: ["chs", "sc", "gb", "zh", "zh-cn", "zh-hans", "chi", "zho", "chinese"])
        {
            return "zh"
        }
        if lower.contains("日文") || !words.isDisjoint(with: ["ja", "jp", "jpn", "japanese"]) { return "ja" }
        if lower.contains("英文") || !words.isDisjoint(with: ["en", "eng", "english"]) { return "en" }
        return nil
    }

    private static let tags: Set<String> = [
        "chs", "cht", "sc", "tc", "gb", "big5", "zh", "zh-cn", "zh-tw", "zh-hk", "zh-hans", "zh-hant", "chi", "zho",
        "ja", "jp", "jpn", "en", "eng", "简体", "繁体", "简", "繁", "简中", "繁中", "简日", "繁日", "chs&jpn", "cht&jpn",
        "sc_jp", "tc_jp", "jpsc", "jptc", "default", "forced",
    ]
}

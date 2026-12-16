import Foundation

public struct ParsedName: Equatable, Sendable {
    public var title: String
    public var year: Int?
    public var season: Int?
    public var episode: Int?
    public var group: String?

    public init(title: String = "", year: Int? = nil, season: Int? = nil, episode: Int? = nil, group: String? = nil) {
        self.title = title
        self.year = year
        self.season = season
        self.episode = episode
        self.group = group
    }
}

/// Reads title, year, season and episode out of release-style file and folder names.
/// The expected results live in `spec/filename-cases.json`, shared by every platform.
public enum FileNameParser {
    public static let videoExtensions: Set<String> = [
        "mkv", "mp4", "avi", "m4v", "mov", "wmv", "flv", "ts", "m2ts", "iso", "rmvb", "webm", "mpg", "mpeg",
    ]

    /// Episode file names: a bare trailing number (`Show 05.mkv`) is read as the episode.
    public static func parseEpisode(_ name: String) -> ParsedName {
        parse(name, trailingEpisode: true)
    }

    /// Movie files and folder names: a bare trailing number belongs to the title
    /// (`Apollo 13`, `District 9`), never an episode.
    public static func parseTitle(_ name: String) -> ParsedName {
        parse(name, trailingEpisode: false)
    }

    /// `Show Season 2` / `Show S2` / `某剧 第2季` / `某剧 第二季` → (`Show`, 2).
    public static func seasonSuffix(_ name: String) -> (base: String, season: Int)? {
        for rx in [rxSuffixSeasonWord, rxSuffixS, rxSuffixCnArabic] {
            if let m = rx.first(in: name), let base = m.group(1)?.trimmed, !base.isEmpty, let season = m.int(2) {
                return (base, season)
            }
        }
        if let m = rxSuffixCnHan.first(in: name), let base = m.group(1)?.trimmed, !base.isEmpty,
            let season = m.group(2).flatMap(chineseNumeral)
        {
            return (base, season)
        }
        return nil
    }

    /// `seasonSuffix`, plus `Title 2nd Season`, `Title Ⅱ` and `Title II`. Only for a folder
    /// already known to hold a show: on a film these belong to the title (`Rocky II`).
    public static func showSeasonSuffix(_ name: String) -> (base: String, season: Int)? {
        if let suffix = seasonSuffix(name) { return suffix }
        if let m = rxSuffixOrdinal.first(in: name), let base = m.group(1)?.trimmed, !base.isEmpty, let season = m.int(2) {
            return (base, season)
        }
        for rx in [rxSuffixRomanLetter, rxSuffixRoman] {
            if let m = rx.first(in: name), let base = m.group(1)?.trimmed, !base.isEmpty,
                let season = m.group(2).flatMap({ romanNumerals[$0] })
            {
                return (base, season)
            }
        }
        return nil
    }

    private static let romanNumerals: [String: Int] = [
        "Ⅱ": 2, "Ⅲ": 3, "Ⅳ": 4, "Ⅴ": 5, "Ⅵ": 6, "Ⅶ": 7, "Ⅷ": 8, "Ⅸ": 9, "Ⅹ": 10,
        "II": 2, "III": 3, "IV": 4, "V": 5, "VI": 6, "VII": 7, "VIII": 8, "IX": 9, "X": 10,
    ]

    public static func chineseNumeral(_ text: String) -> Int? {
        let digits: [Character: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
        ]
        let chars = Array(text)
        guard !chars.isEmpty else { return nil }
        if let tenIndex = chars.firstIndex(of: "十") {
            let tens = tenIndex == 0 ? 1 : digits[chars[tenIndex - 1]]
            let ones = tenIndex == chars.count - 1 ? 0 : digits[chars[tenIndex + 1]]
            guard let tens, let ones else { return nil }
            return tens * 10 + ones
        }
        return chars.count == 1 ? digits[chars[0]] : nil
    }

    // MARK: - Entry

    /// `全142集`, `142集`, `1-40集`, `更新至12集` in a folder's name: how many episodes it
    /// holds. Nil when the name has no such count.
    public static func episodeCount(in name: String) -> Int? {
        guard let m = rxEpisodeCount.first(in: name) else { return nil }
        return m.int(2) ?? m.int(1)
    }

    private static func parse(_ raw: String, trailingEpisode: Bool) -> ParsedName {
        var parsed = parseName(raw, trailingEpisode: trailingEpisode)
        // In a folder's name `142集` counts the episodes; it is not part of the title.
        if !trailingEpisode, let m = rxEpisodeCount.first(in: parsed.title), m.range.lowerBound > parsed.title.startIndex {
            parsed.title = cleanTitle(String(parsed.title[..<m.range.lowerBound]))
        }
        // Likewise `1季全`, `1-4季全`, `全4季`: which seasons the folder holds, not the title.
        if !trailingEpisode, let m = rxSeasonCount.first(in: parsed.title), m.range.lowerBound > parsed.title.startIndex {
            if parsed.season == nil, m.int(1) == nil { parsed.season = m.int(2) }
            parsed.title = cleanTitle(String(parsed.title[..<m.range.lowerBound]))
        }
        return parsed
    }

    private static func parseName(_ raw: String, trailingEpisode: Bool) -> ParsedName {
        var name = dropExtension(raw)
        name = rxSiteBracket.replacing(in: name, with: " ").trimmed
        // `SP01`, `OVA 2`, `OAD3`: an extra episode, filed under season 0 as TMDB does.
        if trailingEpisode, let m = rxSpecialEp.first(in: name), let number = m.int(1) {
            var rest = name
            rest.replaceSubrange(m.range, with: " ")
            var parsed = parseName(rest, trailingEpisode: false)
            parsed.title = parsed.title.trimmingCharacters(in: CharacterSet(charactersIn: " -–_."))
            parsed.season = 0
            parsed.episode = number
            return parsed
        }
        if name.hasPrefix("[") {
            return parseAnime(name, trailingEpisode: trailingEpisode)
        }
        return parseStandard(name, trailingEpisode: trailingEpisode)
    }

    private static func dropExtension(_ name: String) -> String {
        let (stem, ext) = PathUtil.splitExtension(name)
        return videoExtensions.contains(ext.lowercased()) ? stem : name
    }

    // MARK: - Fansub style: [Group] Title - 05 [1080p]

    private static func parseAnime(_ name: String, trailingEpisode: Bool) -> ParsedName {
        var remaining = name
        var group: String?
        if let m = rxGroup.first(in: remaining) {
            group = m.group(1)
            remaining = String(remaining[m.range.upperBound...]).trimmed
        }
        if remaining.isEmpty {
            // `[Title]` alone: the bracket is the title, not a group.
            return animeResult(title: group ?? "", year: nil, episode: nil, group: nil)
        }

        // `[Group][Title][05][1080p]`
        if remaining.hasPrefix("[") {
            let parts = remaining.components(separatedBy: "][")
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")) }
                .filter { !$0.isEmpty }
            if let title = parts.first {
                let episode = parts.dropFirst().lazy.compactMap(bracketEpisode).first
                return animeResult(title: title, year: nil, episode: episode, group: group)
            }
        }

        // `[Group]Show.Name.S01E02.1080p` is a scene name with a group prefix.
        if !remaining.contains(" "), remaining.contains(".") || remaining.contains("_") {
            var parsed = parseStandard(remaining, trailingEpisode: trailingEpisode)
            parsed.group = group
            return parsed
        }

        // Trailing `[tags]`, `[CRC32]` and `(1080p)`-style tags; a trailing `(2019)` is the year.
        var year: Int?
        while true {
            if let m = rxTrailTag.first(in: remaining) {
                remaining = String(remaining[..<m.range.lowerBound])
                continue
            }
            if let m = rxTrailRound.first(in: remaining), let inner = m.group(1)?.trimmed {
                if year == nil, let value = yearValue(inner) {
                    year = value
                } else if !isReleaseTag(inner) {
                    break
                }
                remaining = String(remaining[..<m.range.lowerBound])
                continue
            }
            break
        }
        remaining = remaining.trimmed

        var matchers = [rxAnimeDashEp, rxCnEp]
        if trailingEpisode { matchers.append(rxTrailEp) }
        for rx in matchers {
            if let m = rx.first(in: remaining), let episode = m.int(1) {
                let title = String(remaining[..<m.range.lowerBound]).trimmed
                return animeResult(title: title, year: year, episode: episode, group: group)
            }
        }
        return animeResult(title: remaining, year: year, episode: nil, group: group)
    }

    private static func bracketEpisode(_ part: String) -> Int? {
        guard let value = rxBracketEp.first(in: part)?.int(1), value != 480, value != 720 else { return nil }
        return value
    }

    private static func animeResult(title: String, year: Int?, episode: Int?, group: String?) -> ParsedName {
        var title = title
        var year = year
        if let m = rxTitleYear.first(in: title), m.range.lowerBound > title.startIndex {
            year = year ?? m.int(1)
            title = String(title[..<m.range.lowerBound])
        }
        var season: Int?
        if let suffix = seasonSuffix(title) {
            title = suffix.base
            season = suffix.season
        }
        return ParsedName(title: title.trimmed, year: year, season: season, episode: episode, group: group)
    }

    private static func yearValue(_ text: String) -> Int? {
        guard text.count == 4, text.hasPrefix("19") || text.hasPrefix("20") else { return nil }
        return Int(text)
    }

    private static func isReleaseTag(_ inner: String) -> Bool {
        rxReleaseTag.isMatch(inner) || rxCRC.isMatch(inner)
    }

    // MARK: - Scene style: Show.Name.S01E02.2019.1080p.WEB-DL

    private static func parseStandard(_ name: String, trailingEpisode: Bool) -> ParsedName {
        var s = rxH26.replacing(in: name, with: "H26$1")
        s = rxChannels.replacing(in: s, with: " ")
        s = s.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")

        var season: Int?
        var episode: Int?
        var markers: [Range<String.Index>] = []

        if let m = rxSE.first(in: s) {
            season = m.int(1)
            episode = m.int(2)
            markers.append(m.range)
        } else if let m = rxNx.matches(in: s).first(where: { $0.group(2) != "264" && $0.group(2) != "265" }) {
            season = m.int(1)
            episode = m.int(2)
            markers.append(m.range)
        } else {
            if let m = rxSeasonOnly.first(in: s) ?? rxSeasonWord.first(in: s) {
                season = m.int(1)
                markers.append(m.range)
            } else if let m = rxCnSeason.first(in: s), let text = m.group(1) {
                season = Int(text) ?? chineseNumeral(text)
                markers.append(m.range)
            }
            // A file's `12集` is its episode; a folder's is a count, handled in `parse`.
            if let m = rxCnEp.first(in: s) ?? rxEp.first(in: s) ?? (trailingEpisode ? rxBareCnEp.first(in: s) : nil) {
                episode = m.int(1)
                markers.append(m.range)
            }
        }

        let noise = rxNoise.matches(in: s).map(\.range).filter { $0.lowerBound > s.startIndex }
        let yearPick = pickYear(s, excluding: markers)

        var cut = s.endIndex
        for range in markers { cut = min(cut, range.lowerBound) }
        if let first = noise.first { cut = min(cut, first.lowerBound) }

        var title: String
        var year: Int?
        if let pick = yearPick {
            if pick.leading {
                // `2012 (2009)` never gets here (bracketed wins); this is `1917.mkv` or `2019 Movie`.
                let end = max(cut, pick.range.upperBound)
                let rest = cleanTitle(String(s[pick.range.upperBound..<end]))
                if rest.isEmpty {
                    title = String(pick.year)
                } else {
                    title = rest
                    year = pick.year
                }
            } else {
                year = pick.year
                title = cleanTitle(String(s[..<min(cut, pick.range.lowerBound)]))
            }
        } else {
            title = cleanTitle(String(s[..<cut]))
        }

        if title.isEmpty {
            // The name starts with a marker or tag (`S01E01 Pilot`): keep whatever is left.
            var blanks = markers + noise
            if let pick = yearPick { blanks.append(pick.range) }
            var rest = s
            for range in blanks.sorted(by: { $0.lowerBound > $1.lowerBound }) {
                rest.replaceSubrange(range, with: " ")
            }
            title = cleanTitle(rest)
        }

        if season == nil, let suffix = seasonSuffix(title) {
            title = suffix.base
            season = suffix.season
        }

        if trailingEpisode, season == nil, episode == nil, let m = rxTrailEp.first(in: title), let value = m.int(1) {
            episode = value
            title = String(title[..<m.range.lowerBound]).trimmed
        }

        return ParsedName(title: title, year: year, season: season, episode: episode, group: nil)
    }

    private struct YearPick {
        let range: Range<String.Index>
        let year: Int
        let bracketed: Bool
        let leading: Bool
    }

    /// A bracketed `(2017)` wins; otherwise the last standalone year, so numbers in titles
    /// (`Blade Runner 2049 2017`, `1917 2019`) stay in the title. A leading year-like number
    /// counts only when it is the sole candidate.
    private static func pickYear(_ s: String, excluding markers: [Range<String.Index>]) -> YearPick? {
        let opens: Set<Character> = ["(", "[", "（", "【"]
        let closes: Set<Character> = [")", "]", "）", "】"]
        func isAlnum(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }

        let candidates: [YearPick] = rxYear.matches(in: s).compactMap { m in
            let range = m.range
            if markers.contains(where: { $0.overlaps(range) }) { return nil }
            let before = range.lowerBound > s.startIndex ? s[s.index(before: range.lowerBound)] : nil
            let after = range.upperBound < s.endIndex ? s[range.upperBound] : nil
            if let before, isAlnum(before) { return nil }
            if let after, isAlnum(after) { return nil }
            guard let year = Int(s[range]) else { return nil }
            let open = before.map(opens.contains) ?? false
            let close = after.map(closes.contains) ?? false
            let start = open ? s.index(before: range.lowerBound) : range.lowerBound
            let end = close ? s.index(after: range.upperBound) : range.upperBound
            let leading = s[..<start].trimmingCharacters(in: .whitespaces).isEmpty
            return YearPick(range: start..<end, year: year, bracketed: open && close, leading: leading)
        }
        return candidates.last(where: \.bracketed)
            ?? candidates.last(where: { !$0.leading })
            ?? candidates.first
    }

    private static func cleanTitle(_ raw: String) -> String {
        var text = rxEmptyBrackets.replacing(in: raw, with: " ")
        text = text.split(whereSeparator: \.isWhitespace)
            .filter { !isResidualNoise(String($0)) }
            .joined(separator: " ")
        let edges = CharacterSet(charactersIn: " -–—·,|")
        text = text.trimmingCharacters(in: edges)
        while let last = text.last, "([（【".contains(last) {
            text.removeLast()
            text = text.trimmingCharacters(in: edges)
        }
        return text
    }

    private static func isResidualNoise(_ token: String) -> Bool {
        let upper = token.uppercased()
        return upper == "HD" || upper.contains("世界网") || upper.contains("论坛") || upper.contains("BTSJ")
    }

    // MARK: - Patterns

    private static let rxSiteBracket = Rx(
        #"[\[【][^\]】]*?(?:www|http|\.com|\.net|\.cn|\.cc|\.org|btsj|电影天堂|发布)[^\]】]*?[\]】]"#, .caseInsensitive)
    private static let rxGroup = Rx(#"^\[([^\]]+)\]"#)
    private static let rxTrailTag = Rx(#"\s*[\[【][^\]】]*[\]】]$"#)
    private static let rxTrailRound = Rx(#"\s*[(（]([^()（）]*)[)）]$"#)
    private static let rxAnimeDashEp = Rx(#"\s[-–]\s(\d{1,3})(?:v\d{1,2})?$"#, .caseInsensitive)
    private static let rxCnEp = Rx(#"第\s*(\d{1,3})\s*[話话集]"#)
    private static let rxBareCnEp = Rx(#"(?<![\d第全至\-~～])(\d{1,4})\s*[話话集](?![数])"#)
    private static let rxEpisodeCount = Rx(
        #"(?:全|共|更新至|更至|连载至)?\s*(?<![\d第])(?:(\d{1,4})\s*[-~～]\s*)?(\d{1,4})\s*[話话集]\s*(?:全|完结)?"#)
    private static let rxTrailEp = Rx(#"\s(\d{1,3})$"#)
    private static let rxBracketEp = Rx(#"^(?:EP?)?(\d{1,3})(?:v\d)?(?:\s*END)?$"#, .caseInsensitive)
    private static let rxTitleYear = Rx(#"\s*[(（]((?:19|20)\d{2})[)）]$"#)
    private static let rxReleaseTag = Rx(
        #"\b(?:\d{3,4}p|\d{3,4}x\d{3,4}|[248]k|x26[45]|h\.?26[45]|hevc|avc|av1|aac|flac|opus|e?ac-?3|dts|\d{1,2}-?bit|hdr|web(?:-?dl|rip)?|bd(?:rip)?|blu-?ray|dvd(?:rip)?|hdtv|remux|mkv|mp4|chs|cht|big5|gb|jpsc|jptc)\b"#,
        .caseInsensitive)
    private static let rxCRC = Rx(#"^[0-9A-Fa-f]{8}$"#)

    private static let rxH26 = Rx(#"\bH\.26([45])\b"#, .caseInsensitive)
    private static let rxChannels = Rx(#"(?<![\d.])[257]\.[01](?![\d.])"#)
    private static let rxSE = Rx(#"S(\d{1,2})\s?E(\d{1,3})(?:\s?-\s?E\d{1,3}|E\d{1,3})*"#, .caseInsensitive)
    private static let rxNx = Rx(#"\b(\d{1,2})x(\d{1,3})\b"#, .caseInsensitive)
    private static let rxSeasonOnly = Rx(#"\bS(\d{1,2})\b"#, .caseInsensitive)
    private static let rxSeasonWord = Rx(#"\bSeason\s?(\d{1,2})\b"#, .caseInsensitive)
    private static let rxSeasonCount = Rx(#"(?:全|共)?\s*(?<![\d第])(?:(\d{1,2})\s*[-~～]\s*)?(\d{1,2})\s*季\s*(?:全集|全)?"#)
    private static let rxCnSeason = Rx(#"第\s*(\d{1,2}|[一二三四五六七八九十]+)\s*季"#)
    private static let rxEp = Rx(#"\bEP?(\d{1,3})\b"#, .caseInsensitive)
    private static let rxYear = Rx(#"(?:19|20)\d{2}"#)
    private static let rxEmptyBrackets = Rx(#"[\[(（【]\s*[\])）】]"#)

    private static let rxSuffixSeasonWord = Rx(#"^(.+)\s+Season\s*(\d{1,2})\s*$"#, .caseInsensitive)
    private static let rxSuffixS = Rx(#"^(.+)\s+S(\d{1,2})\s*$"#, .caseInsensitive)
    private static let rxSuffixCnArabic = Rx(#"^(.+?)\s*第\s*(\d{1,2})\s*季\s*$"#)
    private static let rxSuffixOrdinal = Rx(#"^(.+?)\s+(\d{1,2})(?:st|nd|rd|th)\s+Season\s*$"#, .caseInsensitive)
    private static let rxSuffixRomanLetter = Rx(#"^(.+?)\s*([ⅡⅢⅣⅤⅥⅦⅧⅨⅩ])\s*$"#)
    private static let rxSuffixRoman = Rx(#"^(.+?)\s+(II|III|IV|V|VI|VII|VIII|IX|X)\s*$"#)
    private static let rxSpecialEp = Rx(
        #"(?:^|[\s\[\]._\-(（【])(?:SP|OVA|OAD|Special)\s?(\d{1,2})(?:v\d)?(?=$|[\s\[\]._\-)）】])"#, .caseInsensitive)
    private static let rxSuffixCnHan = Rx(#"^(.+?)\s*第\s*([一二三四五六七八九十]+)\s*季\s*$"#)

    /// Tokens that end the title. Words that also appear in real titles (`Web`, `Limited`,
    /// `Extended`) are left out on purpose: a missed tag costs less than a truncated title.
    private static let rxNoise: Rx = {
        let latin = [
            "BluRay", "Blu-ray", "BDRip", "BDRemux", "WEB-DL", "WEBDL", "WEBRip", "HDRip", "HDTV", "DVDRip",
            "x264", "x265", "H264", "H265", "HEVC", "AVC", "AV1", "EAC3", "TrueHD", "DTS-HD", "DTS-MA", "DTS",
            "AAC", "AC3", "DDP", "FLAC", "10bit", "8bit", "SDR", "HDR", "HDR10", "DoVi", "Atmos", "REMUX",
            "REPACK", "REMASTERED", "UNRATED", "IMAX", "HD-MA", "CHS-ENG", "ENG-CHS", "CHS", "CHT", "UHD",
            "4K", "8K", "AMZN", "DSNP", "HMAX", "ATVP", "60fps",
        ]
        let cjk = [
            "国语", "粤语", "中字", "双语", "中英", "国粤", "蓝光", "高清", "修复版", "加长版", "导演剪辑版",
            "未删减", "全集", "完结", "BT世界网",
        ]
        let latinPattern = latin.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        let pattern =
            #"\b(?:(?:HD)?(?:480|720|1080|2160|4320)[PI]|"# + latinPattern + #")\b|"# + cjk.joined(separator: "|")
        return Rx(pattern, .caseInsensitive)
    }()
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }
}

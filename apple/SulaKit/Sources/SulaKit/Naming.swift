import Foundation

/// The naming convention Jellyfin and Emby read:
/// `中文名 (年份)/中文名 (年份).mkv` and `中文名 (年份)/Season 01/中文名 - S01E01 - 标题.mkv`.
public enum Naming {
    /// Characters a file name cannot hold on macOS, Windows or SMB become their
    /// full-width look-alikes, so the title still reads the same.
    public static func sanitize(_ text: String) -> String {
        let replacements: [Character: Character] = [
            "/": "／", "\\": "＼", ":": "：", "*": "＊", "?": "？", "\"": "＂", "<": "＜", ">": "＞", "|": "｜",
        ]
        var out = String(text.map { replacements[$0] ?? $0 })
        out = out.components(separatedBy: .newlines).joined(separator: " ")
        // Windows and SMB drop trailing dots and spaces.
        while let last = out.last, last == "." || last == " " { out.removeLast() }
        return out.trimmingCharacters(in: .whitespaces)
    }

    public static func folderName(title: String, year: Int?) -> String {
        let name = sanitize(title)
        return year.map { "\(name) (\($0))" } ?? name
    }

    public static func seasonFolder(_ season: Int) -> String {
        String(format: "Season %02d", season)
    }

    public static func episodeStem(show: String, season: Int, episode: Int, title: String?) -> String {
        var stem = "\(sanitize(show)) - " + String(format: "S%02dE%02d", season, episode)
        if let title = title.map(sanitize), !title.isEmpty, !isPlaceholderTitle(title) {
            stem += " - \(title)"
        }
        return stem
    }

    /// `第 3 集` / `Episode 3` say nothing the number does not already say.
    static func isPlaceholderTitle(_ title: String) -> Bool {
        rxPlaceholder.isMatch(title)
    }

    private static let rxPlaceholder = Rx(#"^(?:第\s*\d+\s*[集話话]|Episode\s*\d+)$"#, .caseInsensitive)
    static let rxOrganizedFolder = Rx(#"^.+ \((?:19|20)\d{2}\)$"#)
    static let rxOrganizedEpisode = Rx(#"^.+ - S\d{2,}E\d{2,}(?: - .+)?$"#)
    static let rxOrganizedSeason = Rx(#"^Season \d{2}$"#)
}

/// Jellyfin/Emby-style NFO. Carries the Chinese title and the TMDB id; the server
/// fills in everything else from that id.
public enum NFO {
    public static func render(_ details: TitleDetails) -> String {
        let root = details.kind == .movie ? "movie" : "tvshow"
        var lines = [#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"#, "<\(root)>"]
        func add(_ tag: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            lines.append("  <\(tag)>\(escape(value))</\(tag)>")
        }
        add("title", details.title)
        add("originaltitle", details.originalTitle)
        add("year", details.year.map(String.init))
        add("premiered", details.premiered)
        add("plot", details.overview)
        add("tagline", details.tagline)
        if let rating = details.rating, rating > 0 {
            lines.append("  <ratings>")
            lines.append(#"    <rating name="themoviedb" max="10" default="true">"#)
            lines.append("      <value>\(String(format: "%.1f", rating))</value>")
            if let votes = details.votes { lines.append("      <votes>\(votes)</votes>") }
            lines.append("    </rating>")
            lines.append("  </ratings>")
        }
        for genre in details.genres { add("genre", genre) }
        for studio in details.studios { add("studio", studio) }
        add("tmdbid", String(details.tmdbID))
        add("imdbid", details.imdbID)
        lines.append(#"  <uniqueid type="tmdb" default="true">\#(details.tmdbID)</uniqueid>"#)
        if let imdb = details.imdbID, !imdb.isEmpty {
            lines.append(#"  <uniqueid type="imdb" default="false">\#(escape(imdb))</uniqueid>"#)
        }
        lines.append("</\(root)>")
        return lines.joined(separator: "\n") + "\n"
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

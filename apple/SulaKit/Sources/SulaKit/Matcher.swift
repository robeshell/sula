import Foundation

public struct MatchResult: Sendable {
    public var best: Candidate?
    public var candidates: [Candidate]
    /// True when the title agrees and the year confirms it (or leaves no alternative).
    public var confident: Bool
}

/// Picks the candidate for a parsed name. Rule-based only: anything it is not sure about
/// is reported as such for the user (and later the agent) to decide.
public enum Matcher {
    public static func match(_ query: ParsedName, kind: MediaKind, provider: MetadataProvider) async throws -> MatchResult {
        for variant in queryVariants(query.title) {
            var found = try await provider.search(variant, year: query.year, kind: kind)
            if found.isEmpty, query.year != nil {
                found = try await provider.search(variant, year: nil, kind: kind)
            }
            if !found.isEmpty {
                return rank(found, title: variant, year: query.year)
            }
        }
        return MatchResult(best: nil, candidates: [], confident: false)
    }

    static func rank(_ found: [Candidate], title: String, year: Int?) -> MatchResult {
        let wanted = normalize(title)
        func titleMatches(_ candidate: Candidate) -> Bool {
            normalize(candidate.title) == wanted || normalize(candidate.originalTitle) == wanted
        }
        func yearMatches(_ candidate: Candidate) -> Bool {
            guard let year, let candidateYear = candidate.year else { return false }
            return abs(year - candidateYear) <= 1
        }
        func score(_ candidate: Candidate) -> Int {
            (titleMatches(candidate) ? 2 : 0) + (yearMatches(candidate) ? 1 : 0)
        }
        // Stable: ties keep TMDB's own relevance order.
        let ranked = found.enumerated()
            .sorted { (score($0.element), -$0.offset) > (score($1.element), -$1.offset) }
            .map(\.element)
        guard let best = ranked.first else { return MatchResult(best: nil, candidates: [], confident: false) }

        let exactTitles = ranked.filter(titleMatches).count
        let confident: Bool
        if year != nil {
            confident = titleMatches(best) && yearMatches(best)
                && ranked.filter { titleMatches($0) && yearMatches($0) }.count == 1
        } else {
            confident = titleMatches(best) && exactTitles == 1
        }
        return MatchResult(best: best, candidates: Array(ranked.prefix(8)), confident: confident)
    }

    /// `奥本海默 Oppenheimer` is searched whole, then as its Chinese part, then its Latin part.
    static func queryVariants(_ title: String) -> [String] {
        let words = title.split(separator: " ").map(String.init)
        let cjk = words.filter { $0.unicodeScalars.contains(where: isCJK) }
        let latin = words.filter { !$0.unicodeScalars.contains(where: isCJK) }
        var variants = [title]
        if !cjk.isEmpty, !latin.isEmpty {
            variants.append(cjk.joined(separator: " "))
            variants.append(latin.joined(separator: " "))
        }
        return variants.filter { !$0.isEmpty }
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3040...0x30FF).contains(scalar.value)
            || (0x3400...0x4DBF).contains(scalar.value)
    }

    /// Case, width, accents, spaces and punctuation do not count when comparing titles.
    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

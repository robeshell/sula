import Foundation

/// Episode numbers read from a folder's files taken together, for names that say nothing
/// one at a time: `001.mp4`, `01 标题.mp4`, `小丸子01.mp4`. What the names share is set
/// aside; the number each one starts with after that is its episode.
public enum NumberRun {
    /// File name → episode, or nil when the files are not a numbered run.
    /// - Parameter filmsToo: also accept names that could be a film series (`哈利波特1`,
    ///   `Film CD2`). Only for a folder already known to hold a show.
    public static func episodes(in names: [String], filmsToo: Bool = false) -> [String: Int]? {
        guard names.count >= 2 else { return nil }
        let stems = names.map { Array(PathUtil.splitExtension($0).stem) }
        guard let shortest = stems.map(\.count).min(), shortest > 0 else { return nil }

        var prefix = 0
        while prefix < shortest, stems.allSatisfy({ $0[prefix] == stems[0][prefix] }) { prefix += 1 }
        // Never cut inside a number: `001` and `002` share `00`.
        while prefix > 0, stems[0][prefix - 1].isASCIIDigit { prefix -= 1 }

        var suffix = 0
        while suffix < shortest - prefix,
            stems.allSatisfy({ $0[$0.count - 1 - suffix] == stems[0][stems[0].count - 1 - suffix] })
        { suffix += 1 }
        while suffix > 0, stems[0][stems[0].count - suffix].isASCIIDigit { suffix -= 1 }

        var found: [String: Int] = [:]
        var padded = false
        for (name, stem) in zip(names, stems) {
            let middle = stem[prefix..<(stem.count - suffix)]
            let digits = middle.prefix(while: \.isASCIIDigit)
            guard (1...4).contains(digits.count), let value = Int(String(digits)) else { continue }
            // `1080p`, `2nd`, `3D` are not episode numbers.
            if let next = middle.dropFirst(digits.count).first, next.isASCII, next.isLetter { continue }
            if digits.count == 4, (1900...2099).contains(value) { continue }
            if digits.first == "0" || digits.count >= 2 { padded = true }
            found[name] = value
        }

        let values = Set(found.values)
        guard found.count >= 2, values.count == found.count, found.count * 5 >= names.count * 4 else { return nil }
        guard let low = values.min(), let high = values.max() else { return nil }
        guard high - low + 1 <= max(values.count * 2, values.count + 5) else { return nil }

        if !filmsToo {
            // Films of a series each carry their own year.
            let years = Set(names.compactMap { FileNameParser.parseTitle($0).year })
            if years.count > 1 { return nil }
            // `哈利波特1`, `Film CD2`: a title, then a small plain number.
            let lead = String(stems[0][..<prefix])
            let hasTitle = lead.contains { $0.isLetter }
            if hasTitle, !padded { return nil }
        }
        return found
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}

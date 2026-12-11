import Foundation

/// Reads the conventions Xtream panels pack into a VOD or series name, e.g. `4K-A+ - Before (2024) (US)`:
/// a dash-joined code prefix (language, service and claimed-quality tokens), the title, then an optional
/// `(year)` and `(country)` tail. Names that do not follow the convention keep their text as the title.
struct IPTVParsedName: Equatable, Sendable {
    /// The display title without the code prefix and the year/country tail.
    var title: String
    var year: Int?
    /// ISO 3166 alpha-2 code from the tail, e.g. `US`.
    var country: String?
    /// Every prefix token in order, upper-cased, e.g. `["4K", "A+"]`.
    var codes: [String]
    /// The quality the name claims (`4K`, `HDR`, `DV`, …). A claim, not a fact: the panel's stream facts decide what
    /// the badges show.
    var qualityClaims: [String]

    /// The language/service codes that tell copies of one title apart, e.g. `A+` or `IN-TL`; nil when there are none.
    var label: String? {
        let rest = codes.filter { !IPTVTitleParser.isQualityCode($0) }
        return rest.isEmpty ? nil : rest.joined(separator: "-")
    }
}

enum IPTVTitleParser {
    /// Runs for every entry of a catalogue import (hundreds of thousands of names), so it scans the characters itself
    /// instead of using regular expressions.
    static func parse(_ raw: String) -> IPTVParsedName {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = Substring(trimmed)
        var codes: [String] = []
        // `PREFIX - Title`: one to four dash-joined tokens of letters, digits and `+`, then a dash and a space.
        if let (tokens, rest) = splitPrefix(text), isCodePrefix(tokens) {
            codes = tokens.map { $0.uppercased() }
            text = rest
        }
        var year: Int?
        var country: String?
        // The tail is `(year) (country)` in either order; each is read once.
        for _ in 0..<2 {
            if country == nil, let value = trailingGroup(&text, length: 2, where: { $0.isASCII && $0.isUppercase }) {
                country = String(value)
            } else if year == nil, let value = trailingGroup(&text, length: 4, where: { $0.isASCII && $0.isNumber }),
                      let number = Int(value), (1888...2100).contains(number) {
                year = number
            }
        }
        let title = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return IPTVParsedName(
            title: title.isEmpty ? trimmed : title,
            year: year, country: country, codes: codes,
            qualityClaims: codes.filter(isQualityCode)
        )
    }

    private static func isCodeCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "+")
    }

    /// The prefix tokens and the title after the separator, or nil when the name does not start with a code prefix.
    private static func splitPrefix(_ text: Substring) -> ([Substring], Substring)? {
        var end = text.startIndex
        while end < text.endIndex, isCodeCharacter(text[end]) || text[end] == "-" {
            end = text.index(after: end)
        }
        var run = text[text.startIndex..<end]
        guard !run.isEmpty, run.count <= 30 else { return nil }
        var cursor = end
        if run.last == "-" {
            // `SOC- Toulouse`: the run's own last dash is the separator.
            run = run.dropLast()
        } else {
            while cursor < text.endIndex, text[cursor] == " " { cursor = text.index(after: cursor) }
            guard cursor < text.endIndex, text[cursor] == "-" else { return nil }
            cursor = text.index(after: cursor)
        }
        guard cursor < text.endIndex, text[cursor].isWhitespace else { return nil }
        while cursor < text.endIndex, text[cursor].isWhitespace { cursor = text.index(after: cursor) }
        guard cursor < text.endIndex else { return nil }
        let tokens = run.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...4).contains(tokens.count), tokens.allSatisfy({ (1...6).contains($0.count) }) else { return nil }
        return (tokens, text[cursor...])
    }

    /// Reads `(XX)` of exactly `length` matching characters off the end, when something precedes it.
    private static func trailingGroup(
        _ text: inout Substring, length: Int, where isValid: (Character) -> Bool
    ) -> Substring? {
        while let last = text.last, last.isWhitespace { text = text.dropLast() }
        guard text.last == ")" else { return nil }
        let close = text.index(before: text.endIndex)
        guard let open = text.index(close, offsetBy: -(length + 1), limitedBy: text.startIndex), text[open] == "(" else {
            return nil
        }
        let inner = text[text.index(after: open)..<close]
        guard inner.allSatisfy(isValid) else { return nil }
        var before = text[..<open]
        while let last = before.last, last.isWhitespace { before = before.dropLast() }
        guard !before.isEmpty else { return nil }
        text = before
        return inner
    }

    /// Panels name episodes `Before - S01E01 - The Imposter`; the episode's own title is the part after the code.
    /// A name with nothing after the code is kept whole.
    private static let episodeExpression = try! NSRegularExpression(
        pattern: #"^.*?\bS\d{1,3}\s*E\d{1,4}\s*-\s+(\S.*)$"#, options: [.caseInsensitive]
    )

    static func episodeTitle(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = episodeExpression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return text }
        return String(text[range])
    }

    static func isQualityCode(_ code: String) -> Bool {
        let upper = code.uppercased()
        if ["UHD", "FHD", "HDR", "HDR10", "DV", "3D", "CAM", "HEVC"].contains(upper) { return true }
        // `4K`, `8K` and the panel's typos of them (`4M`, `4L`).
        guard upper.count == 2, let first = upper.first, let last = upper.last else { return false }
        return (first == "4" || first == "8") && last.isLetter
    }

    /// Codes are upper-case (`EN`, `A+`, `IN-TL`). Lower-case is accepted only where a word could not be a title anyway:
    /// short tokens in a multi-token prefix (`in-mm`) or one that names a quality (`4k`). `Thor - Love and Thunder` and
    /// `Spider-Man - …` are titles, and a token needs a letter (`9-1-1` is a title).
    private static func isCodePrefix(_ tokens: [Substring]) -> Bool {
        guard tokens.allSatisfy({ $0.contains(where: \.isLetter) }) else { return false }
        if tokens.allSatisfy({ $0 == $0.uppercased() }) { return true }
        guard tokens.allSatisfy({ $0.count <= 3 }) else { return false }
        return tokens.count > 1 || tokens.contains { isQualityCode(String($0)) }
    }
}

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

/// What a strict TMDB search for a title the panel lists without an id asks for.
struct IPTVMatchQuery: Equatable, Sendable {
    /// The title in Latin script, or the only title the name has.
    var title: String
    /// A second title in another script (`Khafaghan (2024) فیلم کوتاه خفقان` → `فیلم کوتاه خفقان`); TMDB's original
    /// title is often exactly this.
    var nativeTitle: String?
    var year: Int?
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

    // MARK: - Search queries for titles without an id

    /// The title and year a strict TMDB search should use, or nil for a name TMDB does not list: sports events and
    /// fixtures, music videos, trailers, award shows and concerts. Runs only for titles the panel gives no id, in the
    /// background, so it may use regular expressions.
    static func matchQuery(_ raw: String) -> IPTVMatchQuery? {
        let name = raw.replacingOccurrences(of: "\u{00A0}", with: " ")
        let parsed = parse(name)
        // Sports (`SOC`) and music videos (`MV`) are categories TMDB does not cover.
        if parsed.codes.contains(where: { ["SOC", "MV"].contains($0) }) { return nil }
        if matches(eventExpression, name) { return nil }
        var title = parsed.title
        var year = parsed.year
        // `IN=BI - Rupasi`: a prefix the code reader does not accept.
        title = replacing(oddPrefixExpression, in: title, with: "")
        // `Dilnaz Naseeb Wali ｜ HUM TV`: the channel after a bar.
        if let bar = title.firstIndex(where: { $0 == "|" || $0 == "｜" }) { title = String(title[..<bar]) }
        // `MINGA.et.la.cuillère.cassée.2016`: a release name with dots for spaces and the year last.
        if !title.contains(" "), title.filter({ $0 == "." }).count >= 2 {
            var words = title.split(separator: ".").map(String.init)
            if year == nil, let last = words.last, let number = Int(last), (1888...2100).contains(number) {
                year = number
                words.removeLast()
            }
            title = words.joined(separator: " ")
        }
        // `Khafaghan (2024) فیلم کوتاه خفقان`: a Latin title, then the same title in its own script.
        var native: String?
        if let split = title.firstIndex(where: isNonLatinLetter),
           title[..<split].contains(where: { $0.isLetter }) {
            let rest = title[split...].trimmingCharacters(in: .whitespaces)
            native = rest.isEmpty ? nil : rest
            title = String(title[..<split])
        }
        // `(2024)` left inside the title, or a solar-calendar `(1393)`; `( PK)` and other spaced country groups.
        if year == nil, let found = firstYear(in: title) { year = found }
        title = replacing(groupExpression, in: title, with: " ")
        title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -:–"))
        guard title.contains(where: \.isLetter) || title.contains(where: \.isNumber) else { return nil }
        return IPTVMatchQuery(title: title, nativeTitle: native, year: year)
    }

    private static func isNonLatinLetter(_ character: Character) -> Bool {
        guard character.isLetter, let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF, 0xFF21...0xFF5A: return false
        default: return true
        }
    }

    private static func firstYear(in text: String) -> Int? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = yearGroupExpression.firstMatch(in: text, range: range),
              let found = Range(match.range(at: 1), in: text), let number = Int(text[found]),
              (1888...2100).contains(number) else { return nil }
        return number
    }

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func replacing(_ expression: NSRegularExpression, in text: String, with template: String) -> String {
        expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template
        )
    }

    /// Dated fixtures (`20.03.25`, `2024-05-25`), `A vs B`, and the leagues, series and formats TMDB does not list.
    private static let eventExpression = try! NSRegularExpression(
        pattern: #"\b\d{1,2}[./]\d{1,2}[./]\d{2,4}\b|\b\d{4}[-.]\d{2}[-.]\d{2}\b|\s(?:vs?\.?|v)\s"#
            + #"|\b(?:WWE|AEW|UFC|NBA|NFL|NHL|MLB|F1|Formula 1|Formule 1|Grand Prix|MotoGP|WRC|Rallye|Giro"#
            + #"|Trailer|Awards?|Live in|Concert|Highlights|Qualifying|Qualifications|Gruppenphase|WM 20\d\d)\b"#,
        options: [.caseInsensitive]
    )
    private static let oddPrefixExpression = try! NSRegularExpression(pattern: #"^[A-Z]{2,3}=[A-Z]{2,3}\s+-\s+"#)
    private static let yearGroupExpression = try! NSRegularExpression(pattern: #"\((\d{4})\)"#)
    /// `(2024)`, `(1393)`, `( PK)`, `(pk)`: groups that are not part of a title.
    private static let groupExpression = try! NSRegularExpression(
        pattern: #"\(\s*(?:\d{4}|[A-Za-z]{2})\s*\)"#
    )
}

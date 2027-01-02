import Foundation

/// Reads a search describing what happens in a show's episode:
/// "the discovery episode where saru goes back to his home planet",
/// "star trek discovery season 2 episode where saru goes home",
/// "which episode of the office has the fire drill".
///
/// Rules only, as in ``MediaSearchEpisodePhrase``. Returns `nil` for quoted titles,
/// numbered or named episode lookups already handled by ``MediaSearchEpisodePhrase``,
/// and general movie/show filter searches.
public struct MediaSearchEpisodeDescriptionPhrase: Equatable, Sendable {
    /// The show name as written in the query.
    public let show: String
    /// Optional season narrowing when specified alongside the show or episode.
    public let season: Int?
    /// The descriptive plot, character, or event text.
    public let clue: String

    public init(show: String, season: Int? = nil, clue: String) {
        self.show = show
        self.season = season
        self.clue = clue
    }

    public init?(_ text: String) {
        guard !text.contains("\""), !text.contains("\u{201C}") else { return nil }
        guard MediaSearchEpisodePhrase(text) == nil else { return nil }
        var reader = DescriptionReader(text: String(text.prefix(300)))
        guard let phrase = reader.read() else { return nil }
        self = phrase
    }
}

private struct DescriptionReader {
    private struct Word {
        let text: String
        let key: String
    }

    private var words: [Word]

    private static let ordinals = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
        "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth",
    ]
    private static let units = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
    ]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50]

    private static let commands: [[String]] = [
        ["can", "you", "find"], ["could", "you", "find"], ["can", "you"], ["could", "you"],
        ["i", "want", "to", "watch"], ["i", "want", "to", "see"], ["please"], ["hey", "siri"],
        ["search", "for"], ["search"], ["look", "for"], ["find", "me"], ["find"],
        ["show", "me"], ["play", "me"], ["play"], ["watch"], ["put", "on"], ["go", "to"], ["open"], ["get", "me"],
        ["what", "is"], ["whats"], ["which", "is"], ["which"], ["what"], ["remember"],
    ]

    /// Clauses that unambiguously introduce an episode description.
    private static let strongConnectors: [[String]] = [
        ["is", "the", "one", "where"], ["is", "the", "one", "when"], ["is", "the", "one", "with"], ["is", "the", "one", "about"],
        ["that", "is", "about"], ["thats", "about"], ["that", "has"], ["that", "had"], ["that", "features"],
        ["that", "involves"], ["that", "shows"],
        ["is", "about"], ["is", "where"], ["is", "when"], ["is", "with"],
        ["was", "about"], ["was", "where"], ["was", "when"], ["was", "with"],
        ["in", "which"],
        ["where"], ["when"], ["has"], ["had"], ["features"], ["featuring"], ["involving"], ["involves"],
    ]

    private static let weakConnectors: [[String]] = [["about"], ["with"]]

    private static let prepositions: Set<String> = ["of", "from", "in", "on"]
    private static let rejectedShows: Set<String> = [
        "show", "shows", "tv", "tv show", "tv shows", "series",
        "movie", "movies", "film", "films",
        "it", "this", "that", "one", "episode", "ep", "a", "an", "the",
    ]
    private static let weakClueWords: Set<String> = [
        "a", "an", "the", "of", "in", "on", "at", "to", "for", "and", "or", "is", "was", "it", "this", "that",
    ]

    init(text: String) {
        var spaced = ""
        for character in text {
            switch character {
            case "\u{2019}", "\u{2018}", "`": spaced.append("'")
            case ",": spaced.append(" , ")
            case "\u{2013}", "\u{2014}", "?", "!", ";", "(", ")", "#": spaced.append(" ")
            default: spaced.append(character)
            }
        }
        words = spaced.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let key = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0 != "'" && $0 != "." && $0 != ":" }
            return key.isEmpty || key == "-" ? nil : Word(text: String(raw), key: key)
        }
    }

    mutating func read() -> MediaSearchEpisodeDescriptionPhrase? {
        while let command = Self.commands.first(where: { starts(with: $0, at: 0) }), command.count < words.count {
            words.removeFirst(command.count)
        }
        guard words.count >= 4 else { return nil }

        // Locate the episode marker ("episode", "ep", or "one").
        if let result = parseNounFirst() ?? parseShowFirst() {
            return result
        }
        return nil
    }

    /// "[the/a/an] [season N] episode|ep|one (of|from|in|on) <show> [season N] <connector> <clue>"
    private func parseNounFirst() -> MediaSearchEpisodeDescriptionPhrase? {
        for index in words.indices where isEpisodeNoun(words[index].key) {
            guard words.indices.contains(index + 1), Self.prepositions.contains(words[index + 1].key) else { continue }

            // Check that everything before the noun is optional article and/or season qualifier.
            var prefix = Array(words[..<index])
            let leadingSeason = extractSeason(from: &prefix)
            let residual = prefix.filter { !["the", "a", "an", ",", "from", "of"].contains($0.key) }
            guard residual.isEmpty else { continue }

            // "one" without a leading article/season is too broad.
            if words[index].key == "one", index == 0 || (words[0].key != "the" && leadingSeason == nil) {
                continue
            }

            let showStart = index + 2
            guard showStart < words.count else { continue }

            guard let (connectorIndex, connectorLength) = findConnector(in: words, from: showStart, preferStrong: true) else {
                continue
            }
            var showWords = Array(words[showStart..<connectorIndex])
            let trailingSeason = extractSeason(from: &showWords)
            let season = leadingSeason ?? trailingSeason
            let show = cleanShow(showWords, stripLeadingArticle: false)
            let clue = cleanClue(words[(connectorIndex + connectorLength)...])
            guard isValidShow(show), isValidClue(clue) else { continue }
            return .init(show: show, season: season, clue: clue)
        }
        return nil
    }

    /// "[the] <show> [season N] episode|ep|one <connector> <clue>"
    private func parseShowFirst() -> MediaSearchEpisodeDescriptionPhrase? {
        for index in words.indices where index > 0 && isEpisodeNoun(words[index].key) {
            // Do not hijack "the one of <show> where..." or "episode of ...".
            if words.indices.contains(index + 1), Self.prepositions.contains(words[index + 1].key) {
                continue
            }
            guard let connectorLength = matchConnector(at: index + 1) else { continue }

            var showWords = Array(words[..<index])
            let season = extractSeason(from: &showWords)
            let show = cleanShow(showWords, stripLeadingArticle: true)
            let clue = cleanClue(words[(index + 1 + connectorLength)...])

            // "one" requires a leading "the" and a strong plot connector so movie + actor queries
            // like "Air Force One with Harrison Ford" or "Rogue One with Mads Mikkelsen" are ignored.
            if words[index].key == "one" {
                let key = words[index + 1].key
                let startsWithThe = words.first?.key == "the"
                let isStrongPlotConnector = ["where", "when", "that"].contains(key) || starts(with: ["in", "which"], at: index + 1)
                guard startsWithThe, isStrongPlotConnector else { continue }
            }
            guard isValidShow(show), isValidClue(clue) else { continue }
            return .init(show: show, season: season, clue: clue)
        }
        return nil
    }

    private func isEpisodeNoun(_ key: String) -> Bool {
        key == "episode" || key == "ep" || key == "one"
    }

    private func findConnector(in words: [Word], from start: Int, preferStrong: Bool) -> (Int, Int)? {
        if preferStrong {
            for index in start..<words.count where index > start {
                if let length = matchConnector(in: Self.strongConnectors, at: index) {
                    return (index, length)
                }
            }
            for index in start..<words.count where index > start {
                if let length = matchConnector(in: Self.weakConnectors, at: index) {
                    return (index, length)
                }
            }
            return nil
        }
        for index in start..<words.count where index > start {
            if let length = matchConnector(at: index) { return (index, length) }
        }
        return nil
    }

    private func matchConnector(at index: Int) -> Int? {
        matchConnector(in: Self.strongConnectors, at: index) ?? matchConnector(in: Self.weakConnectors, at: index)
    }

    private func matchConnector(in list: [[String]], at index: Int) -> Int? {
        for pattern in list where starts(with: pattern, at: index) {
            return pattern.count
        }
        return nil
    }

    /// Extracts an optional season reference ("season 2", "2nd season", "second season", "s2")
    /// from the provided show/prefix slice, removing those tokens.
    private func extractSeason(from slice: inout [Word]) -> Int? {
        var index = 0
        while index < slice.count {
            let key = slice[index].key
            if (key == "season" || key == "series"), let (number, length) = parseNumber(in: slice, at: index + 1), number > 0 {
                slice.removeSubrange(index...(index + length))
                return number
            }
            if index + 1 < slice.count, slice[index + 1].key == "season", let number = parseOrdinal(key), number > 0 {
                slice.removeSubrange(index...(index + 1))
                return number
            }
            if let match = key.wholeMatch(of: #/s([0-9]{1,2})/#), let number = Int(match.1), number > 0 {
                slice.remove(at: index)
                return number
            }
            index += 1
        }
        return nil
    }

    private func parseNumber(in slice: [Word], at index: Int) -> (Int, length: Int)? {
        guard slice.indices.contains(index) else { return nil }
        let key = slice[index].key
        if let value = Int(key), (0...999).contains(value) { return (value, 1) }
        if let value = Self.units.firstIndex(of: key) { return (value, 1) }
        for part in key.split(separator: "-") where part.count < key.count {
            guard let ten = Self.tens[String(part)],
                  let last = key.split(separator: "-").last,
                  let unit = Self.units.firstIndex(of: String(last)),
                  (1...9).contains(unit) else { return nil }
            return (ten + unit, 1)
        }
        guard let ten = Self.tens[key] else { return nil }
        if slice.indices.contains(index + 1),
           let unit = Self.units.firstIndex(of: slice[index + 1].key),
           (1...9).contains(unit) {
            return (ten + unit, 2)
        }
        return (ten, 1)
    }

    private func parseOrdinal(_ key: String) -> Int? {
        if let value = Self.ordinals.firstIndex(of: key) { return value + 1 }
        return key.wholeMatch(of: #/([0-9]{1,3})(?:st|nd|rd|th)/#).flatMap { Int($0.1) }
    }

    private func cleanShow(_ raw: [Word], stripLeadingArticle: Bool) -> String {
        var slice = raw
        while let last = slice.last, [",", "of", "from", "in", "on", "the", "a", "an"].contains(last.key) {
            slice.removeLast()
        }
        while let first = slice.first, first.key == "," || first.key == "of" || first.key == "from" {
            slice.removeFirst()
        }
        if stripLeadingArticle, let first = slice.first, first.key == "the", slice.count > 1 {
            slice.removeFirst()
        }
        return slice.map(\.text).joined(separator: " ")
            .replacingOccurrences(of: " ,", with: ",")
            .trimmingCharacters(in: CharacterSet(charactersIn: ", :-"))
    }

    private func cleanClue(_ raw: ArraySlice<Word>) -> String {
        var slice = Array(raw)
        while let first = slice.first, first.key == "," { slice.removeFirst() }
        while let last = slice.last, last.key == "," { slice.removeLast() }
        return slice.map(\.text).joined(separator: " ")
            .replacingOccurrences(of: " ,", with: ",")
            .trimmingCharacters(in: CharacterSet(charactersIn: ", :-"))
    }

    private func isValidShow(_ show: String) -> Bool {
        let normalized = show.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, !Self.rejectedShows.contains(normalized) else { return false }
        return normalized.contains(where: { $0.isLetter || $0.isNumber })
    }

    private func isValidClue(_ clue: String) -> Bool {
        let tokens = clue.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        return tokens.contains { token in
            !Self.weakClueWords.contains(token) && (token.count >= 2 || token.allSatisfy(\.isNumber))
        }
    }

    private func starts(with keys: [String], at index: Int) -> Bool {
        index + keys.count <= words.count && zip(keys, words[index...]).allSatisfy { $0 == $1.key }
    }
}

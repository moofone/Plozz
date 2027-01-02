import Foundation

/// Reads a search for an episode or a season: "discovery season 2 episode 6", "s2e6 of
/// discovery", "the last episode of lost". `nil` for everything else.
///
/// Rules only, as in ``MediaSearchPhrase``. An exact title still outranks this, because
/// "Open Season 2" is a film.
public struct MediaSearchEpisodePhrase: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        case number(Int)
        /// The newest that has aired.
        case last
        case named(String)
    }

    /// The show as said.
    public let show: String
    /// `nil` when only an episode was given, which then counts from the show's first.
    public let season: Int?
    /// The last season, of a "season finale" or "latest season".
    public let isLastSeason: Bool
    /// `nil` asks for the whole season.
    public let episode: Place?

    public init(show: String, season: Int? = nil, isLastSeason: Bool = false, episode: Place? = nil) {
        self.show = show
        self.season = season
        self.isLastSeason = isLastSeason
        self.episode = episode
    }

    public init?(_ text: String) {
        guard !text.contains("\""), !text.contains("\u{201C}") else { return nil }
        var reader = Reader(text: String(text.prefix(300)))
        guard let phrase = reader.read() else { return nil }
        self = phrase
    }
}

private struct Reader {
    private struct Word { let text, key: String }

    private var words: [Word]
    private var season: Int?
    private var isLastSeason = false
    private var episode: MediaSearchEpisodePhrase.Place?

    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
                                   "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth"]
    private static let units = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                                "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50]
    private static let latest: Set<String> = ["last", "latest", "newest", "final"]
    private static let commands: [[String]] = [
        ["can", "you"], ["could", "you"], ["i", "want", "to", "watch"], ["i", "want", "to", "see"], ["please"], ["hey", "siri"],
        ["search", "for"], ["search"], ["look", "for"], ["find", "me"], ["find"], ["show", "me"], ["play", "me"], ["play"], ["watch"],
        ["put", "on"], ["go", "to"], ["open"], ["get", "me"],
    ]
    /// Join the numbers to each other and to the show, and belong to neither.
    private static let joints: Set<String> = ["of", "from", "in", "on", "the", "and", ",", "for"]
    private static let names: Set<String> = ["called", "named", "titled"]
    private static let interrogatives: Set<String> = ["which", "what", "whats"]
    private static let descriptiveSingleMarkers: Set<String> = [
        "where", "when", "has", "had", "featuring", "features", "involving", "about",
    ]
    private static let descriptivePairMarkers: [[String]] = [
        ["that", "has"], ["in", "which"], ["is", "about"],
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
        words = spaced.split(whereSeparator: \.isWhitespace).compactMap { word in
            let key = word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0 != "'" && $0 != "." && $0 != ":" }
            return key.isEmpty || key == "-" ? nil : Word(text: String(word), key: key)
        }
    }

    mutating func read() -> MediaSearchEpisodePhrase? {
        while let command = Self.commands.first(where: { starts(with: $0, at: 0) }), command.count < words.count {
            // "Open Season 2" is a film, and nobody says "watch season 2" without a show.
            words.removeFirst(command.count)
        }
        // What happens in it is for the AI service to find.
        if hasDescriptiveClause() { return nil }

        guard let name = takeName(), takeNumbers() || name != "" else { return nil }
        if !name.isEmpty { episode = .named(name) }
        guard season != nil || isLastSeason || episode != nil else { return nil }
        trimJoints()
        let show = words.map(\.text).joined(separator: " ").replacingOccurrences(of: " ,", with: ",")
            .trimmingCharacters(in: CharacterSet(charactersIn: ", :-"))
        guard !show.isEmpty else { return nil }
        // The films are numbered as episodes, and aren't a show.
        if season == nil, case .number = episode, words.map(\.key) == ["star", "wars"] { return nil }
        return .init(show: show, season: season, isLastSeason: isLastSeason, episode: episode)
    }

    // MARK: Names

    /// "the episode of friends called the last one", "the red angel episode of discovery".
    /// Empty when no name was given, `nil` when the words can't be split.
    private mutating func takeName() -> String? {
        guard let noun = words.firstIndex(where: { $0.key == "episode" }) else { return "" }
        if let called = words[noun...].firstIndex(where: { Self.names.contains($0.key) }) {
            var end = words.count
            // "the episode called ozymandias of breaking bad"
            if called == noun + 1, let of = words[called...].lastIndex(where: { ["of", "from"].contains($0.key) }), of > called + 1, of + 1 < end { end = of }
            guard called + 1 < end else { return nil }
            let name = text(called + 1..<end)
            words.removeSubrange(called..<end)
            words.remove(at: noun)
            return name
        }
        // Between the article and the noun, unless that is a number.
        guard matches(["of", "from"], at: noun + 1), noun + 2 < words.count, words.first?.key == "the" || noun > 0 else { return "" }
        let start = words[0].key == "the" ? 1 : 0
        guard start < noun,
              !words[start..<noun].contains(where: { Self.interrogatives.contains($0.key) }),
              !matches(Array(Self.latest), at: noun - 1), ordinal(at: noun - 1) == nil,
              !words[..<noun].contains(where: { $0.key == "season" }), code(at: noun - 1) == nil else { return "" }
        let name = text(start..<noun)
        words.removeSubrange(0...noun)
        return name
    }

    // MARK: Numbers

    private mutating func takeNumbers() -> Bool {
        var index = 0
        while index < words.count {
            // "S02E06" and "2x06"
            if let code = code(at: index) {
                season = code.season
                if let number = code.episode { episode = .number(number) }
                words.remove(at: index)
                continue
            }
            if matches(["season", "series"], at: index), let (number, length) = number(at: index + 1) {
                season = number
                words.removeSubrange(index...index + length)
                continue
            }
            if matches(["episode", "ep"], at: index), let (number, length) = number(at: index + 1), number > 0 {
                episode = .number(number)
                words.removeSubrange(index...index + length)
                continue
            }
            if matches(["season"], at: index + 1), let number = ordinal(at: index) {
                season = number
                words.removeSubrange(index...index + 1)
                continue
            }
            if matches(["episode"], at: index + 1), let number = ordinal(at: index) {
                episode = .number(number)
                words.removeSubrange(index...index + 1)
                continue
            }
            if Self.latest.contains(words[index].key), matches(["season"], at: index + 1) {
                isLastSeason = true
                words.removeSubrange(index...index + 1)
                continue
            }
            if Self.latest.contains(words[index].key), matches(["episode"], at: index + 1) {
                episode = .last
                words.removeSubrange(index...index + 1)
                continue
            }
            if matches(["season", "series"], at: index), matches(["finale"], at: index + 1) {
                episode = .last
                if words[index].key == "series" { isLastSeason = true }
                words.removeSubrange(index...index + 1)
                continue
            }
            index += 1
        }
        if episode == .last, season == nil { isLastSeason = true }
        return season != nil || isLastSeason || episode != nil
    }

    private func code(at index: Int) -> (season: Int, episode: Int?)? {
        guard words.indices.contains(index) else { return nil }
        let key = words[index].key
        if let match = key.wholeMatch(of: #/s([0-9]{1,2})e([0-9]{1,3})/#) ?? key.wholeMatch(of: #/([0-9]{1,2})x([0-9]{2,3})/#),
           let season = Int(match.1), let episode = Int(match.2), episode > 0 {
            return (season, episode)
        }
        return nil
    }

    private func number(at index: Int) -> (Int, length: Int)? {
        guard words.indices.contains(index) else { return nil }
        let key = words[index].key
        if let value = Int(key), (0...999).contains(value) { return (value, 1) }
        if let value = Self.units.firstIndex(of: key) { return (value, 1) }
        for part in key.split(separator: "-") where part.count < key.count {
            guard let ten = Self.tens[String(part)], let last = key.split(separator: "-").last,
                  let unit = Self.units.firstIndex(of: String(last)), (1...9).contains(unit) else { return nil }
            return (ten + unit, 1)
        }
        guard let ten = Self.tens[key] else { return nil }
        if words.indices.contains(index + 1), let unit = Self.units.firstIndex(of: words[index + 1].key), (1...9).contains(unit) {
            return (ten + unit, 2)
        }
        return (ten, 1)
    }

    private func ordinal(at index: Int) -> Int? {
        guard words.indices.contains(index) else { return nil }
        let key = words[index].key
        if let value = Self.ordinals.firstIndex(of: key) { return value + 1 }
        return key.wholeMatch(of: #/([0-9]{1,3})(?:st|nd|rd|th)/#).flatMap { Int($0.1) }
    }

    // MARK: Words

    /// Small words left at the ends once the numbers are gone. "The Office" keeps its article.
    private mutating func trimJoints() {
        while let last = words.last, Self.joints.contains(last.key), words.count > 1 { words.removeLast() }
        while words.count > 1, Self.joints.contains(words[0].key),
              words[0].key != "the" || Self.joints.contains(words[1].key) { words.removeFirst() }
        if words.count == 1, Self.joints.contains(words[0].key) { words = [] }
        // "the last episode of season 2 of lost" leaves joints inside only next to where numbers were.
    }

    private func hasDescriptiveClause() -> Bool {
        if words.indices.contains(where: { matches(["episode", "one"], at: $0) && matches(["where", "when", "with", "about"], at: $0 + 1) }) {
            return true
        }
        let hasCode = words.indices.contains { code(at: $0) != nil }
        let hasEpisodeNumber = words.indices.contains { index in
            (matches(["episode", "ep"], at: index) && (number(at: index + 1)?.0 ?? 0) > 0)
                || (ordinal(at: index) != nil && matches(["episode"], at: index + 1))
        }
        let hasLastOrFinale = words.indices.contains { index in
            (Self.latest.contains(words[index].key) && matches(["episode"], at: index + 1))
                || (matches(["season", "series"], at: index) && matches(["finale"], at: index + 1))
        }
        guard !hasCode, !hasEpisodeNumber, !hasLastOrFinale,
              let noun = words.firstIndex(where: { $0.key == "episode" || $0.key == "one" })
        else { return false }
        if words[noun...].contains(where: { Self.names.contains($0.key) }) { return false }
        for index in (noun + 1)..<words.count {
            if Self.descriptiveSingleMarkers.contains(words[index].key) { return true }
            if Self.descriptivePairMarkers.contains(where: { starts(with: $0, at: index) }) { return true }
        }
        return false
    }

    private func text(_ range: Range<Int>) -> String { words[range].map(\.text).joined(separator: " ") }
    private func matches(_ keys: [String], at index: Int) -> Bool { words.indices.contains(index) && keys.contains(words[index].key) }
    private func starts(with keys: [String], at index: Int) -> Bool {
        index + keys.count <= words.count && zip(keys, words[index...]).allSatisfy { $0 == $1.key }
    }
}

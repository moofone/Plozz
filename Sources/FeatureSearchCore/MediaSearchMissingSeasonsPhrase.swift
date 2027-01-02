import Foundation

/// Reads a search asking which seasons of a show are missing or owned, such as
/// "what seasons of breaking bad am I missing", "missing seasons of severance", or
/// "do we have all seasons of game of thrones". `nil` for everything else.
///
/// Rules only, as in ``MediaSearchEpisodePhrase``. Quotes opt out so an exact title
/// search stays untouched.
public struct MediaSearchMissingSeasonsPhrase: Equatable, Sendable {
    public enum Scope: Equatable, Sendable {
        case missing
        case all
    }

    /// The cleaned show name, preserving leading articles like "The Office".
    public let show: String
    /// Whether the viewer asked for missing seasons (default) or all seasons they have.
    public let initialScope: Scope

    public init(show: String, initialScope: Scope = .missing) {
        self.show = show
        self.initialScope = initialScope
    }

    public init?(_ text: String) {
        guard !text.contains("\""), !text.contains("\u{201C}") else { return nil }
        var reader = MissingSeasonsReader(text: String(text.prefix(300)))
        guard let phrase = reader.read() else { return nil }
        self = phrase
    }
}

private struct MissingSeasonsReader {
    private struct Word { let text, key: String }

    private var words: [Word]

    private static let commands: [[String]] = [
        ["can", "you", "tell", "me"], ["could", "you", "tell", "me"],
        ["can", "you", "check"], ["could", "you", "check"],
        ["can", "you", "show", "me"], ["could", "you", "show", "me"],
        ["i", "want", "to", "know"], ["i", "want", "to", "see"], ["i", "need", "to", "know"],
        ["tell", "me"], ["check"], ["please"], ["hey", "siri"],
        ["show", "me"], ["find", "me"], ["find"], ["list"], ["see"],
        ["look", "up"], ["search", "for"], ["search"],
    ]

    private static let leadingQuestionPrefixes: [[String]] = [
        ["are", "there", "any"], ["are", "there"], ["is", "there", "any"], ["is", "there"],
        ["am", "i", "missing", "any"], ["am", "i", "missing", "some"], ["am", "i", "missing", "the"], ["am", "i", "missing"],
        ["are", "we", "missing", "any"], ["are", "we", "missing", "some"], ["are", "we", "missing", "the"], ["are", "we", "missing"],
        ["which"], ["what"], ["any"], ["all", "the"], ["all"], ["the"],
    ]

    private static let prepositions: Set<String> = ["of", "from", "in", "for"]

    private static let trailingFillers: [[String]] = [
        ["on", "my", "server"], ["on", "our", "server"], ["on", "the", "server"],
        ["right", "now"], ["currently"], ["yet"], ["please"],
    ]

    private static let libraryLocationFillers: [[String]] = [
        ["in", "my", "library"], ["in", "our", "library"], ["in", "the", "library"],
    ]

    private static let missingTails: [[String]] = [
        ["that", "i", "am", "missing"], ["that", "we", "are", "missing"],
        ["which", "i", "am", "missing"], ["which", "we", "are", "missing"],
        ["that", "im", "missing"], ["that", "were", "missing"],
        ["which", "im", "missing"], ["which", "were", "missing"],
        ["that", "i", "dont", "have"], ["that", "we", "dont", "have"],
        ["that", "i", "do", "not", "have"], ["that", "we", "do", "not", "have"],
        ["that", "i", "dont", "own"], ["that", "we", "dont", "own"],
        ["that", "i", "do", "not", "own"], ["that", "we", "do", "not", "own"],
        ["that", "i", "havent", "got"], ["that", "we", "havent", "got"],
        ["that", "i", "have", "not", "got"], ["that", "we", "have", "not", "got"],
        ["that", "are", "missing"], ["which", "are", "missing"],
        ["that", "are", "still", "missing"], ["are", "still", "missing"],
        ["that", "arent", "in", "my", "library"], ["that", "arent", "in", "our", "library"],
        ["that", "arent", "in", "the", "library"], ["that", "are", "not", "in", "my", "library"],
        ["that", "are", "not", "in", "our", "library"], ["that", "are", "not", "in", "the", "library"],
        ["that", "arent", "available"], ["that", "are", "not", "available"],
        ["that", "arent", "downloaded"], ["that", "are", "not", "downloaded"],
        ["arent", "in", "my", "library"], ["arent", "in", "our", "library"], ["arent", "in", "the", "library"],
        ["are", "not", "in", "my", "library"], ["are", "not", "in", "our", "library"], ["are", "not", "in", "the", "library"],
        ["arent", "available"], ["are", "not", "available"], ["arent", "downloaded"], ["are", "not", "downloaded"],
        ["am", "i", "missing"], ["are", "we", "missing"],
        ["i", "am", "missing"], ["we", "are", "missing"],
        ["im", "missing"], ["were", "missing"],
        ["are", "missing"], ["is", "missing"], ["missing"],
        ["do", "i", "not", "have"], ["do", "we", "not", "have"],
        ["dont", "i", "have"], ["dont", "we", "have"],
        ["do", "i", "not", "own"], ["do", "we", "not", "own"],
        ["dont", "i", "own"], ["dont", "we", "own"],
        ["i", "do", "not", "have"], ["we", "do", "not", "have"],
        ["i", "dont", "have"], ["we", "dont", "have"],
        ["i", "do", "not", "own"], ["we", "do", "not", "own"],
        ["i", "dont", "own"], ["we", "dont", "own"],
        ["i", "havent", "got"], ["we", "havent", "got"],
        ["i", "have", "not", "got"], ["we", "have", "not", "got"],
        ["i", "havent", "added"], ["we", "havent", "added"],
        ["i", "havent", "downloaded"], ["we", "havent", "downloaded"],
        ["havent", "i", "got"], ["havent", "we", "got"],
    ]

    private static let haveTails: [[String]] = [
        ["do", "i", "have"], ["do", "we", "have"],
        ["do", "i", "own"], ["do", "we", "own"],
        ["have", "i", "got"], ["have", "we", "got"],
        ["that", "i", "have"], ["that", "we", "have"],
        ["that", "i", "own"], ["that", "we", "own"],
        ["i", "have"], ["we", "have"],
        ["i", "own"], ["we", "own"],
        ["are", "in", "my", "library"], ["are", "in", "our", "library"], ["are", "in", "the", "library"],
        ["in", "my", "library"], ["in", "our", "library"], ["in", "the", "library"],
        ["are", "available"], ["are", "owned"],
    ]

    private static let allSeasonsPrefixes: [[String]] = [
        ["do", "we", "have", "all", "the", "seasons"],
        ["do", "i", "have", "all", "the", "seasons"],
        ["do", "we", "have", "all", "seasons"],
        ["do", "i", "have", "all", "seasons"],
        ["do", "we", "have", "every", "season"],
        ["do", "i", "have", "every", "season"],
        ["do", "we", "own", "all", "the", "seasons"],
        ["do", "i", "own", "all", "the", "seasons"],
        ["do", "we", "own", "all", "seasons"],
        ["do", "i", "own", "all", "seasons"],
        ["do", "we", "own", "every", "season"],
        ["do", "i", "own", "every", "season"],
        ["have", "we", "got", "all", "the", "seasons"],
        ["have", "i", "got", "all", "the", "seasons"],
        ["have", "we", "got", "all", "seasons"],
        ["have", "i", "got", "all", "seasons"],
        ["have", "we", "got", "every", "season"],
        ["have", "i", "got", "every", "season"],
        ["which", "seasons", "do", "we", "have"],
        ["which", "seasons", "do", "i", "have"],
        ["what", "seasons", "do", "we", "have"],
        ["what", "seasons", "do", "i", "have"],
        ["which", "seasons", "do", "we", "own"],
        ["which", "seasons", "do", "i", "own"],
        ["what", "seasons", "do", "we", "own"],
        ["what", "seasons", "do", "i", "own"],
        ["which", "seasons", "have", "we", "got"],
        ["which", "seasons", "have", "i", "got"],
        ["what", "seasons", "have", "we", "got"],
        ["what", "seasons", "have", "i", "got"],
    ]

    private static let missingSeasonsPrefixes: [[String]] = [
        ["which", "seasons", "am", "i", "missing"],
        ["which", "seasons", "are", "we", "missing"],
        ["what", "seasons", "am", "i", "missing"],
        ["what", "seasons", "are", "we", "missing"],
        ["which", "seasons", "are", "missing"],
        ["what", "seasons", "are", "missing"],
        ["which", "seasons", "are", "still", "missing"],
        ["what", "seasons", "are", "still", "missing"],
        ["which", "seasons", "is", "missing"],
        ["what", "seasons", "is", "missing"],
        ["which", "seasons", "dont", "i", "have"],
        ["which", "seasons", "dont", "we", "have"],
        ["what", "seasons", "dont", "i", "have"],
        ["what", "seasons", "dont", "we", "have"],
        ["which", "seasons", "do", "i", "not", "have"],
        ["which", "seasons", "do", "we", "not", "have"],
        ["what", "seasons", "do", "i", "not", "have"],
        ["what", "seasons", "do", "we", "not", "have"],
        ["which", "seasons", "dont", "i", "own"],
        ["which", "seasons", "dont", "we", "own"],
        ["what", "seasons", "dont", "i", "own"],
        ["what", "seasons", "dont", "we", "own"],
        ["which", "seasons", "arent", "in", "my", "library"],
        ["which", "seasons", "arent", "in", "our", "library"],
        ["what", "seasons", "arent", "in", "my", "library"],
        ["what", "seasons", "arent", "in", "our", "library"],
    ]

    private static let rejectedShows: Set<String> = [
        "it", "them", "this", "that", "these", "those",
        "show", "shows", "series", "tv", "tv show", "tv shows",
        "any show", "any shows", "all shows", "some shows", "which shows", "what shows",
        "any series", "all series", "which series", "what series",
        "movie", "movies", "film", "films",
        "library", "my library", "our library", "the library",
        "server", "my server", "our server", "the server",
        "all", "any", "some", "none", "more", "every",
        "action", "link", "person", "persons", "piece", "pieces",
    ]

    init(text: String) {
        var spaced = ""
        for character in text {
            switch character {
            case "\u{2019}", "\u{2018}", "`": spaced.append("'")
            case ",", "?", "!", ";", "(", ")", "\u{2013}", "\u{2014}": spaced.append(" ")
            default: spaced.append(character)
            }
        }
        words = spaced.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let cleaned = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let key = cleaned
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0 != "'" && $0 != "." && $0 != ":" }
            return key.isEmpty || key == "-" ? nil : Word(text: cleaned, key: key)
        }
    }

    mutating func read() -> MediaSearchMissingSeasonsPhrase? {
        while let command = Self.commands.first(where: { starts(with: $0, at: 0) }), command.count < words.count {
            words.removeFirst(command.count)
        }
        while let filler = Self.trailingFillers.first(where: { ends(with: $0) }), filler.count < words.count {
            words.removeLast(filler.count)
        }
        // Only strip "in my/our/the library" when it isn't part of a tail like "aren't in my library",
        // "are in my library", or "seasons of <show> in my library".
        while let filler = Self.libraryLocationFillers.first(where: { ends(with: $0) }), filler.count < words.count {
            let stem = words.dropLast(filler.count)
            let before = stem.last?.key
            guard before != "arent", before != "not", before != "are", before != "seasons" else { break }
            if isSeasonsOfWithoutTail(stem) { break }
            words.removeLast(filler.count)
        }

        // Single numbered seasons like "missing season 2" or "lost season 2 missing" are not missing-seasons queries.
        if containsSingleNumberedSeason() { return nil }

        if let show = matchPrefixed(Self.allSeasonsPrefixes) {
            return makePhrase(show, scope: .all)
        }
        if let show = matchPrefixed(Self.missingSeasonsPrefixes) {
            return makePhrase(show, scope: .missing)
        }
        if let phrase = matchAmIMissingPrefix() {
            return phrase
        }
        if let phrase = matchMissingSeasonsPrefix() {
            return phrase
        }
        if let phrase = matchMissingSeasonsSuffix() {
            return phrase
        }
        if let phrase = matchSeasonsOfShowWithTail() {
            return phrase
        }
        return nil
    }

    /// Rejects "missing season 2" / "breaking bad missing season 3" / "season two".
    private func containsSingleNumberedSeason() -> Bool {
        guard words.count >= 2 else { return false }
        for index in 0..<(words.count - 1) where words[index].key == "season" {
            let next = words[index + 1].key
            if Int(next) != nil || Self.numberWords.contains(next) { return true }
        }
        return false
    }

    private static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        "twenty", "thirty", "forty", "fifty",
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
    ]

    private func matchPrefixed(_ prefixes: [[String]]) -> ArraySlice<Word>? {
        for prefix in prefixes where starts(with: prefix, at: 0) {
            let after = prefix.count
            guard after < words.count else { continue }
            guard Self.prepositions.contains(words[after].key), after + 1 < words.count else { continue }
            return words[(after + 1)...]
        }
        return nil
    }

    /// "am I missing any seasons of the office", "are we missing seasons of lost"
    private func matchAmIMissingPrefix() -> MediaSearchMissingSeasonsPhrase? {
        let prefixes: [[String]] = [
            ["am", "i", "missing", "any", "seasons"],
            ["am", "i", "missing", "some", "seasons"],
            ["am", "i", "missing", "the", "seasons"],
            ["am", "i", "missing", "seasons"],
            ["am", "i", "missing", "a", "season"],
            ["are", "we", "missing", "any", "seasons"],
            ["are", "we", "missing", "some", "seasons"],
            ["are", "we", "missing", "the", "seasons"],
            ["are", "we", "missing", "seasons"],
            ["are", "we", "missing", "a", "season"],
            ["are", "there", "any", "missing", "seasons"],
            ["are", "there", "missing", "seasons"],
            ["is", "there", "any", "missing", "seasons"],
        ]
        if let show = matchPrefixed(prefixes) {
            return makePhrase(show, scope: .missing)
        }
        return nil
    }

    /// "missing seasons of severance", "which missing seasons of lost"
    private func matchMissingSeasonsPrefix() -> MediaSearchMissingSeasonsPhrase? {
        var start = 0
        if let prefix = Self.leadingQuestionPrefixes.first(where: { starts(with: $0, at: 0) }) {
            start = prefix.count
        }
        guard start + 3 < words.count,
              words[start].key == "missing",
              words[start + 1].key == "seasons",
              Self.prepositions.contains(words[start + 2].key)
        else { return nil }
        return makePhrase(words[(start + 3)...], scope: .missing)
    }

    /// "severance missing seasons", "the office missing seasons"
    private func matchMissingSeasonsSuffix() -> MediaSearchMissingSeasonsPhrase? {
        guard words.count >= 3, ends(with: ["missing", "seasons"]) else { return nil }
        return makePhrase(words[..<(words.count - 2)], scope: .missing)
    }

    /// "what seasons of breaking bad am I missing", "seasons of lost I don't have",
    /// "which seasons of friends do we have".
    private func matchSeasonsOfShowWithTail() -> MediaSearchMissingSeasonsPhrase? {
        var start = 0
        if let prefix = Self.leadingQuestionPrefixes.first(where: { starts(with: $0, at: 0) }) {
            start = prefix.count
        }
        guard start + 2 < words.count,
              words[start].key == "seasons",
              Self.prepositions.contains(words[start + 1].key)
        else { return nil }
        let rest = words[(start + 2)...]
        if let tail = Self.missingTails.first(where: { ends(rest, with: $0) }), tail.count < rest.count {
            return makePhrase(rest.dropLast(tail.count), scope: .missing)
        }
        if let tail = Self.haveTails.first(where: { ends(rest, with: $0) }), tail.count < rest.count {
            return makePhrase(rest.dropLast(tail.count), scope: .all)
        }
        return nil
    }

    private func makePhrase(_ slice: ArraySlice<Word>, scope: MediaSearchMissingSeasonsPhrase.Scope) -> MediaSearchMissingSeasonsPhrase? {
        var kept = Array(slice)
        while let first = kept.first, Self.prepositions.contains(first.key) { kept.removeFirst() }
        while let last = kept.last,
              Self.prepositions.contains(last.key) || ["and", "with", "that", "which", "have", "having"].contains(last.key) {
            kept.removeLast()
        }
        guard !kept.isEmpty else { return nil }

        let keyPhrase = kept.map(\.key).joined(separator: " ")
        guard !Self.rejectedShows.contains(keyPhrase) else { return nil }

        // Avoid turning "missing seasons of X" with leftover question syntax into a bogus show title.
        let show = kept.map(\.text).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ", :-?!"))
        guard !show.isEmpty else { return nil }
        return MediaSearchMissingSeasonsPhrase(show: show, initialScope: scope)
    }

    private func isSeasonsOfWithoutTail(_ slice: ArraySlice<Word>) -> Bool {
        var start = slice.startIndex
        if let prefix = Self.leadingQuestionPrefixes.first(where: {
            slice.count >= $0.count && zip($0, slice).allSatisfy { $0 == $1.key }
        }) {
            start = slice.index(start, offsetBy: prefix.count)
        }
        guard slice.distance(from: start, to: slice.endIndex) >= 3,
              slice[start].key == "seasons",
              Self.prepositions.contains(slice[slice.index(after: start)].key)
        else { return false }
        let rest = slice[slice.index(start, offsetBy: 2)...]
        let hasMissingTail = Self.missingTails.contains { ends(rest, with: $0) && $0.count < rest.count }
        let hasHaveTail = Self.haveTails.contains { ends(rest, with: $0) && $0.count < rest.count }
        return !hasMissingTail && !hasHaveTail
    }

    private func starts(with keys: [String], at index: Int) -> Bool {
        index + keys.count <= words.count && zip(keys, words[index...]).allSatisfy { $0 == $1.key }
    }

    private func ends(with keys: [String]) -> Bool {
        ends(words[...], with: keys)
    }

    private func ends(_ slice: ArraySlice<Word>, with keys: [String]) -> Bool {
        slice.count >= keys.count && zip(keys, slice.suffix(keys.count)).allSatisfy { $0 == $1.key }
    }
}

import Foundation

/// Reads typed or dictated Live TV search text as the name or content the viewer is looking for.
///
/// "find channels with pokemon", "show me anything matching pokemon", "which channels have pokemon" and
/// "Search for Pokémon." all search for "pokemon": request wording (commands, quantifiers, a noun that says where to
/// look and the word that introduces the subject) is not part of the name. Text in quotes is searched exactly.
///
/// Some wording can also be part of a name: "find Disney Channel" names a channel, "find cbc halifax channel" asks for
/// CBC Halifax. Such a request has more than one reading, most specific first (`["disney channel", "disney"]`,
/// `["cbc halifax channel", "cbc halifax"]`). A search uses the first reading that finds anything, so the exact name
/// wins when it exists and the shorter reading answers when it does not.
///
/// Readings are lower-cased with diacritics folded; apostrophes are kept straight ("grey's") and abbreviation stops
/// are kept ("u.s."), so they still match the channel names and guide text they came from.
///
/// When the request ends by saying when ("smurfs now", "channels playing hockey in the next 2 hours", "news tonight"),
/// that is its `window` and not part of the readings. The words as said stay the last reading, so a name that ends in
/// such a word is still found.
public struct LiveTVSearchPhrase: Equatable, Sendable {
    /// At most three readings, most specific first. Empty only when the text is blank.
    public let readings: [String]
    /// The time the request names, if it names one.
    public let window: LiveTVSearchWindow?

    public init(_ text: String) {
        (readings, window) = Self.read(String(text.prefix(2_048)))
    }

    /// The most specific reading; empty when the text is blank.
    public var name: String { readings.first ?? "" }

    /// The first reading for which `hasMatch` finds anything, or the most specific reading when none does.
    public func firstReading(where hasMatch: (String) throws -> Bool) rethrows -> String {
        for reading in readings where try hasMatch(reading) { return reading }
        return name
    }

    /// The most specific reading of `text`.
    public static func nameText(from text: String) -> String { LiveTVSearchPhrase(text).name }

    // MARK: Reading

    private struct Word: Equatable {
        /// Lower-cased, diacritics folded, straight apostrophes.
        let text: String
        /// `text` without apostrophes or stops, for recognising wording ("what's" is "whats").
        let key: String
        /// Upper-case "US" is the country, never the "us" of "show us".
        let isCountryUS: Bool
    }

    private static func read(_ text: String) -> ([String], LiveTVSearchWindow?) {
        if let quoted = quotedSubject(text) {
            let words = normalizedWords(quoted)
            // "\"the smurfs\" tonight": the time is said outside the quotes.
            let window = timeSuffix(in: normalizedWords(text))?.window
            return (words.isEmpty ? [] : [words.map(\.text).joined(separator: " ")], window)
        }
        let words = normalizedWords(text)
        guard !words.isEmpty else {
            // Symbols alone ("#####") are searched as typed, never widened to everything.
            let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return (typed.isEmpty ? [] : [typed], nil)
        }
        let time = timeSuffix(in: words)
        var readings: [[Word]] = []
        let parsed = parse(time.map { Array(words.dropLast($0.length)) } ?? words)
        readings.append(contentsOf: parsed)
        // Wording that was stripped may yet be the name ("Show Boat"): the text as said is the last resort.
        readings.append(words)
        var seen = Set<String>()
        var result: [String] = []
        for reading in readings where !reading.isEmpty {
            let joined = reading.map(\.text).joined(separator: " ")
            if seen.insert(joined).inserted { result.append(joined) }
            if result.count == 3 { break }
        }
        return (result, time?.window)
    }

    /// Readings after removing request wording, most specific first; empty when nothing was wording.
    private static func parse(_ input: [Word]) -> [[Word]] {
        var words = input[...]
        func dropPrefix(_ candidates: [[String]]) -> Bool {
            guard let match = candidates.first(where: { starts(words, with: $0) }) else { return false }
            guard words.count > match.count else { return false }
            words = words.dropFirst(match.count)
            return true
        }
        func dropSuffix(_ candidates: [[String]]) {
            guard let match = candidates.first(where: { ends(words, with: $0) }), words.count > match.count else { return }
            words = words.dropLast(match.count)
        }

        while dropPrefix(politeness) {}
        dropSuffix(trailingPoliteness)
        let hadCommand = dropPrefix(commands)
        if hadCommand, let first = words.first, objects.contains(first.key), !first.isCountryUS, words.count > 1 {
            words = words.dropFirst()
        }
        // "show me" alone is not a request for anything.
        if hadCommand, words.allSatisfy({ objects.contains($0.key) }) { return [] }
        let hadQuantifier = dropPrefix(quantifiers.map { [$0] })
        // "show me the pokemon shows": an article after the wording is not part of the name ("The Office" alone is).
        if hadCommand || hadQuantifier { _ = dropPrefix([["the"]]) }
        dropSuffix(trailingQualifiers)

        // A run of nouns that says where to look, then the word that introduces the subject:
        // "channels with pokemon", "anything matching pokemon", "the shows about food".
        var nounEnd = words.startIndex
        while nounEnd < words.endIndex, nouns.contains(words[nounEnd].key) { nounEnd += 1 }
        let nounRun = words[words.startIndex..<nounEnd]
        let hasNoun = nounRun.contains { !fillers.contains($0.key) }
        let afterNouns = words[nounEnd...]
        let introducers = hasNoun ? connectors : (hadCommand || hadQuantifier ? strongConnectors : [])
        if let connector = introducers.first(where: { starts(afterNouns, with: $0) }),
           afterNouns.count > connector.count {
            words = afterNouns.dropFirst(connector.count)
            dropSuffix(trailingQualifiers)
            return trailingNounReadings(Array(words))
        }
        guard hadCommand || hadQuantifier || hasNoun else {
            // Nothing but a name, perhaps ending in a plural noun ("pokemon channels").
            return trailingNounReadings(Array(words))
        }
        if hasNoun, nounEnd < words.endIndex {
            let rest = Array(words[nounEnd...])
            if hadCommand || hadQuantifier, nounRun.allSatisfy({ !singularNouns.contains($0.key) }) {
                // "show channels pokemon", "find anything pokemon": the plural noun is wording.
                return trailingNounReadings(rest)
            }
            if hadCommand || hadQuantifier {
                // "find channel cbc halifax": the singular noun may belong to the name ("Channel 4").
                return trailingNounReadings(Array(words)) + trailingNounReadings(rest)
            }
        }
        return trailingNounReadings(Array(words))
    }

    /// A subject ending in a noun that says where to look: a plural is wording ("pokemon channels"); a singular may be
    /// part of the name ("Disney Channel"), so the name as said is read first and the subject without it second.
    private static func trailingNounReadings(_ words: [Word]) -> [[Word]] {
        guard words.count > 1, let last = words.last else { return [words] }
        if pluralNouns.contains(last.key) { return [Array(words.dropLast())] }
        if singularNouns.contains(last.key) { return [words, Array(words.dropLast())] }
        return [words]
    }

    private static func starts(_ words: ArraySlice<Word>, with keys: [String]) -> Bool {
        words.count >= keys.count && zip(words, keys).allSatisfy { $0.key == $1 }
    }

    private static func ends(_ words: ArraySlice<Word>, with keys: [String]) -> Bool {
        words.count >= keys.count && zip(words.suffix(keys.count), keys).allSatisfy { $0.key == $1 }
    }

    // MARK: Time

    /// The time said at the end of the request and how many words say it. Nil unless a subject is left once it is taken
    /// away: "what's on tonight" and "show me now" name no subject, and "Today" alone is a programme.
    private static func timeSuffix(in words: [Word]) -> (window: LiveTVSearchWindow, length: Int)? {
        let keys = words.map(\.key)
        guard var match = timeSuffixMatch(keys), match.length < words.count else { return nil }
        // "star trek on next": the "on" belongs to the time.
        if match.length + 1 < keys.count, keys[keys.count - match.length - 1] == "on" { match.length += 1 }
        let rest = Array(words.dropLast(match.length))
        let subject = parse(rest).first ?? rest
        guard !subject.isEmpty, !subject.allSatisfy({ wordingWords.contains($0.key) }) else { return nil }
        return match
    }

    /// Words that only ever word a request. Nouns are not among them: "movies tonight" searches for movies.
    private static let wordingWords: Set<String> = {
        var words = objects.union(quantifiers)
        for list in [politeness, commands, connectors] { for phrase in list { words.formUnion(phrase) } }
        return words
    }()

    private static func timeSuffixMatch(_ keys: [String]) -> (window: LiveTVSearchWindow, length: Int)? {
        if let hours = hoursSuffix(keys) { return hours }
        for (window, phrases) in fixedTimes {
            if let phrase = phrases.first(where: { keys.count >= $0.count && Array(keys.suffix($0.count)) == $0 }) {
                return (window, phrase.count)
            }
        }
        return nil
    }

    /// "next hour", "in the next 2 hours", "over the next few hours", "for the next couple of hours".
    private static func hoursSuffix(_ keys: [String]) -> (window: LiveTVSearchWindow, length: Int)? {
        guard let last = keys.last, last == "hour" || last == "hours",
              let next = keys.lastIndex(of: "next"), next < keys.count - 1 else { return nil }
        let count = keys[(next + 1)..<(keys.count - 1)].filter { $0 != "of" }
        let hours: Int
        switch count.count {
        case 0: hours = 1
        case 1:
            guard let value = Int(count[count.startIndex]) ?? hourWords[count[count.startIndex]] else { return nil }
            hours = value
        default: return nil
        }
        var start = next
        if start > 0, keys[start - 1] == "the" { start -= 1 }
        if start > 0, ["in", "within", "over", "for", "during", "on"].contains(keys[start - 1]) { start -= 1 }
        if start > 0, keys[start - 1] == "on" { start -= 1 }
        return (LiveTVSearchWindow(hours: hours), keys.count - start)
    }

    private static let hourWords: [String: Int] = [
        "one": 1, "a": 1, "an": 1, "two": 2, "couple": 2, "three": 3, "few": 3, "four": 4, "several": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
    ]

    /// Longest first within each window.
    private static let fixedTimes: [(LiveTVSearchWindow, [[String]])] = [
        (.now, phrases([
            "on right now", "right now", "on at the moment", "at the moment", "on now", "currently on", "now",
            "currently",
        ])),
        (.tonight, phrases(["on later tonight", "later tonight", "on tonight", "tonight", "this evening"])),
        (.today, phrases(["on later today", "later today", "on today", "today"])),
        (.anyTime, phrases([
            "at any time", "any time", "anytime", "coming up", "upcoming", "on later", "later", "next", "soon",
        ])),
    ]

    // MARK: Wording

    private static func phrases(_ list: [String]) -> [[String]] {
        list.map { $0.split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }
    }

    private static let politeness = phrases([
        "please", "can you", "could you", "would you", "will you", "can i", "could i", "hey", "ok", "okay",
    ])
    private static let trailingPoliteness = phrases(["please", "for me", "for us"])
    /// Commands that open a request. Each may be followed by "me" or "us" ("show me", "find us").
    private static let commands = phrases([
        "search for", "search", "look for", "looking for", "look up", "find", "show", "get", "list", "give",
        "i want to watch", "i want to see", "i want to find", "i want", "id like to watch", "id like to see", "id like",
        "i would like to watch", "i would like to see", "im looking for", "i am looking for",
        "where can i watch", "where can i find", "where can i see", "where is", "wheres",
        "is there", "are there", "is anything", "do you have", "do we have", "have you got",
        "what", "which", "whats on", "what is on", "whats playing", "what is playing",
        "play", "watch", "tune to", "switch to", "go to", "put on", "open",
    ])
    private static let objects: Set<String> = ["me", "us"]
    private static let quantifiers = ["all", "any", "every", "some", "more", "other"]
    /// Where to look. Never part of a name when an introducing word or the end of the request follows it.
    private static let pluralNouns: Set<String> = [
        "channels", "stations", "shows", "programs", "programmes", "movies", "films", "episodes", "listings", "results",
        "things",
    ]
    private static let singularNouns: Set<String> = [
        "channel", "station", "show", "program", "programme", "movie", "film", "episode",
    ]
    private static let fillers: Set<String> = ["the", "of", "a", "an", "tv"]
    private static let nouns: Set<String> = pluralNouns.union(singularNouns).union(fillers)
        .union(["anything", "something", "everything", "stuff", "content"])
    /// Words that introduce the subject after a noun: "channels with pokemon", "shows about food".
    private static let connectors = phrases([
        "that have", "that has", "that had", "that contain", "that contains", "that match", "that matches",
        "that mention", "that mentions", "that show", "that shows", "that play", "that plays", "that are", "that is",
        "that air", "that airs", "which have", "which has", "which contain", "which contains", "which match",
        "which matches", "which show", "which shows", "which play", "which plays", "which are",
        "where the name is", "whose name is", "whose name has", "whose name contains",
        "with the name", "with the word", "with the words", "with the title", "with name", "with title",
        "are showing", "are playing", "are airing", "is showing", "is playing", "is airing", "are on", "is on",
        "have", "has", "with", "about", "on", "for", "showing", "playing", "airing", "having",
        "similar to", "related to", "like",
    ] + strongConnectorList)
    /// Words that introduce a subject even without a noun: "find matching pokemon", "search containing cbc".
    private static let strongConnectorList = [
        "matching", "that match", "containing", "including", "mentioning", "featuring", "called", "named", "titled",
        "with the name", "with the word", "with the words", "with the title",
    ]
    private static let strongConnectors = phrases(strongConnectorList)
    /// Where the words are found, never part of them: "channels with pokemon in the name".
    private static let trailingQualifiers = phrases([
        "in the name", "in its name", "in their name", "in the names", "in the title", "in its title",
        "in their title", "in the titles", "in the description", "in the details", "in the guide", "in it",
        "in them", "on tv", "on live tv", "on the guide",
    ])

    // MARK: Normalisation

    /// The text between the first pair of quotes, when the viewer quoted the name.
    private static func quotedSubject(_ text: String) -> String? {
        for (open, close) in [("\"", "\""), ("\u{201C}", "\u{201D}"), ("\u{00AB}", "\u{00BB}")] {
            guard let start = text.range(of: open),
                  let end = text.range(of: close, range: start.upperBound..<text.endIndex) else { continue }
            let inner = text[start.upperBound..<end.lowerBound]
            if inner.contains(where: { $0.isLetter || $0.isNumber }) { return String(inner) }
        }
        return nil
    }

    /// Diacritics folded, lower-cased, curly apostrophes straightened, sentence punctuation dropped (a final stop
    /// too, but not an abbreviation's: "Dr.", "U.S."), "four k" read as "4k".
    private static func normalizedWords(_ text: String) -> [Word] {
        let folded = text.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var cleaned = ""
        cleaned.reserveCapacity(folded.count)
        for character in folded {
            switch character {
            case "\u{2019}", "\u{2018}", "`": cleaned.append("'")
            case ",", "?", "!", ";", ":", "\"", "\u{201C}", "\u{201D}", "\u{00AB}", "\u{00BB}", "(", ")", "[", "]":
                cleaned.append(" ")
            default: cleaned.append(character)
            }
        }
        var raw = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
        raw = raw.compactMap { word in
            var word = word
            // A stop that ends a sentence, not an abbreviation: "Pokémon." but not "Dr." or "U.S.".
            if word.hasSuffix("."), !word.dropLast().contains("."), word.filter(\.isLetter).count >= 4 {
                word.removeLast()
            }
            word = word.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            return word.contains(where: { $0.isLetter || $0.isNumber || $0 == "&" }) ? word : nil
        }
        var words = raw.map { word in
            let text = word.lowercased()
            return Word(
                text: text, key: text.filter { $0 != "'" && $0 != "." }, isCountryUS: word == "US" || word == "U.S."
            )
        }
        var index = 0
        while index + 1 < words.count {
            if words[index].key == "four", words[index + 1].key == "k" {
                words.replaceSubrange(index...index + 1, with: [Word(text: "4k", key: "4k", isCountryUS: false)])
            }
            index += 1
        }
        return words
    }
}

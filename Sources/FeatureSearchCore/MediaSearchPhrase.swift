import CoreModels
import Foundation

/// Reads a typed, dictated or Siri search as filters: "find new kids movies in 4k we
/// haven't watched yet". Rules only, so the same words always mean the same thing and
/// nothing waits on a model.
///
/// Every search is also a possible title. ``titles`` always starts with the words as
/// said, and an exact title match outranks the filters ("Scary Movie").
public struct MediaSearchPhrase: Equatable, Sendable {
    public typealias Mention = MediaSearchMention

    /// Whether to answer with filters. False for anything that reads as a name.
    public private(set) var isRequest = false
    /// Empty means both movies and shows.
    public private(set) var kinds: Set<MediaItemKind> = []
    /// Everything understood without a lookup. People and other names are in ``mentions``.
    public private(set) var filters = MediaSearchFilters()
    public private(set) var mentions: [Mention] = []
    /// What the topic and network filters were called.
    public private(set) var topic: String?
    public private(set) var network: String?
    /// What was asked for but can't be applied, to tell the viewer rather than ignore.
    public private(set) var ignored: [String] = []
    /// Texts to search as a title, best first.
    public private(set) var titles: [String] = []
    /// Exact literal readings of the query (the whole phrase, and the text after a leading
    /// command), without loose names from inside a request.
    public private(set) var literalTitles: [String] = []

    /// Explicit structured filter requests (e.g. "movies starring William Shatner",
    /// "movies like Snatch", or 4+ word filter sentences with no ambiguous name) don't need
    /// broad server-wide literal title, credit, studio, IPTV VOD, and Seerr searches to run
    /// in parallel before showing the filtered answer.
    public var skipsBroadLiteralSearch: Bool {
        guard isRequest else { return false }
        guard !mentions.contains(where: { $0.role == .unspecified && !$0.isExcluded }) else { return false }
        if mentions.contains(where: {
            !$0.isExcluded && ($0.role == .cast || $0.role == .director || $0.role == .writer || $0.role == .similar)
        }) {
            return true
        }
        guard literalTitles.count == 1 else { return false }
        return titles.first.map { $0.split(whereSeparator: \.isWhitespace).count >= 4 } == true
    }

    /// Limits the answer to what the viewer has, however it was asked.
    mutating func keepOwned() {
        filters.ownership = .owned
    }

    public init(_ text: String, now: Date = Date()) {
        let text = String(text.prefix(300))
        let whole = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !whole.isEmpty else { return }
        if let quoted = Self.quoted(text) {
            titles = [quoted]
            literalTitles = [quoted]
            return
        }
        titles = [whole]
        literalTitles = [whole]
        var reader = Reader(words: Self.words(text), year: Self.year(now))
        reader.read()

        kinds = reader.kinds
        filters = reader.filters
        topic = reader.topicName
        ignored = reader.ignored
        for mention in reader.mentions {
            mentions.append(mention.role == .similar ? Mention(mention.text, .similar, kinds: reader.kinds) : mention)
        }
        if !filters.networkIDs.isEmpty {
            // Networks belong to television. For movies there is nothing to filter by.
            if kinds == [.movie] {
                filters.networkIDs = []
                ignored += reader.networkNames
            } else {
                kinds = [.series]
                network = reader.networkNames.joined(separator: ", ")
            }
        }
        if filters.ageRatings != nil {
            // Only movies have these ratings.
            if kinds.isEmpty || kinds.contains(.movie), filters.networkIDs.isEmpty {
                kinds = [.movie]
            } else {
                filters.ageRatings = nil
                ignored += reader.ageRatingNames
            }
        }
        if reader.order == nil, mentions.contains(where: { !$0.isExcluded && ($0.role == .cast || $0.role == .director || $0.role == .writer) }) {
            filters.order = .bestKnown
        }
        isRequest = reader.isRequest

        let literalRemainder = (reader.hadCommand ? Self.stripLeadingCommand(from: text) : nil) ?? reader.remainder
        if reader.hadCommand, !literalRemainder.isEmpty,
           !literalTitles.contains(where: { $0.caseInsensitiveCompare(literalRemainder) == .orderedSame }) {
            literalTitles.append(literalRemainder)
        }
        var alternatives = reader.hadCommand ? [literalRemainder] : []
        if isRequest || filters.is4K, mentions.count == 1, mentions[0].role == .unspecified, !mentions[0].isExcluded { alternatives.append(mentions[0].text) }
        for title in alternatives where !title.isEmpty && !titles.contains(where: { $0.caseInsensitiveCompare(title) == .orderedSame }) {
            titles.append(title)
        }
    }

    fileprivate struct Word {
        let text: String
        let key: String
    }

    private static func year(_ date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.component(.year, from: date)
    }

    private static func quoted(_ text: String) -> String? {
        for (open, close) in [("\"", "\""), ("\u{201C}", "\u{201D}")] {
            guard let start = text.range(of: open),
                  let end = text.range(of: close, range: start.upperBound..<text.endIndex) else { continue }
            let inner = text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespaces)
            if !inner.isEmpty { return inner }
        }
        return nil
    }

    private static func stripLeadingCommand(from text: String) -> String? {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-\u{2013}\u{2014}/?!;,()\""))
        var tokens: [(key: String, start: String.Index)] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            while cursor < text.endIndex, text[cursor].unicodeScalars.allSatisfy(separators.contains) {
                cursor = text.index(after: cursor)
            }
            guard cursor < text.endIndex else { break }
            let start = cursor
            while cursor < text.endIndex, !text[cursor].unicodeScalars.allSatisfy(separators.contains) {
                cursor = text.index(after: cursor)
            }
            let raw = String(text[start..<cursor])
                .replacingOccurrences(of: "\u{2019}", with: "'")
                .replacingOccurrences(of: "\u{2018}", with: "'")
                .replacingOccurrences(of: "`", with: "'")
                .trimmingCharacters(in: CharacterSet(charactersIn: "'."))
            let key = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0 != "'" && $0 != "." }
            if !key.isEmpty { tokens.append((key: key, start: start)) }
        }
        var index = 0
        func match(_ phrases: [String]) -> Int? {
            for phrase in phrases {
                let parts = phrase.split(separator: " ")
                guard index + parts.count < tokens.count else { continue }
                if zip(parts, tokens[index..<index + parts.count]).allSatisfy({ $0 == $1.key }) {
                    return parts.count
                }
            }
            return nil
        }
        while let length = match(MediaSearchVocabulary.politeness) { index += length }
        guard let commandLength = match(MediaSearchVocabulary.commands) else { return nil }
        index += commandLength
        let remainder = text[tokens[index].start...].trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? nil : remainder
    }

    private static func words(_ text: String) -> [Word] {
        var spaced = ""
        // "8/10" is a score, where "action/comedy" is two genres.
        for character in text.replacing(#/([0-9])\/(10|5|100)\b/#, with: { "\($0.1) out of \($0.2)" }) {
            switch character {
            case "\u{2019}", "\u{2018}", "`": spaced.append("'")
            case "-", "\u{2013}", "\u{2014}", "/", "?", "!", ";", ":", "(", ")", "\"": spaced.append(" ")
            case ",": spaced.append(" , ")
            case "+": spaced.append(" plus ")
            case "%": spaced.append(" percent ")
            case "&": spaced.append(" and ")
            default: spaced.append(character)
            }
        }
        return spaced.split(whereSeparator: \.isWhitespace).compactMap { word in
            let text = word.trimmingCharacters(in: CharacterSet(charactersIn: "'."))
            let key = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0 != "'" && $0 != "." }
            return key.isEmpty ? nil : Word(text: text, key: key)
        }
    }
}

/// One pass over the words. Anything not recognised becomes part of a mention.
private struct Reader {
    typealias Vocabulary = MediaSearchVocabulary
    typealias Mention = MediaSearchPhrase.Mention

    var words: [MediaSearchPhrase.Word]
    let year: Int

    var kinds: Set<MediaItemKind> = []
    var filters = MediaSearchFilters()
    var order: MediaSearchFilters.Order?
    var mentions: [Mention] = []
    var ignored: [String] = []
    var topicName: String?
    var networkNames: [String] = []
    var ageRatingNames: [String] = []
    var hadCommand = false
    var remainder = ""

    private var index = 0
    private var open: (role: Mention.Role, words: [String])?
    private var hasFilter = false
    private var hasYear = false
    private var noun = Vocabulary.Noun.none
    /// "a movie with Tom Hanks": the introducing word follows the noun directly.
    private var nounIsIntroduced = false
    private var lastWasNoun = false
    private var isLong: Bool?
    private var isOld = false
    /// "similar to Heat" can only be a request. "Something Like Summer" is a film, so "like" needs more.
    private var asksForSimilar = false
    /// "screenplay by Charlie Kaufman" or "written by Aaron Sorkin" asks for credits directly.
    private var asksForCredit = false

    init(words: [MediaSearchPhrase.Word], year: Int) {
        self.words = words
        self.year = year
        // "better then 4 stars", as it is often typed.
        for index in words.indices.dropFirst() where words[index].key == "then" && Self.comparatives.contains(words[index - 1].key) {
            self.words[index] = .init(text: words[index].text, key: "than")
        }
    }

    var isRequest: Bool {
        guard mentions.isEmpty, ignored.isEmpty else {
            guard hasFilter || noun != .none || asksForSimilar || asksForCredit else { return false }
            return noun == .plural || asksForSimilar || asksForCredit || (noun == .singular && (hadCommand || nounIsIntroduced))
        }
        // "1917" and "2012" are titles; a year narrows a request but can't be one.
        return hasFilter || noun != .none || (hasYear && hadCommand)
    }

    mutating func read() {
        while skip(Vocabulary.politeness) {}
        if skip(Vocabulary.commands) { hadCommand = true }
        remainder = words[index...].map(\.text).joined(separator: " ")
        // "similar movies to Heat"
        if let similar = words[index...].firstIndex(where: { $0.key == "similar" }), similar + 2 < words.count,
           ["to", "too"].contains(words[similar + 2].key), Vocabulary.terms[words[similar + 1].key]?.isKindOnly == true {
            words.swapAt(similar, similar + 1)
        }
        while index < words.count { step() }
        close()
        if let isLong, filters.minimumRuntimeMinutes == nil, filters.maximumRuntimeMinutes == nil {
            let isEpisode = kinds == [.series]
            if isLong { filters.minimumRuntimeMinutes = isEpisode ? 50 : 150 } else { filters.maximumRuntimeMinutes = isEpisode ? 30 : 90 }
        }
        if isOld, filters.released == nil, filters.newWithinDays == nil {
            // Thirty years, in whole decades.
            filters.released = MediaSearchFilters.years(1900...(year - 30) / 10 * 10 - 1)
        }
    }

    private mutating func step() {
        let key = words[index].key
        if let time = releaseTime(at: index) {
            close()
            apply(time)
            return
        }
        if let runtime = runtime(at: index) {
            close()
            if let minimum = runtime.minimum { filters.minimumRuntimeMinutes = minimum }
            if let maximum = runtime.maximum { filters.maximumRuntimeMinutes = maximum }
            hasFilter = true
            lastWasNoun = false
            advance(runtime.length)
            if index < words.count, words[index].key == "long" { index += 1 }
            return
        }
        if let (rating, length) = rating(at: index) {
            close()
            if let rating {
                filters.stars = rating
                hasFilter = true
            } else {
                ignored.append(text(index, length))
            }
            lastWasNoun = false
            advance(length)
            return
        }
        if let (age, length) = age(at: index) {
            close()
            if age < 13 { filters.isForKids = true } else { filters.ageRatings = .g ... .pg13 }
            hasFilter = true
            lastWasNoun = false
            advance(length)
            return
        }
        if let (term, length) = term(at: index), !belongsToName(term, length: length) {
            close()
            if let genre = term.singleGenre, readGenreDisjunction(startingWith: (term, genre), length: length) {
                return
            }
            apply(term, name: text(index, length))
            advance(length)
            return
        }
        if let (role, length) = introducer(at: index) {
            close()
            if lastWasNoun { nounIsIntroduced = true }
            open = (role, [])
            let isLeadingCredit = (index == 0 || (hadCommand && mentions.isEmpty && !hasFilter && noun == .none))
                && length > 1 && (role == .writer || role == .director)
            let isCertain = length > 1 || hadCommand || (index > 0 && Vocabulary.anyTitle.contains(words[index - 1].key))
            advance(length)
            if isLeadingCredit, index < words.count {
                asksForCredit = true
            }
            if role == .similar, index < words.count {
                asksForSimilar = asksForSimilar || isCertain
                // A title follows, and any word can be part of one.
                let end = titleEnd(from: index)
                open?.words = words[index..<end].map(\.text)
                index = end
                close()
            }
            return
        }
        if let length = unsupportedCount(at: index) ?? someoneElsesHistory(at: index) ?? otherCredit(at: index) {
            close()
            ignored.append(text(index, length))
            advance(length)
            return
        }
        if Vocabulary.negations.contains(key), index + 1 < words.count {
            readExclusion()
            return
        }
        if key == "or", let (term, length) = term(at: index + 1), !term.isKindOnly {
            // Filters combine, so "comedy or horror" would find horror comedies.
            close()
            ignored.append(text(index, length + 1))
            advance(length + 1)
            return
        }
        if key == "or", let current = open, !current.words.isEmpty,
           current.role == .cast || current.role == .director || current.role == .writer,
           isUnknown(at: index + 1) {
            // People combine too: two names find what they made together.
            close()
            let start = index
            repeat { index += 1 } while isUnknown(at: index)
            ignored.append(text(start, index - start))
            return
        }
        if key == "," || key == "and", let current = open, !current.words.isEmpty,
           current.role == .cast || current.role == .director || current.role == .writer {
            close()
            open = (current.role, [])
            index += 1
            return
        }
        if key == "," {
            close()
            index += 1
            return
        }
        if open == nil || open?.words.isEmpty == false, let aside = phrase(at: index, from: Vocabulary.asides) {
            close()
            advance(aside.length)
            return
        }
        if Vocabulary.fillers.contains(key) {
            readFiller()
            return
        }
        if open == nil { open = (.unspecified, []) }
        open?.words.append(words[index].text)
        lastWasNoun = false
        index += 1
    }

    /// Where a title gives way to more filters: "Snatch | that we haven't seen", but not
    /// "Escape from New York". Everything after has to be understood.
    private func titleEnd(from start: Int) -> Int {
        words.indices.dropFirst(start + 1).first { position in
            guard Vocabulary.afterTitle.contains(words[position].key) else { return false }
            var rest = Reader(words: Array(words[position...]), year: year)
            rest.read()
            return rest.mentions.isEmpty && rest.ignored.isEmpty && (rest.hasFilter || rest.hasYear)
        } ?? words.count
    }

    /// Small words are part of a name only between words of it: "about the end of the
    /// world". "The Rock" keeps its article.
    private mutating func readFiller() {
        if let current = open {
            let isInside = !current.words.isEmpty || (words[index].key == "the" && current.role == .cast)
            if isInside, isUnknown(at: index + 1) {
                open?.words.append(words[index].text)
            } else if !current.words.isEmpty, !nextFillersLeadToUnknown() {
                close()
            } else if !current.words.isEmpty {
                open?.words.append(words[index].text)
            }
        }
        index += 1
    }

    private func nextFillersLeadToUnknown() -> Bool {
        var next = index + 1
        while next < words.count, Vocabulary.fillers.contains(words[next].key), term(at: next) == nil { next += 1 }
        return isUnknown(at: next)
    }

    private func isUnknown(at position: Int) -> Bool {
        guard position < words.count else { return false }
        let key = words[position].key
        return key != "," && !Vocabulary.fillers.contains(key) && !Vocabulary.negations.contains(key)
            && term(at: position) == nil && introducer(at: position) == nil
            && releaseTime(at: position) == nil && runtime(at: position) == nil && rating(at: position) == nil
    }

    /// "not animated" must never turn into "animated".
    private mutating func readExclusion() {
        close()
        var start = index
        var role = Mention.Role.unspecified
        index += 1
        while index < words.count {
            if term(at: index) == nil, let (introduced, length) = introducer(at: index) {
                guard introduced != .similar else {
                    index = titleEnd(from: min(index + length, words.count))
                    ignored.append(text(start, index - start))
                    return
                }
                role = introduced
                index += length
            } else if index + 1 < words.count, Vocabulary.fillers.contains(words[index].key), term(at: index) == nil {
                index += 1
            } else {
                break
            }
        }
        lastWasNoun = false
        while index < words.count {
            let isName = exclude(role, from: start)
            // "without Tom Cruise or Brad Pitt", "no horror or comedy". After "and", a filter is wanted.
            guard index + 1 < words.count, ["or", "nor", "and", ","].contains(words[index].key),
                  ["or", "nor"].contains(words[index].key) || (isName && isUnknown(at: index + 1)) else { return }
            start = index
            index += 1
        }
    }

    /// Leaves out what comes next, or reports it when nothing can. Whether that was a name.
    private mutating func exclude(_ role: Mention.Role, from start: Int) -> Bool {
        if let length = releaseTime(at: index)?.length ?? runtime(at: index)?.length ?? rating(at: index)?.length {
            advance(length)
            ignored.append(text(start, index - start))
            return false
        }
        guard let (term, length) = term(at: index) else {
            let first = index
            while isUnknown(at: index)
                || (index > first && index < words.count && Vocabulary.fillers.contains(words[index].key) && !["and", "or"].contains(words[index].key)
                    && isUnknown(at: index + 1)) { index += 1 }
            if index == first {
                index += 1
                ignored.append(text(start, index - start))
                return false
            }
            // "without The Rock"
            let name = role != .topic && words[first - 1].key == "the" ? first - 1 : first
            mentions.append(Mention(text(name, index - name), role, isExcluded: true))
            return true
        }
        let name = text(index, length)
        advance(length)
        switch term.effects.count == 1 ? term.effects[0] : .unsupported {
        case let .genre(genre) where !filters.genres.contains(genre) && !filters.anyGenres.contains(genre): filters.excludedGenres.insert(genre)
        case .watch(.watched): filters.watchState = .unwatched
        case let .topic(ids, known) where filters.topicKeywordIDs != ids:
            filters.exclusions.insert(.topic(.init(keywordIDs: ids, name: known ?? name)))
        case let .studio(studio) where filters.studio != studio: filters.exclusions.insert(.studio(studio))
        case let .ageRatings(ratings) where ratings.lowerBound > .pg:
            filters.ageRatings = .g ... (ratings.lowerBound == .pg13 ? .pg : ratings.lowerBound == .r ? .pg13 : .r)
            ageRatingNames.append(name)
        default:
            ignored.append(text(start, index - start))
            return false
        }
        hasFilter = true
        return false
    }

    /// Dawn French is a person, not a language.
    private func belongsToName(_ term: Vocabulary.Term, length: Int) -> Bool {
        // "about old people"
        if length == 1, let open, open.role != .unspecified, Vocabulary.adjectives.contains(words[index].key) { return true }
        guard length == 1, let open, open.words.count == 1,
              open.role == .cast || open.role == .director || open.role == .writer,
              term.effects.count == 1 else { return false }
        return switch term.effects[0] {
        case .language, .genre, .unsupported, .topic: true
        default: false
        }
    }

    private mutating func close() {
        guard let current = open else { return }
        open = nil
        let text = current.words.joined(separator: " ")
        guard !text.isEmpty else { return }
        mentions.append(Mention(text, current.role))
    }

    private mutating func apply(_ term: Vocabulary.Term, name: String) {
        lastWasNoun = term.noun != .none
        if term.noun == .plural || (term.noun == .singular && noun == .none) { noun = term.noun }
        for effect in term.effects {
            switch effect {
            case let .genre(genre): filters.genres.insert(genre)
            case .kids: filters.isForKids = true
            case let .topic(ids, known):
                // Any keyword matches, so a second topic would widen the search.
                guard filters.topicKeywordIDs.isEmpty || filters.topicKeywordIDs == ids else { ignored.append(name); continue }
                filters.topicKeywordIDs = ids
                topicName = topicName ?? known ?? name
            case let .studio(studio):
                guard filters.studio == nil || filters.studio == studio else { ignored.append(name); continue }
                filters.studio = studio
            case let .network(ids):
                filters.networkIDs.formUnion(ids)
                // "on fox", "fox shows"
                networkNames.append(name.replacing(#/^on | (network|shows|series)$/#.ignoresCase(), with: ""))
            case let .language(code):
                guard filters.originalLanguage == nil || filters.originalLanguage == code else { ignored.append(name); continue }
                filters.originalLanguage = code
            case let .order(order):
                filters.order = order
                self.order = order
            case .new: filters.newWithinDays = MediaSearchFilters.defaultNewReleaseDays
            case let .watch(state): filters.watchState = state
            case let .ownership(ownership): filters.ownership = ownership
            case .fourK: filters.is4K = true
            case let .stars(stars): filters.stars = stars
            case let .ageRatings(ratings):
                filters.ageRatings = ratings
                ageRatingNames.append(name)
            case let .runtime(minimum, maximum): (filters.minimumRuntimeMinutes, filters.maximumRuntimeMinutes) = (minimum, maximum)
            case .short: isLong = false
            case .long: isLong = true
            case .old: isOld = true
            case let .kinds(kinds):
                self.kinds.formUnion(kinds)
                continue
            case .unsupported:
                ignored.append(name)
                continue
            }
            hasFilter = true
        }
    }

    /// "comedies or dramas", "comedy, action or thriller movies", "comedy, action, or thriller".
    private mutating func readGenreDisjunction(
        startingWith first: (term: Vocabulary.Term, genre: MediaSearchFilters.Genre), length: Int
    ) -> Bool {
        var collected: [(term: Vocabulary.Term, genre: MediaSearchFilters.Genre)] = [first]
        var cursor = index + length
        var sawOr = false
        while cursor < words.count {
            let key = words[cursor].key
            if key == "," {
                if cursor + 1 < words.count, words[cursor + 1].key == "or",
                   let (nextTerm, nextLength) = term(at: cursor + 2), let nextGenre = nextTerm.singleGenre {
                    sawOr = true
                    collected.append((nextTerm, nextGenre))
                    cursor += 2 + nextLength
                    continue
                }
                if let (nextTerm, nextLength) = term(at: cursor + 1), let nextGenre = nextTerm.singleGenre {
                    collected.append((nextTerm, nextGenre))
                    cursor += 1 + nextLength
                    continue
                }
                break
            }
            if key == "or", let (nextTerm, nextLength) = term(at: cursor + 1), let nextGenre = nextTerm.singleGenre {
                sawOr = true
                collected.append((nextTerm, nextGenre))
                cursor += 1 + nextLength
                continue
            }
            break
        }
        guard sawOr else { return false }
        for entry in collected {
            lastWasNoun = entry.term.noun != .none
            if entry.term.noun == .plural || (entry.term.noun == .singular && noun == .none) { noun = entry.term.noun }
            filters.anyGenres.insert(entry.genre)
        }
        hasFilter = true
        index = cursor
        return true
    }

    // MARK: Matching

    private func term(at position: Int) -> (term: Vocabulary.Term, length: Int)? {
        for length in stride(from: min(Vocabulary.longestTerm, words.count - position), to: 0, by: -1) {
            guard let term = Vocabulary.terms[key(position, length)] else { continue }
            if length == 1, words[position].key == "new", position + 1 < words.count,
               Vocabulary.newPlaces.contains(words[position + 1].key) { return nil }
            if length == 1, Vocabulary.adjectives.contains(words[position].key), !asksForTitles, !namesGenre { return nil }
            if length == 1, Vocabulary.holidays.contains(words[position].key), !asksForTitles { return nil }
            return (term, length)
        }
        return nil
    }

    /// Whether the words ask for a list, wherever its noun is.
    private var asksForTitles: Bool {
        words.contains { word in
            let noun = Vocabulary.terms[word.key]?.noun
            return noun == .plural || (noun == .singular && hadCommand)
        }
    }

    /// "old horror"
    private var namesGenre: Bool {
        words.contains { word in
            Vocabulary.terms[word.key]?.effects.contains { if case .genre = $0 { true } else { false } } == true
        }
    }

    private func introducer(at position: Int) -> (Mention.Role, Int)? {
        for length in stride(from: min(2, words.count - position), to: 0, by: -1) {
            if let role = Vocabulary.introducers[key(position, length)] { return (role, length) }
        }
        return nil
    }

    private func phrase(at position: Int, from phrases: [String]) -> (phrase: String, length: Int)? {
        for phrase in phrases {
            let length = phrase.split(separator: " ").count
            if position + length <= words.count, key(position, length) == phrase { return (phrase, length) }
        }
        return nil
    }

    private mutating func skip(_ phrases: [String]) -> Bool {
        guard let match = phrase(at: index, from: phrases), index + match.length < words.count else { return false }
        index += match.length
        return true
    }

    /// "less than ten episodes": a limit on something other than running time.
    private func unsupportedCount(at position: Int) -> Int? {
        guard let match = phrase(at: position, from: Self.shorterThan + Self.longerThan),
              let (_, length) = number(at: position + match.length) else { return nil }
        return min(match.length + length + 1, words.count - position)
    }

    /// "my wife hasn't seen": only the active profile's history is known.
    private func someoneElsesHistory(at position: Int) -> Int? {
        guard position + 3 < words.count, words[position].key == "my",
              ["hasnt", "havent", "hadnt"].contains(words[position + 2].key),
              ["seen", "watched"].contains(words[position + 3].key) else { return nil }
        return 4
    }

    /// Credits that cannot be filtered (such as "scored by" or "produced by") must not become the films someone directed.
    private func otherCredit(at position: Int) -> Int? {
        guard position + 2 < words.count, Vocabulary.otherCredits.contains(words[position].key), words[position + 1].key == "by" else { return nil }
        var end = position + 2
        while end == position + 2 || isUnknown(at: end), end < words.count { end += 1 }
        return end - position
    }

    private mutating func advance(_ count: Int) { index = min(words.count, index + count) }

    private func key(_ start: Int, _ length: Int) -> String {
        words[start..<start + length].map(\.key).joined(separator: " ")
    }

    private func text(_ start: Int, _ length: Int) -> String {
        words[start..<min(words.count, start + length)].map(\.text).joined(separator: " ")
    }

    // MARK: Release time

    private enum Release {
        case years(ClosedRange<Int>), days(Int)
    }

    private mutating func apply(_ time: (release: Release, length: Int)) {
        switch time.release {
        case let .years(years):
            filters.released = MediaSearchFilters.years(years)
            hasYear = true
        case let .days(days):
            filters.newWithinDays = days
            hasFilter = true
        }
        lastWasNoun = false
        advance(time.length)
    }

    /// "2025", "from the 90s", "before 2000", "between 1990 and 1995", "the last five years".
    private func releaseTime(at start: Int) -> (release: Release, length: Int)? {
        var position = start
        func has(_ phrase: String) -> Bool {
            let length = phrase.split(separator: " ").count
            guard position + length <= words.count, key(position, length) == phrase else { return false }
            position += length
            return true
        }
        func finish(_ years: ClosedRange<Int>) -> (Release, Int) { (.years(years), position - start) }

        let isBefore = has("before") || has("older than") || has("prior to")
        let isAfter = !isBefore && (has("after") || has("newer than"))
        let isSince = !isBefore && !isAfter && has("since")
        let isBetween = !isBefore && !isAfter && !isSince && has("between")
        if !isBefore, !isAfter, !isSince, !isBetween { _ = has("from") || has("in") || has("during") || has("of") }
        _ = has("the")

        if has("this year") { return finish(year...year) }
        if has("last year") { return finish(year - 1...year - 1) }
        if has("this week") { return (.days(7), position - start) }
        if has("this month") { return (.days(30), position - start) }
        if has("last") || has("past") {
            var count = 1
            if position < words.count, let (value, length) = number(at: position) {
                count = value
                position += length
            } else if has("few") || has("couple of") || has("couple") {
                count = 3
            }
            if has("years") || has("year") { return finish(year - min(count, 100)...year) }
            if has("decades") || has("decade") { return finish(year - min(count, 10) * 10...year) }
            for (unit, days) in [("month", 30), ("week", 7), ("day", 1)] where has(unit) || has(unit + "s") {
                return (.days(min(count, 366) * days), position - start)
            }
            return nil
        }

        guard let (first, length) = years(at: position) else { return nil }
        position += length
        if isBefore { return first.lowerBound > 1900 ? finish(1900...first.lowerBound - 1) : nil }
        if isAfter { return first.upperBound < year ? finish(first.upperBound + 1...year) : nil }
        if isSince { return first.lowerBound <= year ? finish(first.lowerBound...year) : nil }
        let beforeSeparator = position
        if has("to") || has("through") || has("until") || has("and") { _ = has("the") }
        if let (second, length) = years(at: position), second.upperBound >= first.lowerBound,
           isBetween || beforeSeparator == position || words[beforeSeparator].key != "and" {
            position += length
            return finish(first.lowerBound...second.upperBound)
        }
        position = beforeSeparator
        return finish(first)
    }

    /// A year or decade, in digits or as dictation may spell it out.
    private func years(at start: Int) -> (ClosedRange<Int>, Int)? {
        guard start < words.count else { return nil }
        for (part, offsets) in [("early", 0...3), ("mid", 4...6), ("late", 7...9)] where words[start].key == part {
            guard let (decade, length) = years(at: start + 1), decade.count == 10 else { return nil }
            return (decade.lowerBound + offsets.lowerBound...decade.lowerBound + offsets.upperBound, length + 1)
        }
        let key = words[start].key
        if key.hasSuffix("s"), let value = Int(key.dropLast()), value % 10 == 0 {
            let decade = switch key.count {
            case 3: value <= 20 ? 2000 + value : 1900 + value
            case 5: value
            default: 0
            }
            return Self.validYears.contains(decade) ? (decade...decade + 9, 1) : nil
        }
        if let decade = Self.decades[key] { return (1900 + decade...1909 + decade, 1) }
        if key.count == 4, let value = Int(key) { return value <= year + 1 && value >= 1900 ? (value...value, 1) : nil }

        // "nineteen ninety nine", "nineteen nineties", "twenty twenty five", "two thousand and ten"
        let next = start + 1 < words.count ? words[start + 1].key : ""
        var value = 0, length = 1
        if key == "nineteen" || key == "twenty" {
            let century = key == "nineteen" ? 1900 : 2000
            if century == 1900, let decade = Self.decades[next] { return (1900 + decade...1909 + decade, 2) }
            guard let (rest, count) = Self.spokenNumber(words[(start + 1)...].map(\.key)), rest >= 10 else { return nil }
            value = century + rest
            length += count
        } else if key == "two", next == "thousand" {
            value = 2000
            length = 2
            let skipsAnd = start + 2 < words.count && words[start + 2].key == "and" ? 1 : 0
            if let (rest, count) = Self.spokenNumber(words[min(words.count, start + 2 + skipsAnd)...].map(\.key)) {
                value += rest
                length += count + skipsAnd
            }
        } else {
            return nil
        }
        return value <= year + 1 ? (value...value, length) : nil
    }

    // MARK: Runtime

    private typealias Runtime = (minimum: Int?, maximum: Int?, length: Int)

    /// "under two hours", "over an hour and a half", "between 90 and 120 minutes", "around 90 minutes",
    /// "a 90 minute movie".
    private func runtime(at start: Int) -> Runtime? {
        guard start < words.count else { return nil }
        if words[start].key == "between", let (first, length) = number(at: start + 1) {
            // "between one and two hours"
            var next = start + 1 + length, minimum: Int?
            if let (minutes, length) = duration(at: start + 1), start + 1 + length < words.count, words[start + 1 + length].key == "and" {
                (minimum, next) = (minutes, start + 1 + length)
            }
            guard next < words.count, words[next].key == "and", let (maximum, length) = duration(at: next + 1) else { return nil }
            let isHours = (next + 1..<next + 1 + length).contains { words[$0].key.hasPrefix("hour") }
            let shortest = minimum ?? (isHours ? first * 60 : first)
            return shortest <= maximum ? (shortest, maximum, next + 1 + length - start) : nil
        }
        let isAbout = ["around", "about", "roughly", "approximately"].contains(words[start].key)
        if let (minutes, length) = duration(at: start + (isAbout ? 1 : 0)) {
            let end = start + (isAbout ? 1 : 0) + length
            if let limit = phrase(at: end, from: ["or less", "or under", "or shorter", "max"]) { return (nil, minutes, end + limit.length - start) }
            if let limit = phrase(at: end, from: ["or more", "or longer", "or over"]) { return (minutes, nil, end + limit.length - start) }
            if phrase(at: end, from: ["episodes", "episode"]) != nil { return (max(1, minutes - 10), minutes + 10, end + 1 - start) }
            let isDescribed = end < words.count && (words[end].key == "long" || term(at: end).map { $0.term.noun != .none } == true)
            if isAbout || isDescribed { return (max(1, minutes - 15), minutes + 15, end - start) }
        }
        for (phrases, isMaximum) in [(Self.shorterThan, true), (Self.longerThan, false)] {
            for phrase in phrases {
                let count = phrase.split(separator: " ").count
                guard start + count < words.count, key(start, count) == phrase,
                      let (minutes, length) = duration(at: start + count) else { continue }
                return (isMaximum ? nil : minutes, isMaximum ? minutes : nil, count + length)
            }
        }
        return nil
    }

    private func duration(at start: Int) -> (Int, Int)? {
        func has(_ phrase: String, at position: Int) -> Bool {
            let length = phrase.split(separator: " ").count
            return position + length <= words.count && key(position, length) == phrase
        }
        for half in ["half an hour", "a half hour", "half hour"] where has(half, at: start) { return (30, half.split(separator: " ").count) }
        guard let (value, length) = number(at: start) else { return nil }
        var position = start + length
        if has("minutes", at: position) || has("minute", at: position) || has("mins", at: position) || has("min", at: position) {
            return (value, position + 1 - start)
        }
        var minutes = value * 60
        if has("and a half hours", at: position) { return (minutes + 30, position + 4 - start) }
        guard has("hours", at: position) || has("hour", at: position) else { return nil }
        position += 1
        if has("and a half", at: position) { return (minutes + 30, position + 3 - start) }
        let rest = has("and", at: position) ? position + 1 : position
        if let (extra, length) = number(at: rest), has("minutes", at: rest + length) {
            minutes += extra
            position = rest + length + 1
        }
        return (minutes, position - start)
    }

    // MARK: Rating

    /// "rated 4 or better", "4 star movies", "better than 3 stars", "between 2 and 4 stars". Ratings
    /// are stars from one to five; `nil` for any other scale, such as "rated 8" or "over 90%".
    private func rating(at start: Int) -> (stars: ClosedRange<Double>?, length: Int)? {
        guard start < words.count else { return nil }
        var position = start
        func has(_ phrases: [String]) -> Bool {
            guard let match = phrase(at: position, from: phrases) else { return false }
            position += match.length
            return true
        }
        func number() -> Double? {
            guard position < words.count,
                  let value = Double(words[position].text) ?? Self.units[words[position].key].map(Double.init),
                  (0...100).contains(value) else { return nil }
            position += 1
            return value
        }
        let scales = ["imdb", "tmdb", "rotten tomatoes", "metacritic", "letterboxd"]
        _ = has(["with an", "with a"])
        var isOtherScale = has(scales)
        let isNamed = has(["rated", "rating of", "ratings of", "ratings", "rating", "score of", "score", "a rating of", "a rating", "a score of"])
        let isAbove = has(["higher than", "better than", "more than", "greater than", "above", "over"])
        let isAtLeast = !isAbove && has(["at least", "no less than", "minimum"])
        let isBelow = !isAbove && !isAtLeast && has(["less than", "lower than", "worse than", "fewer than", "under", "below"])
        let isAtMost = !isAbove && !isAtLeast && !isBelow && has(["at most", "up to", "no more than", "no better than"])
        let isBetween = !isAbove && !isAtLeast && !isBelow && !isAtMost && has(["between", "from"])
        let isExact = has(["exactly"])
        let isCompared = isAbove || isAtLeast || isBelow || isAtMost
        let first = position
        guard let value = number() else { return nil }
        let isDigit = Double(words[first].text) != nil

        var last: Double?
        if !isCompared {
            let end = position
            // "3-4 stars" loses its hyphen.
            let isJoined = has(["stars and", "star and", "and", "to", "or"])
            if isJoined || !isBetween, let second = number(), second >= value,
               isNamed && isJoined || phrase(at: position, from: ["stars", "star"]) != nil {
                last = second
            } else {
                position = end
            }
        }
        let hasPlus = has(["plus"])
        let isStars = has(["stars", "star"])
        if isStars { _ = has(["ratings", "rating", "rated"]) }
        let hasScale = !isStars && has(["out of 5", "out of five"])
        if !isStars, !hasScale, has(["out of ten", "out of 10", "out of 100", "percent"]) { isOtherScale = true }
        // Alone, "8 and up" is an age and "4 or more" could count anything.
        let isRating = isNamed || isStars || hasScale || isOtherScale
        let isOpen = has(["or better", "or higher"]) || isRating && (hasPlus || has(["or more", "or above", "or up", "and up", "and above", "minimum"]))
        let isCapped = !isOpen && isRating && has(["or less", "or lower", "or under", "or below", "or worse", "and under", "and below"])
        let end = position
        if has(["on", "from", "in"]), !has(scales) { position = end } else if position == end { _ = has(scales) }
        if position != end { isOtherScale = true }

        // "The Five Star General" is a name.
        guard isNamed || isOpen || isOtherScale || hasScale || (isStars && (isCompared || last != nil || isCapped || isDigit || asksForTitles))
        else { return nil }
        let length = position - start
        guard !isOtherScale, (1...5).contains(value), last ?? 5 <= 5 else { return (nil, length) }
        if let last { return (value...last, length) }
        if isAbove { return (value < 5 ? value.rounded(.down) + 1...5 : nil, length) }
        if isBelow { return (value > 1 ? 1...max(1, value.rounded(.up) - 1) : nil, length) }
        if isAtMost || isCapped { return (1...value, length) }
        // Nobody asking for four stars minds five, but every title has one.
        if isExact || (value == 1 && !isAtLeast && !isOpen) { return (value...value, length) }
        return (value...5, length)
    }

    /// "for a 5 year old"
    private func age(at start: Int) -> (Int, length: Int)? {
        guard words[start].key == "for" else { return nil }
        var position = start + 1
        if position < words.count, ["a", "an", "my", "our"].contains(words[position].key) { position += 1 }
        guard position + 2 < words.count, let (age, length) = number(at: position), position + length + 1 < words.count,
              ["year", "years"].contains(words[position + length].key), ["old", "olds"].contains(words[position + length + 1].key),
              age < 18 else { return nil }
        return (age, position + length + 2 - start)
    }

    // MARK: Numbers

    private func number(at start: Int) -> (Int, Int)? {
        guard start < words.count else { return nil }
        let key = words[start].key
        if key == "a" || key == "an" { return (1, 1) }
        if let value = Int(key), (1...999).contains(value) { return (value, 1) }
        return Self.spokenNumber(words[start...].map(\.key))
    }

    private static func spokenNumber(_ keys: [String]) -> (Int, Int)? {
        guard let first = keys.first else { return nil }
        if let value = Int(first), (1...99).contains(value) { return (value, 1) }
        if first == "oh" || first == "o", keys.count > 1, let unit = units[keys[1]], unit < 10 { return (unit, 2) }
        if let value = units[first] { return (value, 1) }
        guard let ten = tens[first] else { return nil }
        if keys.count > 1, let unit = units[keys[1]], unit < 10 { return (ten + unit, 2) }
        return (ten, 1)
    }

    private static let comparatives: Set<String> = [
        "better", "more", "less", "higher", "lower", "greater", "fewer", "worse", "longer", "shorter", "older", "newer"
    ]
    private static let validYears = 1900...2090
    private static let shorterThan = ["no longer than", "no more than", "shorter than", "less than", "at most", "up to", "under", "below"]
    private static let longerThan = ["longer than", "more than", "at least", "over"]
    private static let units: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
        "eighteen": 18, "nineteen": 19
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]
    private static let decades: [String: Int] = [
        "twenties": 20, "thirties": 30, "forties": 40, "fifties": 50, "sixties": 60, "seventies": 70, "eighties": 80, "nineties": 90
    ]
}

private extension MediaSearchVocabulary.Term {
    var isKindOnly: Bool {
        effects.allSatisfy { if case .kinds = $0 { true } else { false } }
    }

    var singleGenre: MediaSearchFilters.Genre? {
        guard effects.count == 1, case let .genre(genre) = effects[0] else { return nil }
        return genre
    }
}

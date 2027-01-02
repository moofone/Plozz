import CoreModels
import CoreNetworking
import Foundation

/// What a follow-up sentence led to.
public enum MediaSearchFollowUpOutcome: Equatable, Sendable {
    /// The new filters, and what was asked for but left out.
    case changed(MediaSearchInterpretation, skipped: [String])
    /// A title search for the film or show that was described.
    case title(String)
    case undone
    case nothingToUndo
    /// Nothing changed. `skipped` names what couldn't be used.
    case cannot(reason: String?, skipped: [String])
    case failed(AIEndpointCheck)
    /// A newer sentence or an edit took its place.
    case cancelled
}

/// Reads a follow-up in the viewer's own words ("also with Al Pacino") with their AI service,
/// and applies the reply to the current filters. Only those filters, by name, leave the device
/// with the sentence: no results, library, history, profile or catalog IDs.
struct MediaSearchFollowUp: Sendable {
    typealias Answer = @Sendable ([AIChatMessage]) async throws -> String

    let catalog: MediaSearchCatalog
    let answer: Answer
    var now = Date()

    /// Without outside titles (a kids profile) the search stays in the library.
    private var includesOutside: Bool { catalog.discover != nil }

    func read(_ sentence: String, current: MediaSearchInterpretation?) async -> MediaSearchFollowUpOutcome {
        do {
            let text = try await answer(messages(sentence, current: current))
            try Task.checkCancellation()
            guard let reply = Self.reply(in: text) else { return .cannot(reason: nil, skipped: []) }
            return try await outcome(reply, current: current)
        } catch {
            if Task.isCancelled || error is CancellationError { return .cancelled }
            return .failed((error as? AIEndpointFailure)?.reason ?? .unreachable)
        }
    }

    // MARK: Asking

    func messages(_ sentence: String, current: MediaSearchInterpretation?) -> [AIChatMessage] {
        let today = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let filters = (try? encoder.encode(current.map(named) ?? [:])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return [
            .init(.system, MediaSearchFollowUpInstructions.text),
            .init(.user, "Today: \(today)\nCurrent: \(filters)\nViewer: \(sentence.prefix(300))")
        ]
    }

    /// The filters in the reply's own words.
    private func named(_ understood: MediaSearchInterpretation) -> [String: Value] {
        let filters = understood.filters
        var result: [String: Value] = [:]
        if understood.kinds.count == 1 { result["kind"] = .string(understood.kinds.contains(.movie) ? "movie" : "show") }
        for (key, genres) in [("genres", filters.genres), ("any_genres", filters.anyGenres), ("without_genres", filters.excludedGenres)] where !genres.isEmpty {
            result[key] = .array(MediaSearchFilters.Genre.allCases.filter(genres.contains).map { .string(Self.name($0)) })
        }
        if !filters.topicKeywordIDs.isEmpty, let topic = understood.topic { result["topic"] = .string(topic) }
        let nonWriters = filters.people.filter { $0.role != .writer }.map(\.name).sorted()
        if !nonWriters.isEmpty { result["people"] = .array(nonWriters.map(Value.string)) }
        let writers = filters.people.filter { $0.role == .writer }.map(\.name).sorted()
        if !writers.isEmpty { result["writers"] = .array(writers.map(Value.string)) }
        if let studio = filters.studio { result["studio"] = .string(studio.name) }
        if !filters.networkIDs.isEmpty, let network = understood.network { result["network"] = .string(network) }
        if let title = filters.similarTo { result["similar_to"] = .string(title.name) }
        if let released = filters.released {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            result["years"] = .array([released.lowerBound, released.upperBound].map { .number(Double(calendar.component(.year, from: $0))) })
        }
        if filters.newWithinDays != nil { result["new"] = .bool(true) }
        if let stars = filters.stars {
            result["stars"] = .array([
                stars.lowerBound > 1 ? .number(stars.lowerBound) : .null, stars.upperBound < 5 ? .number(stars.upperBound) : .null
            ])
        }
        if let ages = filters.ageRatings { result["age_ratings"] = .array([ages.lowerBound, ages.upperBound].map { .string($0.rawValue) }) }
        if !filters.exclusions.isEmpty { result["without"] = .array(filters.exclusions.map(\.name).sorted().map(Value.string)) }
        if filters.minimumRuntimeMinutes != nil || filters.maximumRuntimeMinutes != nil {
            result["minutes"] = .array([filters.minimumRuntimeMinutes, filters.maximumRuntimeMinutes].map {
                $0.map { .number(Double($0)) } ?? .null
            })
        }
        if let language = filters.originalLanguage { result["language"] = .string(language) }
        if filters.isForKids { result["kids"] = .bool(true) }
        switch filters.watchState {
        case .any: break
        case .unwatched: result["watched"] = .bool(false)
        case .watched: result["watched"] = .bool(true)
        case .inProgress: result["watched"] = .string("in_progress")
        }
        if includesOutside, filters.ownership != .any { result["library"] = .string(filters.ownership == .owned ? "owned" : "not owned") }
        if let sort = Self.sorts.first(where: { $0.order == filters.order }), filters.order != .popular {
            result["sort"] = .string(sort.name)
        }
        return result
    }

    private static func name(_ genre: MediaSearchFilters.Genre) -> String { // l10n:content — the reply's own words, sent to the AI service
        genre == .scienceFiction ? "science fiction" : genre.rawValue
    }

    private static let sorts: [(name: String, order: MediaSearchFilters.Order)] = [
        ("popular", .popular), ("top rated", .topRated), ("newest", .newest), ("oldest", .oldest), ("best known", .bestKnown), ("most similar", .closest)
    ]

    // MARK: Reading the reply

    /// The first JSON object in the reply that says something, whatever surrounds it.
    static func reply(in text: String) -> [String: Value]? {
        let text = text.prefix(4_000)
        for open in text.indices where text[open] == "{" {
            guard let close = closingBrace(text, from: open),
                  let object = try? JSONDecoder().decode([String: Value].self, from: Data(text[open...close].utf8)),
                  object.keys.contains(where: ["change", "new", "undo", "suggest", "cannot", "skipped"].contains)
            else { continue }
            return object
        }
        return nil
    }

    private static func closingBrace(_ text: Substring, from open: Substring.Index) -> Substring.Index? {
        var depth = 0, isQuoted = false, isEscaped = false
        for index in text[open...].indices {
            let character = text[index]
            if isEscaped {
                isEscaped = false
            } else if isQuoted {
                if character == "\\" { isEscaped = true } else if character == "\"" { isQuoted = false }
            } else if character == "\"" {
                isQuoted = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return nil
    }

    private func outcome(_ reply: [String: Value], current: MediaSearchInterpretation?) async throws -> MediaSearchFollowUpOutcome {
        if reply["undo"] == .bool(true) { return .undone }
        if let titles = reply["suggest"]?.strings, !titles.isEmpty { return try await suggested(Array(titles.prefix(3))) }
        let skipped = reply["skipped"]?.strings ?? []
        let reason = reply["cannot"]?.string
        let changes: [String: Value] = if case let .object(changes)? = reply["change"] { changes } else { [:] }
        let isNew = reply["new"] == .bool(true)
        guard isNew || !changes.isEmpty else { return .cannot(reason: reason, skipped: skipped) }

        let empty = MediaSearchInterpretation(filters: .init())
        let base = isNew ? empty : current ?? empty
        var draft = Draft(result: base)
        for key in Self.keys {
            guard let value = changes[key] else { continue }
            try await apply(key, value, to: &draft)
            try Task.checkCancellation()
        }
        for (key, value) in changes.sorted(by: { $0.key < $1.key }) where !Self.keys.contains(key) {
            draft.drop(value.string ?? key)
        }

        var result = draft.result
        let isUnchanged = result.filters == base.filters && result.kinds == base.kinds
        // A name that can't be found must not leave a wider search behind, and nor must
        // clearing everything for filters that were all refused.
        if draft.isUnanswered || (isNew && !draft.dropped.isEmpty && isUnchanged)
            || (!isNew && isUnchanged && !(skipped + draft.dropped).isEmpty) {
            return .cannot(reason: reason, skipped: skipped + draft.dropped)
        }
        for words in skipped + draft.dropped where !result.unapplied.contains(words) { result.unapplied.append(words) }
        let added = result.unapplied.filter { !base.unapplied.contains($0) }
        return .changed(result, skipped: added)
    }

    /// Kind first, so a network or similar title can settle it. Order last, since adding
    /// a person or title picks one.
    private static let keys = [
        "kind", "similar_to", "genres", "any_genres", "without_genres", "topic", "people", "writers", "studio", "network", "without", "years", "new", "stars",
        "age_ratings", "minutes", "language", "kids", "watched", "library", "sort"
    ]

    private struct Draft {
        var result: MediaSearchInterpretation
        var dropped: [String] = []
        /// A name asked for was not found and nothing stands in its place.
        var isUnanswered = false

        mutating func apply(_ choice: MediaSearchChoice) { result = result.applying(choice) }

        mutating func remove(_ part: MediaSearchInterpretation.Part) {
            if result.parts.contains(part) { result = result.removing(part) }
        }

        mutating func drop(_ words: String) {
            if !dropped.contains(words) { dropped.append(words) }
        }

        mutating func missing(_ name: String, unless isStillFiltered: Bool) {
            drop(name)
            if !isStillFiltered { isUnanswered = true }
        }
    }

    private func apply(_ key: String, _ value: Value, to draft: inout Draft) async throws {
        let filters = draft.result.filters
        let text = value.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = text.flatMap { $0.isEmpty || $0.count > 80 ? nil : $0 }
        func refuse() { draft.drop(name ?? key) }
        switch (key, value) {
        case ("kind", .null): draft.apply(.kinds([]))
        case ("kind", _):
            switch text?.lowercased() {
            case "movie": draft.apply(.kinds([.movie]))
            case "show": draft.apply(.kinds([.series]))
            default: refuse()
            }
        case ("genres", _), ("without_genres", _): applyGenres(value, excluded: key == "without_genres", to: &draft)
        case ("any_genres", _): applyAnyGenres(value, to: &draft)
        case ("people", _): try await applyPeople(value, role: nil, to: &draft)
        case ("writers", _): try await applyPeople(value, role: .writer, to: &draft)
        case ("similar_to", .null): draft.remove(.similar)
        case ("topic", .null): draft.remove(.topic)
        case ("studio", .null): draft.remove(.studio)
        case ("network", .null): draft.remove(.network)
        case ("similar_to", _):
            guard includesOutside, let name else { return refuse() }
            if Self.key(name) == filters.similarTo.map({ Self.key($0.name) }) { return }
            if let title = try await title(name, kinds: draft.result.kinds) {
                draft.apply(.similar(title))
            } else {
                draft.missing(name, unless: filters.similarTo != nil)
            }
        case ("topic", _):
            guard includesOutside, let name else { return refuse() }
            if !filters.topicKeywordIDs.isEmpty, Self.key(name) == draft.result.topic.map(Self.key) { return }
            if let topic = try await topic(name) {
                draft.apply(.topic(topic))
            } else {
                draft.missing(name, unless: !filters.topicKeywordIDs.isEmpty)
            }
        case ("studio", _):
            guard let name else { return refuse() }
            if let studio = Self.studio(name) {
                draft.apply(.studio(studio))
            } else {
                draft.missing(name, unless: filters.studio != nil)
            }
        case ("network", _):
            guard includesOutside, let name else { return refuse() }
            if let network = Self.network(name) {
                draft.apply(.network(network))
            } else {
                draft.missing(name, unless: !filters.networkIDs.isEmpty)
            }
        case ("years", .null): draft.remove(.released)
        case ("years", _):
            guard let (first, last) = value.bounds else { return refuse() }
            if first == nil, last == nil { return draft.remove(.released) }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let year = calendar.component(.year, from: now)
            let start = first ?? min(1900, last ?? 1900), end = last ?? max(year, start)
            guard start >= 1870, end <= year + 10, start <= end, let dates = MediaSearchFilters.years(start...end)
            else { return refuse() }
            draft.apply(.released(dates))
        case ("new", .null), ("new", .bool(false)): draft.remove(.new)
        case ("new", .bool(true)) where includesOutside: draft.apply(.new)
        case ("without", _): try await applyExclusions(value, to: &draft)
        case ("stars", .null): draft.remove(.stars)
        case ("stars", _):
            guard let (low, high) = value.limits, (1...5).contains(low ?? 1), (1...5).contains(high ?? 5), low ?? 1 <= high ?? 5
            else { return refuse() }
            if low ?? 1 == 1, high ?? 5 == 5 { return draft.remove(.stars) }
            draft.apply(.stars((low ?? 1)...(high ?? 5)))
        case ("age_ratings", .null): draft.remove(.ageRatings)
        case ("age_ratings", _):
            guard let ages = value.list?.compactMap(MediaSearchFilters.AgeRating.init), let first = ages.first, let last = ages.last, first <= last
            else { return refuse() }
            draft.apply(.ageRatings(first...last))
        case ("minutes", .null): draft.remove(.runtime)
        case ("minutes", _):
            guard let (low, high) = value.bounds, [low, high].allSatisfy({ (0...1_000).contains($0 ?? 0) }),
                  (low ?? 0) <= (high ?? 1_000), high != 0 else { return refuse() }
            let minimum = low == 0 ? nil : low
            if minimum == nil, high == nil { return draft.remove(.runtime) }
            draft.apply(.runtime(minimum: minimum, maximum: high))
        case ("language", .null): draft.remove(.language)
        case ("language", _):
            guard includesOutside, let code = text?.lowercased(),
                  code == "cn" || (code.count == 2 && Locale.LanguageCode(code).isISOLanguage) else { return refuse() }
            draft.apply(.language(code))
        case ("kids", .null), ("kids", .bool(false)): draft.remove(.kids)
        case ("kids", .bool(true)): draft.apply(.kids)
        case ("watched", .null): draft.apply(.watch(.any))
        case ("watched", .bool(false)): draft.apply(.watch(.unwatched))
        case ("watched", .bool(true)): draft.apply(.watch(.watched))
        case ("watched", _):
            switch text?.lowercased() {
            case "in_progress", "in progress", "in-progress": draft.apply(.watch(.inProgress))
            default: refuse()
            }
        case ("library", .null): draft.apply(.ownership(.any))
        case ("library", _):
            switch text?.lowercased() {
            case "owned": draft.apply(.ownership(.owned))
            case "not owned" where includesOutside: draft.apply(.ownership(.notOwned))
            default: refuse()
            }
        case ("sort", .null): draft.apply(.order(.popular))
        case ("sort", _):
            guard let sort = Self.sorts.first(where: { $0.name == text?.lowercased() }),
                  sort.order != .closest || filters.similarTo != nil else { return refuse() }
            draft.apply(.order(sort.order))
        default: refuse()
        }
    }

    /// A list replaces the list. With something refused in it, nothing is taken away.
    private func applyGenres(_ value: Value, excluded: Bool, to draft: inout Draft) {
        let current = excluded ? draft.result.filters.excludedGenres : draft.result.filters.genres
        guard let names = value.list else { return draft.drop(value.string ?? (excluded ? "without_genres" : "genres")) }
        var wanted: [MediaSearchFilters.Genre] = []
        var isPartial = false
        for name in names {
            if let genre = MediaSearchFilters.Genre.allCases.first(where: { Self.name($0) == name.lowercased() }) {
                wanted.append(genre)
            } else {
                draft.drop(name)
                isPartial = true
            }
        }
        for genre in wanted where !current.contains(genre) { draft.apply(excluded ? .excludedGenre(genre) : .genre(genre)) }
        guard !isPartial else { return }
        for genre in current where !wanted.contains(genre) { draft.remove(excluded ? .excludedGenre(genre) : .genre(genre)) }
    }

    /// A list replaces the list of disjoined genres (any one matches).
    private func applyAnyGenres(_ value: Value, to draft: inout Draft) {
        if case .null = value { return draft.remove(.anyGenres) }
        guard let names = value.list else { return draft.drop(value.string ?? "any_genres") }
        if names.isEmpty { return draft.remove(.anyGenres) }
        var wanted = Set<MediaSearchFilters.Genre>()
        var isPartial = false
        for name in names {
            if let genre = MediaSearchFilters.Genre.allCases.first(where: { Self.name($0) == name.lowercased() }) {
                wanted.insert(genre)
            } else {
                draft.drop(name)
                isPartial = true
            }
        }
        if isPartial, wanted.isEmpty { return }
        draft.apply(.anyGenres(isPartial ? draft.result.filters.anyGenres.union(wanted) : wanted))
    }

    /// With a name nobody recognises, nobody is taken away.
    private func applyPeople(_ value: Value, role: MediaSearchFilters.Person.Role?, to draft: inout Draft) async throws {
        let keyName = role == .writer ? "writers" : "people"
        // Each new name is a lookup.
        guard let names = value.list, names.count <= 8 else { return draft.drop(value.string ?? keyName) }
        let matchesRole: (MediaSearchFilters.Person) -> Bool = role == .writer
            ? { $0.role == .writer }
            : { $0.role != .writer }
        let current = draft.result.filters.people.filter(matchesRole)
        var wanted: [MediaSearchFilters.Person] = []
        var unknown: [String] = []
        for name in names {
            if let known = current.first(where: { Self.key($0.name) == Self.key(name) }) {
                wanted.append(known)
            } else if let found = try await person(name, role: role == .writer ? .writer : .unspecified) {
                wanted.append(found)
            } else {
                unknown.append(name)
            }
        }
        for person in wanted where !draft.result.filters.people.contains(person) {
            draft.apply(.person(person))
        }
        for name in unknown { draft.missing(name, unless: draft.result.filters.people.contains(where: matchesRole)) }
        guard unknown.isEmpty else { return }
        for person in current where !wanted.contains(where: { $0.tmdbID == person.tmdbID }) { draft.remove(.person(person)) }
    }

    private func applyExclusions(_ value: Value, to draft: inout Draft) async throws {
        guard let names = value.list, names.count <= 8 else { return draft.drop(value.string ?? "without") }
        let current = draft.result.filters.exclusions
        var wanted = Set<MediaSearchFilters.Exclusion>(), isPartial = false
        for name in names {
            if let known = current.first(where: { Self.key($0.name) == Self.key(name) }) {
                wanted.insert(known)
            } else if let studio = Self.studio(name) {
                wanted.insert(.studio(studio))
            } else if let topic = Self.knownTopic(name) {
                wanted.insert(.topic(topic))
            } else if let person = try await person(name) {
                wanted.insert(.person(person))
            } else if let topic = try await topic(name) {
                wanted.insert(.topic(topic))
            } else {
                draft.drop("no \(name)")
                isPartial = true
            }
        }
        for exclusion in wanted.subtracting(current) { draft.apply(.excluded(exclusion)) }
        guard !isPartial else { return }
        for exclusion in current.subtracting(wanted) { draft.remove(.excluded(exclusion)) }
    }

    // MARK: Names

    /// A lookup that fails finds nobody, so the name is reported.
    private func resolved(_ mention: MediaSearchMention) async throws -> MediaSearchResolution? {
        do {
            return try await catalog.resolve([mention], .init())
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            return nil
        }
    }

    private func person(_ name: String, role: MediaSearchMention.Role = .unspecified) async throws -> MediaSearchFilters.Person? {
        try await resolved(.init(name, role))?.filters.people.first
    }

    private static func knownTopic(_ name: String) -> MediaSearchChoice.Topic? {
        for effect in MediaSearchVocabulary.terms[key(name)]?.effects ?? [] {
            if case let .topic(ids, label) = effect { return .init(keywordIDs: ids, name: label ?? name) }
        }
        return nil
    }

    private func topic(_ name: String) async throws -> MediaSearchChoice.Topic? {
        if let known = Self.knownTopic(name) { return known }
        guard let found = try await resolved(.init(name, .topic)), !found.filters.topicKeywordIDs.isEmpty else { return nil }
        return .init(keywordIDs: found.filters.topicKeywordIDs, name: found.topic ?? name)
    }

    private static func studio(_ name: String) -> MediaSearchFilters.Studio? {
        for effect in MediaSearchVocabulary.terms[key(name)]?.effects ?? [] {
            if case let .studio(studio) = effect { return studio }
        }
        return MediaSearchVocabulary.studios.first { key($0.name) == key(name) }
    }

    private static func network(_ name: String) -> MediaSearchChoice.Network? {
        // "Syfy" alone is how dictation spells the genre.
        for term in [key(name), key(name) + " channel"] {
            for effect in MediaSearchVocabulary.terms[term]?.effects ?? [] {
                if case let .network(ids) = effect {
                    return MediaSearchVocabulary.offeredNetworks.first { $0.tmdbIDs == ids } ?? .init(tmdbIDs: ids, name: name)
                }
            }
        }
        return nil
    }

    private func title(_ said: String, kinds: Set<MediaItemKind>) async throws -> MediaSearchFilters.Title? {
        let (name, year) = Self.split(said)
        if year != nil, let exact = try await listedTitle(said) { return exact }
        return try await resolved(.init(name, .similar, kinds: kinds))?.filters.similarTo
    }

    /// A title by exactly that name, and about that year when one is given.
    private func listedTitle(_ said: String) async throws -> MediaSearchFilters.Title? {
        let (name, year) = Self.split(said)
        let list = await catalog.names(.init(kind: .title, text: name, includesOnline: true))
        try Task.checkCancellation()
        for case let .similar(title) in list.choices where Self.key(title.name) == Self.key(name) {
            if let year, let found = title.year, abs(found - year) > 1 { continue }
            return title
        }
        return nil
    }

    private func suggested(_ titles: [String]) async throws -> MediaSearchFollowUpOutcome {
        // Without the catalog none can be checked, so the best guess is searched for in the library.
        guard includesOutside else { return .title(Self.split(titles[0]).name) }
        for said in titles {
            if let title = try await listedTitle(said) { return .title(title.name) }
        }
        return .cannot(reason: nil, skipped: [titles[0]])
    }

    /// "Groundhog Day (1993)"
    private static func split(_ said: String) -> (name: String, year: Int?) {
        guard let match = said.wholeMatch(of: #/\s*(.+?)\s*\(([0-9]{4})\)\s*/#) else {
            return (said.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        return (String(match.1), Int(match.2))
    }

    /// Spelled as the vocabulary spells it.
    private static func key(_ name: String) -> String { // l10n:content — normalised name for matching, never shown
        SearchNameIndex<Int>.words(name.replacingOccurrences(of: "+", with: " plus ")).joined(separator: " ")
    }

    // MARK: JSON

    enum Value: Codable, Equatable, Sendable {
        case null, bool(Bool), number(Double), string(String), array([Value]), object([String: Value])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Double.self) {
                self = .number(value)
            } else if let value = try? container.decode(String.self) {
                self = .string(value)
            } else if let value = try? container.decode([Value].self) {
                self = .array(value)
            } else {
                self = .object(try container.decode([String: Value].self))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null: try container.encodeNil()
            case let .bool(value): try container.encode(value)
            case let .number(value): try container.encode(value)
            case let .string(value): try container.encode(value)
            case let .array(value): try container.encode(value)
            case let .object(value): try container.encode(value)
            }
        }

        var string: String? {
            if case let .string(value) = self { value } else { nil }
        }

        /// One string or several.
        var strings: [String]? {
            switch self {
            case let .string(value): value.isEmpty ? [] : [value]
            case let .array(values): values.compactMap(\.string).filter { !$0.isEmpty }
            default: nil
            }
        }

        /// A filter's list of names, where `null` empties it. `nil` when it is something else.
        var list: [String]? {
            switch self {
            case .null: []
            case .string: strings
            case let .array(values): values.allSatisfy { $0.string != nil } ? strings : nil
            default: nil
            }
        }

        /// `[first, last]`, either end open.
        var limits: (Double?, Double?)? {
            guard case let .array(values) = self, values.count == 2 else { return nil }
            var ends: [Double?] = []
            for value in values {
                switch value {
                case .null: ends.append(nil)
                case let .number(number): ends.append(number)
                default: return nil
                }
            }
            return (ends[0], ends[1])
        }

        /// Limits in whole numbers.
        var bounds: (Int?, Int?)? {
            guard let (first, last) = limits else { return nil }
            let low = first.flatMap { Int(exactly: $0) }, high = last.flatMap { Int(exactly: $0) }
            return (low == nil) == (first == nil) && (high == nil) == (last == nil) ? (low, high) : nil
        }
    }
}

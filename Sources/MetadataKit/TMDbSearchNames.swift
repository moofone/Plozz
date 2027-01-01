import CoreModels
import Foundation

/// Turns the names in a search into people and topics. Without TMDb access only the
/// bundled list of well-known people answers, and nothing leaves the device.
extension TMDbDiscoveryProvider {
    public func resolve(_ mentions: [MediaSearchMention], into filters: MediaSearchFilters) async throws -> MediaSearchResolution {
        var result = MediaSearchResolution(filters: filters, unresolved: [])
        for mention in mentions {
            try Task.checkCancellation()
            if mention.isExcluded {
                try await exclude(mention, from: &result)
                continue
            }
            switch mention.role {
            case .cast, .director, .writer:
                if let person = try await person(named: mention.text, isCertain: true) {
                    let role: MediaSearchFilters.Person.Role = switch mention.role {
                    case .cast: .cast
                    case .director: .director
                    case .writer: .writer
                    default: .cast
                    }
                    result.add(person, role: role, heard: mention.text)
                    continue
                }
                // "movies with volcanoes"
                if mention.role == .cast, try await addTopic(mention.text, to: &result) { continue }
                result.unresolved.append(mention.text)
            case .topic:
                if try await addTopic(mention.text, to: &result) { continue }
                // "documentaries about Taylor Swift"
                if let person = try await person(named: mention.text, isCertain: false) {
                    result.add(person, role: .cast, heard: mention.text)
                } else {
                    result.unresolved.append(mention.text)
                }
            case .unspecified:
                if let person = try await person(named: mention.text, isCertain: false) {
                    result.add(person, role: person.filter.role, heard: mention.text)
                    if result.filters.order == .popular { result.filters.order = .bestKnown }
                } else if !(try await addTopic(mention.text, to: &result)) {
                    result.unresolved.append(mention.text)
                }
            case .similar:
                guard result.filters.similarTo == nil, let title = try await title(named: mention.text, kinds: mention.kinds) else {
                    result.unresolved.append(mention.text)
                    continue
                }
                result.filters.similarTo = title
                if Self.titleKey(title.name) != Self.titleKey(mention.text) { result.heard[title.name] = mention.text }
                if result.filters.order == .popular { result.filters.order = .closest }
            }
        }
        return result
    }

    public func portrait(of person: MediaSearchFilters.Person) async -> URL? {
        struct Details: Decodable, Sendable { let profile_path: String? }
        guard isEnabled, let details = try? await http.decode(
            Details.self, from: makeRequest(path: "3/person/\(person.tmdbID)", query: [])
        ), let path = details.profile_path, !path.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w185\(path)")
    }

    /// `isCertain` when the wording says it is a person ("with ..."), so a looser match is safe.
    private func person(named name: String, isCertain: Bool) async throws -> SearchPersonDirectory.Person? {
        let directory = SearchPersonDirectory.shared
        if let known = directory.person(named: name) { return known }
        guard isEnabled else { return directory.closest(to: name, strict: !isCertain) }

        let response = try await http.decode(PeopleResponse.self, from: makeRequest(
            path: "3/search/person", query: [.init(name: "query", value: name), .init(name: "include_adult", value: "false")]
        ))
        let wanted = SearchPersonDirectory.key(name)
        // TMDb holds many people nobody is looking for; "batman" is one of them.
        let known = response.results.filter { ($0.popularity ?? 0) >= 0.5 }
        let exact = known.first { SearchPersonDirectory.key($0.name) == wanted }
        if let match = exact ?? (isCertain ? known.first { ($0.popularity ?? 0) >= 1 } : nil) {
            return .init(
                name: match.name,
                tmdbID: match.id,
                isDirector: match.known_for_department == "Directing",
                isWriter: match.known_for_department == "Writing"
            )
        }
        return directory.closest(to: name, strict: !isCertain)
    }

    /// The best-known title by that name. "Movies like Breaking Bad" means the show, so a title
    /// of the other kind answers when hardly anyone has seen one of the right kind.
    func title(named name: String, kinds: Set<MediaItemKind>, only: Set<MediaItemKind>? = nil) async throws -> MediaSearchFilters.Title? {
        guard isEnabled else { return nil }
        // Spelled with a digit, which TMDb doesn't find by the word.
        let name = name.lowercased() == "seven" ? "Se7en" : name
        let found = try await titles(matching: name, kinds: only ?? [.movie, .series])
        let wanted = Self.titleKey(name), words = SearchNameIndex<Int>.words(name)
        func best(_ isMatch: (FoundTitle) -> Bool) -> FoundTitle? {
            let matches = found.filter(isMatch).sorted { $0.votes > $1.votes }
            return matches.first { kinds.contains($0.title.kind) && $0.votes >= Self.knownTitleVotes } ?? matches.first
        }
        let exact = best { Self.titleKey($0.title.name) == wanted }
        let partial = best {
            $0.votes >= Self.knownTitleVotes && SearchNameIndex<Int>.position(of: words, in: SearchNameIndex<Int>.words($0.title.name)) != nil
        }
        // "Lord of the rings" is exactly a 1978 cartoon, but nobody means that one.
        if let exact, exact.votes >= Self.knownTitleVotes, exact.votes * 20 >= partial?.votes ?? 0 { return exact.title }
        // TMDb also knows titles by other names: "la casa de papel".
        let other = best { $0.votes >= Self.knownTitleVotes && $0.rank == 0 }
        return (partial ?? other ?? exact)?.title
    }

    private struct FoundTitle: Sendable {
        let title: MediaSearchFilters.Title
        let votes: Int
        /// Its place in TMDb's own answer for its kind.
        let rank: Int
    }

    private static let knownTitleVotes = 50

    private func titles(matching name: String, kinds: Set<MediaItemKind> = [.movie, .series]) async throws -> [FoundTitle] {
        @Sendable func search(_ kind: MediaItemKind) async throws -> [FoundTitle] {
            guard kinds.contains(kind) else { return [] }
            let response = try await http.decode(BrowseResponse.self, from: makeRequest(
                path: "3/search/\(kind == .movie ? "movie" : "tv")",
                query: [.init(name: "query", value: name), .init(name: "include_adult", value: "false")]
            ))
            return response.results.enumerated().compactMap { rank, record in
                guard let id = record.id, let item = record.mediaItem(kind: kind) else { return nil }
                return .init(title: .init(tmdbID: id, name: item.title, year: item.productionYear, kind: kind),
                             votes: record.vote_count ?? 0, rank: rank)
            }
        }
        async let movies = search(.movie)
        async let series = search(.series)
        return try await movies + series
    }

    /// "twelve angry men" is "12 Angry Men".
    private static let numbers = [
        "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
        "eleven": "11", "twelve": "12"
    ]

    /// "matrix" is "The Matrix", "fast and furious" is "The Fast and the Furious", and
    /// "oceans eleven" is "Ocean's Eleven".
    private static func titleKey(_ name: String) -> String {
        let key = TMDbMetadataProvider.strictKey(name.filter { !"'\u{2019}".contains($0) })
        let words = key.split(separator: " ").filter { !["the", "a", "an"].contains($0) }
        return words.isEmpty ? key : words.map { numbers[String($0)] ?? String($0) }.joined(separator: " ")
    }

    private func exclude(_ mention: MediaSearchMention, from result: inout MediaSearchResolution) async throws {
        let isPerson = mention.role == .cast || mention.role == .director || mention.role == .writer
        if mention.role == .topic, let (topic, heard) = try await topic(named: mention.text) {
            result.exclude(.topic(topic), heard: heard)
        } else if let person = try await person(named: mention.text, isCertain: isPerson) {
            let isSame = SearchPersonDirectory.key(person.name) == SearchPersonDirectory.key(mention.text)
            let filter = mention.role == .writer
                ? MediaSearchFilters.Person(tmdbID: person.tmdbID, name: person.name, role: .writer)
                : person.filter
            result.exclude(.person(filter), heard: isSame ? nil : mention.text)
        } else if let (topic, heard) = try await topic(named: mention.text) {
            result.exclude(.topic(topic), heard: heard)
        } else {
            result.unresolved.append("no \(mention.text)")
        }
    }

    private func addTopic(_ name: String, to result: inout MediaSearchResolution) async throws -> Bool {
        // Any keyword matches, so a second topic would widen the search.
        guard result.filters.topicKeywordIDs.isEmpty, let (topic, heard) = try await topic(named: name) else { return false }
        result.topic = topic.name
        if let heard { result.heard[topic.name] = heard }
        result.filters.topicKeywordIDs = topic.keywordIDs
        return true
    }

    private func topic(named name: String) async throws -> (MediaSearchChoice.Topic, heard: String?)? {
        guard isEnabled else { return nil }
        let wanted = name.lowercased()
        for spelling in [wanted] + Self.singulars(wanted) {
            let response = try await http.decode(KeywordsResponse.self, from: makeRequest(
                path: "3/search/keyword", query: [.init(name: "query", value: spelling)]
            ))
            // "new york" is filed as "new york city".
            let matches = response.results.filter { $0.name == spelling || $0.name.hasPrefix(spelling + " ") }
            guard !matches.isEmpty else { continue }
            return (.init(keywordIDs: Set(matches.sorted { $0.name.count < $1.name.count }.prefix(5).map(\.id)), name: name), nil)
        }
        guard let topic = SearchTopicDirectory.shared.clearMatch(for: name, within: 0.2) else { return nil }
        return (topic, name)
    }

    // MARK: Picking a name

    /// Names to pick from. The bundled lists answer at once; TMDb adds the rest.
    public func names(_ request: MediaSearchNameRequest, limit: Int = 12) async -> MediaSearchNameList {
        let people = SearchPersonDirectory.shared.index, topics = SearchTopicDirectory.shared
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if request.kind == .title { return .init(choices: await titleChoices(text, isOnline: request.includesOnline, limit: limit)) }
        func nearest() -> [MediaSearchChoice] {
            switch request.kind {
            case .person: people.nearest(to: text, limit: limit).map { .person($0.value.filter) }
            case .topic: topics.nearest(to: text, limit: limit).map { .topic($0.value) }
            case .title: []
            }
        }
        guard !text.isEmpty else {
            return .init(choices: request.kind == .person ? people.first(limit).map { .person($0.filter) } : topics.first(limit).map { .topic($0) })
        }
        guard request.isTyped else { return .init(choices: nearest()) }

        var choices: [MediaSearchChoice] = request.kind == .person
            ? people.completions(of: text, limit: limit).map { .person($0.filter) }
            : topics.completions(of: text, limit: limit).map { .topic($0) }
        if request.includesOnline, isEnabled, choices.count < limit {
            let known = Set(choices.map(\.nameKey))
            let online = await onlineNames(text, kind: request.kind)
            if Task.isCancelled { return .init(choices: Array(choices.prefix(limit))) }
            choices += online.filter { !known.contains($0.nameKey) }
        }
        if Task.isCancelled { return .init(choices: Array(choices.prefix(limit))) }
        return choices.isEmpty ? .init(choices: nearest(), isGuess: true) : .init(choices: Array(choices.prefix(limit)))
    }

    private func onlineNames(_ text: String, kind: MediaSearchNameRequest.Kind) async -> [MediaSearchChoice] {
        guard !Task.isCancelled else { return [] }
        let typed = SearchNameIndex<Int>.words(text)
        func isMatch(_ name: String) -> Bool { SearchNameIndex<Int>.position(of: typed, in: SearchNameIndex<Int>.words(name)) != nil }
        switch kind {
        case .person:
            let response = try? await http.decode(PeopleResponse.self, from: makeRequest(
                path: "3/search/person", query: [.init(name: "query", value: text), .init(name: "include_adult", value: "false")]
            ))
            return (response?.results ?? []).filter { ($0.popularity ?? 0) >= 0.5 && isMatch($0.name) }
                .map {
                    let role: MediaSearchFilters.Person.Role = switch $0.known_for_department {
                    case "Directing": .director
                    case "Writing": .writer
                    default: .cast
                    }
                    return .person(.init(tmdbID: $0.id, name: $0.name, role: role))
                }
        case .topic:
            let response = try? await http.decode(KeywordsResponse.self, from: makeRequest(
                path: "3/search/keyword", query: [.init(name: "query", value: text)]
            ))
            return (response?.results ?? []).filter { isMatch($0.name) }.map { .topic(.init(keywordIDs: [$0.id], name: $0.name)) }
        case .title:
            return []
        }
    }

    private func titleChoices(_ text: String, isOnline: Bool, limit: Int) async -> [MediaSearchChoice] {
        guard isEnabled else { return [] }
        if text.isEmpty {
            let popular = try? await search(.init(), kind: .movie)
            return (popular?.items ?? []).prefix(limit).compactMap { item in
                item.providerID(.tmdb).flatMap { Int($0) }.map {
                    .similar(.init(tmdbID: $0, name: item.title, year: item.productionYear, kind: .movie))
                }
            }
        }
        guard isOnline else { return [] }
        let found = (try? await titles(matching: text)) ?? []
        return found.sorted { $0.votes > $1.votes }.prefix(limit).map { .similar($0.title) }
    }

    private static func singulars(_ word: String) -> [String] {
        guard word.hasSuffix("s"), !word.hasSuffix("ss"), word.count > 3 else { return [] }
        if word.hasSuffix("ies") { return [String(word.dropLast(3)) + "y"] }
        return word.hasSuffix("es") ? [String(word.dropLast()), String(word.dropLast(2))] : [String(word.dropLast())]
    }

    private struct PeopleResponse: Decodable, Sendable {
        struct Person: Decodable, Sendable {
            let id: Int
            let name: String
            let popularity: Double?
            let known_for_department: String?
        }
        let results: [Person]
    }

    private struct KeywordsResponse: Decodable, Sendable {
        struct Keyword: Decodable, Sendable {
            let id: Int
            let name: String
        }
        let results: [Keyword]
    }
}

private extension MediaSearchResolution {
    mutating func exclude(_ exclusion: MediaSearchFilters.Exclusion, heard text: String?) {
        filters.exclusions.insert(exclusion)
        if let text { heard[exclusion.name] = text }
    }

    mutating func add(_ person: SearchPersonDirectory.Person, role: MediaSearchFilters.Person.Role, heard text: String) {
        filters.people.insert(.init(tmdbID: person.tmdbID, name: person.name, role: role))
        if SearchPersonDirectory.key(person.name) != SearchPersonDirectory.key(text) { heard[person.name] = text }
    }
}

private extension MediaSearchChoice {
    /// The same name twice is one choice.
    var nameKey: String {
        switch self {
        case let .person(person): SearchPersonDirectory.key(person.name)
        case let .topic(topic): SearchPersonDirectory.key(topic.name)
        default: ""
        }
    }
}

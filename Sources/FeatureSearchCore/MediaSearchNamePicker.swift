import CoreModels
import Foundation

/// Picking a value by typing or saying it: for a new filter, or in place of one that was
/// misheard.
public struct MediaSearchNamePicker: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case genre, topic, person, studio, title }

    public let kind: Kind
    /// The filter the pick takes the place of.
    public let replacing: MediaSearchInterpretation.Part?
    /// A server knows no topics.
    public let includesTopics: Bool
    public var text = ""
    public var includesOnline = false
    /// The title being swapped for another, which leads the suggestions with its namesakes.
    public var comparing: MediaSearchFilters.Title?

    public init?(adding filter: MediaSearchFilterKind, includesTopics: Bool) {
        switch filter {
        case .genre: kind = .genre
        case .topic: kind = .topic
        case .person: kind = .person
        case .studio: kind = .studio
        case .similar: kind = .title
        default: return nil
        }
        replacing = nil
        self.includesTopics = includesTopics
    }

    public init?(replacing part: MediaSearchInterpretation.Part, includesTopics: Bool) {
        switch part {
        case .genre: kind = .genre
        case .topic: kind = .topic
        case .person: kind = .person
        case .studio: kind = .studio
        case .similar: kind = .title
        default: return nil
        }
        replacing = part
        self.includesTopics = includesTopics
    }

    static let limit = 12
    /// Most used first.
    private static let genres = SearchNameIndex<MediaSearchChoice>([
        "Action", "Comedy", "Drama", "Animation", "Horror", "Sci-Fi", "Thriller", "Romance", "Documentary", "Crime", "Fantasy",
        "Adventure", "Family", "Mystery", "History", "War", "Western", "Music", "Reality"
    ].compactMap { name in
        guard case let .genre(genre)? = MediaSearchVocabulary.terms[name.lowercased().replacingOccurrences(of: "-", with: " ")]?.effects.first
        else { return nil }
        return (name, .genre(genre))
    })
    private static let studios = SearchNameIndex<MediaSearchChoice>(MediaSearchVocabulary.studios.map { ($0.name, .studio($0)) })

    func names(from catalog: MediaSearchCatalog) async -> MediaSearchNameList {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .person:
            return await catalog.names(.init(kind: .person, text: typed, includesOnline: includesOnline))
        case .title:
            if typed.isEmpty, let comparing { return await Self.suggestions(for: comparing, from: catalog) }
            return await catalog.names(.init(kind: .title, text: typed, includesOnline: includesOnline))
        case .studio:
            return Self.local(Self.studios, typed)
        case .genre, .topic:
            let genres = Self.local(Self.genres, typed)
            guard includesTopics else { return genres }
            // Before anything is typed each shows its own; then both are searched.
            if typed.isEmpty, kind == .genre { return genres }
            let topics = await catalog.names(.init(kind: .topic, text: typed, includesOnline: includesOnline))
            if typed.isEmpty { return topics }
            if genres.isGuess != topics.isGuess { return genres.isGuess ? topics : genres }
            let own = genres.isGuess ? Array(genres.choices.prefix(3)) : genres.choices
            return .init(choices: Array((own + topics.choices).prefix(Self.limit)), isGuess: genres.isGuess)
        }
    }

    /// The title in use, others by the same name, then the best known.
    private static func suggestions(
        for current: MediaSearchFilters.Title, from catalog: MediaSearchCatalog
    ) async -> MediaSearchNameList {
        async let named = catalog.names(.init(kind: .title, text: current.name, includesOnline: true))
        async let popular = catalog.names(.init(kind: .title))
        let namesakes = await named.choices.filter { choice in
            guard case let .similar(title) = choice else { return false }
            return title.name.compare(current.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        var seen = Set<AnyHashable>()
        let choices = await ([.similar(current)] + namesakes + popular.choices).filter { seen.insert($0.identity).inserted }
        return .init(choices: Array(choices.prefix(limit)))
    }

    private static func local(_ index: SearchNameIndex<MediaSearchChoice>, _ typed: String) -> MediaSearchNameList {
        guard !typed.isEmpty else { return .init(choices: index.first(limit)) }
        let matches = index.completions(of: typed, limit: limit)
        return matches.isEmpty
            ? .init(choices: index.nearest(to: typed, limit: limit).map(\.value), isGuess: true) : .init(choices: matches)
    }

    /// A few likely alternatives to a part, so fixing a misheard word is one press.
    static func alternatives(
        to part: MediaSearchInterpretation.Part, in understood: MediaSearchInterpretation, catalog: MediaSearchCatalog,
        includesTopics: Bool, limit: Int = 3
    ) async -> [MediaSearchChoice] {
        guard let current = understood.choice(for: part) else { return [] }
        let choices: [MediaSearchChoice]
        switch part {
        case .genre: choices = genres.first(genres.count)
        case .studio: choices = studios.first(limit + 1)
        case .topic, .person:
            let name = switch current {
            case let .topic(topic): topic.name
            case let .person(person): person.name
            default: ""
            }
            guard part != .topic || includesTopics else { return [] }
            choices = await catalog.names(.init(
                kind: part == .topic ? .topic : .person, text: understood.heard[name] ?? name, isTyped: false
            )).choices
        default: return []
        }
        let used = Set(understood.parts.compactMap(understood.choice(for:)).map(\.identity))
        return Array(choices.filter { !used.contains($0.identity) }.prefix(limit))
    }
}

private extension MediaSearchChoice {
    /// A person is the same whether they act or direct, and a topic whatever it is called.
    var identity: AnyHashable {
        switch self {
        case let .person(person): person.tmdbID
        case let .topic(topic): topic.keywordIDs
        case let .similar(title): [title.kind.rawValue, String(title.tmdbID)]
        case let .studio(studio): studio.tmdbIDs
        default: self
        }
    }
}

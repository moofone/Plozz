import CoreModels
import Foundation

/// The filters that can be added to a search, in the order they are offered.
public enum MediaSearchFilterKind: CaseIterable, Hashable, Sendable {
    case topic, genre, person, similar, released, new, kids, stars, ageRatings, runtime, studio, network, language

    /// How a value is chosen.
    public enum Entry: Hashable, Sendable {
        /// There is only one value.
        case only(MediaSearchChoice)
        case list([MediaSearchChoice])
        /// Too many to list, so the viewer types or says it.
        case search
    }

    public func entry(now: Date = Date()) -> Entry {
        switch self {
        case .topic, .genre, .person, .similar, .studio: .search
        case .new: .only(.new)
        case .kids: .only(.kids)
        case .released: .list(Self.years(now: now).compactMap { MediaSearchFilters.years($0).map(MediaSearchChoice.released) })
        case .stars: .list([5, 4, 3, 2].map { .stars($0...5) })
        case .ageRatings: .list([.g ... .g, .pg ... .pg, .g ... .pg13, .pg13 ... .pg13, .r ... .r].map(MediaSearchChoice.ageRatings))
        case .runtime: .list([.runtime(minimum: nil, maximum: 90), .runtime(minimum: nil, maximum: 120), .runtime(minimum: 120, maximum: nil)])
        case .network: .list(MediaSearchVocabulary.offeredNetworks.map(MediaSearchChoice.network))
        case .language: .list(["en", "es", "fr", "ja", "ko", "it", "de", "hi"].map(MediaSearchChoice.language))
        }
    }

    private static func years(now: Date) -> [ClosedRange<Int>] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let year = calendar.component(.year, from: now)
        return [year...year, year - 1...year - 1, year - 4...year, 2010...2019, 2000...2009, 1990...1999, 1980...1989, 1900...1979]
    }
}

extension MediaSearchInterpretation {
    /// What Add Filter offers: whatever isn't used yet, and genres and people again, since
    /// results must match all of them. `includesCatalog` is false when only the library
    /// answers, and a server knows no topics, languages, networks or home release dates.
    public func addableFilters(includesCatalog: Bool) -> [MediaSearchFilterKind] {
        // Until the name is settled there is nothing to narrow.
        guard missingName == nil else { return [] }
        return MediaSearchFilterKind.allCases.filter { kind in
            if filters.similarTo != nil, ![.genre, .released, .stars, .language].contains(kind) { return false }
            return switch kind {
            case .genre, .person: true
            case .similar: includesCatalog && canFindSimilar
            case .topic: includesCatalog && filters.topicKeywordIDs.isEmpty
            case .released: filters.released == nil
            case .new: includesCatalog && filters.newWithinDays == nil
            case .kids: !filters.isForKids
            case .stars: filters.stars == nil
            case .ageRatings: filters.ageRatings == nil && kinds != [.series]
            case .runtime: filters.minimumRuntimeMinutes == nil && filters.maximumRuntimeMinutes == nil
            case .studio: filters.studio == nil
            case .network: includesCatalog && filters.networkIDs.isEmpty && kinds != [.movie]
            case .language: includesCatalog && filters.originalLanguage == nil
            }
        }
    }

    /// Whether a title could join these filters without any being dropped.
    private var canFindSimilar: Bool {
        var trial = self
        trial.filters.similarTo = .init(tmdbID: 0, name: "", kind: kinds.count == 1 ? kinds.first! : .movie)
        return trial.keepingWhatSimilarTitlesAnswer().unapplied == unapplied
    }
}

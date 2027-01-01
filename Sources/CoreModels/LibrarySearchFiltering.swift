import Foundation

public struct LibrarySearchPage: Sendable {
    public let items: [MediaItem]
    /// Counted in server records, because some are left out after checking.
    public let nextStartIndex: Int?

    public static let empty = LibrarySearchPage(items: [], nextStartIndex: nil)

    public init(items: [MediaItem], nextStartIndex: Int?) {
        self.items = items
        self.nextStartIndex = nextStartIndex
    }

    public init(items: [MediaItem], page: PageRequest, received: Int, total: Int) {
        let end = page.startIndex + received
        self.init(items: items, nextStartIndex: received > 0 && end < total ? end : nil)
    }
}

/// Answers ``MediaSearchFilters`` from a server's own catalog, so a title the
/// viewer owns is found however low TMDb ranks it.
public protocol LibrarySearchFiltering: MediaProvider {
    /// Throws ``MediaSearchFilterError/unsupportedFilter`` for a filter this server
    /// can't apply. The page's own sort and filters are not used.
    func libraryItems(
        matching filters: MediaSearchFilters, in libraryID: String, kind: MediaItemKind, page: PageRequest
    ) async throws -> LibrarySearchPage
}

extension MediaSearchFilters {
    /// Topics, networks, languages and first home release dates exist only on TMDb, and a server
    /// can't leave out a studio or a person.
    package func requireLibraryFilters(kind: MediaItemKind) throws {
        guard kind == .movie || kind == .series,
              topicKeywordIDs.isEmpty, exclusions.isEmpty, networkIDs.isEmpty, originalLanguage == nil, newWithinDays == nil,
              people.allSatisfy({ !$0.name.isEmpty }),
              // Series resolution belongs to episodes, and studio lookup covers movies only.
              kind == .movie || (!is4K && studio == nil && ageRatings == nil)
        else { throw MediaSearchFilterError.unsupportedFilter }
    }

    /// Labels a server may use for each requested genre. A title needs one from every group.
    package func libraryGenreGroups(kind: MediaItemKind) -> [[String]] {
        var groups = genres.sorted { $0.rawValue < $1.rawValue }.map(\.libraryLabels)
        if !anyGenres.isEmpty { groups.append(libraryAnyGenreLabels) }
        if isForKids { groups.append(kind == .movie ? ["Family"] : ["Kids", "Children", "Family"]) }
        return groups
    }

    package var libraryAnyGenreLabels: [String] {
        anyGenres.sorted { $0.rawValue < $1.rawValue }.flatMap(\.libraryLabels)
    }

    package var libraryExcludedGenres: [String] {
        excludedGenres.sorted { $0.rawValue < $1.rawValue }.flatMap(\.libraryLabels)
    }

    package var releaseYears: [Int]? {
        guard let released else { return nil }
        return Array(Self.year(released.lowerBound)...Self.year(released.upperBound))
    }

    /// Checks what a year filter, or a tracker-only watch history, can't settle on the server.
    package func acceptsLibraryItem(_ item: MediaItem) -> Bool {
        guard acceptsWatchState(item) else { return false }
        let excluded = libraryExcludedGenres
        if !excluded.isEmpty, item.genres.contains(where: { genre in
            excluded.contains { $0.caseInsensitiveCompare(genre) == .orderedSame }
        }) { return false }
        guard acceptsScore(item.viewerRating) else { return false }
        if let ageRatings {
            guard let rating = item.officialRating.flatMap(AgeRating.init), ageRatings.contains(rating) else { return false }
        }
        if minimumRuntimeMinutes != nil || maximumRuntimeMinutes != nil {
            guard let runtime = item.runtime else { return false }
            let minutes = Int(runtime / 60)
            if let minimumRuntimeMinutes, minutes < minimumRuntimeMinutes { return false }
            if let maximumRuntimeMinutes, minutes > maximumRuntimeMinutes { return false }
        }
        guard let released, let years = releaseYears, let first = years.first, let last = years.last,
              released != Self.years(first...last) else { return true }
        return item.releaseDate.map(released.contains) == true
    }

    package var librarySort: SortDescriptor {
        switch order {
        case .newest: SortDescriptor(field: .releaseDate, direction: .descending)
        case .oldest: SortDescriptor(field: .releaseDate, direction: .ascending)
        default: SortDescriptor(field: .communityRating, direction: .descending)
        }
    }

    package var ageRatingLabels: [String] {
        ageRatings.map { range in AgeRating.allCases.filter(range.contains).map(\.rawValue) } ?? []
    }

    private static func year(_ date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.component(.year, from: date)
    }
}

private extension MediaItem {
    /// The viewers' score closest to TMDb's, out of ten. Critics rate something else.
    var viewerRating: Double? {
        for source in [RatingSource.tmdb, .community, .imdb, .rottenTomatoesAudience] {
            guard let rating = ratings.first(where: { $0.source == source }) else { continue }
            return rating.scale == .outOfTen ? rating.value : rating.value / 10
        }
        return nil
    }
}

private extension MediaSearchFilters.Genre {
    /// Server labels follow the metadata agent: TMDb, TVDB and Plex differ, and
    /// television merges some genres.
    var libraryLabels: [String] {
        switch self {
        case .action: ["Action", "Action & Adventure", "Action/Adventure"]
        case .adventure: ["Adventure", "Action & Adventure", "Action/Adventure"]
        case .animation: ["Animation"]
        case .comedy: ["Comedy"]
        case .crime: ["Crime"]
        case .documentary: ["Documentary"]
        case .drama: ["Drama"]
        case .family: ["Family"]
        case .fantasy: ["Fantasy", "Sci-Fi & Fantasy"]
        case .history: ["History"]
        case .horror: ["Horror"]
        case .music: ["Music", "Musical"]
        case .mystery: ["Mystery"]
        case .reality: ["Reality", "Reality-TV"]
        case .romance: ["Romance"]
        case .scienceFiction: ["Science Fiction", "Sci-Fi", "Sci-Fi & Fantasy"]
        case .thriller: ["Thriller", "Suspense"]
        case .war: ["War", "War & Politics"]
        case .western: ["Western"]
        }
    }
}

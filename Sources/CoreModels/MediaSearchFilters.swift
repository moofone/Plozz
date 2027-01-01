import Foundation

/// What a search asks for, independent of who answers it. Every part narrows the
/// result: "romantic comedies from the 90s" is both genres and the date range.
public struct MediaSearchFilters: Hashable, Sendable {
    public enum Genre: String, CaseIterable, Hashable, Sendable {
        case action, adventure, animation, comedy, crime, documentary, drama, family, fantasy
        case history, horror, music, mystery, reality, romance, scienceFiction, thriller, war, western
    }

    public struct Person: Hashable, Sendable {
        public enum Role: Hashable, Sendable { case cast, director, writer }
        public var tmdbID: Int
        /// The credited name. Libraries know people by name, TMDb by ID.
        public var name: String
        public var role: Role

        public init(tmdbID: Int, name: String, role: Role = .cast) {
            self.tmdbID = tmdbID
            self.name = name
            self.role = role
        }
    }

    public struct Studio: Hashable, Sendable {
        /// Any of them matches, because one studio name ("Disney") covers several companies.
        public var tmdbIDs: Set<Int>
        /// How library credits begin, such as "Pixar" for "Pixar Animation Studios".
        public var name: String

        public init(tmdbIDs: Set<Int>, name: String) {
            self.tmdbIDs = tmdbIDs
            self.name = name
        }
    }

    /// A title to find others like.
    public struct Title: Hashable, Sendable {
        public var tmdbID: Int
        public var name: String
        public var year: Int?
        /// TMDb relates movies to movies and shows to shows.
        public var kind: MediaItemKind

        public init(tmdbID: Int, name: String, year: Int? = nil, kind: MediaItemKind) {
            self.tmdbID = tmdbID
            self.name = name
            self.year = year
            self.kind = kind
        }
    }

    /// Something no result may have.
    public enum Exclusion: Hashable, Sendable {
        case topic(MediaSearchChoice.Topic), person(Person), studio(Studio)

        public var name: String {
            switch self {
            case let .topic(topic): topic.name
            case let .person(person): person.name
            case let .studio(studio): studio.name
            }
        }
    }

    /// United States film ratings, mildest first.
    public enum AgeRating: String, CaseIterable, Hashable, Comparable, Sendable {
        case g = "G", pg = "PG", pg13 = "PG-13", r = "R", nc17 = "NC-17"

        public static func < (lhs: Self, rhs: Self) -> Bool {
            allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
        }
    }

    public enum Ownership: Hashable, Sendable { case any, owned, notOwned }

    public enum WatchState: String, CaseIterable, Hashable, Sendable {
        case any, unwatched, watched, inProgress
    }

    public enum Order: Hashable, Sendable {
        case popular, topRated, bestKnown, newest, oldest
        /// Most like ``MediaSearchFilters/similarTo`` first.
        case closest
    }

    public static let defaultNewReleaseDays = 30

    public var genres: Set<Genre>
    /// A title must match at least one of these genres ("comedies or dramas").
    public var anyGenres: Set<Genre>
    /// A title with any of these is left out.
    public var excludedGenres: Set<Genre>
    public var exclusions: Set<Exclusion>
    /// Viewers' average, from one to five stars.
    public var stars: ClosedRange<Double>?
    /// Movies only.
    public var ageRatings: ClosedRange<AgeRating>?
    /// Calendar days, compared in GMT like every catalog release date.
    public var released: ClosedRange<Date>?
    /// First became watchable at home (or first aired) within this many days.
    /// A later re-release never makes an older title new.
    public var newWithinDays: Int?
    public var people: Set<Person>
    /// TMDb keyword IDs for one topic. Any of them matches, because "nature" is
    /// spread over wildlife, ocean, animals and more.
    public var topicKeywordIDs: Set<Int>
    public var isForKids: Bool
    public var minimumRuntimeMinutes: Int?
    public var maximumRuntimeMinutes: Int?
    /// ISO 639-1 code of the original language.
    public var originalLanguage: String?
    public var studio: Studio?
    /// TMDb network IDs. Television only.
    public var networkIDs: Set<Int>
    /// Only the catalog can answer this, and only with genre, date, rating and language.
    public var similarTo: Title?
    public var ownership: Ownership
    /// For the active profile. A title nobody here owns counts as unwatched unless watched via tracker.
    public var watchState: WatchState
    /// Convenience view of ``watchState`` for callers that only ask whether to hide watched titles.
    public var isUnwatched: Bool {
        get { watchState == .unwatched }
        set { watchState = newValue ? .unwatched : (watchState == .unwatched ? .any : watchState) }
    }
    /// A copy in the library is 4K. TMDb knows nothing about files.
    public var is4K: Bool
    public var order: Order

    public init(
        genres: Set<Genre> = [], anyGenres: Set<Genre> = [], excludedGenres: Set<Genre> = [], exclusions: Set<Exclusion> = [],
        stars: ClosedRange<Double>? = nil, ageRatings: ClosedRange<AgeRating>? = nil,
        released: ClosedRange<Date>? = nil, newWithinDays: Int? = nil,
        people: Set<Person> = [], topicKeywordIDs: Set<Int> = [], isForKids: Bool = false,
        minimumRuntimeMinutes: Int? = nil, maximumRuntimeMinutes: Int? = nil,
        originalLanguage: String? = nil, studio: Studio? = nil, networkIDs: Set<Int> = [], similarTo: Title? = nil,
        ownership: Ownership = .any, watchState: WatchState? = nil, isUnwatched: Bool = false, is4K: Bool = false,
        order: Order = .popular
    ) {
        self.genres = genres
        self.anyGenres = anyGenres
        self.excludedGenres = excludedGenres
        self.exclusions = exclusions
        self.stars = stars
        self.ageRatings = ageRatings
        self.released = released
        self.newWithinDays = newWithinDays
        self.people = people
        self.topicKeywordIDs = topicKeywordIDs
        self.isForKids = isForKids
        self.minimumRuntimeMinutes = minimumRuntimeMinutes
        self.maximumRuntimeMinutes = maximumRuntimeMinutes
        self.originalLanguage = originalLanguage
        self.studio = studio
        self.networkIDs = networkIDs
        self.similarTo = similarTo
        self.ownership = ownership
        self.watchState = watchState ?? (isUnwatched ? .unwatched : .any)
        self.is4K = is4K
        self.order = order
    }

    public func acceptsWatchState(_ item: MediaItem) -> Bool {
        switch watchState {
        case .any: true
        case .unwatched: !item.isPlayed && !item.hasBeenPlayed
        case .watched: item.isPlayed || (item.kind != .series && item.hasBeenPlayed)
        case .inProgress: LibraryQueryRecord.isInProgress(item) || (item.kind == .series && item.hasBeenPlayed && !item.isPlayed)
        }
    }

    /// Scores out of ten bunch between five and eight: twice the stars would leave hardly anything
    /// with five. So five stars is eight and up, four is seven, three is six and two is five.
    public static func stars(forScore score: Double) -> Int { min(5, max(1, Int((score - 3).rounded(.down)))) }

    /// The lowest score out of ten that has enough stars.
    public var minimumScore: Double? { stars.flatMap { $0.lowerBound > 1 ? $0.lowerBound + 3 : nil } }

    /// The lowest score out of ten that has too many stars.
    public var scoreLimit: Double? { stars.flatMap { $0.upperBound < 5 ? $0.upperBound + 4 : nil } }

    public func acceptsScore(_ score: Double?) -> Bool {
        guard stars != nil else { return true }
        guard let score, score > 0 else { return false }
        return score >= minimumScore ?? 0 && score < scoreLimit ?? .infinity
    }

    /// Whole calendar years, for "2025" or "the 90s".
    public static func years(_ years: ClosedRange<Int>) -> ClosedRange<Date>? {
        guard let first = MediaItem.calendarDayReleaseDate(from: String(format: "%04d-01-01", years.lowerBound)),
              let last = MediaItem.calendarDayReleaseDate(from: String(format: "%04d-12-31", years.upperBound))
        else { return nil }
        return first...last
    }
}

public enum MediaSearchFilterError: Error, Equatable, Sendable {
    /// This source can't apply one of the filters to this kind of title. Thrown
    /// instead of dropping the filter, which would answer a different question.
    case unsupportedFilter
}

/// Words in a search that name something only a catalog can recognise.
public struct MediaSearchMention: Hashable, Sendable {
    public enum Role: Hashable, Sendable {
        case cast, director, writer, topic
        /// "robert deniro movies" may name a person, a topic or part of a title.
        case unspecified
        /// "movies like Inception"
        case similar
    }

    public var text: String
    public var role: Role
    /// What a title should be, when that was said: "shows like Fargo".
    public var kinds: Set<MediaItemKind>
    /// "without Tom Cruise"
    public var isExcluded: Bool

    public init(_ text: String, _ role: Role, kinds: Set<MediaItemKind> = [], isExcluded: Bool = false) {
        self.text = text
        self.role = role
        self.kinds = kinds
        self.isExcluded = isExcluded
    }
}

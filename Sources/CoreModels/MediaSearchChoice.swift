import Foundation

/// One value for one filter. Everything that changes a search uses these, so a button,
/// a spoken sentence and an outside model can only ask for the same things.
public enum MediaSearchChoice: Hashable, Sendable {
    public struct Topic: Hashable, Sendable {
        public var keywordIDs: Set<Int>
        public var name: String

        public init(keywordIDs: Set<Int>, name: String) {
            self.keywordIDs = keywordIDs
            self.name = name
        }
    }

    public struct Network: Hashable, Sendable {
        public var tmdbIDs: Set<Int>
        public var name: String

        public init(tmdbIDs: Set<Int>, name: String) {
            self.tmdbIDs = tmdbIDs
            self.name = name
        }
    }

    case ownership(MediaSearchFilters.Ownership), watch(MediaSearchFilters.WatchState), kinds(Set<MediaItemKind>)
    case genre(MediaSearchFilters.Genre), anyGenres(Set<MediaSearchFilters.Genre>), excludedGenre(MediaSearchFilters.Genre)
    case topic(Topic), person(MediaSearchFilters.Person), studio(MediaSearchFilters.Studio), network(Network)
    case similar(MediaSearchFilters.Title)
    case kids, new, unwatched, fourK
    case released(ClosedRange<Date>), runtime(minimum: Int?, maximum: Int?)
    case excluded(MediaSearchFilters.Exclusion)
    case stars(ClosedRange<Double>), ageRatings(ClosedRange<MediaSearchFilters.AgeRating>)
    case language(String), order(MediaSearchFilters.Order)
}

/// Asks for names a viewer can pick from.
public struct MediaSearchNameRequest: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case person, topic, title }

    public var kind: Kind
    /// What was typed, or heard wrong. Empty asks for the best known.
    public var text: String
    /// Typing narrows by how names start. Otherwise the closest-sounding come first.
    public var isTyped: Bool
    /// Also asks TMDb, which knows far more names but takes a moment. Titles only come from there.
    public var includesOnline: Bool

    public init(kind: Kind, text: String = "", isTyped: Bool = true, includesOnline: Bool = false) {
        self.kind = kind
        self.text = text
        self.isTyped = isTyped
        self.includesOnline = includesOnline
    }
}

public struct MediaSearchNameList: Hashable, Sendable {
    public var choices: [MediaSearchChoice]
    /// Nothing starts as typed, so these only sound or look alike.
    public var isGuess: Bool

    public init(choices: [MediaSearchChoice] = [], isGuess: Bool = false) {
        self.choices = choices
        self.isGuess = isGuess
    }
}

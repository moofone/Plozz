import Foundation

/// A title a provider lists without any external id, as a strict TMDB search should ask for it.
public struct CatalogTitleQuery: Hashable, Sendable {
    public var title: String
    /// The same title in another script, when the listing has one.
    public var alternateTitle: String?
    public var year: Int?
    public var isSeries: Bool

    public init(title: String, alternateTitle: String? = nil, year: Int? = nil, isSeries: Bool) {
        self.title = title
        self.alternateTitle = alternateTitle
        self.year = year
        self.isSeries = isSeries
    }
}

public enum CatalogTitleMatch: Equatable, Sendable {
    /// The TMDB id of the one title that matches exactly.
    case matched(tmdbID: String)
    /// TMDB answered and nothing, or more than one title, matches exactly.
    case notFound
    /// TMDB could not be asked (no access, offline, or a failed request); try again later.
    case unavailable
}

/// Finds the TMDB id of a title a provider lists without one. Implementations must prefer no answer to a guess: a
/// wrong id puts another film's artwork and details on the title.
public protocol CatalogTitleMatching: Sendable {
    func match(_ query: CatalogTitleQuery) async -> CatalogTitleMatch
}

import Foundation

/// A show's seasons and some of its episodes from the catalog, for finding one of them.
public struct MediaSearchShow: Equatable, Sendable {
    /// Which show is meant: by the name said, or a known one.
    public enum Reference: Hashable, Sendable {
        case name(String), tmdbID(Int)
    }

    /// Which episodes to fetch along with it.
    public enum Wanted: Hashable, Sendable {
        case season(Int)
        /// Counting from the first episode of the show.
        case overall(Int)
        /// The season of the newest episode that has aired.
        case latest
        /// Every season, to look for a title.
        case all
    }

    public struct Season: Hashable, Sendable, Identifiable {
        public var number: Int
        public var name: String?
        public var episodeCount: Int
        public var airDate: Date?
        public var posterURL: URL?
        public var id: Int { number }

        public init(number: Int, name: String? = nil, episodeCount: Int, airDate: Date? = nil, posterURL: URL? = nil) {
            self.number = number
            self.name = name
            self.episodeCount = episodeCount
            self.airDate = airDate
            self.posterURL = posterURL
        }
    }

    public var tmdbID: Int
    public var item: MediaItem
    /// In order. Specials, season 0, come last.
    public var seasons: [Season]
    /// By season number, only for the seasons fetched.
    public var episodes: [Int: [MediaItem]]
    public var latest: (season: Int, episode: Int)? {
        latestSeason.flatMap { season in latestEpisode.map { (season, $0) } }
    }
    private var latestSeason: Int?
    private var latestEpisode: Int?

    public init(
        tmdbID: Int, item: MediaItem, seasons: [Season], episodes: [Int: [MediaItem]] = [:],
        latest: (season: Int, episode: Int)? = nil
    ) {
        self.tmdbID = tmdbID
        self.item = item
        self.seasons = seasons.filter { $0.number > 0 }.sorted { $0.number < $1.number } + seasons.filter { $0.number == 0 }
        self.episodes = episodes
        latestSeason = latest?.season
        latestEpisode = latest?.episode
    }

    /// "Episode 30" of a show, as its season and number there.
    public func place(ofOverall number: Int) -> (season: Int, episode: Int)? {
        var left = number
        for season in seasons where season.number > 0 {
            if left <= season.episodeCount { return left > 0 ? (season.number, left) : nil }
            left -= season.episodeCount
        }
        return nil
    }
}

import CoreModels
import Foundation

/// Finds a show and its episodes. TMDb adds up to twenty seasons to the show's own record, so
/// this takes one request after the name, or two when the season depends on the show.
extension TMDbDiscoveryProvider {
    private static let seasonsPerRequest = 20
    /// Enough for all but daily shows, whose episodes are named by date anyway.
    private static let searchedSeasons = 60

    public func show(
        _ reference: MediaSearchShow.Reference, wanting wanted: MediaSearchShow.Wanted, language: String
    ) async throws -> MediaSearchShow? {
        guard isEnabled else { return nil }
        let id: Int
        switch reference {
        case .tmdbID(let known): id = known
        case .name(let name):
            guard let title = try await title(named: name, kinds: [.series], only: [.series]) else { return nil }
            id = title.tmdbID
        }
        let first: [Int] = switch wanted {
        case .season(let number): [number]
        case .overall, .latest: []
        // The rest follow once the show says how many there are.
        case .all: Array(1...Self.seasonsPerRequest)
        }
        guard let record = try await details(of: id, seasons: first, language: language), var show = record.show else { return nil }
        let missing: [Int] = switch wanted {
        case .season: []
        case .overall(let number): show.place(ofOverall: number).map { [$0.season] } ?? []
        case .latest: show.latest.map { [$0.season] } ?? []
        case .all: show.seasons.map(\.number).filter { show.episodes[$0] == nil }
        }
        var left = Array(missing.prefix(Self.searchedSeasons))[...]
        while !left.isEmpty {
            let page = try await details(of: id, seasons: Array(left.prefix(Self.seasonsPerRequest)), language: language)
            show.episodes.merge(page?.show?.episodes ?? [:]) { $1 }
            left = left.dropFirst(Self.seasonsPerRequest)
        }
        return show
    }

    private func details(of id: Int, seasons: [Int], language: String) async throws -> ShowRecord? {
        try Task.checkCancellation()
        let language = language.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        var query = [URLQueryItem(name: "language", value: language.isEmpty ? "en" : language)]
        if !seasons.isEmpty {
            query.append(.init(name: "append_to_response", value: seasons.map { "season/\($0)" }.joined(separator: ",")))
        }
        do {
            return try await http.decode(ShowRecord.self, from: makeRequest(path: "3/tv/\(id)", query: query))
        } catch MetadataDiscoveryHTTPError.status(404, _) {
            return nil
        }
    }
}

private struct ShowRecord: Decodable, Sendable {
    struct Season: Decodable, Sendable {
        let season_number: Int?
        let name: String?
        let episode_count: Int?
        let air_date: String?
        let poster_path: String?
    }

    struct Episode: Decodable, Sendable {
        let id: Int?
        let season_number: Int?
        let episode_number: Int?
        let name: String?
        let overview: String?
        let air_date: String?
        let still_path: String?
        let runtime: Int?
    }

    private struct Appended: Decodable, Sendable { let episodes: [Episode]? }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    let record: TMDbDiscoveryProvider.Record
    let seasons: [Season]
    let latest: Episode?
    let appended: [Int: [Episode]]

    init(from decoder: any Decoder) throws {
        record = try .init(from: decoder)
        let container = try decoder.container(keyedBy: Key.self)
        seasons = try container.decodeIfPresent([Season].self, forKey: .init(stringValue: "seasons")) ?? []
        latest = try container.decodeIfPresent(Episode.self, forKey: .init(stringValue: "last_episode_to_air"))
        var appended: [Int: [Episode]] = [:]
        for key in container.allKeys where key.stringValue.hasPrefix("season/") {
            guard let number = Int(key.stringValue.dropFirst("season/".count)) else { continue }
            appended[number] = try container.decode(Appended.self, forKey: key).episodes
        }
        self.appended = appended
    }

    var show: MediaSearchShow? {
        typealias Record = TMDbDiscoveryProvider.Record
        guard let id = record.id, var item = record.mediaItem(kind: .series) else { return nil }
        item.genres = record.genres?.compactMap(\.name) ?? []
        if let average = record.vote_average, average > 0, let votes = record.vote_count, votes > 0 {
            item.ratings = [ExternalRating(source: .tmdb, value: average, scale: .outOfTen, ratingCount: votes)]
        }
        let seasons = seasons.compactMap { season -> MediaSearchShow.Season? in
            guard let number = season.season_number, number >= 0, let count = season.episode_count, count > 0 else { return nil }
            return .init(number: number, name: Record.text(season.name), episodeCount: count,
                         airDate: Record.releaseDate(season.air_date), posterURL: Record.image(season.poster_path, size: "w500"))
        }
        let known = Set(seasons.map(\.number))
        let series = item
        return .init(
            tmdbID: id, item: item, seasons: seasons,
            episodes: appended.filter { known.contains($0.key) }.mapValues { episodes in
                episodes.compactMap { $0.item(of: series, tmdbID: id) }
            },
            latest: latest.flatMap { latest in latest.season_number.flatMap { season in latest.episode_number.map { (season, $0) } } }
        )
    }
}

private extension ShowRecord.Episode {
    func item(of series: MediaItem, tmdbID: Int) -> MediaItem? {
        typealias Record = TMDbDiscoveryProvider.Record
        guard let id, id > 0, let season_number, let episode_number, episode_number > 0 else { return nil }
        return MediaItem(
            id: "tmdb:episode:\(id)", title: Record.text(name) ?? "", kind: .episode, overview: Record.text(overview),
            parentTitle: series.title, seasonNumber: season_number, episodeNumber: episode_number,
            productionYear: air_date.flatMap { Int($0.prefix(4)) }, releaseDate: Record.releaseDate(air_date),
            runtime: runtime.flatMap { $0 > 0 ? TimeInterval($0) * 60 : nil },
            seriesPosterURL: series.posterURL, backdropURL: Record.image(still_path, size: "w780"),
            providerIDs: ["Tmdb": String(id), "SeriesTmdb": String(tmdbID)],
            availability: .unknown, locallyValidatedPlayableSource: false
        )
    }
}

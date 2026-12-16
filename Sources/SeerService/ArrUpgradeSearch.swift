import CoreModels
import CoreNetworking
import Foundation

public enum ArrManager: String, CaseIterable, Identifiable, Sendable {
    case radarr, sonarr

    public var id: Self { self }
    public var name: String { self == .radarr ? "Radarr" : "Sonarr" }

    public init?(ownedItem item: MediaItem) {
        guard item.locallyValidatedPlayableSource, !item.isUpcomingUnaired,
              !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer,
              !item.isPersonalVideo, !item.opensExternalSource else { return nil }
        switch item.kind {
        case .movie:
            guard Self.positiveID(item.providerID(.tmdb)) != nil else { return nil }
            self = .radarr
        case .episode:
            guard Self.positiveID(item.providerID(.tvdb)) != nil,
                  let seriesID = item.seriesID, !seriesID.isEmpty,
                  let season = item.seasonNumber, season >= 0,
                  let episode = item.episodeNumber, episode > 0,
                  item.episodeNumberEnd == nil || item.episodeNumberEnd == episode
            else { return nil }
            self = .sonarr
        default: return nil
        }
    }

    /// A whole owned series (or one of its seasons) searched through Sonarr.
    public init?(ownedSeries item: MediaItem) {
        guard item.kind == .series, item.locallyValidatedPlayableSource, !item.isUpcomingUnaired,
              !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer,
              !item.isPersonalVideo, !item.opensExternalSource,
              Self.positiveID(item.providerID(.tvdb)) != nil
        else { return nil }
        self = .sonarr
    }

    static func positiveID(_ raw: String?) -> Int? {
        guard let raw, let id = Int(raw), id > 0 else { return nil }
        return id
    }
}

struct ArrUpgradeCredential: Codable, Equatable, Sendable {
    let baseURL: URL
    let apiKey: String

    init(address: String, apiKey: String) throws {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url, !key.isEmpty,
              key.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw ArrUpgradeFailure.invalidConfiguration }
        self.baseURL = url
        self.apiKey = key
    }
}

public enum ArrUpgradeFailure: Error, Equatable, Sendable {
    case unauthorized, invalidConfiguration, notConfigured, storageFailed
    case noExactMatch, unavailable, rejected, commandUnconfirmed, cancelled, alreadySearching, recentlySubmitted

    public var message: LocalizedStringResource {
        switch self {
        case .unauthorized: "This profile isn’t authorized to search for upgrades."
        case .invalidConfiguration: "Enter an HTTP or HTTPS server address and a valid API key."
        case .notConfigured: "Set up the media manager in Seerr settings first."
        case .storageFailed: "Couldn’t access the saved media manager connection."
        case .noExactMatch: "No exact match with an existing file was found. Nothing was queued."
        case .unavailable: "Couldn’t verify the item on the media manager. Nothing was queued."
        case .rejected: "The media manager refused the search. Check its API key and settings."
        case .commandUnconfirmed: "Couldn’t confirm the search was queued. Check the media manager before trying again."
        case .cancelled: "The upgrade search was cancelled."
        case .alreadySearching: "An upgrade search is already being submitted for this item."
        case .recentlySubmitted: "A search was submitted recently. Check the media manager before trying again."
        }
    }
}

/// V3 has a scoped automatic search command for each kind. This client never
/// uses lookup/add routes, changes profiles or monitoring, or calls Seerr.
struct ArrUpgradeSearch: Sendable {
    enum Target: Sendable {
        case movie(tmdbID: Int)
        case episode(seriesTVDBID: Int, episodeTVDBID: Int, season: Int, number: Int)
        case series(tvdbID: Int, scope: SeriesUpgradeScope)
    }

    private struct Movie: Decodable {
        let id: Int
        let tmdbId: Int
        let hasFile: Bool
    }
    private struct Series: Decodable {
        let id: Int
        let tvdbId: Int
        var seasons: [SeriesSeason]? = nil
        var statistics: Statistics? = nil
    }
    private struct Statistics: Decodable { let episodeFileCount: Int? }
    private struct SeriesSeason: Decodable {
        let seasonNumber: Int
        var statistics: Statistics? = nil
    }
    private struct Episode: Decodable {
        let id: Int
        let seriesId: Int
        let tvdbId: Int
        let seasonNumber: Int
        let episodeNumber: Int
        let hasFile: Bool
    }
    private struct Command: Encodable {
        let name: String
        var movieIds: [Int]? = nil
        var episodeIds: [Int]? = nil
        var seriesId: Int? = nil
        var seasonNumber: Int? = nil
    }
    private struct Receipt: Decodable { let id: Int }

    let credential: ArrUpgradeCredential
    let http: any HTTPClient

    @MainActor
    func submit(_ target: Target, authorize: @MainActor () throws -> Void) async throws {
        try Task.checkCancellation()
        try authorize()
        let command: Command
        switch target {
        case let .series(tvdbID, scope):
            guard tvdbID > 0 else { throw ArrUpgradeFailure.noExactMatch }
            if case let .season(number) = scope, number < 0 { throw ArrUpgradeFailure.noExactMatch }
            let shows = try await lookup([Series].self, route: "series", key: "tvdbId", id: tvdbID)
            let matches = shows.filter { $0.tvdbId == tvdbID }
            guard matches.count == 1, let series = matches.first, series.id > 0,
                  shows.filter({ $0.id == series.id }).count == 1
            else { throw ArrUpgradeFailure.noExactMatch }
            switch scope {
            case .allSeasons:
                // Sonarr reports no files for the series: nothing exists to upgrade.
                if let files = series.statistics?.episodeFileCount, files <= 0 { throw ArrUpgradeFailure.noExactMatch }
                command = Command(name: "SeriesSearch", seriesId: series.id)
            case let .season(number):
                let matching = (series.seasons ?? []).filter { $0.seasonNumber == number }
                guard matching.count == 1 else { throw ArrUpgradeFailure.noExactMatch }
                if let files = matching[0].statistics?.episodeFileCount, files <= 0 { throw ArrUpgradeFailure.noExactMatch }
                command = Command(name: "SeasonSearch", seriesId: series.id, seasonNumber: number)
            }
        case let .movie(tmdbID):
            guard tmdbID > 0 else { throw ArrUpgradeFailure.noExactMatch }
            let movies = try await lookup([Movie].self, route: "movie", key: "tmdbId", id: tmdbID)
            let matches = movies.filter { $0.tmdbId == tmdbID }
            guard matches.count == 1, let movie = matches.first, movie.id > 0, movie.hasFile,
                  movies.filter({ $0.id == movie.id }).count == 1
            else { throw ArrUpgradeFailure.noExactMatch }
            command = Command(name: "MoviesSearch", movieIds: [movie.id])
        case let .episode(seriesTVDBID, episodeTVDBID, season, number):
            guard seriesTVDBID > 0, episodeTVDBID > 0, season >= 0, number > 0
            else { throw ArrUpgradeFailure.noExactMatch }
            let shows = try await lookup([Series].self, route: "series", key: "tvdbId", id: seriesTVDBID)
            let matches = shows.filter { $0.tvdbId == seriesTVDBID }
            guard matches.count == 1, let series = matches.first, series.id > 0,
                  shows.filter({ $0.id == series.id }).count == 1
            else { throw ArrUpgradeFailure.noExactMatch }
            try Task.checkCancellation()
            try authorize()
            let episodes = try await lookup([Episode].self, route: "episode", key: "seriesId", id: series.id)
            let byID = episodes.filter { $0.tvdbId == episodeTVDBID }
            let byNumber = episodes.filter { $0.seriesId == series.id && $0.seasonNumber == season && $0.episodeNumber == number }
            guard byID.count == 1, byNumber.count == 1, let episode = byID.first,
                  episode.id > 0, episode.id == byNumber.first?.id,
                  episode.seriesId == series.id, episode.seasonNumber == season, episode.episodeNumber == number,
                  episode.hasFile, episodes.filter({ $0.id == episode.id }).count == 1
            else { throw ArrUpgradeFailure.noExactMatch }
            command = Command(name: "EpisodeSearch", episodeIds: [episode.id])
        }
        let request = try endpoint("command", method: .post).jsonBody(command)
        try Task.checkCancellation()
        try authorize()
        let result: (Data, HTTPURLResponse)
        do {
            result = try await http.sendRaw(request, baseURL: credential.baseURL)
        } catch {
            // A transport error after dispatch is not proof the POST failed.
            throw ArrUpgradeFailure.commandUnconfirmed
        }
        if [401, 403, 404, 400, 409, 422].contains(result.1.statusCode) { throw ArrUpgradeFailure.rejected }
        guard (200...299).contains(result.1.statusCode),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: result.0), receipt.id > 0
        else { throw ArrUpgradeFailure.commandUnconfirmed }
    }

    private func lookup<T: Decodable>(_ type: T.Type, route: String, key: String, id: Int) async throws -> T {
        let request = endpoint(route, query: [URLQueryItem(name: key, value: String(id))])
        let (data, response) = try await http.sendRaw(request, baseURL: credential.baseURL)
        if response.statusCode == 404 { throw ArrUpgradeFailure.noExactMatch }
        if [401, 403].contains(response.statusCode) { throw ArrUpgradeFailure.rejected }
        guard response.statusCode == 200 else { throw ArrUpgradeFailure.unavailable }
        return try JSONDecoder().decode(type, from: data)
    }

    private func endpoint(_ route: String, method: HTTPMethod = .get, query: [URLQueryItem] = []) -> Endpoint {
        var endpoint = Endpoint(
            method: method, path: "/api/v3/\(route)", queryItems: query,
            headers: ["X-Api-Key": credential.apiKey, "Accept": "application/json", "Cache-Control": "no-store"],
            redirectPolicy: .doNotFollow, allowsAutomaticAddressRetry: false
        )
        endpoint.redactsURLForLogging = true
        return endpoint
    }
}

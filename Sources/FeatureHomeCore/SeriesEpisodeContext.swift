import CoreModels
import MetadataKit

public struct SeriesEpisodeContext: Sendable {
    public let seriesTMDbID: String?
    public let animeIDs: [String: String]
    public let isAnime: Bool

    public init(series: MediaItem) {
        seriesTMDbID = series.providerID(.tmdb)
        animeIDs = series.providerIDs.filter { ContentClassifier.isAnimeProviderIDKey($0.key) }
        isAnime = ContentClassifier.isAnime(series)
    }

    public init(seriesTMDbID: String?, animeIDs: [String: String], isAnime: Bool) {
        self.seriesTMDbID = seriesTMDbID
        self.animeIDs = animeIDs
        self.isAnime = isAnime
    }

    public var isEmpty: Bool {
        (seriesTMDbID?.isEmpty != false) && animeIDs.isEmpty && !isAnime
    }

    public func stamping(_ episodes: [MediaItem]) -> [MediaItem] {
        guard !isEmpty else { return episodes }
        return episodes.map { episode in
            var copy = episode
            if let seriesTMDbID, !seriesTMDbID.isEmpty, copy.providerID(.seriesTmdb) == nil {
                copy.providerIDs[ProviderIDNamespace.seriesTmdb.canonicalKey] = seriesTMDbID
            }
            for (key, value) in animeIDs where !copy.providerIDs.hasProviderID(matchingKey: key) {
                copy.providerIDs[key] = value
            }
            if isAnime, !copy.genres.contains(where: { $0.lowercased().contains("anime") }) {
                copy.genres.append("Anime")
            }
            return copy
        }
    }
}

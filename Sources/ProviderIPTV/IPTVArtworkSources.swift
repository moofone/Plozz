import CoreModels
import Foundation

/// Applies the user's Artwork Sources order to a panel's title. Many panels brand their own posters with "4K"/"8K"
/// banners, so by default TMDB's artwork, then the other metadata providers', is shown ahead of the panel's.
///
/// The panel's picture is never discarded while the provider is enabled. When an online source comes first, the
/// picture is tagged ``MetadataSource/providerListing``: the first paint skips it, and the artwork router returns it
/// only after every online source above it found nothing. A disabled provider's pictures are removed.
///
/// Only titles the online sources can identify (a TMDB, TheTVDB or IMDb id) are held back. A title without one keeps
/// the panel's picture: a lookup by its raw panel name can match the wrong film.
enum IPTVArtworkSources {
    enum Treatment: Equatable {
        /// Painted at once, as library artwork.
        case shown
        /// Shown after the online sources above the provider.
        case deferred
        /// Never shown.
        case removed
    }

    static func applying(_ settings: ArtworkSourceSettings, to item: MediaItem) -> MediaItem {
        // Live channels keep their icons: no online source has artwork for a channel.
        guard [.movie, .series, .season, .episode].contains(item.kind) else { return item }
        let sources = settings.enabledSources
        var copy = item
        let identified = isIdentified(item)
        let own: [WritableKeyPath<MediaItem, URL?>] = [.movie, .series].contains(item.kind)
            ? [\.posterURL, \.backdropURL] : []
        for path in own {
            copy[keyPath: path] = apply(item[keyPath: path], identified: identified, sources: sources, to: &copy)
        }
        // A season's or episode's own picture stays the panel's, and so does its series poster: the child carries
        // no id for the series, so an online lookup could not confirm the show.
        copy.seriesPosterURL = apply(
            item.seriesPosterURL, identified: own.isEmpty ? false : identified, sources: sources, to: &copy
        )
        return copy
    }

    private static func apply(
        _ listed: URL?, identified: Bool, sources: [ArtworkSource], to item: inout MediaItem
    ) -> URL? {
        guard let listed else { return nil }
        switch treatment(of: listed, identified: identified, sources: sources) {
        case .shown: return listed
        case .removed: return nil
        case .deferred:
            item.recordArtworkMetadataSource(.providerListing, for: listed)
            return listed
        }
    }

    /// What happens to one listed picture under `sources`, highest priority first.
    static func treatment(of listed: URL, identified: Bool, sources: [ArtworkSource]) -> Treatment {
        // A picture already on TMDB's image host is TMDB's artwork, whoever listed it.
        if isTMDBImage(listed), sources.contains(.tmdb) { return .shown }
        guard let provider = sources.firstIndex(of: .provider) else { return .removed }
        guard identified else { return .shown }
        return provider == sources.startIndex ? .shown : .deferred
    }

    static func isTMDBImage(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "image.tmdb.org" || host == "themoviedb.org" || host.hasSuffix(".themoviedb.org")
    }

    private static let identifyingIDs = ["tmdb", "tvdb", "imdb"]

    private static func isIdentified(_ item: MediaItem) -> Bool {
        identifyingIDs.contains { item.providerIDs[$0]?.isEmpty == false }
    }
}

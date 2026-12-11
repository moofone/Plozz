import CoreModels
import Foundation

/// Applies the user's artwork-source order to a panel's title. Many panels brand their own posters with "4K"/"8K"
/// banners, so by default TMDB's artwork wins whenever the panel reports the title's TMDB id.
///
/// The resolver only ever removes a listed picture; it never invents a URL. A removed or missing poster is filled by
/// the app's TMDB lookup for the title (by its TMDB id, or its cleaned title and year), and an unmatched title shows
/// its name instead of a branded picture.
enum IPTVArtworkSources {
    static func applying(_ settings: ArtworkSourceSettings, to item: MediaItem) -> MediaItem {
        let sources = settings.enabledSources
        guard sources != ArtworkSourceSettings.defaultOrder || needsDefaultResolution(item) else { return item }
        let identified = item.providerIDs["tmdb"] != nil
        var copy = item
        copy.posterURL = resolve(item.posterURL, identifiedOnTMDB: identified, sources: sources)
        copy.backdropURL = resolve(item.backdropURL, identifiedOnTMDB: identified, sources: sources)
        copy.seriesPosterURL = resolve(item.seriesPosterURL, identifiedOnTMDB: false, sources: sources)
        return copy
    }

    /// The listed picture when an enabled source vouches for it, walking the sources in priority order. TMDB vouches
    /// for a picture already on TMDB's image host; for any other picture of a title TMDB can identify, it defers to
    /// the app's lookup by id. The provider vouches for whatever it lists.
    static func resolve(_ listed: URL?, identifiedOnTMDB: Bool, sources: [ArtworkSource]) -> URL? {
        guard let listed else { return nil }
        let isTMDBImage = isTMDBImage(listed)
        for source in sources {
            switch source {
            case .tmdb:
                if isTMDBImage { return listed }
                if identifiedOnTMDB { return nil }
            case .provider:
                return listed
            }
        }
        return nil
    }

    static func isTMDBImage(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "image.tmdb.org" || host == "themoviedb.org" || host.hasSuffix(".themoviedb.org")
    }

    /// With the default order a picture changes only when TMDB can stand in for a non-TMDB one.
    private static func needsDefaultResolution(_ item: MediaItem) -> Bool {
        guard item.providerIDs["tmdb"] != nil else { return false }
        return [item.posterURL, item.backdropURL].contains { $0.map { !isTMDBImage($0) } ?? false }
    }
}

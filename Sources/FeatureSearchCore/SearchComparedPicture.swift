import CoreModels
import Foundation

/// Which picture a compared title shows. Chosen once, so it never changes while shown.
public enum SearchComparedPicture {
    /// A scene without lettering, then the item's own backdrop. With neither, the title's poster
    /// art: what `posterArt` finds, then the item's poster. A viewer who wants their library's
    /// artwork gets the item's poster without a lookup. Each is tried until one loads.
    public static func first<Picture>(
        for item: MediaItem, textless: URL?, keepsLibraryArt: Bool,
        posterArt: () async -> URL?, load: (URL) async -> Picture?
    ) async -> Picture? {
        for url in [textless, item.heroBackdropURL ?? item.backdropURL].compactMap(\.self) {
            if let picture = await load(url) { return picture }
        }
        var posters = [item.posterURL]
        if !keepsLibraryArt || item.posterURL == nil { posters.insert(await posterArt(), at: 0) }
        for url in posters.compactMap(\.self) {
            if let picture = await load(url) { return picture }
        }
        return nil
    }
}

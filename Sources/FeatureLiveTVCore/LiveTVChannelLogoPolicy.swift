import Foundation

extension LiveTVPrototypeChannel {
    /// The image Live TV draws for this channel: none yet. The provider's own `logoURL` is never drawn (the images are
    /// too poor to identify channels), so the channel's name is drawn as text instead. User overrides, TMDB, Wikidata
    /// and crisp XMLTV icons will arrive here; `logoURL` keeps its non-display uses.
    public var displayedLogoURL: URL? { nil }
}

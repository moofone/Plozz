import Foundation

/// Which logo a channel shows. The provider's playlist logo (`tvg-logo`, Xtream `stream_icon`)
/// comes first and the matched XMLTV guide icon second.
///
/// Views draw one URL today. Choosing the better of two candidates by image quality needs the
/// downloaded image, so it belongs in the UI layer: it would rank `candidates` and fall back to
/// `preferred` until the images are known.
public struct LiveTVChannelLogoChoice: Equatable, Sendable {
    public let candidates: [URL]

    public init(playlistLogoURL: URL?, guideLogoURL: URL?) {
        var ordered: [URL] = []
        for url in [playlistLogoURL, guideLogoURL].compactMap({ $0 }) where !ordered.contains(url) {
            ordered.append(url)
        }
        candidates = ordered
    }

    public init(channel: LiveTVPrototypeChannel) {
        self.init(playlistLogoURL: channel.logoURL, guideLogoURL: channel.guideLogoURL)
    }

    /// The playlist logo when present, otherwise the guide icon.
    public var preferred: URL? { candidates.first }
}

extension LiveTVPrototypeChannel {
    public var logoCandidates: [URL] { LiveTVChannelLogoChoice(channel: self).candidates }
    public var preferredLogoURL: URL? { LiveTVChannelLogoChoice(channel: self).preferred }
}

import Foundation
import os

/// TEMPORARY exploration switch (Debug builds only, off by default, never shipped): replaces each
/// channel's `logoURL` with a hosted logo chosen offline by name matching, so the app's logo
/// rendering can be compared across logo sources.
///
/// Launch arguments:
/// - `-PlozzLiveTVLogoSource provider|tvlogos|iptvorg|wikidata` (`provider` or absent = unchanged)
/// - `-PlozzLiveTVLogoMap <absolute path to logo-map.json>` (the simulator can read host paths)
///
/// The map is `{"tvlogos": {<exact channel name>: <https url>}, "iptvorg": {...}, "wikidata": {...}}`. Channels
/// without an entry keep the provider's logo. The provider logo URL itself is never logged.
enum LiveTVDebugLogoSource {
    #if DEBUG
    private static let log = Logger(subsystem: "com.plozz.livetv", category: "DebugLogoSource")

    private struct LogoMap: Decodable {
        let tvlogos: [String: String]
        let iptvorg: [String: String]
        let wikidata: [String: String]
        let tmdbPrefixes: [String: String]?
    }

    /// Resolved once per process: the chosen name → URL table, or nil when the switch is off.
    nonisolated(unsafe) private static var usesPrefixes = false

    private static let replacements: [String: URL]? = {
        let defaults = UserDefaults.standard
        guard let source = defaults.string(forKey: "PlozzLiveTVLogoSource"),
              ["tvlogos", "iptvorg", "wikidata", "tmdb"].contains(source),
              let path = defaults.string(forKey: "PlozzLiveTVLogoMap") else { return nil }
        guard let data = FileManager.default.contents(atPath: path),
              let map = try? JSONDecoder().decode(LogoMap.self, from: data) else {
            log.error("Logo map unreadable at the given path; keeping provider logos")
            return nil
        }
        let table: [String: String]
        switch source {
        case "tvlogos": table = map.tvlogos
        case "iptvorg": table = map.iptvorg
        case "tmdb": table = map.tmdbPrefixes ?? [:]; usesPrefixes = true
        default: table = map.wikidata
        }
        let urls = table.compactMapValues { string -> URL? in
            guard let url = URL(string: string), url.scheme == "https" else { return nil }
            return url
        }
        log.notice("Logo source \(source, privacy: .public): \(urls.count) mapped names")
        return urls
    }()

    static func replacingLogos(in channels: [LiveTVPrototypeChannel]) -> [LiveTVPrototypeChannel] {
        guard let replacements, !channels.isEmpty else { return channels }
        var replaced = 0
        let result = channels.map { channel -> LiveTVPrototypeChannel in
            let upper = channel.name.uppercased()
            let match = usesPrefixes
                ? replacements.filter { upper.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
                : replacements[channel.name]
            guard let url = match else { return channel }
            replaced += 1
            return LiveTVPrototypeChannel(
                id: channel.id, number: channel.number, name: channel.name, category: channel.category,
                symbol: channel.symbol, accent: channel.accent, source: channel.source, tagline: channel.tagline,
                logoURL: url, streamURL: channel.streamURL, logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
                guideID: channel.guideID, guideName: channel.guideName, httpHeaders: channel.httpHeaders,
                playlistSourceID: channel.playlistSourceID, language: channel.language, country: channel.country,
                groups: channel.groups, plozzChannelMood: channel.plozzChannelMood
            )
        }
        log.notice("Replaced logos for \(replaced) of \(channels.count) channels")
        return result
    }
    #else
    static func replacingLogos(in channels: [LiveTVPrototypeChannel]) -> [LiveTVPrototypeChannel] { channels }
    #endif
}

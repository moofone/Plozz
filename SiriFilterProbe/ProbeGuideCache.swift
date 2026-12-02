import CoreSecureStore
import FeatureLiveTVCore
import Foundation

/// The production XMLTV importer and disk cache, with an isolated synthetic guide.
actor ProbeGuideCache {
    struct Result: Identifiable {
        let program: LiveTVPrototypeProgram
        let channelName: String
        var id: String { program.id }
    }

    enum Lookup {
        case title(String)
        case onNow
    }

    private struct Channel {
        let id: String
        let name: String
        let number: Int
        let tags: Set<FilterProbe.Tag>

        var model: LiveTVPrototypeChannel {
            .init(id: id, number: number, name: name, category: "Probe", symbol: "tv", accent: 0,
                  source: .iptv, tagline: "Synthetic guide", guideID: id)
        }
    }

    private static let channels: [Channel] = [
        .init(id: "kids-fr", name: "Mini Télé", number: 11, tags: [.kids, .french]),
        .init(id: "sports", name: "Diamond Sports", number: 12, tags: [.sports]),
        .init(id: "space", name: "Orbit TV", number: 13, tags: [])
    ]
    static let now = Date(timeIntervalSince1970: 1_795_114_800) // 19 November 2026, 19:00 UTC
    static let clockLabel = "Demo clock: Nov 19, 2026 at 19:00 UTC"
    private static let source = "siri-probe-xmltv-v1"
    private static let fixture = """
        <tv>
          <channel id="kids-fr"><display-name>Mini Télé</display-name></channel>
          <channel id="sports"><display-name>Diamond Sports</display-name></channel>
          <channel id="space"><display-name>Orbit TV</display-name></channel>
          <programme channel="space" start="20261119180000 +0000" stop="20261119190000 +0000"><title>Orbit Recap</title></programme>
          <programme channel="sports" start="20261119183000 +0000" stop="20261119200000 +0000"><title>Diamond Tonight</title></programme>
          <programme channel="kids-fr" start="20261119190000 +0000" stop="20261119193000 +0000"><title>Space Pals</title></programme>
          <programme channel="space" start="20261119191000 +0000" stop="20261119194000 +0000"><title>Space Almanac</title></programme>
          <programme channel="space" start="20261119210000 +0000" stop="20261119220000 +0000"><title>Star Trek</title><sub-title>Balance of Terror</sub-title></programme>
          <programme channel="sports" start="20261120200000 +0000" stop="20261120230000 +0000"><title>Blue Jays at Boston</title></programme>
        </tv>
        """

    private let cache = LiveTVIndexedCache(
        url: URL.applicationSupportDirectory.appending(path: "SiriFilterProbe/guide.sqlite"),
        namespace: "com.thatcube.Plozz.SiriFilterProbe", authorizationScope: "synthetic-guide",
        secureStore: KeychainStore(service: "com.thatcube.Plozz.SiriFilterProbe.guide", userIndependent: false)
    )
    private var preparation: Task<Bool, any Error>?

    /// True if this process opened an already saved guide instead of importing the fixture.
    func prepare() async throws -> Bool {
        if let preparation { return try await preparation.value }
        let preparation = Task { [cache] in
            if try await cache.freshness(kind: "guide", sourceID: Self.source) != nil { return true }
            _ = try await cache.importGuide(
                data: Data(Self.fixture.utf8), sourceID: Self.source, channels: Self.channels.map(\.model),
                provider: nil, now: Self.now
            )
            return false
        }
        self.preparation = preparation
        return try await preparation.value
    }

    func lookup(_ lookup: Lookup, tags: Set<FilterProbe.Tag>) async throws -> [Result] {
        _ = try await prepare()
        try Task.checkCancellation()
        let channels = Self.channels.filter { tags.isSubset(of: $0.tags) }
        let ids = channels.map(\.id)
        let programs: [LiveTVPrototypeProgram]
        switch lookup {
        case .title(let text):
            programs = try await cache.searchPrograms(
                query: text, sourceIDs: [Self.source], range: .init(start: Self.now, duration: 7 * 86_400),
                limit: 25, allowedChannelIDs: Set(ids)
            )
        case .onNow:
            // XMLTV timestamps have whole-second precision. A one-second interval includes starts at now,
            // but excludes both a programme ending at now and one starting the following second.
            programs = try await cache.programs(
                sourceID: Self.source, channelIDs: ids, range: .init(start: Self.now, duration: 1), limit: 25
            )
        }
        let names = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0.name) })
        return programs.compactMap { program in
            names[program.channelID].map { Result(program: program, channelName: $0) }
        }
    }
}

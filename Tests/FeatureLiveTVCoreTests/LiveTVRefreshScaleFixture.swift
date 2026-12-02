import CoreModels
import CryptoKit
import Foundation
import MetadataKit
@testable import FeatureLiveTVCore

// Frozen scale fixture for the HIGH_CPU 1916 before/after probe (CPU-06 item 1).
//
// Everything here is arm independent: a fixed seed and clock generate 43,000 distinct source-qualified lineup IDs over two
// playlist sources and one server source, a real v1 logo-store file with 55,000 distinct keys (43,000 current + 12,000 stale,
// written by the production store writer), a profile preference value (My Channels, hidden channels, full stable-number set)
// and deterministic directory files. It contains no credential, network address that resolves, or provider data. The
// generator, the shared probe and the per-arm adapter are SHA-256 hashed into the manifest so a run can be tied to its code.

/// Fixed seeded generator (SplitMix64). Never `SystemRandomNumberGenerator`: every run must see the same bytes.
struct ScaleRandom: Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}

struct ScaleFixtureSource: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case playlist, server }
    let id: String
    let name: String
    let kind: Kind
    let count: Int
    let playlistURL: URL?
    let guideURL: URL?
    let accountID: String?
}

/// One lineup row as the generator defines it, before any production code has seen it.
struct ScaleChannel: Sendable {
    enum Tier: String, Codable, Sendable {
        case ordinary, regionalShared, datedEvent, undatedEvent, foreign, marker
    }
    let source: ScaleFixtureSource
    let localID: String
    let finalID: String
    let name: String
    let groups: [String]
    let country: String?
    let guideID: String?
    let providerNumber: Int
    let tier: Tier
    /// A guide row is returned for this channel by the deterministic loader/transport.
    let hasGuide: Bool
    var isMarker: Bool { tier == .marker }
    var isEvent: Bool { tier == .datedEvent || tier == .undatedEvent }
}

struct ScaleFixtureSummary: Codable, Equatable, Sendable {
    var generator: String
    var seed: UInt64
    var clock: Date
    var lineupCount: Int
    var markerCount: Int
    var eventCount: Int
    var guaranteedCount: Int
    var guidedGuaranteedCount: Int
    var programmeCount: Int
    var favoriteCount: Int
    var hiddenCount: Int
    var overrideCount: Int
    var seededNumberCount: Int
    var logoStoreKeyCount: Int
    var staleKeyCount: Int
    var sources: [ScaleFixtureSource]
    var lineupDigest: String
    var fileBytes: [String: Int]
    var fileSHA256: [String: String]
    var codeSHA256: [String: String]
}

/// Frozen expectations the common probe checks against. All of them are computed here, not read back from production.
struct ScaleExpectations: Sendable {
    /// Final lineup IDs, in publication order (playlists then server).
    let lineupIDs: [String]
    let markerIDs: Set<String>
    /// Present in the installed catalog in every revision: no marker, not an event slot, not hidden.
    let guaranteedIDs: [String]
    let guidedGuaranteedIDs: [String]
    let hiddenIDs: [String]
    let favoriteIDs: Set<String>
    let seededNumbers: [String: Int]
    /// Installed number for every guaranteed channel (a seeded Plozz number, else the provider's).
    let numbers: [String: Int]
    /// Revision → final ID → name for channels whose name differs from revision 0.
    let renamed: [Int: [String: String]]
    let overrideIDs: Set<String>
    let programmesPerGuidedChannel: Int
}

struct FixtureManifest: Sendable {
    let root: URL
    let summary: ScaleFixtureSummary
    let expected: ScaleExpectations
    let channels: [ScaleChannel]
    let sources: [ScaleFixtureSource]
    /// Raw playlist rows by revision and source ID, exactly as the fixture loader returns them.
    let playlistRows: [Int: [String: [LiveTVPrototypeChannel]]]
    /// Raw server rows by revision.
    let serverRows: [Int: [ServerLiveTVChannel]]
    /// Provider-local IDs (playlist/server) that have deterministic guide rows.
    let guidedLocalIDs: [String: Set<String>]
    let preferences: LiveTVPreferences
    let logoStoreURL: URL
    let tmdbDirectoryURL: URL
    let wikidataDirectoryURL: URL
    let remoteChanges: [(key: LiveTVChannelLogoKey, url: URL)]

    var playlistSources: [ScaleFixtureSource] { sources.filter { $0.kind == .playlist } }
    var serverSource: ScaleFixtureSource { sources.first { $0.kind == .server }! }
    var clock: Date { summary.clock }

    /// The configuration both arms hand to the real import model.
    var configuration: LiveTVSourcesConfiguration {
        LiveTVSourcesConfiguration(
            playlists: playlistSources.map {
                LiveTVPlaylistSource(
                    id: $0.id, name: $0.name, playlistURL: $0.playlistURL!,
                    guideURLs: $0.guideURL.map { [$0] } ?? [], guideSourceIDs: ["\($0.id).guide.0"])
            },
            servers: [LiveTVServerSource(id: serverSource.id, name: serverSource.name, accountID: serverSource.accountID!)])
    }
}

enum LiveTVRefreshScaleFixture {
    static let generator = "scale-fixture-v1"
    static let clock = Date(timeIntervalSince1970: 1_794_050_400)
    static let lineupCount = 43_000
    static let staleKeyCount = 12_000
    static let favoriteCount = 9_700
    static let hiddenCount = 150
    static let overrideCount = 300
    static let programmesPerGuidedChannel = 3
    static let revisionCount = 3
    static let remoteChangeCount = 150
    static let profileID = "scale-profile"
    static let viewerScopeID = "scale-viewer"
    static let authorizationID = "scale-authorization"

    static let sources: [ScaleFixtureSource] = [
        .init(id: "scale-a", name: "Scale A", kind: .playlist, count: 20_000,
              playlistURL: URL(string: "https://scale-a.invalid/list.m3u")!,
              guideURL: URL(string: "https://scale-a.invalid/guide.xml")!, accountID: nil),
        .init(id: "scale-b", name: "Scale B", kind: .playlist, count: 15_000,
              playlistURL: URL(string: "https://scale-b.invalid/list.m3u")!,
              guideURL: URL(string: "https://scale-b.invalid/guide.xml")!, accountID: nil),
        .init(id: "scale-srv", name: "Scale Server", kind: .server, count: 8_000,
              playlistURL: nil, guideURL: nil, accountID: "scale-account")
    ]

    private static let cities = [
        "CALGARY", "EDMONTON", "VANCOUVER", "VICTORIA", "WINNIPEG", "REGINA", "SASKATOON", "TORONTO", "OTTAWA", "LONDON",
        "WINDSOR", "KITCHENER", "BARRIE", "KINGSTON", "SUDBURY", "THUNDER BAY", "MONTREAL", "QUEBEC", "HALIFAX", "MONCTON",
        "SAINT JOHN", "CHARLOTTETOWN", "ST JOHNS", "KELOWNA", "KAMLOOPS", "LETHBRIDGE", "RED DEER", "BRANDON", "OSHAWA", "GUELPH",
        "HAMILTON", "NIAGARA", "SARNIA", "PETERBOROUGH", "TRURO", "SYDNEY", "FREDERICTON", "GANDER", "YELLOWKNIFE", "WHITEHORSE"
    ]

    // MARK: Generation

    private static func mix(_ seed: UInt64, _ source: Int, _ index: Int) -> UInt64 {
        var generator = ScaleRandom(seed: seed ^ (UInt64(source + 1) &* 0xD6E8_FEB8_6659_FD93) ^ UInt64(index) &* 0xA076_1D64_78BD_642F)
        return generator.next()
    }

    private static func row(seed: UInt64, source: ScaleFixtureSource, sourceIndex: Int, index: Int) -> ScaleChannel {
        var random = ScaleRandom(seed: mix(seed, sourceIndex, index))
        let localID = "\(source.id)-\(String(format: "%06d", index))"
        let finalID: String
        switch source.kind {
        case .playlist: finalID = LiveTVConfiguredSources.scopedChannelID(sourceID: source.id, channelID: localID)
        case .server:
            finalID = LiveTVServerCatalog.channelID(
                source: LiveTVServerSource(id: source.id, name: source.name, accountID: source.accountID!), nativeID: localID)
        }
        let providerNumber = 1 + random.below(60_000)
        var name: String
        var groups: [String]
        var country: String?
        var tier = ScaleChannel.Tier.ordinary
        let day = 1 + index % 27
        switch (source.kind, index % 400 == 399, index % 24) {
        case (.playlist, true, _):
            name = "#### SECTION \(index / 400) ####"
            groups = ["CA| GENERAL EN"]
            tier = .marker
        case (_, _, 1), (_, _, 2):
            let city = cities[index % cities.count]
            name = "CA EN: CBC \(city) HD"
            groups = ["CA| GENERAL EN"]
            country = "CA"
            tier = .regionalShared
        case (_, _, 3):
            name = "US ESPN+ \(index % 400) Team \(index) vs Team \(index + 1) Nov \(day) 5:00pm ET (2099-11-\(String(format: "%02d", day)) 17:00)"
            groups = ["US| ESPN+ PPV"]
            tier = .datedEvent
        case (_, _, 4):
            name = "US: NBA \(index % 30): Boston Celtics vs Miami Heat (2099-11-\(String(format: "%02d", day)) 19:00)"
            groups = ["US| NBA"]
            tier = .datedEvent
        case (_, _, 5):
            name = "US ESPN+ \(index % 400) Western Carolina vs Cincinnati"
            groups = ["US| ESPN+ PPV"]
            tier = .undatedEvent
        case (_, _, 6):
            name = "UK|BBC STATION \(index) HD"
            groups = ["UK| ENTERTAINMENT"]
            country = "GB"
            tier = .foreign
        case (_, _, 7):
            name = "FR|CHAINE \(index) FHD"
            groups = ["FR| GENERALISTE"]
            country = "FR"
            tier = .foreign
        case (_, _, 8):
            name = "DE|SENDER \(index) HD"
            groups = ["DE| ALLGEMEIN"]
            country = "DE"
            tier = .foreign
        default:
            name = "CA EN: NETWORK \(source.id.suffix(1).uppercased()) \(index) HD"
            groups = ["CA| GENERAL EN", index % 5 == 0 ? "CA| NEWS EN" : "CA| MOVIES EN"]
            country = "CA"
        }
        let wantsGuide = index % 3 == 0 && tier != .marker
        let guideID = wantsGuide ? "g-\(source.id)-\(index)" : nil
        let hasGuide = wantsGuide && !(tier == .datedEvent || tier == .undatedEvent) && random.below(10) < 8
        return ScaleChannel(
            source: source, localID: localID, finalID: finalID, name: name, groups: groups, country: country,
            guideID: guideID, providerNumber: providerNumber, tier: tier, hasGuide: hasGuide)
    }

    /// The raw playlist row a loader returns; production assigns the final ID and source.
    private static func playlistRow(_ channel: ScaleChannel, name: String? = nil) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: channel.localID, number: channel.providerNumber, name: name ?? channel.name, category: channel.groups[0],
            symbol: "tv", accent: channel.providerNumber % 6, source: .iptv, tagline: "",
            guideID: channel.guideID, guideName: channel.guideID.map { _ in channel.name },
            country: channel.country, groups: channel.groups)
    }

    private static func serverRow(_ channel: ScaleChannel, name: String? = nil) -> ServerLiveTVChannel {
        ServerLiveTVChannel(
            id: channel.localID, name: name ?? channel.name, number: String(channel.providerNumber),
            groups: channel.groups, guideID: channel.guideID, guideName: channel.guideID.map { _ in channel.name },
            guideCountry: channel.country)
    }

    /// Provider-local IDs renamed in a revision: revision 1 renames 500 ordinary playlist-A rows and 100 server rows;
    /// revision 2 additionally renames exactly one row of source B (the single changed input).
    private static func renames(in channels: [ScaleChannel]) -> [Int: [String: String]] {
        var result: [Int: [String: String]] = [1: [:], 2: [:]]
        let ordinary = channels.filter { $0.tier == .ordinary }
        let a = ordinary.filter { $0.source.id == "scale-a" }.prefix(500)
        let server = ordinary.filter { $0.source.kind == .server }.prefix(100)
        for channel in a + server { result[1]![channel.finalID] = channel.name + " PLUS" }
        result[2] = result[1]
        if let single = ordinary.first(where: { $0.source.id == "scale-b" }) {
            result[2]![single.finalID] = single.name + " SINGLE"
        }
        return result
    }

    // MARK: Materialize

    /// Generates the fixture and writes its on-disk inputs under `root`. Deterministic for a seed: the same bytes every time.
    static func materialize(seed: UInt64, root: URL) throws -> FixtureManifest {
        precondition(sources.reduce(0) { $0 + $1.count } == lineupCount)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        var channels: [ScaleChannel] = []
        channels.reserveCapacity(lineupCount)
        for (sourceIndex, source) in sources.enumerated() {
            for index in 0..<source.count {
                channels.append(row(seed: seed, source: source, sourceIndex: sourceIndex, index: index))
            }
        }
        guard Set(channels.map(\.finalID)).count == lineupCount else { throw ScaleFixtureError.duplicateLineupID }

        // Profile preferences are drawn from the channels guaranteed to be installed, with a seeded shuffle.
        var random = ScaleRandom(seed: seed ^ 0x5CA1_E5CA_1E5C_A1E5)
        var pool = channels.filter { $0.tier != .marker && !$0.isEvent }
        for index in stride(from: pool.count - 1, to: 0, by: -1) { pool.swapAt(index, random.below(index + 1)) }
        let hidden = Array(pool.prefix(hiddenCount))
        let favourites = Array(pool.dropFirst(hiddenCount).prefix(favoriteCount))
        let numbered = Array(pool.dropFirst(hiddenCount + favoriteCount).prefix(LiveTVStableChannelNumbers.maximumAssignments))
        let overrides = Array(pool.dropFirst(hiddenCount).suffix(overrideCount))
        let hiddenIDs = Set(hidden.map(\.finalID))
        guard numbered.count == LiveTVStableChannelNumbers.maximumAssignments else { throw ScaleFixtureError.notEnoughChannels }

        var assignments: [String: LiveTVChannelNumberAssignment] = [:]
        for (offset, channel) in numbered.enumerated() {
            assignments[channel.finalID] = .init(
                number: 70_001 + offset, assignedAt: Int(clock.timeIntervalSince1970) - 86_400)
        }
        let stable = LiveTVStableChannelNumbers(assignments: assignments)
        let preferences = LiveTVPreferences(
            favoriteIDs: Set(favourites.map(\.finalID)),
            hiddenChannels: hidden.map { LiveTVHiddenChannel(id: $0.finalID, name: $0.name) },
            favoriteChannels: favourites.map { LiveTVHiddenChannel(id: $0.finalID, name: $0.name) },
            stableChannelNumbers: stable)

        let renamed = renames(in: channels)
        var playlistRows: [Int: [String: [LiveTVPrototypeChannel]]] = [:]
        var serverRows: [Int: [ServerLiveTVChannel]] = [:]
        for revision in 0..<revisionCount {
            let names = revision == 0 ? [:] : renamed[revision] ?? [:]
            var playlists: [String: [LiveTVPrototypeChannel]] = [:]
            var server: [ServerLiveTVChannel] = []
            for channel in channels {
                let name = names[channel.finalID]
                switch channel.source.kind {
                case .playlist: playlists[channel.source.id, default: []].append(playlistRow(channel, name: name))
                case .server: server.append(serverRow(channel, name: name))
                }
            }
            playlistRows[revision] = playlists
            serverRows[revision] = server
        }

        var guided: [String: Set<String>] = [:]
        for channel in channels where channel.hasGuide { guided[channel.source.id, default: []].insert(channel.localID) }

        let guaranteed = channels.filter { $0.tier != .marker && !$0.isEvent && !hiddenIDs.contains($0.finalID) }
        let guidedGuaranteed = guaranteed.filter(\.hasGuide)
        var numbers: [String: Int] = [:]
        for channel in guaranteed {
            numbers[channel.finalID] = stable.number(for: channel.finalID) ?? channel.providerNumber
        }
        let seededNumbers = Dictionary(uniqueKeysWithValues: numbered.map { ($0.finalID, stable.number(for: $0.finalID)!) })

        // Real v1 logo store, written by the production writer under a fixed clock. Every lineup ID has a record (markers
        // as stale-looking rows) plus 12,000 stale ones: 55,000 distinct keys.
        let logoURL = root.appendingPathComponent("logos/channel-logos.json")
        try fileManager.createDirectory(at: logoURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.removeItem(at: logoURL)
        let logoClock = clock
        let store = LiveTVChannelLogoStore(fileURL: logoURL, writeDelay: 0.05, now: { logoClock })
        var matches: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch] = [:]
        var wikidata: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
        matches.reserveCapacity(lineupCount + staleKeyCount)
        let directoryDate = clock.addingTimeInterval(-86_400)
        for (position, channel) in channels.enumerated() {
            let identity = LiveTVChannelLogoIdentity(channel: logoChannel(channel))
            if channel.tier == .marker || position % 3 != 0 {
                matches[identity] = .none(directoryDate: directoryDate)
            } else {
                matches[identity] = .network(id: 1 + position % 64, filePath: "/scale-\(position % 64).png")
            }
            wikidata[identity] = channel.isEvent && identity.nameKey != "event:espn+"
                ? .logo(qid: "Q\(100 + position % 8)", file: "Scale League \(position % 8).svg")
                : .none(directoryDate: directoryDate)
        }
        for index in 0..<staleKeyCount {
            let identity = LiveTVChannelLogoIdentity(
                key: .init(sourceID: "scale-a", channelID: "gone-\(index)"), nameKey: "gone\(index)")
            matches[identity] = .none(directoryDate: directoryDate)
        }
        store.recordMatches(matches)
        store.recordWikidataMatches(wikidata)
        for id in 1...64 {
            store.recordNetwork(TMDbNetworkLogo(networkID: id, name: "Scale Network \(id)", originCountry: "CA", filePath: "/scale-\(id - 1).png"))
        }
        for (offset, channel) in overrides.enumerated() {
            store.setOverride(
                .url(URL(string: "https://logos.invalid/override-\(offset).png")!),
                for: .init(sourceID: channel.source.id, channelID: channel.finalID))
        }
        store.flush()
        guard store.isLoaded, store.writeCount > 0 else { throw ScaleFixtureError.logoStoreNotWritten }

        // Deterministic directory files, so a launch reads them and no refresh is due.
        let tmdbURL = root.appendingPathComponent("tmdb/directory.json")
        let wikidataURL = root.appendingPathComponent("wikidata/directory.json")
        try writeDirectories(tmdb: tmdbURL, wikidata: wikidataURL)

        // Peer changes that arrive as iCloud records during the remote-apply phase: a later stamp than the local store.
        let remote = Array(guaranteed.filter { !$0.hasGuide && $0.tier == .ordinary }.suffix(remoteChangeCount))
            .enumerated().map { offset, channel in
                (key: LiveTVChannelLogoKey(sourceID: channel.source.id, channelID: channel.finalID),
                 url: URL(string: "https://logos.invalid/remote-\(offset).png")!)
            }

        let preferencesURL = root.appendingPathComponent("preferences.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let preferencesData = try encoder.encode(preferences)
        try preferencesData.write(to: preferencesURL, options: .atomic)

        var digest = SHA256()
        for channel in channels {
            digest.update(data: Data(
                "\(channel.finalID)|\(channel.source.id)|\(channel.name)|\(channel.groups.joined(separator: ","))|\(channel.country ?? "")|\(channel.guideID ?? "")|\(channel.providerNumber)|\(channel.tier.rawValue)|\(channel.hasGuide)\n".utf8))
        }
        let lineupDigest = hex(digest.finalize())

        let expected = ScaleExpectations(
            lineupIDs: channels.map(\.finalID), markerIDs: Set(channels.filter(\.isMarker).map(\.finalID)),
            guaranteedIDs: guaranteed.map(\.finalID), guidedGuaranteedIDs: guidedGuaranteed.map(\.finalID),
            hiddenIDs: hidden.map(\.finalID), favoriteIDs: preferences.favoriteIDs, seededNumbers: seededNumbers,
            numbers: numbers, renamed: renamed,
            overrideIDs: Set(overrides.map(\.finalID)), programmesPerGuidedChannel: programmesPerGuidedChannel)

        let files: [String: URL] = [
            "logo-store": logoURL, "tmdb-directory": tmdbURL, "wikidata-directory": wikidataURL,
            "preferences": preferencesURL
        ]
        var bytes: [String: Int] = [:]
        var hashes: [String: String] = [:]
        for (name, url) in files {
            let data = try Data(contentsOf: url)
            bytes[name] = data.count
            hashes[name] = hex(SHA256.hash(data: data))
        }
        var code: [String: String] = [:]
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for file in ["LiveTVRefreshScaleFixture.swift", "LiveTVRefreshScaleProbeTests.swift", "LiveTVRefreshScaleAdapter.swift"] {
            code[file] = (try? Data(contentsOf: directory.appendingPathComponent(file))).map { hex(SHA256.hash(data: $0)) } ?? "unavailable"
        }
        let summary = ScaleFixtureSummary(
            generator: generator, seed: seed, clock: clock, lineupCount: channels.count,
            markerCount: expected.markerIDs.count, eventCount: channels.filter(\.isEvent).count,
            guaranteedCount: guaranteed.count, guidedGuaranteedCount: guidedGuaranteed.count,
            programmeCount: channels.filter(\.hasGuide).count * programmesPerGuidedChannel,
            favoriteCount: preferences.favoriteIDs.count, hiddenCount: hidden.count, overrideCount: overrides.count,
            seededNumberCount: seededNumbers.count, logoStoreKeyCount: lineupCount + staleKeyCount,
            staleKeyCount: staleKeyCount, sources: sources, lineupDigest: lineupDigest,
            fileBytes: bytes, fileSHA256: hashes, codeSHA256: code)
        let manifestData = try encoder.encode(summary)
        try manifestData.write(to: root.appendingPathComponent("manifest.json"), options: .atomic)

        return FixtureManifest(
            root: root, summary: summary, expected: expected, channels: channels, sources: sources,
            playlistRows: playlistRows, serverRows: serverRows, guidedLocalIDs: guided, preferences: preferences,
            logoStoreURL: logoURL, tmdbDirectoryURL: tmdbURL, wikidataDirectoryURL: wikidataURL, remoteChanges: remote)
    }

    /// The channel as the logo store sees it after production has scoped it: final ID, configured source, name and groups.
    static func logoChannel(_ channel: ScaleChannel) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: channel.finalID, number: channel.providerNumber, name: channel.name, category: channel.groups[0],
            symbol: "tv", accent: 0, source: channel.source.kind == .server ? .jellyfin : .iptv, tagline: "",
            playlistSourceID: channel.source.id, groups: channel.groups)
    }

    // MARK: Directory documents (mirrors of the private v1/v2 documents; a mismatch is caught by the adapter's fetch counters)

    private struct TMDbDocument: Codable {
        let version: Int
        let exportDate: Date
        let refreshedAt: Date
        let networks: [TMDbNetworkEntry]
    }

    private struct WikidataGroup: Codable {
        var refreshedAt: Date
        var entries: [WikidataLogoEntry]
    }

    private struct WikidataDocument: Codable {
        var version: Int
        var groups: [String: WikidataGroup]
        var licences: [String: String]
        var artists: [String: String]?
    }

    private static func writeDirectories(tmdb: URL, wikidata: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: tmdb.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: wikidata.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(TMDbDocument(
            version: 1, exportDate: clock, refreshedAt: clock,
            networks: (1...64).map { TMDbNetworkEntry(id: $0, name: "Scale Network \($0)") })).write(to: tmdb, options: .atomic)
        let entries = (0..<8).map {
            WikidataLogoEntry(qid: "Q\(100 + $0)", label: "Scale League \($0)", altLabels: [], file: "Scale League \($0).svg")
        }
        try encoder.encode(WikidataDocument(
            version: 2, groups: ["country:Q16": .init(refreshedAt: clock, entries: entries),
                                 "country:Q30": .init(refreshedAt: clock, entries: entries)],
            licences: [:], artists: [:])).write(to: wikidata, options: .atomic)
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

enum ScaleFixtureError: Error, Equatable {
    case duplicateLineupID, notEnoughChannels, logoStoreNotWritten
}

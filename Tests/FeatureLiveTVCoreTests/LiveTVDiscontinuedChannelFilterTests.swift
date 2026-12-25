#if DEBUG
import CoreModels
import CoreNetworking
import Foundation
import XCTest
import zlib
@testable import FeatureLiveTVCore

final class LiveTVDiscontinuedChannelFilterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_767_225_600)

    // MARK: XMLTV parser

    func testXMLTVParserMarksOnlyFullyDiscontinuedStationsInPlainGzipAndIndexedModes() throws {
        let xml = Data("""
        <tv>
          <channel id="DisneyJunior.ca"><display-name>Disney Junior</display-name></channel>
          <channel id="DisneyChannel.ca"><display-name>Disney Channel</display-name></channel>
          <channel id="Mixed.ca"><display-name>Mixed Station</display-name></channel>
          <channel id="OffAir.de"><display-name>Off Air Station</display-name></channel>
          <channel id="SignOff.ca"><display-name>Sign Off Station</display-name></channel>
          <programme channel="DisneyJunior.ca" start="20260101000000 +0000" stop="20260101040000 +0000">
            <title>Channel No Longer Available</title>
            <desc>This channel is no longer available.</desc>
          </programme>
          <programme channel="DisneyJunior.ca" start="20260101040000 +0000" stop="20260101080000 +0000">
            <title>Channel No Longer Available</title>
            <desc>This channel is no longer available.</desc>
          </programme>
          <programme channel="DisneyChannel.ca" start="20260101000000 +0000" stop="20260101040000 +0000">
            <title>Chaîne non disponible</title>
            <desc>Cette chaîne n'est plus disponible.</desc>
          </programme>
          <programme channel="Mixed.ca" start="20260101000000 +0000" stop="20260101020000 +0000">
            <title>Channel No Longer Available</title>
          </programme>
          <programme channel="Mixed.ca" start="20260101020000 +0000" stop="20260101040000 +0000">
            <title>Morning News</title>
          </programme>
          <programme channel="OffAir.de" start="20260101000000 +0000" stop="20260101040000 +0000">
            <title>Sendepause</title>
            <desc>Der Sendebetrieb ist vorübergehend eingestellt.</desc>
          </programme>
          <programme channel="SignOff.ca" start="20260101000000 +0000" stop="20260101040000 +0000">
            <title>SIGN OFF</title>
          </programme>
        </tv>
        """.utf8)
        let channels = [
            makeChannel(id: "dj", name: "CA: Disney Junior", guideID: "DisneyJunior.ca"),
            makeChannel(id: "dc", name: "CA: Disney Channel", guideID: "DisneyChannel.ca"),
            makeChannel(id: "mx", name: "CA: Mixed", guideID: "Mixed.ca"),
            makeChannel(id: "de", name: "DE: Off Air", guideID: "OffAir.de"),
            makeChannel(id: "so", name: "CA: Sign Off", guideID: "SignOff.ca"),
        ]
        let expected: Set<String> = ["DisneyJunior.ca", "DisneyChannel.ca"]

        let plain = try LiveTVXMLTVParser().parseXML(data: xml, channels: channels, now: now)
        XCTAssertEqual(plain.discontinuedGuideChannelIDs, expected)

        let compressed = try LiveTVXMLTVParser().parse(gzipData: gzip(xml), channels: channels, now: now)
        XCTAssertEqual(compressed.discontinuedGuideChannelIDs, expected)

        let indexed = try LiveTVXMLTVParser().parseIndexed(data: xml, channels: channels, now: now, sink: { _ in })
        XCTAssertEqual(indexed.discontinuedGuideChannelIDs, expected)
    }

    func testLegacyLiveTVGuideImportWithoutDiscontinuedFieldDecodesAsEmpty() throws {
        let legacyJSON = Data("""
        {
          "programs": [],
          "guideChannelCount": 1,
          "matchedChannelCount": 0,
          "programCount": 0,
          "guideChannels": {},
          "matches": {}
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(LiveTVGuideImport.self, from: legacyJSON)
        XCTAssertTrue(decoded.discontinuedGuideChannelIDs.isEmpty)
    }

    // MARK: M3U stream line & placeholder filtering

    func testM3UParserSkipsUnbracketedDiscontinuedNoticeLines() throws {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="dead" group-title="Canada",CA: Dead Channel
        Channel No Longer Available
        #EXTINF:-1 tvg-id="live" group-title="Canada",CA: Live Channel
        streams/live.m3u8
        """
        let baseURL = try XCTUnwrap(URL(string: "https://provider.test/playlist.m3u"))
        let parsed = try M3UPlaylistParser(baseURL: baseURL).parse(m3u)
        XCTAssertEqual(parsed.channels.map(\.name), ["CA: Live Channel"])
        XCTAssertEqual(parsed.channels.first?.streamURL?.absoluteString, "https://provider.test/streams/live.m3u8")
        XCTAssertEqual(parsed.skippedEntryCount, 1)
    }

    func testPlaceholderAndCatalogNamingDropDiscontinuedChannelNames() {
        XCTAssertTrue(LiveTVPlaceholder.isPlaceholder(name: "CA: Channel No Longer Available", groups: ["Canada"], eventGroups: ["Canada"], now: now))
        XCTAssertFalse(LiveTVPlaceholder.isPlaceholder(name: "CA: Family Channel East", groups: ["Canada"], eventGroups: ["Canada"], now: now))
    }

    // MARK: Model hiding, counts, and recovery

    @MainActor
    func testModelHidesDiscontinuedChannelsFromGuideCountsAndRecoversWhenRealListingsReturn() throws {
        let dead = makeChannel(id: "dead", name: "CA: Disney Junior", category: "Canada", guideID: "DisneyJunior.ca")
        let namedDead = makeChannel(id: "named-dead", name: "CA: Channel No Longer Available", category: "Canada")
        let live = makeChannel(id: "live", name: "CA: CBC Toronto", category: "Canada", guideID: "CBC.ca")

        let model = LiveTVPrototypeModel(now: now, channels: [dead, namedDead, live])
        // Channel named "CA: Channel No Longer Available" is dropped at catalog naming time.
        XCTAssertNil(model.channel(id: "named-dead"))
        XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["dead", "live"])

        // When programs arrive with only discontinued notices, the channel disappears from guide, counts, and home.
        try model.replacePrograms([
            LiveTVPrototypeProgram(
                id: "p-dead-1", channelID: "dead", title: "Channel No Longer Available", subtitle: "",
                start: now, end: now.addingTimeInterval(3_600),
                details: LiveTVProgramDetails(description: "This channel is no longer available.")
            ),
            LiveTVPrototypeProgram(
                id: "p-live-1", channelID: "live", title: "The National", subtitle: "",
                start: now, end: now.addingTimeInterval(3_600)
            ),
        ])
        XCTAssertEqual(model.guideDiscontinuedChannelIDs, ["dead"])
        XCTAssertTrue(model.effectiveHiddenChannelIDs.contains("dead"))
        XCTAssertEqual(model.visibleChannels.map(\.id), ["live"])
        XCTAssertEqual(model.guideChannels.map(\.channel.id), ["live"])
        XCTAssertEqual(model.categoryChannelCount("Canada"), 1)
        XCTAssertFalse(model.showChannel("dead"), "Discontinued channels cannot be manually unhidden while discontinued.")

        // Reversible: if real listings later arrive for the channel, it reappears automatically.
        try model.replacePrograms([
            LiveTVPrototypeProgram(
                id: "p-dead-2", channelID: "dead", title: "Bluey", subtitle: "",
                start: now, end: now.addingTimeInterval(3_600)
            ),
            LiveTVPrototypeProgram(
                id: "p-live-1", channelID: "live", title: "The National", subtitle: "",
                start: now, end: now.addingTimeInterval(3_600)
            ),
        ])
        XCTAssertTrue(model.guideDiscontinuedChannelIDs.isEmpty)
        XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["dead", "live"])
        XCTAssertEqual(model.categoryChannelCount("Canada"), 2)
    }

    @MainActor
    func testIndexedDiscontinuedChannelsHideBeforeGuideWindowLoadsAndYieldToRealPrograms() throws {
        let offscreenDead = makeChannel(id: "offscreen", name: "CA: Family Channel East", category: "Canada")
        let live = makeChannel(id: "live", name: "CA: TSN 1", category: "Canada")
        let model = LiveTVPrototypeModel(now: now, channels: [offscreenDead, live])

        model.setIndexedDiscontinuedChannelIDs(["offscreen"])
        XCTAssertEqual(model.visibleChannels.map(\.id), ["live"])

        // A real programme loaded later overrides the indexed flag.
        try model.replacePrograms([
            LiveTVPrototypeProgram(
                id: "real-1", channelID: "offscreen", title: "Live Broadcast", subtitle: "",
                start: now, end: now.addingTimeInterval(3_600)
            ),
        ])
        XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["offscreen", "live"])
    }

    @MainActor
    func testServerReloadHidesProviderIndexedDiscontinuedChannelsEagerly() async throws {
        let provider = DiscontinuedServerProvider(
            channels: [
                ServerLiveTVChannel(id: "live:1", name: "CA: CBC", groups: ["Canada"]),
                ServerLiveTVChannel(id: "live:2", name: "CA: Disney XD", groups: ["Canada"]),
            ],
            discontinuedIDs: ["live:2"]
        )
        let source = LiveTVServerSource(id: "srv-1", name: "Provider", accountID: "acct-1")
        let imports = LiveTVPrototypeImportModel(
            configuration: LiveTVSourcesConfiguration(servers: [source]),
            serverProviderResolver: { _ in
                LiveTVAuthorizedServerProvider(
                    accountID: "acct-1", authorizationID: "auth-1", kind: .iptv, provider: provider
                )
            }
        )
        let model = LiveTVPrototypeModel(now: now, channels: [])
        await imports.reload(into: model, forceServerRefresh: false, warmServerGuides: false)

        XCTAssertEqual(model.visibleChannels.map(\.name), ["CBC"])
        XCTAssertEqual(model.guideDiscontinuedChannelIDs.count, 1)

        // When the provider clears the discontinued channel, reloading restores it.
        await provider.setDiscontinuedIDs([])
        await imports.reload(into: model, forceServerRefresh: false, warmServerGuides: false)
        XCTAssertEqual(Set(model.visibleChannels.map(\.name)), ["CBC", "Disney XD"])
        XCTAssertTrue(model.guideDiscontinuedChannelIDs.isEmpty)
    }

    // MARK: Helpers

    private func makeChannel(
        id: String, name: String, category: String = "Canada", guideID: String? = nil
    ) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id, number: 1, name: name, category: category, symbol: "tv", accent: 0,
            source: .iptv, tagline: "", guideID: guideID, guideName: name
        )
    }

    private func gzip(_ data: Data) -> Data {
        var stream = z_stream()
        deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        defer { deflateEnd(&stream) }
        var output = Data(count: max(64, data.count + 64))
        let total: Int = data.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            return output.withUnsafeMutableBytes { out in
                stream.next_out = out.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(out.count)
                deflate(&stream, Z_FINISH)
                return Int(stream.total_out)
            }
        }
        return output.prefix(total)
    }
}

private actor DiscontinuedServerProvider: ServerLiveTVProviding {
    let channels: [ServerLiveTVChannel]
    var discontinuedIDs: Set<String>

    init(channels: [ServerLiveTVChannel], discontinuedIDs: Set<String>) {
        self.channels = channels
        self.discontinuedIDs = discontinuedIDs
    }

    func setDiscontinuedIDs(_ ids: Set<String>) {
        discontinuedIDs = ids
    }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        ServerLiveTVAvailability(status: .available, channelCount: channels.count, supportsGuide: true)
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] { channels }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] { [] }

    func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String> {
        discontinuedIDs
    }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedPlaybackMode
    }
}
#endif

#if DEBUG
import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVGuideMatcherTests: XCTestCase {
    func testMatchesOnlyUniqueDisplayNamesAndTechnicalResolutionSuffixes() {
        let channels = [
            channel(id: "one", name: "ACC Network (720p)", guideID: "ACCNetwork.us@SD"),
            channel(id: "two", name: "Movies! (480p)", guideID: "Movies.us@SD"),
        ]
        let result = LiveTVGuideMatcher().match(
            channels: channels,
            guideChannels: [
                "ACC.Network.us2": ["ACC Network"],
                "Movies!.us2": ["Movies!"],
            ]
        )
        XCTAssertEqual(result["ACC.Network.us2"]?.map(\.id), ["one"])
        XCTAssertEqual(result["Movies!.us2"]?.map(\.id), ["two"])
    }

    func testDisplayNamesFoldPresentationOnlyLetterforms() {
        let matcher = LiveTVGuideMatcher()
        XCTAssertEqual(matcher.normalizedDisplayName("NOW TV SPORT ᵁᴴᴰ ³⁸⁴⁰ᴾ"), "now tv sport uhd 3840p")
        XCTAssertEqual(matcher.normalizedDisplayName("NOW TV ENTERTAINMENT ᴴᴰ/ᴿᴬᵂ"), "now tv entertainment hd/raw")
        XCTAssertEqual(matcher.normalizedDisplayName("PARAMOUNT+ ᴿᴬᵂ ⁶⁰ᶠᵖˢ"), "paramount+ raw 60fps")
        XCTAssertEqual(matcher.normalizedDisplayName("CABO VERDE ᵛᴵᴾ"), "cabo verde vip")
        XCTAssertEqual(matcher.normalizedDisplayName("ꜱᴋʏ ɴᴇᴡꜱ ʀᴀᴡ"), "sky news raw")
        XCTAssertEqual(matcher.normalizedDisplayName("ＢＢＣ　Ｏｎｅ"), "bbc one")
        XCTAssertEqual(matcher.normalizedDisplayName("Comedy Central (ᴴᴰ)"), "comedy central")
        // Letters from other scripts are not small capitals and must survive.
        XCTAssertEqual(matcher.normalizedDisplayName("Қазақстан ғ"), "қазақстан ғ")
    }

    func testSuperscriptQualityTagsMatchTheirPlainGuideNames() {
        let channels = [
            channel(id: "sport", name: "NOW TV Sport ᵁᴴᴰ", guideID: "NowTVSportUHD.uk@SD"),
            channel(id: "news", name: "ꜱᴋʏ ɴᴇᴡꜱ", guideID: "SkyNews.uk@SD"),
        ]
        let result = LiveTVGuideMatcher().match(
            channels: channels,
            guideChannels: [
                "Now.TV.Sport.UHD.uk": ["NOW TV Sport UHD"],
                "Sky.News.uk": ["Sky News"],
            ]
        )
        XCTAssertEqual(result["Now.TV.Sport.UHD.uk"]?.map(\.id), ["sport"])
        XCTAssertEqual(result["Sky.News.uk"]?.map(\.id), ["news"])
    }

    func testSuperscriptTimeShiftsMatchOnlyTheirOwnFeed() {
        let channels = [
            channel(id: "main", name: "Film4", guideID: "Film4.uk@SD"),
            channel(id: "plus", name: "Film4 ⁺¹", guideID: "Film4plus1.uk@SD"),
        ]
        let result = LiveTVGuideMatcher().match(
            channels: channels,
            guideChannels: ["Film4.uk": ["Film4"], "Film4.plus1.uk": ["Film4 +1"]]
        )
        XCTAssertEqual(result["Film4.uk"]?.map(\.id), ["main"])
        XCTAssertEqual(result["Film4.plus1.uk"]?.map(\.id), ["plus"])
    }

    func testRejectsAmbiguousNamesDifferentRegionsAffiliatesAndTimeShifts() {
        let channels = [
            channel(id: "a", name: "Comet", guideID: "Comet.us@SD"),
            channel(id: "b", name: "Comet", guideID: "Comet.us@West"),
            channel(id: "c", name: "KABC 7", guideID: "KABC.us"),
            channel(id: "d", name: "HBO", guideID: "HBO.us@East"),
            channel(id: "e", name: "News +1", guideID: "News.us@+1"),
            channel(id: "f", name: "Haunt TV", guideID: "HauntTV.ca@SD"),
        ]
        let result = LiveTVGuideMatcher().match(
            channels: channels,
            guideChannels: [
                "Comet.us2": ["Comet"],
                "WABC.New.York.us2": ["KABC 7"],
                "HBO.us2": ["HBO"],
                "News.us2": ["News +1"],
                "Haunt.TV.us2": ["Haunt TV"],
            ]
        )
        XCTAssertTrue(result.isEmpty)
    }
    func testVerifiedProviderAliasesRemainExactAndConservative() {
        let channels = [
            channel(
                id: "english",
                name: "3ABN English",
                guideID: "3ABNEnglish.us@SD"
            ),
            channel(
                id: "proclaim",
                name: "3ABN Proclaim! Network",
                guideID: "3ABNProclaimNetwork.us@SD"
            ),
        ]
        let result = LiveTVGuideMatcher(aliasSet: .iptvOrgToEPGShareUS2Version1).match(
            channels: channels,
            guideChannels: [
                "3ABN.us2": ["3ABN"],
                "3ABN.Proclaim.Network.us2": ["3ABN Proclaim Network"],
                "3ABN.Radio.Network.us2": ["3ABN Radio Network"],
            ]
        )
        XCTAssertEqual(result["3ABN.us2"]?.map(\.id), ["english"])
        XCTAssertEqual(result["3ABN.Proclaim.Network.us2"]?.map(\.id), ["proclaim"])
        XCTAssertNil(result["3ABN.Radio.Network.us2"])
    }

    func testStreamVariantsWithOneExactIDShareTheGuide() {
        let channels = [
            channel(id: "one", name: "Station SD", guideID: "station"),
            channel(id: "two", name: "Station HD", guideID: "station")
        ]
        let matches = LiveTVGuideMatcher().match(channels: channels, guideChannels: ["station": ["Station"]])
        XCTAssertEqual(Set(matches["station"]?.map(\.id) ?? []), ["one", "two"])
    }

    func testGuideAliasesCannotArbitrarilyChooseBetweenDifferentStations() {
        let channels = [
            channel(id: "one", name: "News", guideID: "a"),
            channel(id: "two", name: "Noticias", guideID: "b")
        ]
        XCTAssertTrue(LiveTVGuideMatcher().match(
            channels: channels, guideChannels: ["station": ["News", "Noticias"]]
        ).isEmpty)
    }

    func testPlutoNativeIDBeatsNamesAndDoesNotGuessWhenIDIsMissing() {
        let id = "62ba60f059624e000781c436"
        let channels = [
            channel(id: "exact", name: "Renamed stream", guideID: "Replay.us@SD",
                    streamURL: "https://jmp2.uk/plu-\(id).m3u8"),
            channel(id: "different-region", name: "Replay", guideID: "Replay.us@HD",
                    streamURL: "https://jmp2.uk/plu-000000000000000000000000.m3u8"),
            channel(id: "lookalike-host", name: "Replay", guideID: "Replay.us@FHD",
                    streamURL: "https://jmp2.uk.example.com/plu-\(id).m3u8")
        ]
        let result = LiveTVGuideMatcher(provider: .pluto).matching(
            channels: channels, guideChannels: [id: ["Replay"]]
        )
        XCTAssertEqual(result.channelsByGuideID[id]?.map(\.id), ["exact"])
        XCTAssertEqual(result.assignments["exact"]?.method, .nativeID)
        XCTAssertEqual(result.assignments.count, 1)
    }

    func testProviderNamesDoNotCrossProvidersOrGuessUnknownStreamOrigins() {
        let channels = [
            channel(id: "plex", name: "Movies (720p) [Not 24/7]", guideID: "Movies.us@SD",
                    streamURL: "https://example-movies-plex.amagi.tv/playlist.m3u8"),
            channel(id: "samsung", name: "Movies", guideID: "Movies.us@HD",
                    streamURL: "https://example-movies-samsungus.amagi.tv/playlist.m3u8"),
            channel(id: "unknown", name: "Movies", guideID: "Movies.us@FHD")
        ]
        let guide = ["station": ["Movies"]]
        let result = LiveTVGuideMatcher(provider: .plex).matching(channels: channels, guideChannels: guide)
        XCTAssertTrue(result.assignments.isEmpty)
        XCTAssertTrue(LiveTVGuideMatcher(provider: .samsung).match(channels: channels, guideChannels: guide).isEmpty)
        XCTAssertTrue(LiveTVGuideMatcher().match(channels: channels, guideChannels: guide).isEmpty)
    }

    func testUSGuideRejectsExplicitForeignSamsungFeedsEvenWithUSPlaylistIDs() {
        let hosts = [
            "station-samsungau.amagi.tv", "station-samsunguk.amagi.tv",
            "station-1-nl.samsung.wurl.tv", "station-samsung-ca.amagi.tv",
            "station-samsungmx.amagi.tv"
        ]
        let channels = hosts.enumerated().map { index, host in
            channel(id: "\(index)", name: "Station", guideID: "Station.us",
                    streamURL: "https://\(host)/playlist.m3u8")
        }
        XCTAssertTrue(LiveTVGuideMatcher(provider: .samsung).match(
            channels: channels, guideChannels: ["Station.us": ["Station"]]
        ).isEmpty)
    }

    func testExplicitGuideIDCanIdentifyAStreamWithUnknownDistributor() {
        let channels = [channel(id: "one", name: "Different name", guideID: "provider-native")]
        let result = LiveTVGuideMatcher(provider: .plex).matching(
            channels: channels, guideChannels: ["provider-native": ["Guide name"]]
        )
        XCTAssertEqual(result.assignments["one"]?.method, .exactID)
    }

    private func channel(
        id: String,
        name: String,
        guideID: String,
        streamURL: String? = nil
    ) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id,
            number: 1,
            name: name,
            category: "Test",
            symbol: "tv.fill",
            accent: 0,
            source: .iptv,
            tagline: "Test",
            streamURL: URL(string: streamURL ?? "https://example.com/\(id).m3u8"),
            guideID: guideID
        )
    }
}
#endif

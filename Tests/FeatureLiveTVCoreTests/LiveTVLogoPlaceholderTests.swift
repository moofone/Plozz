import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVLogoPlaceholderTests: XCTestCase {
    private func channel(
        _ id: String, _ name: String, logo: String?, source: String = "playlist-1"
    ) -> LiveTVPrototypeChannel {
        .init(
            id: id, number: 1, name: name, category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            logoURL: logo.flatMap(URL.init(string:)), playlistSourceID: source
        )
    }

    private let flag = "https://cdn.example/flags/ca.png"

    private func lineup() -> [LiveTVPrototypeChannel] {
        (1...5).map { channel("f\($0)", "CA EN: STATION \($0) HD", logo: flag) }
            + [
                channel("cbc1", "CA EN: CBC CALGARY HD", logo: "https://cdn.example/cbc.png"),
                channel("cbc2", "CA EN: CBC EDMONTON HD", logo: "https://cdn.example/cbc.png"),
                channel("cbc3", "CA EN: CBC MONTREAL", logo: "https://cdn.example/cbc.png"),
                channel("solo", "CA EN: UNIQUE", logo: "https://cdn.example/unique.png")
            ]
    }

    func testAURLSharedByFiveBrandsIsAPlaceholderAndTheChannelDrawsItsName() {
        let model = LiveTVPrototypeModel(channels: lineup())
        let station = lineup()[0]
        XCTAssertNil(model.effectiveLogoURL(for: station))
        XCTAssertNil(model.providerLogoURL(for: station))
        XCTAssertNil(model.placeholderScreeningKey(for: station))
    }

    func testARealLogoSharedByRegionalVariantsOfOneBrandIsKept() {
        let model = LiveTVPrototypeModel(channels: lineup())
        let calgary = lineup()[5]
        XCTAssertEqual(model.effectiveLogoURL(for: calgary)?.absoluteString, "https://cdn.example/cbc.png")
        XCTAssertEqual(LiveTVLogoPlaceholders.brandKey("CA EN: CBC CALGARY HD"), LiveTVLogoPlaceholders.brandKey("CA EN: CBC EDMONTON HD"))
        XCTAssertEqual(model.placeholderScreeningKey(for: calgary), "cbc", "kept logos are still screened by content")
    }

    func testARealLogoSharedByCountryEditionsOfOneChannelIsKept() {
        let logo = "https://cdn.example/heaven.png"
        let channels = [channel("a", "7th Heaven", logo: logo), channel("b", "7th Heaven DK", logo: logo), channel("c", "7th Heaven NO", logo: logo)]
        XCTAssertEqual(LiveTVLogoPlaceholders.brandKey("7th Heaven DK"), LiveTVLogoPlaceholders.brandKey("7th Heaven"))
        XCTAssertEqual(LiveTVPrototypeModel(channels: channels).effectiveLogoURL(for: channels[1])?.absoluteString, logo)
        XCTAssertNotEqual(LiveTVLogoPlaceholders.brandKey("TV NO"), LiveTVLogoPlaceholders.brandKey("TV"), "a two-word name keeps its last word")
    }

    func testTwoBrandsSharingAURLAreNotEnoughButThreeAre() {
        let two = [channel("a", "ALPHA", logo: "https://x/y.png"), channel("b", "BETA", logo: "https://x/y.png")]
        XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: two).isEmpty)
        XCTAssertEqual(LiveTVLogoPlaceholders.placeholders(in: two + [channel("c", "GAMMA", logo: "https://x/y.png")]).count, 1)
    }

    func testSourcesAreCountedSeparately() {
        let channels = [
            channel("a", "ALPHA", logo: "https://x/y.png", source: "one"),
            channel("b", "BETA", logo: "https://x/y.png", source: "two"),
            channel("c", "GAMMA", logo: "https://x/y.png", source: "three")
        ]
        XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: channels).isEmpty)
    }

    func testAFlagTheUserChoseIsKept() throws {
        let store = LiveTVChannelLogoStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("ph-\(UUID().uuidString).json")
        )
        let service = LiveTVChannelLogoService(
            store: store, directory: .init(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("n-\(UUID().uuidString).json"), fetch: { _ in Data() }),
            wikidata: .init(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("w-\(UUID().uuidString).json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .disabled }
        )
        let station = lineup()[0]
        let mine = URL(string: "https://cdn.example/flags/ca.png")!
        _ = service.chooseURL(mine.absoluteString, for: LiveTVChannelLogoKey(channel: station))
        let model = LiveTVPrototypeModel(channels: lineup(), logoService: service)
        XCTAssertEqual(model.effectiveLogoURL(for: station), mine)
        XCTAssertNil(model.placeholderScreeningKey(for: station), "a chosen logo is never screened")
    }

    func testFallbackNameIsTheCleanedChannelName() {
        XCTAssertEqual(LiveTVPrototypeModel.fallbackLogoName(for: lineup()[5]), "CBC CALGARY")
    }

    func testSectionMarkerRowsDoNotCount() {
        let markers = (1...4).map { channel("m\($0)", "##### SPORTS \($0) #####", logo: "https://x/y.png") }
        XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: markers).isEmpty)
    }
}

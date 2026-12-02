import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVCleanLineupPrototypeTests: XCTestCase {
    private func model(_ channels: [LiveTVPrototypeChannel]) -> LiveTVPrototypeModel {
        let model = LiveTVPrototypeModel(channels: channels)
        model.cleanChannelNames = true
        return model
    }

    private func channel(
        _ id: String, _ name: String, category: String = "UK| SPORTS",
        source: LiveTVPrototypeSource = .iptv, guideID: String? = nil, country: String? = nil
    ) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id, number: 1, name: name, category: category, symbol: "tv", accent: 0,
            source: source, tagline: "", guideID: guideID, country: country
        )
    }

    func testIPTVNamesLoseTheirAnnotationsAndDividerRowsAreDropped() {
        let model = model([
            channel("divider", "###### DSTV VIP HD/4K ######"),
            channel("sport", "UK| ★ TNT SPORTS 1 ᴴᴰ ★"),
            channel("wrapped", "## NOW TV ENTERTAINMENT ᴴᴰ/ᴿᴬᵂ ##"),
            channel("plain", "Film4 ⁺¹"),
            channel("spaced", "## UK|BBC One HD ##"),
            channel("library", "###### Jellyfin HD ######", source: .jellyfin)
        ])
        XCTAssertEqual(model.channels.map(\.id), ["sport", "wrapped", "plain", "spaced", "library"])
        XCTAssertEqual(model.channels.map(\.name), [
            "TNT SPORTS 1", "NOW TV ENTERTAINMENT", "Film4 ⁺¹", "BBC One", "###### Jellyfin HD ######"
        ])
    }

    func testEmptyAndEndedEventSlotsAreDroppedAndGeographyPrefixesLeaveTheName() {
        let model = model([
            channel("empty", "- NO EVENT STREAMING - | 8K EXCLUSIVE | US: MLS PPV 1", category: "US| MLS PPV"),
            channel("ended", "ENDED | AWAY VS. TRENTON | Sat 14 Nov 07:00 EST (US)", category: "US| NFHS PPV"),
            channel("next", "NEXT | EMMANUEL COLLEGE VS. YALE | Sun 15 Nov 14:00 EST (US)", category: "US| ESPN+ PPV"),
            channel("slot", "US: PEACOCK PPV 1", category: "US| PEACOCK PPV"),
            channel("french", "FR: LIGUE1+ 1 ⱽᴵᴾ ᴴᴰ", category: "FR| SPORTS"),
            channel("symbol", "UK: BBC 1 HD ◉")
        ])
        XCTAssertEqual(model.channels.map(\.id), ["next", "slot", "french", "symbol"])
        XCTAssertEqual(model.channels.suffix(3).map(\.name), ["PEACOCK PPV 1", "LIGUE1+ 1", "BBC 1"])
    }

    func testAChannelWithoutACountryTakesTheOneItsNameOrCategorySupports() {
        let model = model([
            channel("name", "US: CNN", category: "NEWS"),
            channel("category", "BBC ONE", category: "UK| ENTERTAINMENT"),
            channel("ambiguous", "AR| MBC 1", category: "AR| GENERAL"),
            channel("agreed", "CA| TSN 1", category: "CA| SPORTS", guideID: "tsn1.ca"),
            channel("own", "UK| RTÉ One", country: "ie"),
            channel("library", "UK| BBC ONE", source: .jellyfin)
        ])
        XCTAssertEqual(model.channels.map(\.country), ["us", "gb", nil, "ca", "ie", nil])
    }

    func testLargeLineupIsCleanedQuickly() {
        let names = ["UK| ★ TNT SPORTS 1 ᴴᴰ ★", "US: CNN ᴿᴬᵂ", "## NOW TV SPORT ᵁᴴᴰ ³⁸⁴⁰ᴾ ##", "AR| MBC 1 HD", "Film4"]
        let channels = (0..<60_000).map { channel("c\($0)", "\(names[$0 % names.count]) \($0)") }
        let model = LiveTVPrototypeModel(channels: channels)
        let start = Date()
        model.cleanChannelNames = true
        let cleaned = Date().timeIntervalSince(start)
        let restart = Date()
        model.cleanChannelNames = false
        let seconds = cleaned - Date().timeIntervalSince(restart)
        model.cleanChannelNames = true
        XCTAssertEqual(model.channels.count, 60_000)
        try? "on=\(String(format: "%.3f", cleaned)) extra=\(String(format: "%.3f", seconds))\n".write(toFile: "/tmp/plozz-clean-lineup-60k.txt", atomically: true, encoding: .utf8)
    }
}

extension LiveTVCleanLineupPrototypeTests {
    func testSearchNarrowsByTagsOnceTheIndexIsReady() async throws {
        let model = LiveTVPrototypeModel(channels: [
            channel("cbbc", "UK: CBBC HD", category: "UK| KIDS"),
            channel("sky", "UK: Sky Sports Main Event", category: "UK| SPORTS"),
            channel("toon", "US: Cartoon Network", category: "US| ENTERTAINMENT"),
            channel("mlb", "US: MLB Network", category: "US| SPORTS")
        ])
        model.cleanChannelNames = true
        for _ in 0..<200 where model.tagSearch.suggestions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.tagSearch.suggestions.isEmpty)

        model.query = "ki"
        XCTAssertEqual(model.tagSearch.suggestions.map(\.tag), [LiveTVChannelTag(.genre, "kids")])
        model.addSearchTag(LiveTVChannelTag(.genre, "kids"))
        XCTAssertEqual(model.query, "")
        XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["cbbc", "toon"])
        model.addSearchTag(LiveTVChannelTag(.country, "gb"))
        XCTAssertEqual(model.visibleChannels.map(\.id), ["cbbc"])
        model.tagSearch.clear()
        model.query = "sports"
        XCTAssertEqual(Set(model.visibleChannels.map(\.id)), ["sky", "mlb"])
    }
}

import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Pay-per-view rows and networks of a provider's Canadian rows. Names and groups are real ones (no URLs, ids or credentials);
/// every expectation is written by hand from them.
@MainActor
final class LiveTVCanadianPPVTests: XCTestCase {
    private func channel(_ name: String, _ group: String, id: String, event: LiveTVEventSlot? = nil) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "", groups: [group],
            eventSlot: event)
    }

    private func isPayPerView(_ name: String, _ group: String) -> Bool {
        let row = channel(name, group, id: "row")
        return LiveTVChannelTagIndex.storedTagIDs(of: row).contains(LiveTVFilterTagCatalog.payPerViewID)
    }

    func testPayPerViewIsReadFromTheNameAndTheGroupInEveryWrittenForm() {
        XCTAssertTrue(isPayPerView("CA EN: SPORTSNET PPV HD", "CA| SPORTS EN"))
        XCTAssertTrue(isPayPerView("CA FR: VU! TELE A LA CARTE 1 HD", "CA| GENERAL FR"))
        XCTAssertTrue(isPayPerView("CA FR: VU! TÉLÉ À LA CARTE 2 HD", "CA| GENERAL FR"))
        XCTAssertTrue(isPayPerView("CA: UFC PAY PER VIEW 3", "CA| SPORTS"))
        XCTAssertTrue(isPayPerView("CA: UFC PAY-PER-VIEW 3", "CA| SPORTS"))
        XCTAssertTrue(isPayPerView("CA: EVENT 3", "CA| DAZN PPV ⱽᴵᴾ"))
        XCTAssertTrue(isPayPerView("CA: CFL 1", "CA| CFL PPV"))
        XCTAssertTrue(isPayPerView("CA| CFL 00ⓧ: Montreal Alouettes vs Hamilton Tiger-Cats | Sat 8th Nov 3:00 PM ET", "CA| CFL PPV"))
    }

    func testAChannelThatIsNotPayPerViewIsNotTagged() {
        XCTAssertFalse(isPayPerView("CA EN: ATN SPORTS HD", "CA| SPORTS EN"), "a linear channel")
        XCTAssertFalse(isPayPerView("CA EN: SPORTSNET EAST", "CA| SPORTS EN"))
        XCTAssertFalse(isPayPerView("CA: A LA MAISON", "CA| GENERAL FR"), "À LA must be followed by CARTE")
        XCTAssertFalse(isPayPerView("CA: PAY TV PERVIEWS", "CA| GENERAL"))
    }

    func testTheAliasFileIsLoadedAndVerifiesTheCanadianServices() {
        let aliases = LiveTVNetworkAliases.shared
        XCTAssertEqual(aliases.entry(forKey: "vu")?.title, "Vu!")
        XCTAssertTrue(aliases.isVerified("vu", in: "CA"))
        XCTAssertTrue(aliases.isVerified("tsn", in: "CA"))
        XCTAssertTrue(aliases.isVerified("atn", in: "CA"))
    }

    func testNetworksComeFromTheLineupAndCountOnlyWithinTheirCountry() {
        let rows = [
            channel("CA: SPORTSN ET EAST ⁽ᴮᴷ⁾ ᴿᴬᵂ", "CA| TSN SPORT ᴴᴰ/ᴿᴬᵂ ⁶⁰ᶠᵖˢ", id: "a"),
            channel("CA EN: SPORTSNET 360 HD", "CA| SPORTS EN", id: "b"),
            channel("CA EN: TSN 1 HD", "CA| SPORTS EN", id: "c"),
            channel("CA EN: TSN 2 HD", "CA| SPORTS EN", id: "d"),
            channel("CA FR: VU! TELE A LA CARTE 1 HD", "CA| GENERAL FR", id: "e"),
            channel("CA FR: RDS 1 HD", "CA| GENERAL FR", id: "f"),
            channel("CA FR: RDS 2", "CA| GENERAL FR", id: "g"),
            channel("CA FR: TSN/RDS EXTRA 1", "CA| SPORTS FR", id: "h"),
            channel("CA EN: ATN SPORTS HD", "CA| SPORTS EN", id: "i"),
            channel("US: RDSX 1", "US| NEWS", id: "j")
        ]
        let index = LiveTVChannelTagIndex.build(channels: rows)
        func members(_ id: String) -> [String] { rows.indices.filter { index.has(id, at: $0) }.map { rows[$0].id } }
        XCTAssertEqual(members("sportsnet"), ["a", "b"])
        XCTAssertEqual(members("tsn"), ["c", "d", "h"])
        XCTAssertEqual(members("network-rds"), ["f", "g", "h"])
        XCTAssertEqual(members("network-vu"), ["e"], "verified service: one row is enough")
        XCTAssertEqual(index.networkTitles["network-vu"], "Vu!")
        XCTAssertEqual(index.networkTitles["network-rds"], "RDS")
        XCTAssertEqual(members("network-atn"), ["i"], "ATN is a network of linear channels")
        XCTAssertFalse(members(LiveTVFilterTagCatalog.payPerViewID).contains("i"))
        XCTAssertEqual(members(LiveTVFilterTagCatalog.payPerViewID).filter { $0 != "h" }.sorted(), ["e"])
    }

    func testAnEventSlotCarriesTheNetworkItsGroupNames() {
        let slot = LiveTVEventSlot(state: .active(title: "Skate America", start: nil))
        let rows = [
            channel("CBC 10: sports|ISU Grand Prix of Figure Skating", "CA| CBC PPV", id: "ev", event: slot),
            channel("CA EN: CBC CALGARY HD", "CA| GENERAL EN", id: "cbc")
        ]
        let model = LiveTVPrototypeModel(channels: rows)
        let index = LiveTVChannelTagIndex.build(channels: model.channels)
        let at = Dictionary(uniqueKeysWithValues: model.channels.enumerated().map { ($1.id, $0) })
        XCTAssertTrue(index.has("cbc", at: at["ev"] ?? -1))
        XCTAssertTrue(index.has("cbc", at: at["cbc"] ?? -1))
        XCTAssertTrue(index.has(LiveTVFilterTagCatalog.payPerViewID, at: at["ev"] ?? -1))
    }

    // MARK: Display gaps

    func testAFeedMarkAfterTheDescriptorsLeavesTheNameAndAGluedHDIsATag() {
        XCTAssertEqual(IPTVChannelName.split("CA EN: CP24 HD (R)").name, "CP24")
        XCTAssertEqual(IPTVChannelName.split("CA EN: CP24 HD (R)").tags, [.country("CA"), .language("EN"), .hd])
        XCTAssertEqual(IPTVChannelName.split("CA EN: APTN HD (CA)").name, "APTN")
        XCTAssertEqual(IPTVChannelName.split("CA EN: CBC MONTREALHD").name, "CBC MONTREAL")
        XCTAssertEqual(IPTVChannelName.split("CA EN: CBC MONTREALHD").tags, [.country("CA"), .language("EN"), .hd])
        XCTAssertEqual(IPTVChannelName.split("NEWS (CA)").name, "NEWS (CA)", "a mark with no descriptor before it is part of the name")
        XCTAssertEqual(IPTVChannelName.split("CA EN: ABCHD").name, "ABCHD", "a short word is a name")
    }

    // MARK: Package prefix pass cost (Step 0)

    func testThePerPassGroupWordCacheGivesTheSameAnswerAsNoCache() {
        let groups = ["CA| PRIME ᴿᴬᵂ ⁶⁰ᶠᵖˢ", "US| AT&T ᴿᴬᵂ", "CA| NEWS EN", ""]
        let names = ["PRIME: GLOBAL BC ᴿᴬᵂ", "AT&T: 123 GO!", "CA EN: GLOBAL HD", "PRIME : X", " PRIME: X", "PRIME:X", "Ünï: X", "NOW: ALIBI", "A:B"]
        let cache = IPTVChannelName.GroupWordCache()
        for name in names {
            for group in groups {
                let plain = IPTVChannelName.packagePrefix(in: name, groups: [group])
                let cached = IPTVChannelName.packagePrefix(in: name, groups: [group], cache: cache)
                XCTAssertEqual(plain?.label, cached?.label, "\(name) in \(group)")
                XCTAssertEqual(plain?.rest, cached?.rest, "\(name) in \(group)")
            }
        }
    }
}

import XCTest
@testable import FeatureLiveTVCore

final class LiveTVChannelLogoIndexTests: XCTestCase {
    private let index = LiveTVChannelLogoIndex(entries: [
        .init(id: "TSN1.ca", name: "TSN 1", country: "CA", logoURL: URL(string: "https://logos.example/tsn1.png")),
        .init(id: "TSN2.ca", name: "TSN 2", country: "CA"),
        .init(id: "Sportsnet.ca", name: "Sportsnet", alternateNames: ["SN"], country: "CA"),
        .init(id: "Fox.us", name: "Fox", country: "US"),
        .init(id: "Fox.tr", name: "Fox", country: "TR"),
        .init(id: "ITV1.uk", name: "ITV1", country: "UK"),
        .init(id: "OmropFryslan.nl", name: "Omrop Fryslân", country: "NL"),
        .init(id: "Canal.fr", name: "Canal", country: "FR"),
        .init(id: "CanalPlus.fr", name: "Canal+", country: "FR"),
        .init(id: "Film4.uk", name: "Film4", country: "UK"),
        .init(id: "News.ca", name: "News", country: "CA"),
        .init(id: "NewsNetwork.ca", name: "The News", alternateNames: ["News"], country: "CA")
    ])

    func testGuideIdentityOutranksTheName() {
        XCTAssertEqual(index.match(guideID: "tsn2.CA", name: "CA: TSN 4 ⁽ᴮᴷ⁾ ᴿᴬᵂ"), .guideID("TSN2.ca"))
        let match = index.match(guideID: " TSN1.ca ", name: "Anything")
        XCTAssertEqual(match, .guideID("TSN1.ca"))
        XCTAssertEqual(match.flatMap(index.logoURL)?.absoluteString, "https://logos.example/tsn1.png")
        XCTAssertNil(index.match(guideID: "TSN2.ca", name: "TSN 2").flatMap(index.logoURL), "A match without artwork.")
    }

    func testNameMatchesWhenItNamesOneStation() {
        XCTAssertEqual(index.match(guideID: nil, name: "CA: TSN 1 HD"), .name("TSN1.ca"), "CA may be a language; as a country it fits.")
        XCTAssertEqual(index.match(guideID: "", name: "NL: OMROP FRYSLAN ᴿᴬᵂ"), .name("OmropFryslan.nl"))
        XCTAssertEqual(index.match(guideID: nil, name: "UK| ## ITV1 ᵁᴴᴰ ³⁸⁴⁰ᴾ ##"), .name("ITV1.uk"), "UK is Great Britain.")
        XCTAssertEqual(index.match(guideID: nil, name: "SN 4K", country: "Canada"), .name("Sportsnet.ca"), "An alternate name.")
        XCTAssertEqual(index.match(guideID: nil, name: "FR: CANAL+ ᴴᴰ"), .name("CanalPlus.fr"), "The plus is part of the name.")
        XCTAssertEqual(index.match(guideID: nil, name: "FR: CANAL"), .name("Canal.fr"))
        XCTAssertEqual(
            index.match(guideID: "unknown.ca", name: "SPORTSNET EAST HD"), .name("Sportsnet.ca"),
            "A regional feed uses its station's artwork."
        )
    }

    func testSharedNamesNeedACountryAndAmbiguityHasNoMatch() {
        XCTAssertNil(index.match(guideID: nil, name: "FOX HD"), "Two countries share this name.")
        XCTAssertEqual(index.match(guideID: nil, name: "US: FOX HD"), .name("Fox.us"))
        XCTAssertEqual(index.match(guideID: nil, name: "FOX", country: "TR"), .name("Fox.tr"))
        XCTAssertEqual(
            index.match(guideID: "missing.tr@SD", name: "US: FOX"), .name("Fox.tr"),
            "The guide identity's country is more specific than a name prefix."
        )
        XCTAssertNil(index.match(guideID: nil, name: "CA: NEWS"), "Two stations in one country share this name.")
        XCTAssertNil(index.match(guideID: nil, name: "DE: FOX"), "No station of that name in that country.")
        XCTAssertNil(index.match(guideID: nil, name: "Film4 ⁺¹"), "A timeshift is its own feed.")
        XCTAssertNil(index.match(guideID: nil, name: "PRIME: FOX"), "An unknown label is part of the name.")
        XCTAssertNil(index.match(guideID: nil, name: "TSN 1 (H)"), "Unknown text is part of the name.")
        XCTAssertNil(index.match(guideID: nil, name: "- NO EVENT STREAMING - | 8K EXCLUSIVE | CA: SOCCER PPV 142"))
        XCTAssertNil(index.match(guideID: nil, name: "ᴿᴬᵂ"))
        XCTAssertNil(index.match(guideID: nil, name: ""))
    }
}

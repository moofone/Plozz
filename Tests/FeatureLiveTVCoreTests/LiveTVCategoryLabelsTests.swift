import XCTest
@testable import FeatureLiveTVCore

final class LiveTVCategoryLabelsTests: XCTestCase {
    private typealias Labels = LiveTVCategoryLabels
    private typealias Channel = (name: String, category: LiveTVChannelLabels.Category?, guideID: String?)

    /// `count` channels in `category` whose guide identities end in `origin`.
    private func channels(_ category: String, _ origin: String, _ count: Int) -> [Channel] {
        (0..<count).map { (name: "Station \($0)", category: .init(category), guideID: "station\($0).\(origin)") }
    }

    func testThePrefixIsTheGroupAndTheRestTheTitle() {
        let cases: [(name: String, group: Labels.Group, title: String?)] = [
            ("UK| SPORTS ᴴᴰ", .country("gb"), "SPORTS"),
            ("US| ESPN+ PPV", .country("us"), "ESPN+ PPV"),
            ("DE| DOCUMENTARY", .country("de"), "DOCUMENTARY"),
            ("AFR| CANAL+ VIP HD/4K", .region("africa"), "CANAL+ VIP"),
            ("ASIA| 24/7 BOLLYWOOD", .region("asia"), "24/7 BOLLYWOOD"),
            ("4K| RELAX ᵁᴴᴰ ³⁸⁴⁰ᴾ ☼", .ultraHD, "RELAX ³⁸⁴⁰ᴾ"),
            ("8K| SPORT ON AIR ⁸ᴷ", .other, "SPORT ON AIR"),
            ("BO| BOLIVIA", .country("bo"), "BOLIVIA"),
            // `AM` is also a word providers use, so it is never read as a prefix.
            ("AM| ARMENIA", .other, "AM| ARMENIA"),
            // A prefix with no supported meaning stays in the title.
            ("AR| NEWS", .other, "AR| NEWS"),
            ("TN| TAIWAN", .other, "TN| TAIWAN"),
            ("GOLD| MOVIES", .other, "GOLD| MOVIES"),
            ("Sports", .other, "Sports"),
            ("", .other, "")
        ]
        for (name, group, title) in cases {
            let labels = Labels(name: name)
            XCTAssertEqual(labels.group, group, name)
            XCTAssertEqual(labels.title, title, name)
        }
    }

    func testTheLineupSettlesAPrefixThatCouldBeACountryOrALanguage() {
        let geography = LiveTVLineupGeography(channels:
            channels("CA| SPORTS", "ca", 8) + channels("CA| NEWS", "us", 1)
                + channels("AR| NEWS", "qa", 6) + channels("AR| SPORTS", "ae", 4) + channels("AR| KIDS", "ar", 3)
                + channels("SR| SERBIA", "rs", 5) + channels("LA| PERU", "pe", 5)
                + channels("BO| BOLIVIA", "bo", 4)
        )
        let cases: [(name: String, group: Labels.Group, title: String?)] = [
            ("CA| KIDS FR", .country("ca"), "KIDS FR"),
            ("AR| MOVIES", .language("ar"), "MOVIES"),
            ("SR| SERBIA", .language("sr"), "SERBIA"),
            ("LA| COLOMBIA", .region("latin-america"), "COLOMBIA"),
            // Too few identified channels settle nothing; the title still names the country.
            ("BO| BOLIVIA", .country("bo"), "BOLIVIA"),
            ("BO| GENERAL", .other, "BO| GENERAL"),
            ("FR| ENFANTS", .country("fr"), "ENFANTS")
        ]
        for (name, group, title) in cases {
            let labels = Labels(name: name, geography: geography)
            XCTAssertEqual(labels.group, group, name)
            XCTAssertEqual(labels.title, title, name)
        }
    }

    func testAChannelTakesTheCountryItsLineupShows() {
        let geography = LiveTVLineupGeography(channels: channels("CA| SPORTS", "ca", 8) + channels("AR| NEWS", "qa", 6))
        XCTAssertEqual(LiveTVChannelLabels(name: "CA| TSN 1", geography: geography).country, "ca")
        XCTAssertEqual(LiveTVChannelLabels(name: "TSN 1", category: "CA| SPORTS", geography: geography).country, "ca")
        XCTAssertNil(LiveTVChannelLabels(name: "AR| MBC 1", geography: geography).country)
        XCTAssertNil(LiveTVChannelLabels(name: "CA| TSN 1").country)
        // The channel's own guide identity still outranks the lineup.
        XCTAssertEqual(LiveTVChannelLabels(name: "AR| TELEFE", guideID: "telefe.ar", geography: geography).country, "ar")
    }

    func testAPrefixOnTheNameIsCountedBeforeTheCategorys() {
        let named: [Channel] = (0..<6).map { (name: "CA: Station \($0)", category: .init("Sports"), guideID: "s\($0).ca") }
        XCTAssertEqual(
            LiveTVLineupGeography(channels: named).meaning(country: "ca", language: "ca"), .country("ca")
        )
        XCTAssertNil(LiveTVLineupGeography.none.meaning(country: "ca", language: "ca"))
        XCTAssertEqual(LiveTVLineupGeography.none.meaning(country: "de", language: "de"), .country("de"))
    }
}

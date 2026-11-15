import XCTest
@testable import FeatureLiveTVCore

final class LiveTVChannelLabelsTests: XCTestCase {
    private typealias Labels = LiveTVChannelLabels

    func testKindIsReadFromTheNameShapeAndCategory() {
        let cases: [(name: String, category: String?, kind: Labels.Kind)] = [
            ("UK| ★ TNT SPORTS 1 ᴴᴰ ★", "UK| SPORTS", .channel),
            ("###### DSTV VIP HD/4K ######", "AFR| DSTV VIP HD/4K", .divider),
            ("## NOW TV SPORT ##", nil, .channel),
            ("24/7: SLIDERS", nil, .loop),
            ("US: 24/7 HBO MAX 7", nil, .loop),
            ("## 24/7 COMEDY ᴿᴬᵂ ⁶⁰ᶠᵖˢ ##", "US| 24/7 ACTION/ADVENTURE", .loop),
            ("SLIDERS", "4K| 24/7 ᵁᴴᴰ ³⁸⁴⁰ᴾ", .loop),
            ("UK: BBC RADIO HUMBERSIDE ᴿᴬᵂ", nil, .radio),
            ("STUDIO 26", "NL| RADIO", .radio),
            ("NEXT | NHL DALLAS - FLORIDA | Mon 16 Nov 02:05 CET (DK) | 8K EXCLUSIVE", nil, .event),
            ("ENDED | CHARLES SCHWAB CUP | DAY 4", nil, .event),
            ("SCSU vs AIC @ Nov 14 1:00 PM :Flo College 77", "US| FLO SPORTS PPV", .event),
            ("Next Level Sports", nil, .channel),
            ("Radiohead TV", nil, .channel),
            ("Channel 24", nil, .channel)
        ]
        for (name, category, kind) in cases {
            XCTAssertEqual(Labels(name: name, category: category).kind, kind, name)
        }
    }

    func testEventSlotsStateWhetherTheyCarryAnEvent() {
        let ppv = "US| SOCCER PPV"
        let cases: [(name: String, category: String?, status: Labels.EventStatus?)] = [
            ("NEXT | NHL DALLAS - FLORIDA | Mon 16 Nov 02:05 CET (DK) | 8K EXCLUSIVE", nil, .upcoming),
            ("ENDED | AWAY VS. TRENTON | Sat 14 Nov 07:00 EST (US) | 8K EXCLUSIVE | US: NFHS PPV 4", nil, .ended),
            ("End | Dubai | all | 14-11-2026 | 06:55 (GMT) | 8K EXCLUSIVE | US: SOCCER PPV 3", nil, .ended),
            ("LIVE | Arsenal vs Chelsea | US: SOCCER PPV 1", nil, .live),
            ("- NO EVENT STREAMING - | 8K EXCLUSIVE | US: MLS PPV 1", ppv, .empty),
            ("UK: EU GAME PASS 16 - NO EVENT STREAMING -", ppv, .empty),
            ("US (MiLB 002) |  (2098-12-31 08:00:01)", ppv, .empty),
            ("NEXT |  | 8K EXCLUSIVE", nil, .upcoming),
            ("NEXT | (TBC)", nil, .empty),
            (":Milb  02", ppv, .empty),
            ("UFC 09:", ppv, .empty),
            // A slot that names an event, or only itself, states nothing.
            ("Inter Miami CF vs Charlotte FC @ Nov 7 2:30 PM :MLS  01", ppv, nil),
            ("US (ESPN+ 001) | Valladolid vs. Castellón Nov 14 7:50AM ET (2026-11-14 07:50:00)", ppv, nil),
            ("US: PEACOCK PPV 1", ppv, nil),
            // Only an event slot has a status.
            ("NOW TV: Sport", "UK| SPORTS", nil),
            ("Breaking: No Event Horizon", "UK| MOVIES", nil)
        ]
        for (name, category, status) in cases {
            XCTAssertEqual(Labels(name: name, category: category).eventStatus, status, name)
        }
    }

    func testCountryNeedsOneSupportedReading() {
        let cases: [(name: String, category: String?, guideID: String?, country: String?)] = [
            ("UK| BBC ONE", nil, nil, "gb"),
            ("US: CNN", nil, nil, "us"),
            ("BBC ONE", "UK| ENTERTAINMENT", nil, "gb"),
            // A code shared with that country's own language is the country.
            ("DE| ZDF", nil, nil, "de"),
            ("FR| TF1", nil, nil, "fr"),
            // A code shared with another country's language needs the guide identity to agree.
            ("AR| MBC 1", nil, nil, nil),
            ("CA| TSN 1", nil, nil, nil),
            ("CA| TSN 1", nil, "tsn1.ca", "ca"),
            ("TSN 1", "CA| SPORTS", "TSN1.ca", "ca"),
            ("AR| MBC 1", nil, "mbc1.ae", nil),
            // A region or a quality prefix names no country.
            ("AFR| CANAL+ VIP", nil, nil, nil),
            ("4K| RELAX", nil, nil, nil),
            ("BBC ONE", nil, "bbcone.uk", nil),
            ("TV: Shopping", nil, nil, nil)
        ]
        for (name, category, guideID, country) in cases {
            XCTAssertEqual(Labels(name: name, category: category, guideID: guideID).country, country, name)
        }
    }

    func testProviderCountryIsPreferredAndUnknownValuesAreIgnored() {
        XCTAssertEqual(Labels(name: "UK| BBC ONE", providerCountry: "Ireland").country, "ie")
        XCTAssertEqual(Labels(name: "UK| BBC ONE", providerCountry: "Atlantis").country, "gb")
        XCTAssertNil(Labels(name: "BBC ONE", providerCountry: "").country)
    }

    func testUltraHDNeedsAnUnmixedClaim() {
        let cases: [(name: String, category: String?, ultra: Bool)] = [
            ("UK| NOW TV SPORT ᵁᴴᴰ ³⁸⁴⁰ᴾ", nil, true),
            ("Sky Sports F1 4K", nil, true),
            ("Sky Sports F1 2160p", nil, true),
            ("4K| RELAX", nil, true),
            ("RELAX", "4K| RELAX ᵁᴴᴰ ³⁸⁴⁰ᴾ ☼", true),
            ("Sky Sports F1 HD", nil, false),
            ("Sky Sports F1", "AFR| DSTV VIP HD/4K", false),
            ("###### DAZN VIP HD/4K ######", nil, false),
            ("NEXT | NHL | 8K EXCLUSIVE", "8K| SPORT ON AIR ⁸ᴷ", false),
            ("4K Ultra Nature", nil, false)
        ]
        for (name, category, ultra) in cases {
            XCTAssertEqual(Labels(name: name, category: category).isUltraHD, ultra, name)
        }
    }

    func testGenreMatchesWholeWordsWithTheNameBeforeTheCategory() {
        let cases: [(name: String, category: String?, genre: Labels.Genre?)] = [
            ("UK| ★ TNT SPORTS 1 ᴴᴰ ★", nil, .sport),
            ("ꜱᴋʏ ɴᴇᴡꜱ ʀᴀᴡ", nil, .news),
            ("Sky Sports News", nil, .sport),
            ("CBeebies", nil, .kids),
            ("Film4 ⁺¹", nil, nil),
            ("US: 24/7 HBO MAX 7", nil, .movies),
            ("Nat Geo Wild", nil, nil),
            ("National Geographic", nil, .documentary),
            ("MTV Hits", nil, .music),
            ("Comedy Central (ᴴᴰ)", nil, .entertainment),
            ("BBC ONE", "UK| ENTERTAINMENT", .entertainment),
            ("BBC NEWS", "UK| ENTERTAINMENT", .news),
            // Words are never matched in part.
            ("Newsroom Transport", nil, nil),
            ("Nickel Mines TV", nil, nil),
            ("Historia", nil, nil)
        ]
        for (name, category, genre) in cases {
            XCTAssertEqual(Labels(name: name, category: category).genre, genre, name)
        }
    }

    func testUninterpretableNamesAreOrdinaryChannelsWithoutLabels() {
        for name in ["", "   ", String(repeating: "A", count: 600), "| | |", "####"] {
            let labels = Labels(name: name)
            XCTAssertEqual(labels.kind, .channel, name)
            XCTAssertNil(labels.eventStatus, name)
            XCTAssertNil(labels.country, name)
            XCTAssertNil(labels.genre, name)
            XCTAssertFalse(labels.isUltraHD, name)
        }
    }
}

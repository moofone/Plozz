import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Guide matching, round 5: explicit West / +1 feeds, UK regional feeds, an exact domestic stem over an international duplicate,
/// network plus market, and Canadian call signs. Each rule has a row it reads and a row it refuses.
@MainActor
final class LiveTVGuideMatch5Tests: XCTestCase {
    private func read(_ name: String, country: String, in guide: [String: [String]], guideID: String? = nil) -> String? {
        let row = LiveTVPrototypeChannel(
            id: "row", number: 0, name: name, category: "", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            guideID: guideID, country: country, groups: [])
        return LiveTVGuideMatcher().matching(channels: [row], guideChannels: guide, trustsGuideIDs: true).assignments[row.id]?.guideChannelID
    }

    // MARK: West and +1 feeds

    func testAWestRowReadsTheWestFeedAndNeverTheBase() {
        let guide = ["HBO.us@East": ["HBO - Eastern"], "HBO.us@West": ["HBO - Pacific"], "Cinemax.us@East": ["Cinemax"]]
        XCTAssertEqual(read("US: HBO WEST ᴿᴬᵂ", country: "US", in: guide), "HBO.us@West")
        XCTAssertNil(read("US: CINEMAX WEST HD", country: "US", in: guide), "no West feed of Cinemax: the East feed is another schedule")
    }

    func testAPlusOneRowReadsItsPlusOneFeedOnly() {
        let guide = ["GREATtv.uk@SD": ["Great! TV"], "GREATtv.uk@Plus1": ["Great! TV +1"], "More4.uk@SD": ["More4"]]
        XCTAssertEqual(read("UK: GREAT TV CHANNEL +1 ◉", country: "GB", in: guide), "GREATtv.uk@Plus1")
        XCTAssertNil(read("UK: MORE 4 +1", country: "GB", in: guide), "More4 has no +1 feed here")
    }

    func testAShiftedFeedAgreeingStationsAreNotGuessedBetween() {
        let guide = ["Discovery.us@West": ["Discovery West"], "DiscoveryLife.us@West": ["Discovery Life West"]]
        XCTAssertEqual(read("US: DISCOVERY WEST", country: "US", in: guide), "Discovery.us@West")
        XCTAssertNil(read("US: DISCOVERY LIFE EAST WEST", country: "US", in: guide))
    }

    // MARK: UK regions

    func testAUKRegionalRowReadsItsRegionAndRefusesAnotherRegion() {
        let guide = ["ITV1.uk@London": ["ITV London"], "ITV1.uk@Wales": ["ITV Wales"], "BBCOne.uk@EastMidlands": ["BBC ONE E Mid"]]
        XCTAssertEqual(read("UK: ITV LONDON", country: "GB", in: guide), "ITV1.uk@London")
        XCTAssertNil(read("UK: ITV TYNE TEES", country: "GB", in: guide), "no Tyne Tees feed")
        XCTAssertEqual(read("BBC One East Midlands", country: "GB", in: guide, guideID: "BBCOne.uk@EastMidlands"), "BBCOne.uk@EastMidlands")
    }

    // MARK: Exact domestic stem

    func testAnExactDomesticStemBeatsAnInternationalDisplayNameDuplicate() {
        let guide = ["TBS.us": ["TBS"], "TBSLatinAmerica.us": ["TBS"]]
        XCTAssertEqual(read("US: TBS HD", country: "US", in: guide), "TBS.us")
        let tied = ["TBSLatinAmerica.us": ["TBS"], "TBSEurope.us": ["TBS"]]
        XCTAssertNil(read("US: TBS HD", country: "US", in: tied), "two stations call themselves TBS and neither is the stem")
    }

    func testAMislabelledIDIsNotTrustedWhenItsLabelsShareNoWordWithTheRow() {
        let guide = ["TreehouseTV.ca@SD": ["Treehouse"], "CIVTDT.ca@SD": ["CTV Vancouver"]]
        XCTAssertNotEqual(read("CA: CTV VANCOUVER HD", country: "CA", in: guide, guideID: "TreehouseTV.ca@SD"), "TreehouseTV.ca@SD")
        XCTAssertEqual(read("CA: CTV VANCOUVER HD", country: "CA", in: guide, guideID: "CIVTDT.ca@SD"), "CIVTDT.ca@SD")
    }

    // MARK: Network plus market

    func testANetworkAndMarketReadTheOneStationThatCarriesBoth() {
        let guide = ["WLOS131.us@HD": ["ABC (WLOS) Asheville, NC HD"], "WYFF41.us@HD": ["NBC (WYFF) Greenville, SC HD"]]
        XCTAssertEqual(read("US: ABC 13 Asheville", country: "US", in: guide), "WLOS131.us@HD")
        XCTAssertNil(read("US: CBS 13 Asheville", country: "US", in: guide), "no CBS station in that market")
        XCTAssertNil(read("US: NBC LOS ANGELES NEWS", country: "US", in: ["KNBC41.us@HD": ["NBC (KNBC) Los Angeles, CA HD"]]), "a news channel is not the station")
    }

    func testAMarketWithTwoStationsOfOneNetworkIsRefused() {
        let guide = ["WXYZ71.us@HD": ["ABC (WXYZ) Springfield, MA HD"], "WABC21.us@HD": ["ABC (WABC) Springfield, IL HD"]]
        XCTAssertNil(read("US: ABC SPRINGFIELD", country: "US", in: guide))
    }

    // MARK: Canadian call signs

    func testACanadianLocalReadsItsStationByMarket() {
        let guide = ["CITVDT.ca@SD": ["Global Edmonton"], "CISADT.ca@SD": ["Global Lethbridge"]]
        XCTAssertEqual(read("CA EN: GLOBAL NEWS EDMONTON HD", country: "CA", in: guide), "CITVDT.ca@SD")
        XCTAssertNil(read("CA EN: GLOBAL NEWS CALGARY HD", country: "CA", in: guide), "no Calgary station")
    }

    // MARK: Call sign network

    func testARowNamingAnotherNetworkOnTheCallSignKeepsTheOnlyStationOfThatSign() {
        let guide = ["KBMT12.us@HD": ["ABC (KBMT) Beaumont, TX HD"], "KBMT122.us@SD": ["NBC (KBMT-DT2) Beaumont, TX"]]
        XCTAssertEqual(read("US: NBC 12 (KBMT) BEAUMONT", country: "US", in: guide), "KBMT122.us@SD")
        XCTAssertNil(read("US: CBS 12 (KBMT) BEAUMONT", country: "US", in: guide), "no CBS station of that sign")
    }

    func testAnIDThatIsAnotherStationsPlainCallSignDoesNotTakeTheNamedOne() {
        let guide = ["WBZ.us": ["CBS (WSBK) Boston, MA HD"]]
        XCTAssertNil(read("US: CBS (WSBK) BOSTON HD", country: "US", in: guide))
    }

    func testAPlatformTagInBracketsIsNotPartOfTheName() {
        let guide = ["NBCSportsBayArea.us": ["NBC Sports Bay Area"]]
        XCTAssertEqual(read("US: NBC SPORTS BAY AREA (A) ᴿᴬᵂ", country: "US", in: guide), "NBCSportsBayArea.us")
        XCTAssertNil(read("US: NBC SPORTS BAY AREA (CHICAGO)", country: "US", in: guide), "a place in brackets stays part of the name")
    }

    func testAnEastRowIsNotGivenAnotherExplicitFeed() {
        let uk = ["DiscoveryChannel.uk@UK": ["Discovery"]]
        XCTAssertNil(read("DISCOVERY EAST", country: "", in: uk), "the only Discovery is the UK feed")
        let both = uk.merging(["DiscoveryChannel.us@East": ["Discovery East"]]) { a, _ in a }
        XCTAssertEqual(read("DISCOVERY EAST", country: "", in: both), "DiscoveryChannel.us@East", "the one East feed, never the UK feed")
        XCTAssertEqual(read("US: DISCOVERY EAST HD", country: "US", in: both), "DiscoveryChannel.us@East")
    }

    func testAnExactNameOutranksAnIDThatNamesAnotherStation() {
        let guide = ["ESPN.us": ["ESPN"], "ESPNNews.us": ["ESPNews"], "FuboSportsNetwork.us": ["Fubo Sports Network"]]
        XCTAssertEqual(read("US: ESPN HD", country: "US", in: guide, guideID: "ESPNNews.us"), "ESPN.us")
        XCTAssertEqual(read("US: FUBO SPORTS", country: "US", in: guide, guideID: "FuboSportsNetwork.us"), "FuboSportsNetwork.us", "an id that extends the name stays")
        XCTAssertEqual(read("US: ESPN HD", country: "US", in: ["ESPNNews.us": ["ESPNews"]], guideID: "ESPNNews.us"), "ESPNNews.us", "no exact station to prefer: the id stays")
    }

    func testAShiftedRowWhoseIDNamesAnotherShiftedStationReadsItsOwn() {
        let guide = ["QuestRed.uk@Plus1": ["Quest Red +1"], "UGold.uk@Plus1": ["U&Gold +1"]]
        XCTAssertEqual(read("UK: QUEST RED +1 HD", country: "GB", in: guide, guideID: "UGold.uk@Plus1"), "QuestRed.uk@Plus1")
        XCTAssertNil(read("UK: QUEST RED +1 HD", country: "GB", in: ["UGold.uk@Plus1": ["U&Gold +1"]], guideID: "UGold.uk@Plus1"), "no Quest Red feed: nothing")
    }

    func testASiblingIDDoesNotServeAStationTheGuideLacks() {
        let guide = ["SkySportsF1.uk": ["SKY SPORTS F1"]]
        XCTAssertNil(read("UK ▎SKY SPORTS DARTS ᴴᴰ", country: "GB", in: guide, guideID: "SkySportsF1.uk"))
    }

    func testARowNamingPartOfTheMarketReadsTheOneStationThatHasIt() {
        let guide = ["WFLX291.us@HD": ["FOX (WFLX) West Palm Beach, FL HD"], "WTVT131.us@HD": ["FOX (WTVT) Tampa, FL HD"]]
        XCTAssertEqual(read("US: FOX 29 HD [PALM BEACH]", country: "US", in: guide), "WFLX291.us@HD")
        XCTAssertNil(read("US: FOX 29 HD [BAY]", country: "US", in: guide), "a market word shorter than five letters is not a market")
        let two = guide.merging(["WPEC121.us@HD": ["FOX (WPEC) Palm Beach Gardens, FL HD"]]) { a, _ in a }
        XCTAssertNil(read("US: FOX 29 HD [PALM BEACH]", country: "US", in: two), "two stations carry the words")
        XCTAssertNil(read("US: CBS 29 HD [PALM BEACH]", country: "US", in: guide), "no CBS station there")
    }

    func testInitialsInBracketsNameTheStationThatSpellsThemOut() {
        let guide = ["AWE.us": ["AWE HD"], "NECN.us": ["NECN"]]
        XCTAssertEqual(read("US: A WEALTH OF ENTERTAINMENT (AWE)", country: "US", in: guide), "AWE.us")
        XCTAssertEqual(read("US: NBC NEW ENGLAND CABLE NEWS (NECN) (D) ᴿᴬᵂ", country: "US", in: guide), "NECN.us")
        XCTAssertNil(read("US: ANOTHER WEALTHY PLACE (AWE)", country: "US", in: guide), "the initials do not spell the bracket")
    }

    func testAnIDQualityWordIsNotPartOfTheStationName() {
        XCTAssertEqual(read("US: MGM", country: "US", in: ["MGMHD.us@SD": ["MGM HD (USA)"]]), "MGMHD.us@SD")
        XCTAssertNil(read("US: MG", country: "US", in: ["MGMHD.us@SD": ["MGM HD (USA)"]]))
    }

    func testALowPowerCallSignAndItsFullPowerSpellingAreOneStationWhenThePlaceAgrees() {
        let low = ["WNBJLD391.us@HD": ["NBC (WNBJ-LD) Jackson, TN"]]
        XCTAssertEqual(read("TV: JACKSON, TN WNBJ NBC 6 A3 HD", country: "US", in: low), "WNBJLD391.us@HD")
        XCTAssertNil(read("TV: MEMPHIS, TN WNBJ NBC 6 A3 HD", country: "US", in: low), "another place")
        XCTAssertNil(read("TV: JACKSON, TN WNBJ CBS 6 A3 HD", country: "US", in: low), "another network")
        let both = low.merging(["WNBJ.us": ["NBC (WNBJ) Jackson, TN"]]) { a, _ in a }
        XCTAssertEqual(read("TV: JACKSON, TN WNBJ NBC 6 A3 HD", country: "US", in: both), "WNBJ.us", "the plain call sign has its own station")
        let full = ["WIFRDT1.us@SD": ["CBS (WIFR) Rockford, IL HD"]]
        XCTAssertEqual(read("US: CBS 23 (WIFR-LD) ROCKFORD HD", country: "US", in: full), "WIFRDT1.us@SD")
        XCTAssertNil(read("US: CBS 23 (WIFR-LD) CHICAGO HD", country: "US", in: full), "another place")
        XCTAssertNil(read("US: CBS 23 (WIFR-LD2) ROCKFORD HD", country: "US", in: full), "a named subchannel is not the main service")
    }

    func testARowWhoseIDLabelsShareNoWordWithItIsReadByNameOrRefused() {
        let guide = ["ESPN.us": ["US: ESPN HD"], "ESPNNews.us": ["ESPNews"], "GameTV.ca": ["GAME TV"], "TPlusE.ca": ["T+E"],
                     "History.ca": ["History Canada East"], "KPTV.us": ["US: FOX 12 (KPTV) PORTLAND HD"]]
        XCTAssertEqual(read("US: ESPNEWS HD", country: "US", in: guide, guideID: "ESPN.us"), "ESPNNews.us", "the name reaches its own station")
        XCTAssertEqual(read("US: ESPN HD", country: "US", in: guide, guideID: "ESPN.us"), "ESPN.us", "an id that matches stays")
        XCTAssertNil(read("CA: H2 CANADA HD", country: "CA", in: guide, guideID: "History.ca"), "only a generic word is shared: refused")
        XCTAssertEqual(read("US: FETV HD", country: "US", in: guide, guideID: "KPTV.us"), "KPTV.us", "one unknown word may be a short name for anything: the id stays")
        XCTAssertEqual(read("CA: T+E HD", country: "CA", in: guide.filter { $0.key != "TPlusE.ca" }.merging(["TPlusE.ca@SD": ["T+E"]]) { a, _ in a }, guideID: "GameTV.ca"), "TPlusE.ca@SD", "the name's own station is read, not the unrelated id")
        XCTAssertEqual(read("CA: T+E HD", country: "CA", in: guide, guideID: "TPlusE.ca"), "TPlusE.ca", "the id's own name holds the row's letters")
    }

    func testARowAndItsIDThatDisagreeOnTheCountryOrSubchannelRefuse() {
        let countries = ["HLN.us": ["HLN"], "HLN.ca": ["HLN"]]
        XCTAssertNil(read("US: HLN HD", country: "US", in: countries, guideID: "HLN.ca"), "the guide has the station in both countries")
        XCTAssertEqual(read("CA: HLN HD", country: "CA", in: ["HLN.ca": ["HLN"]], guideID: "HLN.ca"), "HLN.ca")
        let subchannels = ["WNBC471.us@HD": ["NBC (WNBC) New York, NY HD"], "WNBC472.us@SD": ["Cozi (WNBC-DT2) New York, NY"]]
        XCTAssertNil(read("US: WNBC HD", country: "US", in: subchannels, guideID: "WNBC472.us@SD"), "the row names the main service, the id a subchannel")
        XCTAssertEqual(read("US: WNBC HD", country: "US", in: subchannels, guideID: "WNBC471.us@HD"), "WNBC471.us@HD")
    }

    func testSeparateNumbersAreNotOneNumbersStation() {
        XCTAssertNil(read("US: 2 2 HD", country: "US", in: ["BloombergTV.us@MiddleEast": ["22"]]))
    }
}

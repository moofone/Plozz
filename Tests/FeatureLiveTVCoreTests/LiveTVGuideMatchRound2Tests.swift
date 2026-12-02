import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Guide matching, round 2: the general signals (id case, loose names, aliases from the guide's own ids, feeds shared between
/// countries, radio, event slots) with names a provider really writes plus other providers' styles. Nothing here is keyed to a
/// provider; the data tables are `LiveTVGuideStationData`.
@MainActor
final class LiveTVGuideMatchRound2Tests: XCTestCase {
    private func channel(_ id: String, _ name: String, group: String = "CA| CANADA", guideID: String? = nil, country: String? = nil, language: String? = nil) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "",
            guideID: guideID, language: language, country: country, groups: [group])
    }

    /// Station ids as a standard XMLTV carries them; display names only where noted.
    private let guide: [String: [String]] = [
        "CTVCalgary.ca": [], "ctvcalgary.ca": [], "CTVNC.ca": ["CTV News Channel"], "GlobalBC.ca": ["Global BC"],
        "CookingChannel.ca": [], "TheWeatherNetwork.ca": [], "CasaTV.ca": [], "HBO2.ca": [], "RDS.ca": [], "RDINews.ca": [],
        "ICITeleMontreal.ca": [], "Explora.ca": [], "CBCNews.ca": [], "CityTVToronto.ca": [],
        "CNN.us": [], "cnn.ar": [], "cnn.il": [], "FoxNews.us": [], "TCM.es": [], "TCM.fr": [], "BET.us": [],
        "TVO.ch": [], "ONE.mt": [], "MAVTV.us": [], "CNBC.us": [], "CNBC.uk": [], "AMC.us": [], "AMC.ca": [],
        "BBCOne.uk": ["BBC One"], "Dave.uk": []
    ]

    private func index() -> LiveTVGuideStationIndex { LiveTVGuideStationIndex(guideChannels: guide) }

    // MARK: Names

    func testNamesAreReadWithAccentsHyphensSpacesAndBracketTagsFolded() {
        let index = index()
        XCTAssertEqual(index.resolve(name: "CA FR: ICI RADIO-CANADA TÉLÉ MONTREAL HD", country: "CA"), "ICITeleMontreal.ca")
        XCTAssertEqual(index.resolve(name: "CA FR: ICI  RADIO CANADA TELE  MONTREAL", country: "CA"), "ICITeleMontreal.ca")
        XCTAssertEqual(index.resolve(name: "CA EN: HBO 2 (R)", country: "CA"), "HBO2.ca")
        XCTAssertEqual(index.resolve(name: "CA EN: HBO2 (CA)", country: "CA"), "HBO2.ca")
        XCTAssertEqual(index.resolve(name: "CA: HBO 2 [FR]", country: "CA"), "HBO2.ca")
        XCTAssertEqual(index.resolve(name: "CA FR: ICI EXPLORA HD", country: "CA"), "Explora.ca", "the brand word ici is generic")
    }

    func testOtherSeparatorStylesGiveTheSameStation() {
        let index = index()
        for name in ["CA| THE COOKING CHANNEL HD", "CA - Cooking Channel", "[CA] COOKING CHANNEL ᴴᴰ", "Cooking Channel FHD", "CA|EN| COOKING CHANNEL"] {
            XCTAssertEqual(index.resolve(name: name, country: "CA"), "CookingChannel.ca", name)
        }
        XCTAssertEqual(index.resolve(name: "CA EN: WEATHER NETWORK", country: "CA"), "TheWeatherNetwork.ca", "camel-case id read as words")
        XCTAssertEqual(index.resolve(name: "CA FR: CASA", country: "CA"), "CasaTV.ca", "tv is a generic word")
    }

    func testAliasesComeFromTheGuidesOwnIDs() {
        let index = index()
        XCTAssertEqual(index.resolve(name: "CA EN: GLOBAL VANCOUVER", country: "CA"), "GlobalBC.ca")
        XCTAssertEqual(index.resolve(name: "CA EN: CTV NEWS CHANNEL HD", country: "CA"), "CTVNC.ca")
        XCTAssertEqual(index.resolve(name: "CA: RDS 1", country: "CA"), "RDS.ca")
        XCTAssertEqual(index.resolve(name: "CA FR: ICI RDI HD", country: "CA"), "RDINews.ca")
        XCTAssertEqual(index.resolve(name: "CA EN: CTV CALGARY", country: "CA"), "CTVCalgary.ca", "same stem in two spellings: the plain id wins")
    }

    func testADisplayNameOnlyGuideIsMatchedByItsNames() {
        let index = LiveTVGuideStationIndex(guideChannels: ["ch-17": ["Comedy Central", "Comedy Central HD"], "ch-18": ["Paramount Network"]])
        XCTAssertEqual(index.resolve(name: "US| COMEDY CENTRAL 4K", country: nil), "ch-17")
        XCTAssertEqual(index.resolve(name: "PARAMOUNT NETWORK", country: nil), "ch-18")
    }

    // MARK: Shared feeds

    func testACanadianRowUsesTheUSFeedOfAnInternationalNetworkInItsLanguage() {
        let index = index()
        for name in ["CA EN: CNN HD", "CA: CNN", "CA EN: FOX NEWS HD", "CA EN: MAV TV HD", "CA: BET"] {
            XCTAssertEqual(index.resolution(name: name, country: "CA")?.method, .foreignFeed, name)
        }
        XCTAssertEqual(index.resolve(name: "CA EN: CNN HD", country: "CA"), "CNN.us", "not Argentina's or Israel's CNN")
        XCTAssertEqual(index.resolve(name: "CA: CNBC", country: "CA"), "CNBC.us", "the country's own order, US before UK")
    }

    func testAForeignFeedIsDeclinedWhenItsLanguageOrCountryIsNotShared() {
        let index = index()
        XCTAssertNil(index.resolve(name: "CA FR: BET", country: "CA"), "US feed is English")
        XCTAssertNil(index.resolve(name: "CA EN: TCM", country: "CA"), "only Spanish and French feeds exist")
        XCTAssertNil(index.resolve(name: "CA: TVO", country: "CA"), "TVO.ch is Swiss")
        XCTAssertNil(index.resolve(name: "CA: ONE", country: "CA"), "ONE.mt is Maltese")
        XCTAssertNil(index.resolve(name: "UK: CNN", country: "GB"), "the UK shares no feeds")
        XCTAssertEqual(index.resolution(name: "CA EN: AMC HD", country: "CA")?.method, .displayName, "its own feed wins over the shared one")
        XCTAssertEqual(index.resolve(name: "CA EN: AMC HD", country: "CA"), "AMC.ca")
    }

    func testARowLanguageFromTheProviderFieldDecidesWhenTheNameHasNone() {
        let index = index()
        XCTAssertEqual(index.resolve(name: "CA: BET", country: "CA", language: "EN"), "BET.us")
        XCTAssertNil(index.resolve(name: "CA: BET", country: "CA", language: "FR"))
    }

    func testAnAmbiguousNameGivesNoStation() {
        let ambiguous = LiveTVGuideStationIndex(guideChannels: ["Sport1.ca": ["Sport"], "Sport2.ca": ["Sport"], "Sport.us": []])
        XCTAssertNil(ambiguous.resolve(name: "CA: SPORT", country: "CA"), "two different Canadian stations claim it")
        XCTAssertEqual(ambiguous.resolve(name: "US: SPORT", country: "US"), "Sport.us")
    }

    // MARK: Matcher sources

    func testTheMatchSourceIsRecorded() {
        let rows = [
            channel("exact", "CA EN: CTV CALGARY", guideID: "CTVCalgary.ca"),
            channel("case", "CA EN: CTV HALIFAX", guideID: "CTVHALIFAX.CA"),
            channel("name", "CA EN: THE COOKING CHANNEL"),
            channel("foreign", "CA EN: CNN HD")
        ]
        var stations = guide
        stations["ctvhalifax.ca"] = []
        let result = LiveTVGuideMatcher().matching(channels: rows, guideChannels: stations, trustsGuideIDs: true)
        XCTAssertEqual(result.assignments["exact"]?.method, .exactID)
        XCTAssertEqual(result.assignments["case"]?.method, .idCase)
        XCTAssertEqual(result.assignments["case"]?.guideChannelID, "ctvhalifax.ca")
        XCTAssertEqual(result.assignments["name"]?.method, .displayName)
        XCTAssertEqual(result.assignments["foreign"]?.method, .foreignFeed)
        XCTAssertLessThan(LiveTVGuideMatchMethod.foreignFeed, .displayName)
        XCTAssertLessThan(LiveTVGuideMatchMethod.idCase, .exactID)
        XCTAssertGreaterThan(LiveTVGuideMatchMethod.idCase, .nativeID)
    }

    func testAnIDWithNoListingsFallsThroughToTheNameInCoverage() {
        let rows = [channel("a", "CA EN: THE COOKING CHANNEL", guideID: "Missing.ca"), channel("b", "CA EN: CASA", guideID: "CasaTV.ca")]
        let coverage = LiveTVGuideCoverage.measure(
            channels: rows, stations: ["CookingChannel.ca": [], "CasaTV.ca": [], "Missing.ca": []], stationsWithListings: ["CookingChannel.ca"])
        XCTAssertEqual(coverage.matched, 1)
        XCTAssertEqual(coverage.sources["name"], 1)
        XCTAssertEqual(coverage.unmatched.map(\.id), ["b"])
        XCTAssertEqual(coverage.providerGaps.map(\.id), ["b"], "its own station has no listings: the provider's gap")
    }

    func testCoverageSeparatesProviderGapsFromMatcherMisses() {
        let rows = [
            channel("gap", "CA EN: GLOBAL NEWS KINGSTON HD"),
            channel("miss", "CA FR: BET"),
            channel("ok", "CA EN: CNN")
        ]
        let coverage = LiveTVGuideCoverage.measure(channels: rows, stations: guide)
        XCTAssertEqual(coverage.matched, 1)
        XCTAssertEqual(coverage.sources["name-foreign-feed"], 1)
        XCTAssertEqual(Set(coverage.unmatched.map(\.id)), ["gap", "miss"])
        XCTAssertEqual(coverage.providerGaps.map(\.id), ["gap"], "BET.us exists, a rule declined it")
        XCTAssertTrue(coverage.logLine.hasSuffix("radio=0 sources=id:0,id-case:0,name:0,name-foreign-feed:1"))
        XCTAssertFalse(coverage.logLine.contains("UK:"), "countries are ISO codes")
    }

    // MARK: Radio and event slots

    func testRadioIsRecognisedBySignalAndTVBrandsAreKept() {
        for name in ["CA: Best Hits Radio 80's", "CA: CJWV Oldies 96.7 FM", "CA FR: CANAL M FM", "US: KISS 1010 AM", "FM 101.1 Rock", "NL: Sky Radio"] {
            XCTAssertTrue(LiveTVChannelKind.isRadio(name: name), name)
            XCTAssertEqual(LiveTVChannelKind.classify(name: name, groups: ["CA| GENERAL EN"]), .radio, name)
        }
        for name in ["CA FR: ICI RADIO-CANADA TÉLÉ TORONTO", "CA FR: ICI RADIO CANADA TELE VANCOUVER HD", "CA FR: ICI RADIO TELE TORONTO HD",
                     "CA EN: CTV NEWS", "US: AMC HD", "CA EN: CANAL FAMILY", "CA: FAMILY JR"] {
            XCTAssertFalse(LiveTVChannelKind.isRadio(name: name), name)
        }
    }

    func testRadioIsNotInTheLinearCountsOrTheDenominator() {
        let rows = [channel("radio", "CA: CJWV Oldies 96.7 FM"), channel("tv", "CA EN: THE COOKING CHANNEL")]
        let coverage = LiveTVGuideCoverage.measure(channels: rows, stations: guide)
        XCTAssertEqual(coverage.radio, 1)
        XCTAssertEqual(coverage.linear, 1)
        XCTAssertEqual(coverage.byCountry["CA"], .init(matched: 1, total: 1))
        XCTAssertTrue(coverage.logLine.contains(" radio=1 "))
    }

    func testNumberedLiveEventSlotsAreEventsNotLinearAndIdleOnesArePlaceholders() {
        for number in 1...6 {
            let name = "CA EN: CTV NEWS LIVE EVENTS \(number) HD"
            XCTAssertEqual(LiveTVChannelKind.classify(name: name, groups: ["CA| NEWS EN"]), .event, name)
            XCTAssertTrue(LiveTVPlaceholder.isPlaceholder(name: name, groups: ["CA| NEWS EN"], eventGroups: ["CA| NEWS EN"]), "idle: nothing shows")
        }
        XCTAssertEqual(LiveTVChannelKind.classify(name: "CA EN: CTV NEWS CHANNEL HD", groups: ["CA| NEWS EN"]), .linear)
        let coverage = LiveTVGuideCoverage.measure(
            channels: [channel("event", "CA EN: CTV NEWS LIVE EVENTS 1 HD", group: "CA| NEWS EN")], stations: guide)
        XCTAssertEqual(coverage.linear, 0, "not in the linear denominator")
    }

    // MARK: Real list (env-gated)

    private func value(_ key: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        return env[key] ?? env["TEST_RUNNER_" + key]
    }

    /// The provider list, the country-level match report and the match-pass time. Skipped unless `PLOZZ_COVERAGE_CHANNELS` (the
    /// snapshot's `channels.jsonl`) and `PLOZZ_COVERAGE_STATIONS` (one station id per line) are set; `PLOZZ_COVERAGE_REPORT` receives it.
    func testRealListMatchReport() throws {
        guard let channelsPath = value("PLOZZ_COVERAGE_CHANNELS"), let stationsPath = value("PLOZZ_COVERAGE_STATIONS") else {
            throw XCTSkip("Set PLOZZ_COVERAGE_CHANNELS and PLOZZ_COVERAGE_STATIONS to measure a real list.")
        }
        var rows: [LiveTVPrototypeChannel] = []
        for line in try String(contentsOfFile: channelsPath, encoding: .utf8).split(separator: "\n") {
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = object["stableID"] as? String, let name = object["name"] as? String else { continue }
            let groups = object["groups"] as? [String] ?? []
            rows.append(LiveTVPrototypeChannel(
                id: id, number: 0, name: name, category: groups.first ?? "", symbol: "tv", accent: 0, source: .iptv, tagline: "",
                guideID: object["epgID"] as? String, groups: groups))
        }
        var stations: [String: [String]] = [:]
        for id in try String(contentsOfFile: stationsPath, encoding: .utf8).split(separator: "\n") { stations[String(id)] = [] }
        let kept = LiveTVLineupFilter.apply(.standard, to: rows).kept
        let coverage = LiveTVGuideCoverage.measure(channels: kept, stations: stations, stationsWithListings: Set(stations.keys))
        var report = [coverage.logLine]
        report.append("providerGaps\t\(coverage.providerGaps.count)\tmatcherMisses\t\(coverage.unmatched.count - coverage.providerGaps.count)")
        // The match pass alone over every row of the list: median of five.
        var timings: [Double] = []
        for _ in 0..<5 {
            let start = Date()
            _ = LiveTVGuideMatcher().matching(channels: rows, guideChannels: stations, trustsGuideIDs: true)
            timings.append(Date().timeIntervalSince(start) * 1000)
        }
        report.append("matchPassMs\trows=\(rows.count)\tmedian=\(timings.sorted()[2])\tall=\(timings.map { Int($0) })")
        // Where the pass spends its time: the lineup classifier and the name split are shared with the old rule, the index is
        // built once, and the name lookups are the new part.
        func median(_ body: () -> Void) -> Double {
            var values: [Double] = []
            for _ in 0..<5 { let start = Date(); body(); values.append(Date().timeIntervalSince(start) * 1000) }
            return values.sorted()[2]
        }
        var placed = LiveTVLineupClassifier()
        let classifierMs = median { var classifier = LiveTVLineupClassifier(); for row in rows { _ = classifier.placement(of: row) }; placed = classifier }
        _ = placed
        let splitMs = median { for row in rows { _ = IPTVChannelName.split(row.guideName ?? row.name) } }
        var built: LiveTVGuideStationIndex?
        let indexMs = median { built = LiveTVGuideStationIndex(guideChannels: stations) }
        let lookups = rows.map { $0.guideName ?? $0.name }
        let lookupMs = median { for name in lookups { _ = built?.resolution(name: name, country: "CA") } }
        report.append("components(ms, median of 5, \(rows.count) rows)\tclassifier=\(Int(classifierMs))\tsplit=\(Int(splitMs))\tindexBuild=\(Int(indexMs))\tnameLookups=\(Int(lookupMs))")
        let gaps = Set(coverage.providerGaps.map(\.id))
        var classifier = LiveTVLineupClassifier()
        for channel in coverage.unmatched {
            guard case .country(let code) = classifier.placement(of: channel) else { continue }
            report.append("\(gaps.contains(channel.id) ? "gap" : "miss")\t\(code)\t\(channel.name)\t\(channel.guideID ?? "-")")
        }
        if let out = value("PLOZZ_COVERAGE_REPORT") { try report.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
        XCTAssertGreaterThan(coverage.matched, 0)
    }

    /// Hides every tvg-id of the iptv-org playlist (its ids are authoritative) and measures the name matcher against them:
    /// `PLOZZ_IPTVORG_M3U` is the snapshot's `index.nourl.m3u`.
    func testIPTVOrgNameMatcherPrecisionWithTheIDHidden() throws {
        guard let path = value("PLOZZ_IPTVORG_M3U") else { throw XCTSkip("Set PLOZZ_IPTVORG_M3U to measure the name matcher.") }
        var stations: [String: [String]] = [:]
        var rows: [(expected: String, name: String, country: String?)] = []
        var pendingID: String?
        var pendingName: String?
        for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
            if line.hasPrefix("#EXTINF") {
                guard let idRange = line.range(of: #"tvg-id="([^"]*)""#, options: .regularExpression),
                      let comma = line.lastIndex(of: ",") else { pendingID = nil; continue }
                pendingID = String(line[idRange].dropFirst(8).dropLast())
                pendingName = String(line[line.index(after: comma)...])
            } else if let id = pendingID, let name = pendingName, !id.isEmpty {
                let base = id.split(separator: "@").first.map(String.init) ?? id
                let suffix = base.split(separator: ".").last.map { String($0.prefix(2)).uppercased() }
                stations[id, default: []].append(name)
                rows.append((id, name, suffix == "UK" ? "GB" : suffix))
                pendingID = nil
            }
        }
        let index = LiveTVGuideStationIndex(guideChannels: stations)
        var matched = 0, correct = 0
        let start = Date()
        for row in rows {
            guard let found = index.resolve(name: row.name, country: row.country) else { continue }
            matched += 1
            let expectedBase = row.expected.split(separator: "@").first.map(String.init)
            if found == row.expected || found.split(separator: "@").first.map(String.init) == expectedBase { correct += 1 }
        }
        let elapsed = Date().timeIntervalSince(start) * 1000
        let line = "iptvOrgNameMatcher rows=\(rows.count) matched=\(matched) correct=\(correct) precision=\(Double(correct) / Double(max(matched, 1))) recall=\(Double(correct) / Double(max(rows.count, 1))) passMs=\(elapsed)"
        if let out = value("PLOZZ_COVERAGE_REPORT") { try line.write(toFile: out + ".iptvorg", atomically: true, encoding: .utf8) }
        XCTAssertGreaterThan(Double(correct) / Double(max(matched, 1)), 0.9, line)
    }
}

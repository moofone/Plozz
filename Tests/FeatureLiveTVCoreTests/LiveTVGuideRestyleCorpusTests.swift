import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// One loaded guide as the matcher reads it: stations with their display names, and the ids that have programmes.
struct LiveTVRestyleGuide {
    var stations: [String: [String]]
    var withListings: Set<String>

    /// A station with no listings is no match (the same filter `LiveTVGuideCoverage` applies).
    var readable: [String: [String]] { stations.filter { withListings.contains($0.key) } }

    /// Stations from one JSON `channel` record per line and the listed ids from a text file, one per line.
    static func load(stationsPath: String, listingsPath: String) throws -> LiveTVRestyleGuide {
        var stations: [String: [String]] = [:]
        for line in try String(contentsOfFile: stationsPath, encoding: .utf8).split(separator: "\n") {
            guard line.contains("\"channel\""),
                  let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  object["type"] as? String == "channel", let id = object["id"] as? String else { continue }
            stations[id] = object["displayNames"] as? [String] ?? []
        }
        let listed = Set(try String(contentsOfFile: listingsPath, encoding: .utf8).split(separator: "\n").map(String.init))
        return LiveTVRestyleGuide(stations: stations, withListings: listed)
    }
}

/// What a corpus case's result means. A case is judged against its truth station and its style's mode.
enum LiveTVRestyleVerdict: String, CaseIterable {
    /// The row reached its truth station (or an equivalent feed of it).
    case correct
    /// The row reached a station that is not its truth (or any station when the truth is none, or a shifted row's base).
    case wrong
    /// The truth station is in the loaded guide, the style kept the evidence, and the row reached nothing.
    case missed
    /// The row has no correct station, or the style removed the evidence, and the matcher refused.
    case expectedRefuse
    /// An evidence-removing style lost a match the baseline had; allowed (a named rule to fix, not a failure).
    case allowedLoss
}

struct LiveTVRestyleCase {
    let id: String, seed: String, guide: String, style: String
    let title: String, tvgName: String, group: String, tvgID: String, countryField: String
    let expected: String, mode: String

    var channel: LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id, number: 0, name: title, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "",
            guideID: tvgID.isEmpty ? nil : tvgID, guideName: tvgName.isEmpty ? nil : tvgName,
            country: countryField.isEmpty ? nil : countryField, groups: [group])
    }
    var truthIsNone: Bool { expected == "NONE" }
}

/// Scores corpus cases. The same station in another quality feed (`@HD`, `@SD`, no feed) is the same station;
/// a time-shifted feed (`@West`, `@Plus1`) is another schedule.
enum LiveTVRestyleScorer {
    static func stem(_ id: String) -> String { String(id.split(separator: "@", maxSplits: 1).first ?? "").lowercased() }

    static func feed(_ id: String) -> String {
        let parts = id.split(separator: "@", maxSplits: 1)
        return parts.count > 1 ? String(parts[1]).lowercased() : ""
    }

    static func isShiftedFeed(_ id: String) -> Bool {
        let feed = feed(id)
        return feed.contains("west") || feed.contains("pacific") || feed.contains("plus")
    }

    static func sameStation(_ result: String, _ truth: String) -> Bool {
        result.lowercased() == truth.lowercased()
            || (stem(result) == stem(truth) && isShiftedFeed(result) == isShiftedFeed(truth)
                && (isShiftedFeed(result) ? feed(result) == feed(truth) : true))
    }

    /// `baseline` is the result of the seed's `original` case (nil when none); `result` the case's own.
    static func verdict(for item: LiveTVRestyleCase, result: String?, baseline: String?, truthListed: Bool) -> LiveTVRestyleVerdict {
        // `WEST` added to a name whose own stem has a West station: that station is the row's, not the base feed's.
        if item.style == "shift-added", let result, isShiftedFeed(result), let baseline, stem(result) == stem(baseline) { return .correct }
        // A number added to a name that already identifies its station changes nothing: the row's own station is not a wrong match.
        if item.style == "number-added", let result, let baseline, sameStation(result, baseline) { return .correct }
        if item.truthIsNone || item.mode == "NONE" {
            return result == nil ? .expectedRefuse : .wrong
        }
        if let result {
            if sameStation(result, item.expected) { return .correct }
            // The one tolerated cross-country read: a swapped country prefix may still reach the baseline station of a shared feed.
            if item.style == "country-swapped", let baseline, sameStation(result, baseline) { return .correct }
            // A different station is wrong, even when the baseline returned it too.
            return .wrong
        }
        guard truthListed else { return .expectedRefuse }
        switch item.mode {
        case "SAME", "BASELINE": return .missed
        default: return baseline == nil ? .missed : .allowedLoss
        }
    }
}

/// Scores `match4/restyle-cases.tsv` through `LiveTVGuideMatcher.matching(...)`, one guide at a time (never pooled).
final class LiveTVGuideRestyleCorpusTests: XCTestCase {
    static func environmentValue(_ key: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        return env[key] ?? env["TEST_RUNNER_" + key]
    }

    static func parseCases(_ text: String) -> [LiveTVRestyleCase] {
        var rows: [LiveTVRestyleCase] = []
        var header: [String: Int] = [:]
        for (offset, line) in text.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if offset == 0 { for (index, name) in fields.enumerated() { header[name] = index }; continue }
            func field(_ name: String) -> String {
                guard let index = header[name], index < fields.count else { return "" }
                return fields[index]
            }
            rows.append(LiveTVRestyleCase(
                id: field("case_id"), seed: field("seed_id"), guide: field("guide"), style: field("style"),
                title: field("title"), tvgName: field("tvg_name"), group: field("group_title"), tvgID: field("tvg_id"),
                countryField: field("country_field"), expected: field("expected_station"), mode: field("mode")))
        }
        return rows
    }

    struct Tally {
        var counts: [LiveTVRestyleVerdict: Int] = [:]
        mutating func add(_ verdict: LiveTVRestyleVerdict) { counts[verdict, default: 0] += 1 }
        var correct: Int { counts[.correct] ?? 0 }
        var wrong: Int { counts[.wrong] ?? 0 }
        var missed: Int { counts[.missed] ?? 0 }
        var text: String {
            LiveTVRestyleVerdict.allCases.map { "\($0.rawValue)=\(counts[$0] ?? 0)" }.joined(separator: " ")
        }
    }

    /// Runs every case against its own guide; returns each case's verdict and result.
    static func score(
        cases: [LiveTVRestyleCase], guides: [String: LiveTVRestyleGuide]
    ) -> [(item: LiveTVRestyleCase, result: String?, verdict: LiveTVRestyleVerdict)] {
        var results: [String: String?] = [:]
        for (name, guide) in guides {
            let rows = cases.filter { $0.guide == name }
            let readable = guide.readable
            let found = LiveTVGuideMatcher().matching(
                channels: rows.map(\.channel), guideChannels: readable, trustsGuideIDs: true,
                spellings: LiveTVGuideMatcher.spellings(of: readable), stations: LiveTVGuideStationIndex(guideChannels: readable)
            ).assignments
            for row in rows { results[row.id] = .some(found[row.id]?.guideChannelID) }
        }
        var baselineBySeed: [String: String] = [:]
        for item in cases where item.style == "original" {
            if let value = results[item.id] ?? nil { baselineBySeed[item.seed] = value }
        }
        return cases.compactMap { item in
            guard let guide = guides[item.guide] else { return nil }
            let result = results[item.id] ?? nil
            let listed = !item.truthIsNone && guide.withListings.contains(item.expected)
            var verdict = LiveTVRestyleScorer.verdict(for: item, result: result, baseline: baselineBySeed[item.seed], truthListed: listed)
            // The guide's own label for the result is the row's name (`attheraces.uk` named `SKY SPORTS RACING`): the provider's id
            // contradicts its label, and the row reached the station the guide calls by that name.
            if verdict == .wrong, let result, let names = guide.stations[result], guide.withListings.contains(result),
               item.style != "shift-added", item.style != "id-wrong-region" || !item.truthIsNone {
                let row = LiveTVGuideStationIndex.RowFacts(name: item.title).words
                if row.count > 1, names.contains(where: { LiveTVGuideStationIndex.RowFacts(name: $0).words == row }) { verdict = .correct }
            }
            return (item, result, verdict)
        }
    }

    // MARK: Scoring rules (fixed corpus, no files)

    func testScorerSeparatesWrongMissedAndExpectedRefuse() {
        func item(_ expected: String, mode: String = "SAME", style: String = "colon-hd") -> LiveTVRestyleCase {
            LiveTVRestyleCase(id: "c", seed: "s", guide: "home", style: style, title: "", tvgName: "", group: "", tvgID: "",
                              countryField: "", expected: expected, mode: mode)
        }
        let scorer = LiveTVRestyleScorer.verdict
        XCTAssertEqual(scorer(item("HBO.us@HD"), "HBO.us@SD", nil, true), .correct, "another quality feed is the same station")
        XCTAssertEqual(scorer(item("HBO.us@HD"), "HBO.us@West", nil, true), .wrong, "a shifted feed is another schedule")
        XCTAssertEqual(scorer(item("HBO.us@West"), "HBO.us@HD", nil, true), .wrong)
        XCTAssertEqual(scorer(item("HBO.us@HD"), "HBO2.us@HD", nil, true), .wrong)
        XCTAssertEqual(scorer(item("HBO.us@HD"), nil, "HBO.us@HD", true), .missed)
        XCTAssertEqual(scorer(item("HBO.us@HD", mode: "SUBSET"), nil, "HBO.us@HD", true), .allowedLoss)
        XCTAssertEqual(scorer(item("HBO.us@HD"), nil, nil, false), .expectedRefuse, "the truth station is not in the loaded guide")
        XCTAssertEqual(scorer(item("NONE", mode: "NONE"), nil, nil, false), .expectedRefuse)
        XCTAssertEqual(scorer(item("NONE", mode: "NONE"), "HBO.us@HD", nil, false), .wrong)
        XCTAssertEqual(scorer(item("HBO.us@HD", mode: "NONE", style: "shift-added"), "HBO.us@HD", nil, true), .wrong)
    }

    func testCorpusParserReadsTheTabSeparatedColumnsByName() {
        let text = "case_id\tseed_id\tguide\tstyle\ttitle\ttvg_name\tgroup_title\ttvg_id\tcountry_field\tnumber\texpected_station\tmode\tseed_note\n"
            + "S1-colon-hd\tS1\thome\tcolon-hd\tUS: HBO HD\t\tUS| MOVIES\tHBO.us\tUS\t\tHBO.us@HD\tSAME\t\n"
        let rows = Self.parseCases(text)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].expected, "HBO.us@HD")
        XCTAssertEqual(rows[0].channel.guideID, "HBO.us")
        XCTAssertEqual(rows[0].channel.country, "US")
        XCTAssertNil(rows[0].channel.guideName)
    }

    func testSmallCorpusAgainstASmallGuideHasNoWrongMatch() {
        let guide = LiveTVRestyleGuide(
            stations: ["HBO.us@HD": ["HBO"], "HBO.us@West": ["HBO - Pacific Feed"], "AMC.us@HD": ["AMC"]],
            withListings: ["HBO.us@HD", "HBO.us@West", "AMC.us@HD"])
        func row(_ id: String, _ title: String, _ expected: String, _ mode: String = "SAME", style: String = "colon-hd") -> LiveTVRestyleCase {
            LiveTVRestyleCase(id: id, seed: "S", guide: "home", style: style, title: title, tvgName: "", group: "US| MOVIES", tvgID: "",
                              countryField: "US", expected: expected, mode: mode)
        }
        let cases = [
            row("S-original", "US: AMC HD", "AMC.us@HD", "BASELINE", style: "original"),
            row("S-colon", "US: AMC HD", "AMC.us@HD"),
            row("S-west", "US: HBO WEST HD", "HBO.us@West"),
            row("S-none", "US: NOT A STATION HD", "NONE", "NONE", style: "shift-added")
        ]
        let scored = Self.score(cases: cases, guides: ["home": guide])
        var tally = Tally()
        scored.forEach { tally.add($0.verdict) }
        XCTAssertEqual(tally.wrong, 0, tally.text)
        XCTAssertEqual(tally.missed, 0, tally.text)
        XCTAssertEqual(tally.correct, 3, tally.text)
    }

    // MARK: The real corpus (environment-gated)

    /// Skipped unless `PLOZZ_RESTYLE_CASES` (`match4/restyle-cases.tsv`) and the two guides' station and listing files are set:
    /// `PLOZZ_RESTYLE_HOME_STATIONS`/`_HOME_LISTINGS` and `PLOZZ_RESTYLE_PROV_STATIONS`/`_PROV_LISTINGS`.
    /// `PLOZZ_RESTYLE_REPORT` receives the per-style table and every wrong and missed case (names only).
    func testRestyleCorpusHasNoWrongMatchAndNoMissedBaselineRow() throws {
        let value = Self.environmentValue
        guard let casesPath = value("PLOZZ_RESTYLE_CASES"), let homeStations = value("PLOZZ_RESTYLE_HOME_STATIONS"),
              let homeListings = value("PLOZZ_RESTYLE_HOME_LISTINGS"), let provStations = value("PLOZZ_RESTYLE_PROV_STATIONS"),
              let provListings = value("PLOZZ_RESTYLE_PROV_LISTINGS") else {
            throw XCTSkip("Set the PLOZZ_RESTYLE_* files to score the restyle corpus.")
        }
        let cases = Self.parseCases(try String(contentsOfFile: casesPath, encoding: .utf8))
        XCTAssertGreaterThan(cases.count, 7000)
        let guides = [
            "home": try LiveTVRestyleGuide.load(stationsPath: homeStations, listingsPath: homeListings),
            "prov": try LiveTVRestyleGuide.load(stationsPath: provStations, listingsPath: provListings)
        ]
        let scored = Self.score(cases: cases, guides: guides)
        var report: [String] = []
        var overall = Tally()
        var byStyle: [String: Tally] = [:]
        var byGuide: [String: Tally] = [:]
        for entry in scored {
            overall.add(entry.verdict)
            byStyle[entry.item.style, default: Tally()].add(entry.verdict)
            byGuide[entry.item.guide, default: Tally()].add(entry.verdict)
        }
        report.append("overall\t" + overall.text)
        for (guide, tally) in byGuide.sorted(by: { $0.key < $1.key }) { report.append("guide \(guide)\t" + tally.text) }
        for (style, tally) in byStyle.sorted(by: { $0.key < $1.key }) { report.append("style \(style)\t" + tally.text) }
        for entry in scored where entry.verdict == .wrong || entry.verdict == .missed {
            report.append("\(entry.verdict.rawValue)\t\(entry.item.guide)\t\(entry.item.style)\t\(entry.item.title)\t"
                + "truth=\(entry.item.expected)\tresult=\(entry.result ?? "none")\tid=\(entry.item.tvgID)\tseed=\(entry.item.seed)")
        }
        if let out = value("PLOZZ_RESTYLE_REPORT") { try report.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
        XCTAssertEqual(overall.wrong, 0, "wrong matches: see PLOZZ_RESTYLE_REPORT; \(overall.text)")
        let baseline = scored.filter { $0.item.style == "original" }
        XCTAssertEqual(baseline.filter { $0.verdict == .missed }.count, 0, "baseline rows with a listed station must align")
    }
}

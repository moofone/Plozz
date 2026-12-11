#if DEBUG
import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class IPTVOrgRealDataReportTests: XCTestCase {
    func testRealDataCoverageGainAndCountryNonRegression() throws {
        let environment = ProcessInfo.processInfo.environment
        func value(_ name: String) -> String? { environment[name] ?? environment["TEST_RUNNER_" + name] }
        guard let lineupPath = value("PLOZZ_COVERAGE_CHANNELS"), let guidePath = value("PLOZZ_GUIDE_JSONL") else {
            throw XCTSkip("Set PLOZZ_COVERAGE_CHANNELS and PLOZZ_GUIDE_JSONL for the real provider snapshot report.")
        }
        var channels: [LiveTVPrototypeChannel] = []
        for line in try String(contentsOfFile: lineupPath, encoding: .utf8).split(separator: "\n") {
            guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = row["stableID"] as? String, let name = row["name"] as? String else { continue }
            let groups = row["groups"] as? [String] ?? []
            channels.append(.init(id: id, number: 0, name: name, category: groups.first ?? "", symbol: "tv",
                                  accent: 0, source: .iptv, tagline: "", guideID: row["epgID"] as? String, groups: groups))
        }
        var stations: [String: [String]] = [:], listed = Set<String>()
        for line in try String(contentsOfFile: guidePath, encoding: .utf8).split(separator: "\n") {
            guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if row["type"] as? String == "channel", let id = row["id"] as? String {
                stations[id] = row["displayNames"] as? [String] ?? []
            } else if row["type"] as? String == "programme", let id = row["channel"] as? String { listed.insert(id) }
        }
        let kept = LiveTVLineupFilter.apply(.standard, to: channels).kept
        let old = IPTVOrgStationDirectory(stations: [])
        let baseline = LiveTVGuideCoverage.measure(channels: kept, stations: stations, stationsWithListings: listed, stationDirectory: old)
        let current = LiveTVGuideCoverage.measure(channels: kept, stations: stations, stationsWithListings: listed)
        let usGain = (current.byCountry["US"]?.matched ?? 0) - (baseline.byCountry["US"]?.matched ?? 0)
        XCTAssertGreaterThan(usGain, 0, "Snapshot rules should add verified US coverage over the previous matcher")
        for country in ["CA", "GB"] {
            XCTAssertGreaterThanOrEqual(current.byCountry[country]?.matched ?? 0, baseline.byCountry[country]?.matched ?? 0,
                                        "Bundled identity must not reduce existing \(country) matches")
        }
        var countryClassifier = LiveTVLineupClassifier()
        let usRows = current.linearRows.filter { row in
            if case .country(let code) = countryClassifier.placement(of: row), code == "US" { return true }
            return false
        }
        let identifiedWithoutGuide = usRows.compactMap { row -> IPTVOrgStationDirectory.Station? in
            guard let id = IPTVOrgStationDirectory.shared.stationID(for: row),
                  !stations.keys.contains(where: { $0.caseInsensitiveCompare(id.channelID) == .orderedSame }) else { return nil }
            return IPTVOrgStationDirectory.shared.station(for: id)
        }
        let recommendations = Dictionary(identifiedWithoutGuide.flatMap { $0.guides.keys }.map { ($0, 1) },
                                         uniquingKeysWith: +).sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        var report = ["baseline \(baseline.logLine)", "after \(current.logLine)", "US gain \(usGain)",
                      "identified without guide station \(identifiedWithoutGuide.count)",
                      "recognized guide recommendations (station counts) \(recommendations)"]
        if let output = value("PLOZZ_COVERAGE_REPORT") {
            try report.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
        }
        XCTAssertGreaterThan(current.matched, baseline.matched)
    }
}
#endif

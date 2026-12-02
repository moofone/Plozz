import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Measures a real lineup against two guides, per guide and never pooled: the provider's guide first, then the extra guide for
/// the rows the provider's guide has no listings for (the pipeline `LiveTVGuideCoverage.measure` runs). Names only.
final class LiveTVGuideAlignmentReportTests: XCTestCase {
    /// Skipped unless `PLOZZ_ALIGN_CHANNELS` (`channels.jsonl`), `PLOZZ_ALIGN_PROV_STATIONS`/`_PROV_LISTINGS` and
    /// `PLOZZ_ALIGN_HOME_STATIONS`/`_HOME_LISTINGS` are set. `PLOZZ_ALIGN_REPORT` receives one line per linear row:
    /// country, status, guide, station, name, group, the provider's own guide id.
    func testLinearRowAlignmentPerCountry() throws {
        let value = LiveTVGuideRestyleCorpusTests.environmentValue
        guard let channelsPath = value("PLOZZ_ALIGN_CHANNELS"), let provStations = value("PLOZZ_ALIGN_PROV_STATIONS"),
              let provListings = value("PLOZZ_ALIGN_PROV_LISTINGS"), let homeStations = value("PLOZZ_ALIGN_HOME_STATIONS"),
              let homeListings = value("PLOZZ_ALIGN_HOME_LISTINGS") else {
            throw XCTSkip("Set the PLOZZ_ALIGN_* files to measure a real lineup.")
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
        let kept = LiveTVLineupFilter.apply(.standard, to: rows).kept
        let provider = try LiveTVRestyleGuide.load(stationsPath: provStations, listingsPath: provListings)
        let home = try LiveTVRestyleGuide.load(stationsPath: homeStations, listingsPath: homeListings)
        let coverage = LiveTVGuideCoverage.measure(
            channels: kept, stations: provider.stations, stationsWithListings: provider.withListings,
            extraStations: home.stations, extraStationsWithListings: home.withListings)
        let linear = coverage.linearRows
        let providerReadable = provider.readable
        let homeReadable = home.readable
        func matchPass() -> (provider: [String: LiveTVGuideMatch], home: [String: LiveTVGuideMatch]) {
            let providerAssignments = LiveTVGuideMatcher().matching(
                channels: linear, guideChannels: providerReadable, trustsGuideIDs: true).assignments
            let gaps = linear.filter { providerAssignments[$0.id] == nil }
            let homeAssignments = LiveTVGuideMatcher().matching(
                channels: gaps, guideChannels: homeReadable, trustsGuideIDs: true).assignments
            return (providerAssignments, homeAssignments)
        }
        // The whole pass (indexes included), five times; the median is the number to compare between builds.
        var times: [Double] = []
        var pass = matchPass()
        for _ in 0..<5 {
            let start = Date()
            pass = matchPass()
            times.append(Date().timeIntervalSince(start) * 1000)
        }
        times.sort()
        let providerAssignments = pass.provider, homeAssignments = pass.home
        var classifier = LiveTVLineupClassifier()
        var lines: [String] = ["country\tstatus\tguide\tstation\tname\tgroup\tprovider_guide_id"]
        var counts: [String: (matched: Int, total: Int)] = [:]
        for channel in linear {
            var country = "?"
            if case .country(let code) = classifier.placement(of: channel) { country = code }
            let status: String, guide: String, station: String
            if let found = providerAssignments[channel.id] { status = "matched"; guide = "provider"; station = found.guideChannelID }
            else if let found = homeAssignments[channel.id] { status = "matched"; guide = "extra"; station = found.guideChannelID }
            else { status = "unmatched"; guide = ""; station = "" }
            var count = counts[country] ?? (0, 0)
            count.total += 1
            if status == "matched" { count.matched += 1 }
            counts[country] = count
            lines.append([country, status, guide, station, channel.name, channel.categories.first ?? "", channel.guideID ?? ""]
                .map { $0.replacingOccurrences(of: "\t", with: " ") }.joined(separator: "\t"))
        }
        let summary = "linear=\(linear.count) matched=\(counts.values.map(\.matched).reduce(0, +)) "
            + ["US", "CA", "GB"].map { "\($0):\(counts[$0]?.matched ?? 0)/\(counts[$0]?.total ?? 0)" }.joined(separator: " ")
        lines.insert("# " + summary + " matchPassMs median=\(Int(times[2])) all=\(times.map { Int($0) })", at: 0)
        if let out = value("PLOZZ_ALIGN_REPORT") { try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
        XCTAssertGreaterThan(linear.count, 0)
    }
}

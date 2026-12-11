#if DEBUG
import Foundation
import FoundationXML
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
        if let corpus = value("PLOZZ_IPTV_ORG_CORPUS") {
            var extra: [String: [String]] = [:], extraListed = Set<String>()
            let guideFiles = ["i.mjh.nz_Plex_us.xml.gz", "i.mjh.nz_PlutoTV_us.xml.gz",
                              "i.mjh.nz_SamsungTVPlus_us.xml.gz", "kanya_us.xml.gz",
                              "epgshare01.online_epgshare01_epg_ripper_US2.xml.gz",
                              "epgshare01.online_epgshare01_epg_ripper_PLEX1.xml.gz"]
            for filename in guideFiles {
                let url = URL(fileURLWithPath: corpus).appendingPathComponent(filename)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
                process.arguments = ["-dc", url.path]
                let pipe = Pipe(); process.standardOutput = pipe
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0, "Could not decompress local corpus guide \(filename)")
                let parser = XMLTVStationCollector()
                let xml = XMLParser(data: data); xml.delegate = parser
                XCTAssertTrue(xml.parse(), "Could not parse local corpus guide \(filename)")
                extra.merge(parser.stations) { first, _ in first }
                extraListed.formUnion(parser.listed)
            }
            let supplemented = LiveTVGuideCoverage.measure(
                channels: kept, stations: stations, stationsWithListings: listed,
                extraStations: extra, extraStationsWithListings: extraListed
            )
            for country in ["US", "CA", "GB"] {
                XCTAssertGreaterThanOrEqual(supplemented.byCountry[country]?.matched ?? 0,
                                            current.byCountry[country]?.matched ?? 0,
                                            "Additional local XMLTV sources must not lower \(country) coverage")
            }
            report.append("with public corpus \(supplemented.logLine)")
            report.append("public corpus incremental matches by country " + ["US", "CA", "GB"].map { code in
                let gain = (supplemented.byCountry[code]?.matched ?? 0) - (current.byCountry[code]?.matched ?? 0)
                return "\(code):+\(gain)"
            }.joined(separator: ","))
            XCTAssertFalse(extra.isEmpty, "The configured public corpus must parse at least one station")
        }
        if let output = value("PLOZZ_COVERAGE_REPORT") {
            try report.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
        }
        XCTAssertGreaterThan(current.matched, baseline.matched)
    }
}

private final class XMLTVStationCollector: NSObject, XMLParserDelegate {
    private var channelID: String?
    private var displayName = ""
    private var names: [String] = []
    private var captureName = false
    var stations: [String: [String]] = [:]
    var listed = Set<String>()

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if name == "channel" { channelID = attributes["id"]; names = [] }
        else if name == "programme", let id = attributes["channel"] { listed.insert(id) }
        else if name == "display-name", channelID != nil { displayName = ""; captureName = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if captureName { displayName += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name == "display-name", captureName {
            let value = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { names.append(value) }
            captureName = false
        } else if name == "channel", let id = channelID {
            stations[id] = names; channelID = nil
        }
    }
}
#endif

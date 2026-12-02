import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// The cost the package prefix adds to a guide match pass over a provider snapshot (`channels.jsonl`, one JSON row per line with
/// `name` and `groups`). Skipped unless `PLOZZ_SNAPSHOT_CHANNELS` is set (as `TEST_RUNNER_PLOZZ_SNAPSHOT_CHANNELS`).
/// `PACKAGEPREFIX …` lines are appended to the file named by `PLOZZ_PACKAGE_PREFIX_REPORT`.
///
/// Same process, same rows, median of seven runs, runs interleaved so machine load hits each variant alike:
/// - `before`: `RowFacts(name:)` with no groups, the cost before the package prefix existed.
/// - `uncached`: the first version of the rule (`oldPackagePrefix` below, every row reads its group labels again).
/// - `after`: `RowFacts(name:groups:groupWords:)` with the per-pass group-word cache and the byte pre-filter.
@MainActor
final class LiveTVPackagePrefixMeasurementTests: XCTestCase {
    private func environment(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_" + name]
    }

    /// The first version of the rule, kept here only to measure against: every row splits each group label again.
    private func oldPackagePrefix(in name: String, groups: [String]) -> (label: String, rest: String)? {
        guard !groups.isEmpty, let colon = name.firstIndex(of: ":") else { return nil }
        guard name.utf8.distance(from: name.startIndex, to: colon) <= 16 else { return nil }
        let word = name[name.startIndex..<colon].trimmingCharacters(in: .whitespaces)
        guard (2...12).contains(word.count), let first = word.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic,
              !word.contains(where: \.isWhitespace), !word.contains("|") else { return nil }
        let rest = name[name.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        let folded = word.uppercased()
        for group in groups where IPTVChannelName.split(group).name.split(whereSeparator: \.isWhitespace).first.map({ $0.uppercased() }) == folded {
            return (folded, rest)
        }
        return nil
    }

    func testPackagePrefixCostOnTheSnapshot() throws {
        guard let path = environment("PLOZZ_SNAPSHOT_CHANNELS") else { throw XCTSkip("Set PLOZZ_SNAPSHOT_CHANNELS to measure.") }
        struct Row: Decodable { let name: String; let groups: [String]? }
        let text = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
        let rows = try text.split(separator: "\n").map { try JSONDecoder().decode(Row.self, from: Data($0.utf8)) }
        let clock = ContinuousClock()
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
        var before: [Double] = [], uncached: [Double] = [], after: [Double] = []
        var sink = 0
        for _ in 0..<7 {
            before.append(milliseconds(clock.measure {
                for row in rows { sink &+= LiveTVGuideStationIndex.RowFacts(name: row.name).words.count }
            }))
            uncached.append(milliseconds(clock.measure {
                for row in rows {
                    let name = oldPackagePrefix(in: row.name, groups: row.groups ?? [])?.rest ?? row.name
                    sink &+= LiveTVGuideStationIndex.RowFacts(name: name).words.count
                }
            }))
            after.append(milliseconds(clock.measure {
                let cache = IPTVChannelName.GroupWordCache()
                for row in rows { sink &+= LiveTVGuideStationIndex.RowFacts(name: row.name, groups: row.groups ?? [], groupWords: cache).words.count }
            }))
        }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let (b, u, a) = (median(before), median(uncached), median(after))
        let line = String(
            format: "PACKAGEPREFIX rows=%d beforeMs=%.0f uncachedMs=%.0f afterMs=%.0f afterOverBefore=%.1f%% uncachedOverBefore=%.1f%% sink=%d\n",
            rows.count, b, u, a, (a / b - 1) * 100, (u / b - 1) * 100, sink)
        print(line)
        if let report = environment("PLOZZ_PACKAGE_PREFIX_REPORT"), let data = line.data(using: .utf8) {
            if let handle = FileHandle(forWritingAtPath: report) { handle.seekToEndOfFile(); handle.write(data); try? handle.close() }
            else { try data.write(to: URL(fileURLWithPath: report)) }
        }
    }
}

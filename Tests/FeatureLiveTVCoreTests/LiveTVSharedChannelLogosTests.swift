import XCTest
@testable import FeatureLiveTVCore

final class LiveTVSharedChannelLogosTests: XCTestCase {
    private let flag = URL(string: "https://provider.example/flag-us.png")!
    private let brand = URL(string: "https://provider.example/fox-news.png")!
    private let package = URL(string: "https://provider.example/package.png")!
    private let own = URL(string: "https://provider.example/own.png")!

    private func channel(
        _ id: String, _ name: String, logo: URL?, source: LiveTVPrototypeSource = .iptv
    ) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id, number: 1, name: name, category: "US", symbol: "tv", accent: 0,
            source: source, tagline: "", logoURL: logo
        )
    }

    private let stations = [
        "ABC", "NBC", "CBS", "FOX", "PBS", "ESPN", "CNN", "HBO", "AMC", "TNT", "TBS", "USA", "Bravo", "Syfy",
        "Discovery", "History", "Lifetime", "Hallmark", "Nickelodeon", "Cartoon Network", "Comedy Central",
        "MTV", "VH1", "BET", "Showtime", "Starz", "Cinemax", "Paramount", "Freeform", "Oxygen"
    ]

    func testArtworkRepeatedAcrossUnrelatedChannelsIsNotALogo() {
        let channels = stations.enumerated().map { channel("f\($0)", "US: \($1) ᴴᴰ", logo: flag) }
        XCTAssertEqual(LiveTVSharedChannelLogos.nonIdentifying(in: channels), [flag])
    }

    func testArtworkSharedByOneBrandsFeedsStillIdentifiesThem() {
        let feeds = (1...300).map { channel("b\($0)", "US: FOX NEWS \($0) ᴴᴰ", logo: brand) }
        let events = (1...200).map { channel("p\($0)", "NO EVENT | 8K EXCLUSIVE | US: DAZN PPV \($0)", logo: package) }
        XCTAssertEqual(LiveTVSharedChannelLogos.nonIdentifying(in: feeds + events), [])
    }

    func testAMixedGroupIsJudgedAcrossItsWholeLengthNotItsFirstRows() {
        // Fifty feeds of one brand lead a group of otherwise unrelated stations.
        let leading = (1...50).map { channel("l\($0)", "US: CM PREMIERE \($0) 4K", logo: flag) }
        let mixed = (0..<600).map { channel("m\($0)", "US: \(stations[$0 % stations.count]) \($0 / stations.count)", logo: flag) }
        XCTAssertEqual(LiveTVSharedChannelLogos.nonIdentifying(in: leading + mixed), [flag])
    }

    func testSmallGroupsOtherSourcesAndMissingArtworkAreLeftAlone() {
        let few = stations.prefix(19).enumerated().map { channel("s\($0)", $1, logo: flag) }
        XCTAssertEqual(LiveTVSharedChannelLogos.nonIdentifying(in: few), [], "Too few channels to judge.")
        let jellyfin = stations.enumerated().map { channel("j\($0)", $1, logo: flag, source: .jellyfin) }
        XCTAssertEqual(LiveTVSharedChannelLogos.nonIdentifying(in: jellyfin), [], "Only IPTV lineups repeat artwork this way.")
        let none = stations.enumerated().map { channel("n\($0)", $1, logo: nil) }
        XCTAssertEqual(LiveTVSharedChannelLogos.nonIdentifying(in: none), [])
        XCTAssertEqual(LiveTVSharedChannelLogos.nonIdentifying(in: []), [])
    }

    @MainActor
    func testModelDropsRepeatedArtworkAndKeepsEverythingElseAboutTheChannel() {
        let repeated = stations.enumerated().map { channel("f\($0)", "US: \($1)", logo: flag) }
        let single = channel("own", "US: Own", logo: own)
        let library = channel("lib", "US: Library", logo: flag, source: .jellyfin)
        let model = LiveTVPrototypeModel(channels: repeated + [single, library])
        XCTAssertEqual(model.channels.count, repeated.count + 2)
        XCTAssertTrue(model.channels.prefix(repeated.count).allSatisfy { $0.logoURL == nil })
        XCTAssertEqual(model.channels.map(\.id), (repeated + [single, library]).map(\.id))
        XCTAssertEqual(model.channels.map(\.name), (repeated + [single, library]).map(\.name))
        XCTAssertEqual(model.channels.first { $0.id == "own" }?.logoURL, own)
        XCTAssertEqual(model.channels.first { $0.id == "lib" }?.logoURL, flag, "Another source's artwork is untouched.")
    }

    func testLargeLineupIsJudgedQuickly() {
        // 1,499 logos of about 40 channels each, every group spanning all the stations.
        let channels = (0..<60_000).map { index in
            channel("c\(index)", "US: \(stations[index % stations.count]) \(index)", logo: URL(string: "https://provider.example/\(index % 1_499).png"))
        }
        let start = Date()
        let shared = LiveTVSharedChannelLogos.nonIdentifying(in: channels)
        let seconds = Date().timeIntervalSince(start)
        XCTAssertEqual(shared.count, 1_499)
        try? "seconds=\(String(format: "%.3f", seconds))\n".write(toFile: "/tmp/plozz-shared-logos-60k.txt", atomically: true, encoding: .utf8)
        XCTAssertLessThan(seconds, 2, "Runs on the model's refresh path.")
    }

    /// Local measurement only: skipped unless a lineup sample is present.
    func testLocalLineupSample() throws {
        let url = URL(fileURLWithPath: "/tmp/lineup-sample.json")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("No local lineup sample.") }
        struct Row: Decodable { let name: String; let icon_hash: String? }
        let rows = try JSONDecoder().decode([Row].self, from: data)
        let channels = rows.enumerated().map { index, row in
            channel("c\(index)", row.name, logo: row.icon_hash.flatMap { $0.isEmpty ? nil : URL(string: "https://provider.example/\($0).png") })
        }
        let start = Date()
        let shared = LiveTVSharedChannelLogos.nonIdentifying(in: channels)
        let seconds = Date().timeIntervalSince(start)
        let affected = channels.filter { $0.logoURL.map(shared.contains) ?? false }
        var report = ""
        report += ("LINEUP channels=\(channels.count) sharedLogos=\(shared.count) affected=\(affected.count) seconds=\(String(format: "%.3f", seconds))\n")
        var groups: [URL: [String]] = [:]
        for channel in channels { if let url = channel.logoURL { groups[url, default: []].append(channel.name) } }
        for (url, names) in groups.filter({ $0.value.count >= 20 }).sorted(by: { $0.value.count > $1.value.count }).prefix(45) {
            report += "\(shared.contains(url) ? "DROP" : "KEEP") n=\(names.count) \(names[names.count / 3].prefix(48)) || \(names[2 * names.count / 3].prefix(48))\n"
        }
        try report.write(toFile: "/tmp/plozz-lineup-shared.txt", atomically: true, encoding: .utf8)
    }
}

import Foundation
import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

/// Live TV logos must never cost the main thread anything that grows with the lineup: a 43k-channel lineup and a 55k-record store
/// (names and groups are synthetic). Lines `LOGOPERF …` go to the test log and to the file named by `PLOZZ_LOGO_PERF_REPORT`.
@MainActor
final class LiveTVLogoMainThreadTests: XCTestCase {
    private static let sourceID = "server-perf"
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveTVLogoMainThreadTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Fixtures

    private func lineup(_ count: Int = 43_000) -> [LiveTVPrototypeChannel] {
        (0..<count).map { index in
            let name: String
            var groups = ["CA| GENERAL EN"]
            switch index % 12 {
            case 0:
                name = "US ESPN+ \(index % 400) Team \(index) vs Team \(index + 1) Nov \(index % 28 + 1) 5:00pm ET (2026-11-\(String(format: "%02d", index % 28 + 1)) 17:00)"
                groups = ["US| ESPN+ PPV"]
            case 1:
                name = "US: NBA \(index % 30): Boston Celtics vs Miami Heat (2026-11-18 19:00)"
                groups = ["US| NBA"]
            case 2, 3: name = "CA EN: CBC CITY\(index % 60) HD"
            default: name = "CA EN: NETWORK \(index) HD"
            }
            return LiveTVPrototypeChannel(
                id: "server-channel-\(index)", number: index + 1, name: name, category: groups[0], symbol: "tv", accent: 0,
                source: .iptv, tagline: "", playlistSourceID: Self.sourceID, groups: groups)
        }
    }

    private final class Access: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TMDbAccess
        init(_ value: TMDbAccess) { self.value = value }
        var current: TMDbAccess { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    private func makeService(
        access: TMDbAccess = .directToken("t"), writeDelay: TimeInterval = 0.3, name: String = "store"
    ) -> LiveTVChannelLogoService {
        LiveTVChannelLogoService(
            store: LiveTVChannelLogoStore(fileURL: directory.appendingPathComponent("\(name).json"), writeDelay: writeDelay),
            directory: .init(fileURL: directory.appendingPathComponent("n-\(name).json"), fetch: { _ in Data() }),
            wikidata: .init(fileURL: directory.appendingPathComponent("w-\(name).json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { access })
    }

    /// A result for every channel of `channels` (and `extra` stale records), as a settled lineup leaves the store.
    private func seed(_ store: LiveTVChannelLogoStore, for channels: [LiveTVPrototypeChannel], extra: Int = 12_000) {
        let date = Date(timeIntervalSince1970: 1_794_050_400)
        var matches: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch] = [:]
        var wikidata: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
        for channel in channels {
            let identity = LiveTVChannelLogoIdentity(channel: channel)
            matches[identity] = .none(directoryDate: date)
            wikidata[identity] = identity.nameKey.hasPrefix("event:") && identity.nameKey != "event:espn+"
                ? .logo(qid: "Q1", file: "League.svg") : .none(directoryDate: date)
        }
        for index in 0..<extra {
            let identity = LiveTVChannelLogoIdentity(
                key: .init(sourceID: Self.sourceID, channelID: "gone-\(index)"), nameKey: "gone\(index)")
            matches[identity] = .none(directoryDate: date)
        }
        store.recordMatches(matches)
        store.recordWikidataMatches(wikidata)
        store.recordNetwork(TMDbNetworkLogo(networkID: 1, name: "N", originCountry: "CA", filePath: "/n.png"))
    }

    private func report(_ line: String) {
        print("LOGOPERF \(line)")
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_LOGO_PERF_REPORT"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_PLOZZ_LOGO_PERF_REPORT"] else { return }
        let handle = FileHandle(forWritingAtPath: path) ?? { FileManager.default.createFile(atPath: path, contents: nil); return FileHandle(forWritingAtPath: path)! }()
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    /// Measures how long the main thread goes without servicing its queue while it is awaited work.
    private final class StallMonitor: @unchecked Sendable {
        private let lock = NSLock()
        private var running = true
        private var worst: TimeInterval = 0
        private var thread: Thread?

        func start() {
            let thread = Thread { [self] in
                while lock.withLock({ running }) {
                    let sent = ContinuousClock.now
                    let done = DispatchSemaphore(value: 0)
                    DispatchQueue.main.async { done.signal() }
                    done.wait()
                    let elapsed = (ContinuousClock.now - sent).seconds
                    lock.withLock { worst = max(worst, elapsed) }
                    Thread.sleep(forTimeInterval: 0.005)
                }
            }
            thread.qualityOfService = .userInteractive
            self.thread = thread
            thread.start()
        }

        func stop() -> TimeInterval {
            lock.withLock { running = false }
            return lock.withLock { worst }
        }
    }

    // MARK: Store

    func testWritesAreCoalescedAndNeverOnTheMainThread() async throws {
        let channels = lineup(8_000)
        let service = makeService(writeDelay: 0.3)
        seed(service.store, for: channels, extra: 2_000)
        service.store.flush()
        let baseline = service.store.writeCount

        var worst = Duration.zero
        let clock = ContinuousClock()
        for batch in 0..<60 {
            let identity = LiveTVChannelLogoIdentity(channel: channels[batch])
            let elapsed = clock.measure {
                service.store.recordMatches([identity: .network(id: batch, filePath: "/\(batch).png")])
            }
            worst = max(worst, elapsed)
        }
        XCTAssertLessThan(worst, .milliseconds(50), "a store mutation never encodes or writes on the caller's thread")
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(service.store.writeCount - baseline, 1, "60 changes inside one settle period share a write")
        XCTAssertFalse(service.store.lastWriteWasOnMainThread)
        XCTAssertEqual(LiveTVChannelLogoStore(fileURL: directory.appendingPathComponent("store.json")).match(
            for: LiveTVChannelLogoIdentity(channel: channels[59])), .network(id: 59, filePath: "/59.png"))
    }

    func testAnIdenticalPassChangesNothingAndWritesNothing() async throws {
        let channels = lineup(8_000)
        let service = makeService(writeDelay: 0.2)
        seed(service.store, for: channels, extra: 0)
        service.store.flush()
        let baseline = service.store.writeCount
        let stamps = service.store.syncSnapshot().map(\.modified).reduce(0, +)

        seed(service.store, for: channels, extra: 0)
        service.store.recordNetwork(TMDbNetworkLogo(networkID: 1, name: "N", originCountry: "CA", filePath: "/n.png"))
        service.store.noteAccess(enabled: false)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(service.store.writeCount, baseline, "nothing semantically changed: nothing is written")
        XCTAssertEqual(service.store.syncSnapshot().map(\.modified).reduce(0, +), stamps, "and nothing is stamped for iCloud")
    }

    func testPruneDropsChannelsThatLeftTheLineupAndKeepsOverrides() {
        let channels = lineup(200)
        let service = makeService(writeDelay: 0.2)
        seed(service.store, for: channels, extra: 300)
        let kept = LiveTVChannelLogoKey(sourceID: Self.sourceID, channelID: "gone-1")
        service.store.setOverride(.tmdbNetwork(1), for: kept)
        let otherSource = LiveTVChannelLogoKey(sourceID: "other", channelID: "x")
        service.store.recordMatches([.init(key: otherSource, nameKey: "x"): .none(directoryDate: Date())])

        let removed = service.pruneStore(keepingChannelIDs: [Self.sourceID: Set(channels.map(\.id))])
        XCTAssertEqual(removed, 299, "300 stale channels, one of them with an override")
        XCTAssertEqual(service.store.override(for: kept), .tmdbNetwork(1))
        XCTAssertNotNil(service.store.match(for: otherSource, nameKey: nil), "a source that was not in the lineup is untouched")
        XCTAssertNil(service.store.match(for: .init(sourceID: Self.sourceID, channelID: "gone-2"), nameKey: nil))
        XCTAssertNotNil(service.store.match(for: .init(key: .init(sourceID: Self.sourceID, channelID: channels[0].id), nameKey: LiveTVChannelLogoIdentity(channel: channels[0]).nameKey)))
    }

    // MARK: Identity

    func testAnEventChannelKeepsItsIdentityWhenTheProviderRenamesItForTheNextEvent() {
        func event(_ name: String, _ group: String) -> LiveTVPrototypeChannel {
            LiveTVPrototypeChannel(
                id: "e", number: 1, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "",
                playlistSourceID: Self.sourceID, groups: [group])
        }
        let first = LiveTVChannelLogoIdentity(channel: event("US ESPN+ 056 Grand Slam of Curling National Nov 17 3:00pm ET (2026-11-17 15:00)", "US| ESPN+ PPV"))
        let second = LiveTVChannelLogoIdentity(channel: event("US ESPN+ 056 Western Carolina vs Cincinnati Nov 18 5:00pm ET (2026-11-18 17:00)", "US| ESPN+ PPV"))
        XCTAssertEqual(first, second, "the logo of an event channel is its broadcaster's, not the event's")
        let nba1 = LiveTVChannelLogoIdentity(channel: event("US: NBA 05: Boston Celtics vs Miami Heat (2026-11-18 19:00)", "US| NBA"))
        let nba2 = LiveTVChannelLogoIdentity(channel: event("US: NBA 05: Denver Nuggets vs Utah Jazz (2026-11-19 19:00)", "US| NBA"))
        XCTAssertEqual(nba1, nba2)
        let renamed = LiveTVChannelLogoIdentity(channel: LiveTVPrototypeChannel(
            id: "e", number: 1, name: "CA EN: CTV CALGARY", category: "x", symbol: "tv", accent: 0, source: .iptv, tagline: "", playlistSourceID: Self.sourceID))
        let regular = LiveTVChannelLogoIdentity(channel: LiveTVPrototypeChannel(
            id: "e", number: 1, name: "CA EN: CTV EDMONTON", category: "x", symbol: "tv", accent: 0, source: .iptv, tagline: "", playlistSourceID: Self.sourceID))
        XCTAssertNotEqual(renamed, regular, "an ordinary channel's identity still follows its name")
    }

    // MARK: Launch and refetch

    func testRelaunchWithAnUnchangedLineupMatchesNothingAndWritesNothing() async throws {
        let channels = lineup(6_000)
        let service = makeService(writeDelay: 0.2)
        seed(service.store, for: channels, extra: 0)
        service.store.flush()
        let baseline = service.store.writeCount
        let stamps = service.store.syncSnapshot().map(\.modified).reduce(0, +)

        let requests = channels.map(LiveTVLogoRequest.init(channel:))
        XCTAssertTrue(service.pendingRequests(requests).isEmpty, "every channel has a stored result for its inputs")

        let model = LiveTVPrototypeModel(channels: channels, logoService: service)
        for _ in 0..<400 where model.isResolvingLogos { try await Task.sleep(for: .milliseconds(25)) }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(model.isResolvingLogos)
        XCTAssertEqual(service.store.writeCount, baseline, "no store write")
        XCTAssertEqual(service.store.syncSnapshot().map(\.modified).reduce(0, +), stamps, "no record changed")
    }

    func testARefetchWithOneRenamedChannelMatchesExactlyThatChannel() async throws {
        let channels = lineup(6_000)
        let service = makeService(writeDelay: 0.2)
        seed(service.store, for: channels, extra: 0)
        service.store.flush()
        var edited = channels
        let target = 4_321
        let old = edited[target]
        edited[target] = LiveTVPrototypeChannel(
            id: old.id, number: old.number, name: "CA EN: BRAND NEW NETWORK HD", category: old.category, symbol: old.symbol,
            accent: old.accent, source: old.source, tagline: old.tagline, playlistSourceID: old.playlistSourceID, groups: old.groups)

        let pending = service.pendingRequests(edited.map(LiveTVLogoRequest.init(channel:)))
        XCTAssertEqual(pending.map(\.key), [LiveTVChannelLogoKey(channel: edited[target])], "only the renamed channel needs matching")
    }

    // MARK: Main-thread gates

    func testALargeLineupNeverBlocksTheMainThreadForLong() async throws {
        let channels = lineup()
        let service = makeService(writeDelay: 0.5)
        seed(service.store, for: channels)
        service.store.flush()
        let baseline = service.store.writeCount
        let clock = ContinuousClock()

        // The pre-change cost of the same work on the main thread, for the report: the whole-document write on every mutation,
        // the priority order built twice, and a sports parse of every channel.
        let legacyWrite = clock.measure { _ = LegacyReplica.encodeWholeStore(service.store) }
        let legacyOrder = clock.measure {
            _ = LiveTVPrototypeModel.logoPriorityOrder(channels: channels, visible: [], favoriteIDs: [])
            _ = LiveTVPrototypeModel.logoPriorityOrder(channels: channels, visible: [], favoriteIDs: [])
            _ = channels.compactMap { LiveTVSportsEventParser.parse($0.name, groups: $0.groups ?? []) }
            _ = channels.map(LiveTVLogoRequest.init(channel:))
        }
        let legacyRegion = clock.measure {
            var counts: [URL: Int] = [:]
            for other in channels where LiveTVChannelRegion.region(for: other) != nil {
                if let url = service.displayedLogoURL(for: other) { counts[url, default: 0] += 1 }
            }
        }

        let monitor = StallMonitor()
        monitor.start()
        let loadStart = ContinuousClock.now
        let model = LiveTVPrototypeModel(channels: channels, logoService: service)
        let initTime = ContinuousClock.now - loadStart
        for _ in 0..<800 where model.isResolvingLogos { try await Task.sleep(for: .milliseconds(20)) }
        let applyStall = monitor.stop()

        let steadyMonitor = StallMonitor()
        steadyMonitor.start()
        // Steady state: scrolling reads a logo and a region label per row.
        var rows = 0
        let reads = clock.measure {
            for channel in model.channels.prefix(2_000) {
                _ = model.effectiveLogoURL(for: channel)
                _ = model.regionLabel(for: channel)
                rows += 1
            }
        }
        try await Task.sleep(for: .milliseconds(1_500))
        let steadyStall = steadyMonitor.stop()

        report("lineup=\(channels.count) storeRecords=\(service.store.syncSnapshot().count) " +
               "legacyWholeStoreEncodeOnMain=\(legacyWrite) legacyRequestBuildOnMain=\(legacyOrder) legacyRegionCountOnMain=\(legacyRegion) " +
               "modelInit=\(initTime) worstMainStallDuringApply=\(Int(applyStall * 1_000))ms worstMainStallSteady=\(Int(steadyStall * 1_000))ms " +
               "rowReads(2000)=\(reads) storeWrites=\(service.store.writeCount - baseline)")
        XCTAssertLessThan(applyStall, 0.25 + initTime.seconds, "no main-thread block over 250 ms while the lineup is applied (init itself excluded)")
        XCTAssertLessThan(steadyStall, 0.05, "no main-thread block over 50 ms in steady state")
        XCTAssertLessThanOrEqual(service.store.writeCount - baseline, 1, "the only write is the one pruning 12,000 stale records")
        XCTAssertFalse(service.store.lastWriteWasOnMainThread)
        XCTAssertEqual(rows, 2_000)
    }

    func testLaunchLoadOfAFiftyFiveThousandRecordStore() throws {
        let channels = lineup()
        let seeded = makeService(writeDelay: 0.2, name: "launch")
        seed(seeded.store, for: channels)
        seeded.store.flush()
        let file = directory.appendingPathComponent("launch.json")
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        let clock = ContinuousClock()
        let load = clock.measure { _ = LiveTVChannelLogoStore(fileURL: file) }
        report("storeFile=\(size / 1_000_000).\(size / 10_000 % 100)MB records=\(seeded.store.syncSnapshot().count) launchLoad=\(load)")
        XCTAssertLessThan(load, .seconds(2))
    }
}

private extension Duration {
    var seconds: TimeInterval { TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18 }
}

/// What a mutation used to do on the calling thread: build, sort and encode the whole document.
private enum LegacyReplica {
    private struct Record: Codable { let key: LiveTVChannelLogoKey; let nameKey: String; let at: Int64 }

    static func encodeWholeStore(_ store: LiveTVChannelLogoStore) -> Data {
        let rows = store.syncSnapshot().map { Record(key: $0.key, nameKey: $0.match?.nameKey ?? "", at: $0.modified) }
            .sorted { ($0.key.sourceID, $0.key.channelID) < ($1.key.sourceID, $1.key.channelID) }
        return (try? JSONEncoder().encode(rows + rows)) ?? Data()
    }
}

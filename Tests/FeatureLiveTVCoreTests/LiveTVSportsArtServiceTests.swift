#if DEBUG
import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVSportsArtServiceTests: XCTestCase {
    private var fileURL: URL!

    override func setUpWithError() throws {
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveTVSportsArtServiceTests-\(UUID().uuidString)/art.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        private var sleeps: [TimeInterval] = []
        private var rateLimited = 0
        var urls: [String] { lock.withLock { items } }
        var slept: [TimeInterval] { lock.withLock { sleeps } }
        func add(_ value: String) { lock.withLock { items.append(value) } }
        func sleep(_ value: TimeInterval) { lock.withLock { sleeps.append(value) } }
        func nextShouldFail(_ count: Int) { lock.withLock { rateLimited = count } }
        func takeFailure() -> Bool { lock.withLock { if rateLimited > 0 { rateLimited -= 1; return true }; return false } }
    }

    private static let badge = "https://r2.thesportsdb.com/images/media/league/badge/mls.png"
    private static let seattle = "https://r2.thesportsdb.com/images/media/team/badge/sea.png"

    private func service(_ log: Log) -> LiveTVSportsArtService {
        LiveTVSportsArtService(fileURL: fileURL, fetch: { url in
            log.add(url.absoluteString)
            if log.takeFailure() { return (Data(), 429) }
            let body: String
            if url.path.hasSuffix("lookupleague.php") {
                body = #"{"leagues":[{"idLeague":"4346","strBadge":"\#(Self.badge)"}]}"#
            } else if url.absoluteString.contains("Seattle%20Sounders%20FC") {
                // The search also returns a club from another league first.
                body = """
                {"teams":[{"strTeam":"Seattle Sounders FC","idLeague":"5279","strBadge":"https://x/wrong.png"},
                          {"strTeam":"Seattle Sounders FC","idLeague":"4346","strBadge":"\(Self.seattle)"}]}
                """
            } else {
                body = #"{"teams":null}"#
            }
            return (Data(body.utf8), 200)
        }, sleep: { log.sleep($0) })
    }

    func testLeagueBadgeAndTeamCrestUseTheSmallVariantAndTheTaggedLeague() async {
        let log = Log()
        let art = await service(log).art(for: LiveTVSportsEvent(league: .mls, teams: ["Seattle", "Salt Lake"]))
        XCTAssertEqual(art.leagueBadge?.absoluteString, Self.badge + "/small")
        XCTAssertEqual(art.crests.map(\.absoluteString), [Self.seattle + "/small"])
        XCTAssertTrue(log.urls.allSatisfy { $0.hasPrefix("https://www.thesportsdb.com/api/v1/json/123/") })
    }

    func testEverythingIncludingNotFoundIsRequestedOnceAndSurvivesRelaunch() async {
        let log = Log()
        let event = LiveTVSportsEvent(league: .mls, teams: ["Seattle", "Salt Lake"])
        _ = await service(log).art(for: event)
        let first = log.urls.count
        XCTAssertEqual(first, 3, "league, Seattle, Real Salt Lake")
        let relaunched = await service(log).art(for: event)
        XCTAssertEqual(log.urls.count, first)
        XCTAssertEqual(relaunched.crests.count, 1)
    }

    func testAmbiguousCityAndUnknownNamesMakeNoTeamRequest() async {
        let log = Log()
        let art = await service(log).art(for: LiveTVSportsEvent(league: .mls, teams: ["Los Angeles", "New York"]))
        XCTAssertEqual(log.urls.count, 1, "only the league lookup")
        XCTAssertTrue(art.crests.isEmpty)
        XCTAssertNotNil(art.leagueBadge)
    }

    func testA429WaitsSixtySecondsAndRetriesOnce() async {
        let log = Log()
        log.nextShouldFail(1)
        let art = await service(log).art(for: LiveTVSportsEvent(league: .mls, teams: []))
        XCTAssertEqual(log.slept, [60])
        XCTAssertEqual(log.urls.count, 2)
        XCTAssertNotNil(art.leagueBadge)
    }

    func testASecond429GivesUpAndCachesNothing() async {
        let log = Log()
        log.nextShouldFail(2)
        let svc = service(log)
        let art = await svc.art(for: LiveTVSportsEvent(league: .mls, teams: []))
        XCTAssertNil(art.leagueBadge)
        let again = await svc.art(for: LiveTVSportsEvent(league: .mls, teams: []))
        XCTAssertNotNil(again.leagueBadge, "a failure is asked again, not remembered")
    }

    func testLimiterAllowsTwentyEightPerRollingMinute() async {
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var time = Date(timeIntervalSince1970: 0)
            var now: Date { lock.withLock { time } }
            func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
        }
        let clock = Clock()
        let limiter = LiveTVRollingWindowLimiter(limit: 28, window: 60, now: { clock.now }, sleep: { clock.advance($0) })
        for _ in 0..<28 { await limiter.acquire() }
        XCTAssertEqual(clock.now.timeIntervalSince1970, 0, "the first 28 do not wait")
        await limiter.acquire()
        XCTAssertGreaterThanOrEqual(clock.now.timeIntervalSince1970, 60)
    }

    func testUEFAClubsAreSearchedAsWrittenAndAcceptedBySport() {
        XCTAssertEqual(LiveTVSportsArtService.fullTeamName("Inter Milan", league: .uefaChampionsLeague), "Inter Milan")
        XCTAssertTrue(LiveTVSportsArtService.accepts(
            ["strTeam": "Inter Milan", "strSport": "Soccer", "strBadge": "https://x/a.png"],
            fullName: "Inter Milan", league: .uefaChampionsLeague))
        XCTAssertFalse(LiveTVSportsArtService.accepts(
            ["strTeam": "Inter Milan", "strSport": "Basketball", "strBadge": "https://x/a.png"],
            fullName: "Inter Milan", league: .uefaChampionsLeague))
    }
}
#endif

#if DEBUG
import XCTest
@testable import FeatureLiveTV

final class LiveTVAutomationTests: XCTestCase {
    private func parse(_ url: String) -> LiveTVAutomationCommand? {
        let items = (URLComponents(string: url)?.queryItems ?? []).map { (name: $0.name, value: $0.value) }
        return LiveTVAutomationCommand(queryItems: items)
    }

    func testTuneByNumberAndName() {
        XCTAssertEqual(parse("plozz://shots/livetv?tune=5813"), .tune(.number(5813)))
        XCTAssertEqual(parse("plozz://shots/livetv?tune=name:CBC%20Toronto"), .tune(.name("CBC Toronto")))
        XCTAssertEqual(parse("plozz://shots/livetv?tune=NAME:%20TSN"), .tune(.name("TSN")))
    }

    func testTuneWithoutUsableValueIsNotACommand() {
        XCTAssertNil(parse("plozz://shots/livetv?tune"))
        XCTAssertNil(parse("plozz://shots/livetv?tune="))
        XCTAssertNil(parse("plozz://shots/livetv?tune=abc"))
        XCTAssertNil(parse("plozz://shots/livetv?tune=name:"))
    }

    func testNavigationCommandsNeedNoValue() {
        XCTAssertEqual(parse("plozz://shots/livetv?back"), .back)
        XCTAssertEqual(parse("plozz://shots/livetv?guide"), .guide)
    }

    func testFocusSearchAndFilter() {
        XCTAssertEqual(parse("plozz://shots/livetv?focus=12"), .focus(number: 12))
        XCTAssertNil(parse("plozz://shots/livetv?focus=x"))
        XCTAssertEqual(parse("plozz://shots/livetv?search=hockey%20night"), .search("hockey night"))
        XCTAssertNil(parse("plozz://shots/livetv?search="))
        XCTAssertEqual(parse("plozz://shots/livetv?filter=All%20Channels"), .filter("All Channels"))
        XCTAssertNil(parse("plozz://shots/livetv"))
        XCTAssertNil(parse("plozz://shots/livetv?unknown=1"))
    }

    func testFirstRecognisedKeyWins() {
        XCTAssertEqual(parse("plozz://shots/livetv?x=1&back&guide"), .back)
    }

    func testLogDescriptionsAreTheRequestStrings() {
        XCTAssertEqual(LiveTVAutomationCommand.tune(.number(5)).logDescription, "tune=5")
        XCTAssertEqual(LiveTVAutomationCommand.tune(.name("CBC")).logDescription, "tune=name:CBC")
        XCTAssertEqual(LiveTVAutomationCommand.back.logDescription, "back")
        XCTAssertEqual(LiveTVAutomationCommand.focus(number: 3).logDescription, "focus=3")
    }

    func testChannelQueryMatchesFirstByNumberOrNameSubstring() {
        let channels = [(1, "CBC Toronto"), (2, "Global News"), (3, "cbc Calgary")]
        let byName = LiveTVAutomationCommand.ChannelQuery.name("CBC").firstMatch(
            in: channels, number: { $0.0 }, name: { $0.1 })
        XCTAssertEqual(byName?.0, 1)
        let byNumber = LiveTVAutomationCommand.ChannelQuery.number(2).firstMatch(
            in: channels, number: { $0.0 }, name: { $0.1 })
        XCTAssertEqual(byNumber?.1, "Global News")
        XCTAssertNil(LiveTVAutomationCommand.ChannelQuery.number(9).firstMatch(
            in: channels, number: { $0.0 }, name: { $0.1 }))
    }

    func testFilterResolutionOrder() {
        let filters = [(id: "f1", name: "Sports"), (id: "f2", name: "Kids Shows")]
        func resolve(_ name: String) -> LiveTVAutomationFilterTarget? {
            LiveTVAutomationFilterTarget.resolve(
                name, eventsName: "Events", favoriteFilters: filters, categories: ["Sports", "News", "Movies"])
        }
        XCTAssertEqual(resolve("all channels"), .allChannels)
        XCTAssertEqual(resolve("ALL"), .allChannels)
        XCTAssertEqual(resolve("events"), .events)
        XCTAssertEqual(resolve("sports"), .favoriteFilter(id: "f1"))
        XCTAssertEqual(resolve("kids"), .favoriteFilter(id: "f2"))
        XCTAssertEqual(resolve("news"), .category("News"))
        XCTAssertEqual(resolve("mov"), .category("Movies"))
        XCTAssertNil(resolve("weather"))
        XCTAssertNil(resolve("  "))
    }

    @MainActor
    func testHubAcknowledgesOnceAndSupersedesAPendingCommand() {
        let hub = LiveTVAutomation()
        var acks: [String] = []
        hub.submit(.back) { acks.append($0) }
        let firstID = hub.pending?.id
        hub.submit(.guide) { acks.append($0) }
        XCTAssertEqual(acks, ["error"])
        XCTAssertNotEqual(hub.pending?.id, firstID)
        hub.complete(id: firstID ?? -1, result: .ok)
        XCTAssertEqual(acks, ["error"], "A stale id must not acknowledge the newer command")
        hub.complete(id: hub.pending?.id ?? -1, result: .notFound, detail: "x")
        XCTAssertEqual(acks, ["error", "notFound"])
        XCTAssertNil(hub.pending)
    }
}
#endif

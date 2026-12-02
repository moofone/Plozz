import XCTest
@testable import FeatureLiveTV

final class LiveTVPrototypeGlassStateTests: XCTestCase {
    func testDimmingFollowsThePresentation() {
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.none.dimming, .none)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rail.dimming, .recede)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rightPanel(channelID: "a").dimming, .recede)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.quickMenu.dimming, .menuScrim)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.context(channelID: "a", programID: nil).dimming, .none)
    }

    func testBackClosesOnlyOurPresentations() {
        XCTAssertFalse(LiveTVPrototypeGlassPresentation.none.handlesBack)
        XCTAssertFalse(LiveTVPrototypeGlassPresentation.rail.handlesBack)
        for presentation: LiveTVPrototypeGlassPresentation in [
            .quickMenu, .rightPanel(channelID: "a"), .context(channelID: "a", programID: "p")
        ] {
            XCTAssertTrue(presentation.handlesBack)
            XCTAssertEqual(presentation.backResult, .none)
        }
    }

    func testFocusReturnsToWhereThePresentationOpened() {
        XCTAssertNil(LiveTVPrototypeGlassPresentation.none.focusReturn)
        XCTAssertNil(LiveTVPrototypeGlassPresentation.rail.focusReturn)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.quickMenu.focusReturn, .heading)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rightPanel(channelID: "a").focusReturn, .plate(channelID: "a"))
        XCTAssertEqual(
            LiveTVPrototypeGlassPresentation.context(channelID: "a", programID: "p").focusReturn,
            .cell(channelID: "a", programID: "p"))
    }
}

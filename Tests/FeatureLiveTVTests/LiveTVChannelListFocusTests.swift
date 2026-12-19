#if os(tvOS)
@testable import FeatureLiveTV
import SwiftUI
import XCTest

final class LiveTVChannelListFocusTests: XCTestCase {
    func testDownFromTheMenuRowReturnsToTheCardLeftThenTheHerosChannelThenTheFirst() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(LiveTVChannelListFocus.entry(remembered: "b", selected: "c", channelIDs: ids), "b")
        XCTAssertEqual(LiveTVChannelListFocus.entry(remembered: "gone", selected: "c", channelIDs: ids), "c",
                       "A Smart Guide change can drop the remembered card")
        XCTAssertEqual(LiveTVChannelListFocus.entry(remembered: nil, selected: nil, channelIDs: ids), "a")
        XCTAssertNil(LiveTVChannelListFocus.entry(remembered: nil, selected: nil, channelIDs: []))
    }

    func testUpFromTheFirstRowAndLeftFromTheFirstColumnLeaveForTheMenuRow() {
        XCTAssertTrue(LiveTVChannelListFocus.leavesGrid(direction: .up, index: 2, columns: 3))
        XCTAssertFalse(LiveTVChannelListFocus.leavesGrid(direction: .up, index: 3, columns: 3))
        XCTAssertTrue(LiveTVChannelListFocus.leavesGrid(direction: .left, index: 3, columns: 3))
        XCTAssertFalse(LiveTVChannelListFocus.leavesGrid(direction: .left, index: 4, columns: 3))
        XCTAssertFalse(LiveTVChannelListFocus.leavesGrid(direction: .down, index: 0, columns: 3))
    }
}
#endif

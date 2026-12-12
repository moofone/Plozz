@testable import FeaturePlayback
import XCTest

final class LiveChannelDisplayPolicyTests: XCTestCase {
    /// Back from a full-screen channel to the guide must not blank the TV: live TV never changes the display mode.
    func testLiveTVNeverMatchesTheDisplayOnTV() {
        #if os(tvOS)
        for expanded in [false, true] {
            for multiview in [false, true] {
                XCTAssertFalse(
                    LiveChannelDisplayPolicy.matchesDisplay(isExpanded: expanded, isMultiview: multiview),
                    "expanded=\(expanded) multiview=\(multiview)")
            }
        }
        #endif
        XCTAssertFalse(LiveChannelDisplayPolicy.fadesDisplayChanges, "no mode change, so no black fade")
    }
}

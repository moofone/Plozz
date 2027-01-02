import XCTest
import CoreModels
@testable import FeaturePlayback

final class RemoteTouchScrubGateTests: XCTestCase {
    func testDefaultAllowsSurfacePanAndLiveTouchReveal() {
        XCTAssertFalse(PlaybackSettings.default.touchScrubRequiresOpenControls)
        XCTAssertTrue(RemoteTouchScrubGate.allowsSurfacePan(
            requiresOpenControls: false, controlsVisible: false, isScrubbing: false
        ))
        XCTAssertTrue(RemoteTouchScrubGate.allowsSurfaceTap(
            showsControlsOnTap: true, requiresOpenControls: false
        ))
        XCTAssertTrue(RemoteTouchScrubGate.allowsLiveClosedTouchReveal(requiresOpenControls: false))
    }

    func testRequiringOpenControlsBlocksClosedPlaybackTouchUntilTransportOpens() {
        XCTAssertFalse(RemoteTouchScrubGate.allowsSurfacePan(
            requiresOpenControls: true, controlsVisible: false, isScrubbing: false
        ))
        XCTAssertTrue(RemoteTouchScrubGate.allowsSurfacePan(
            requiresOpenControls: true, controlsVisible: true, isScrubbing: false
        ))
        XCTAssertTrue(RemoteTouchScrubGate.allowsSurfacePan(
            requiresOpenControls: true, controlsVisible: false, isScrubbing: true
        ))
        XCTAssertFalse(RemoteTouchScrubGate.allowsSurfaceTap(
            showsControlsOnTap: true, requiresOpenControls: true
        ))
        XCTAssertFalse(RemoteTouchScrubGate.allowsLiveClosedTouchReveal(requiresOpenControls: true))
    }

    func testPlaybackSettingsRoundTripsTouchScrubRequiresOpenControls() throws {
        var settings = PlaybackSettings.default
        settings.touchScrubRequiresOpenControls = true
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(PlaybackSettings.self, from: encoded)
        XCTAssertTrue(decoded.touchScrubRequiresOpenControls)

        // Legacy payload missing the new key preserves the default (false).
        let legacy = try JSONDecoder().decode(PlaybackSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.touchScrubRequiresOpenControls)
    }
}

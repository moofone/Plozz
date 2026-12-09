#if os(tvOS)
import CoreGraphics
import CoreUI
import XCTest
@testable import FeatureLiveTV

/// The glass behind the guide over a playing picture is placed from the plain layout, so playback starting moves nothing.
final class PrototypeGuideBackingTests: XCTestCase {
    func testTheBackingHoldsTheRulerAndRowsFromThePlainLayoutAndRunsOffTheBottom() {
        let glass = LiveTVGlassLayout.hd1080
        let canvas = CGSize(width: 1920, height: 1080)
        let (frame, radius) = PrototypeGuideBacking.placement(glass: glass, canvas: canvas)
        let padding = PrototypePlayingGlass.sheetPadding * glass.pixelScale
        // Just above the ruler, which stays where the plain layout puts it.
        XCTAssertEqual(frame.minY, glass.guideTop - glass.ui(PrototypePlayingGlass.rulerInset))
        XCTAssertEqual(glass.guideSheetDrop, 0)
        XCTAssertLessThan(frame.minY, glass.guideTop)
        // Round the plates and programmes, its bottom corners off screen.
        XCTAssertEqual(frame.minX, glass.leadingInset - padding)
        XCTAssertEqual(frame.maxX, canvas.width - glass.trailingInset - glass.cellGap + padding)
        XCTAssertEqual(frame.maxY, canvas.height + radius)
        XCTAssertEqual(radius, glass.cellRadius + padding)
    }
}
#endif

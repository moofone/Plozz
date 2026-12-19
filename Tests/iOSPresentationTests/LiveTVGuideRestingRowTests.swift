#if os(iOS)
@testable import FeatureLiveTV
import FeatureLiveTVCore
import SwiftUI
import UIKit
import XCTest

/// Touch: the guide list always rests on a row edge, placed there in its own layout pass. A saved position between edges and
/// rows that change height (a tablet's rows filling the guide, rotation, Dynamic Type) never show a cut row or settle on screen.
@MainActor
final class LiveTVGuideRestingRowTests: XCTestCase {
    private typealias Guide = PrototypeNativeGuideList<Int, Text, Text>
    private let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }

    private func guide(pitch: CGFloat, scroll: PrototypeGuideScrollController, initial: PrototypeGuideListViewport?) -> Guide {
        Guide(
            rows: rows, rowHeight: pitch, scrollController: scroll, scrolled: { _, _ in },
            initialViewport: initial, revision: { _ in 0 }, timelineWidth: 5_000, pinnedWidth: 140,
            stationaryContent: { Text($0.channelID) }, scrollingContent: { _ in Text("Programme") })
    }

    private func host(_ body: (Guide.Controller, UICollectionView) -> Void) {
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 700))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        body(controller, controller.collectionView)
    }

    /// The offset is a row edge: whole rows above the viewport (rows start a lead-in down, and the list rests that far
    /// above a row, so an edge is a whole number of pitches).
    private func assertOnRowEdge(_ collection: UICollectionView, pitch: CGFloat, row: Int,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(collection.contentOffset.y, CGFloat(row) * pitch, accuracy: 0.01, file: file, line: line)
    }

    func testASavedPositionBetweenEdgesOpensOnTheNearerRowEdge() {
        let pitch: CGFloat = 64
        let scroll = PrototypeGuideScrollController()
        host { controller, collection in
            // 20 pt into row 3,000 (nearer its own edge) and 50 pt into it (nearer the next).
            controller.update(guide(pitch: pitch, scroll: scroll, initial: .init(row: rows[3_000], relativeOffset: 20)),
                              environment: EnvironmentValues())
            controller.view.layoutIfNeeded()
            assertOnRowEdge(collection, pitch: pitch, row: 3_000)
            XCTAssertFalse(collection.isDecelerating)
            XCTAssertEqual(scroll.scrollCommandCount, 0, "placed in layout, not scrolled there")
        }
        host { controller, collection in
            controller.update(guide(pitch: pitch, scroll: scroll, initial: .init(row: rows[3_000], relativeOffset: 50)),
                              environment: EnvironmentValues())
            controller.view.layoutIfNeeded()
            assertOnRowEdge(collection, pitch: pitch, row: 3_001)
        }
    }

    func testRowsThatChangeHeightKeepTheTopRowOnItsEdgeInTheSameLayoutPass() {
        let scroll = PrototypeGuideScrollController()
        host { controller, collection in
            let lead = min(PrototypeLayout.smallGap, PrototypeLayout.rowGap)
            controller.update(guide(pitch: 64, scroll: scroll, initial: .init(row: rows[1_200], relativeOffset: -lead)),
                              environment: EnvironmentValues())
            controller.view.layoutIfNeeded()
            assertOnRowEdge(collection, pitch: 64, row: 1_200)
            // Grown to fill the guide, then back (rotation), at an odd pitch on a display pixel.
            for pitch: CGFloat in [86, 71.5, 64] {
                controller.update(guide(pitch: pitch, scroll: scroll, initial: .init(row: rows[1_200], relativeOffset: -lead)),
                                  environment: EnvironmentValues())
                controller.view.layoutIfNeeded()
                assertOnRowEdge(collection, pitch: pitch, row: 1_200)
                XCTAssertFalse(collection.isDecelerating)
            }
            XCTAssertEqual(scroll.scrollCommandCount, 0)
        }
    }
}
#endif

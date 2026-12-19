#if os(iOS)
@testable import FeatureLiveTV
import UIKit
import XCTest

/// A tablet's guide shows at most the TV guide's row count: its rows grow to fill the list instead of adding rows.
@MainActor
final class LiveTVGuideRowCountTests: XCTestCase {
    private func shownRows(room: CGFloat, width: CGFloat, scale: CGFloat) -> Int {
        let height = max(PrototypeLayout.baseRowHeight(for: width),
                         PrototypeLayout.touchRowHeight(filling: room, width: width, scale: scale))
        let pitch = PrototypeLayout.pixelAligned(height, scale: scale) + PrototypeLayout.rowGap
        let lead = min(PrototypeLayout.smallGap, PrototypeLayout.rowGap)
        let list = PrototypeGuideCollectionLayout.wholeRowsHeight(available: room, pitch: pitch, gap: PrototypeLayout.rowGap)
        return Int(((list - lead + PrototypeLayout.rowGap) / pitch).rounded())
    }

    func testTabletShowsTheTVGuidesRowCountInATallList() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Tablet layout")
        for room: CGFloat in [700, 768, 900, 1_100] {
            for scale: CGFloat in [1, 2, 3] {
                XCTAssertEqual(shownRows(room: room, width: 820, scale: scale), PrototypeLayout.touchMaxVisibleRows,
                               "room \(room) @\(scale)x")
            }
        }
        XCTAssertEqual(PrototypeLayout.touchMaxVisibleRows, 9)
    }

    func testTabletKeepsItsMinimumRowInAShortList() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Tablet layout")
        // A short list (landscape) keeps the 56 pt row and shows fewer rows, never cramped ones.
        XCTAssertEqual(PrototypeLayout.touchRowHeight(filling: 300, width: 1_180, scale: 2) < PrototypeLayout.regularRowHeight, true)
        XCTAssertLessThan(shownRows(room: 300, width: 1_180, scale: 2), PrototypeLayout.touchMaxVisibleRows)
    }

    func testCompactWidthKeepsItsRows() {
        XCTAssertEqual(PrototypeLayout.touchRowHeight(filling: 900, width: 374, scale: 3), 0)
    }
}
#endif

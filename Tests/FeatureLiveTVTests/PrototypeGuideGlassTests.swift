#if DEBUG && canImport(SwiftUI) && canImport(UIKit)
import CoreGraphics
import CoreUI
import FeatureLiveTVCore
import XCTest
@testable import FeatureLiveTV

final class PrototypeGuideGlassTests: XCTestCase {
    override func setUp() { super.setUp(); LiveTVGlassLayout.override = .hd1080 }
    override func tearDown() { LiveTVGlassLayout.override = nil; super.tearDown() }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func program(from: TimeInterval, to: TimeInterval) -> LiveTVPrototypeProgram {
        LiveTVPrototypeProgram(
            id: "p", channelID: "c", title: "Show", subtitle: "",
            start: now.addingTimeInterval(from), end: now.addingTimeInterval(to))
    }

    func testToneFollowsTheClock() {
        XCTAssertEqual(PrototypeGuideTone(program: program(from: 600, to: 1_800), now: now), .upcoming)
        XCTAssertEqual(PrototypeGuideTone(program: program(from: -600, to: 600), now: now), .onNow)
        XCTAssertEqual(PrototypeGuideTone(program: program(from: -600, to: 0), now: now), .ended)
        XCTAssertEqual(PrototypeGuideTone(program: program(from: 0, to: 600), now: now), .onNow)
        XCTAssertEqual(PrototypeGuideTone(program: nil, now: now), .noData)
    }

    func testToneFillAndInkOpacities() {
        XCTAssertEqual(PrototypeGuideTone.upcoming.fillOpacity, 0.065)
        XCTAssertEqual(PrototypeGuideTone.onNow.fillOpacity, 0.065)
        XCTAssertEqual(PrototypeGuideTone.ended.fillOpacity, 0.035)
        XCTAssertEqual(PrototypeGuideTone.noData.fillOpacity, 0.035)
        XCTAssertEqual(PrototypeGuideTone.upcoming.inkOpacity, 1)
        XCTAssertEqual(PrototypeGuideTone.onNow.inkOpacity, 0.8)
        XCTAssertEqual(PrototypeGuideTone.ended.inkOpacity, 0.55)
        XCTAssertEqual(PrototypeGuideTone.noData.inkOpacity, 0.5)
    }

    func testFocusScaleGrowsNarrowCellsMore() {
        XCTAssertEqual(PrototypeGuideCellMetrics.focusScale(cellWidth: 601), 1.02)
        XCTAssertEqual(PrototypeGuideCellMetrics.focusScale(cellWidth: 600), 1.04)
        XCTAssertEqual(PrototypeGuideCellMetrics.focusScale(cellWidth: 346), 1.04)
    }

    func testTitleHidesBelowOneHundredTenPoints() {
        XCTAssertFalse(PrototypeGuideCellMetrics.showsTitle(cellWidth: 109.9))
        XCTAssertTrue(PrototypeGuideCellMetrics.showsTitle(cellWidth: 110))
    }

    func testFocusedFillEndsWhereNowIsOnScreen() {
        // Mockup: 346 pt cell, now 259.1 pt in → fill drawn 259.1 pt scaled about the centre.
        let width: CGFloat = 346
        let scale = PrototypeGuideCellMetrics.focusScale(cellWidth: width)
        let fill = PrototypeGuideCellMetrics.elapsedFillWidth(elapsed: 259.1, cellWidth: width, scale: scale)
        let screenRight = width / 2 + (fill - width / 2) * scale
        XCTAssertEqual(screenRight, 259.1, accuracy: 0.001)
        XCTAssertEqual(fill, 346 / 2 + (259.1 - 346 / 2) / scale, accuracy: 0.001)
    }

    func testFocusedFillClampsToTheCell() {
        XCTAssertEqual(PrototypeGuideCellMetrics.elapsedFillWidth(elapsed: 0, cellWidth: 300, scale: 1.04), 0)
        XCTAssertEqual(PrototypeGuideCellMetrics.elapsedFillWidth(elapsed: -20, cellWidth: 300, scale: 1.04), 0)
        XCTAssertEqual(
            PrototypeGuideCellMetrics.elapsedFillWidth(elapsed: 900, cellWidth: 300, scale: 1),
            300, accuracy: 0.001)
    }

    func testRulerLabelIsGoneOnceItsHalfHourEnds() {
        let tick = now.addingTimeInterval(-1_800)
        XCTAssertTrue(PrototypeGuideCellMetrics.isGone(tickStart: tick, now: now))
        XCTAssertFalse(PrototypeGuideCellMetrics.isGone(tickStart: tick.addingTimeInterval(1), now: now))
    }

    #if os(tvOS)
    /// The narrowed column keeps the full logo box with numbers hidden, and shrinks the logo's cell to the zone when they show.
    func testLogoReferenceCellFitsTheNarrowedLogoZone() {
        let zoneWithoutNumbers = PrototypeLayout.stationColumnWidth - PrototypeLayout.plateLeadingInset - PrototypeLayout.plateLogoTrailingInset
        XCTAssertGreaterThanOrEqual(zoneWithoutNumbers, 164)
        XCTAssertEqual(PrototypeGuidePlateContent.logoReferenceWidth(zoneWidth: zoneWithoutNumbers, scale: 1), 252)
        let zoneWithNumbers = zoneWithoutNumbers - PrototypeLayout.plateNumberWidth
        let reference = PrototypeGuidePlateContent.logoReferenceWidth(zoneWidth: zoneWithNumbers, scale: 1)
        XCTAssertEqual(reference * 164 / 252, zoneWithNumbers, accuracy: 0.001, "the logo box is exactly the zone")
    }

    func testLiquidGlassGuideMetrics() {
        XCTAssertEqual(PrototypeLayout.rowHeight, 82)
        XCTAssertEqual(PrototypeLayout.rowGap, 10)
        XCTAssertEqual(PrototypeLayout.stationColumnWidth, 204)
        XCTAssertEqual(PrototypeLayout.columnGap, 12)
        XCTAssertEqual(PrototypeLayout.cellGap, 12)
        XCTAssertEqual(PrototypeLayout.rowRadius, 24)
        XCTAssertEqual(PrototypeLayout.rulerHeight, 52)
        // First cell starts 216 pt right of the plate's leading edge.
        XCTAssertEqual(PrototypeLayout.stationColumnWidth + PrototypeLayout.columnGap, 216)
        // 1696 pt guide: the ruler spans 2 h across the timeline width.
        XCTAssertEqual(PrototypeLayout.timelineWidth(for: 1_696), 1_480)
    }
    #endif
}
#endif

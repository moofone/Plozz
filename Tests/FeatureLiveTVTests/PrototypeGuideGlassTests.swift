#if DEBUG && canImport(SwiftUI) && canImport(UIKit)
import CoreGraphics
import CoreUI
import FeatureLiveTVCore
import SwiftUI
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

    /// Already playing: the SDK glass path is taken exactly when a picture plays under the guide on tvOS 26 with transparency allowed.
    func testPlayingGlassIsTheSDKPathOnlyWhenAPictureIsPlayingAndTransparencyIsAllowed() {
        func uses(picture: Bool = true, multiview: Bool = false, reduce: Bool = false, contrast: Bool = false, sdk: Bool = true) -> Bool {
            PrototypePlayingGlass.usesSDKGlass(
                hasPicture: picture, isMultiview: multiview, reduceTransparency: reduce, increasedContrast: contrast, sdkHasLiquidGlass: sdk)
        }
        XCTAssertTrue(uses())
        XCTAssertFalse(uses(picture: false), "nothing playing keeps today's look")
        XCTAssertFalse(uses(multiview: true))
        XCTAssertFalse(uses(reduce: true), "Reduce Transparency keeps the opaque fills")
        XCTAssertFalse(uses(contrast: true))
        XCTAssertFalse(uses(sdk: false), "older systems keep their fallback")
    }

    /// The mockup's glass-row values: focus lifts to white 24% (no rim, no shadow), text shadows replace scrims.
    func testPlayingGlassValuesFollowTheMockup() {
        XCTAssertEqual(PrototypePlayingGlass.focusFillOpacity, 0.24)
        XCTAssertEqual(PrototypePlayingGlass.textShadowOpacity, 0.45)
        XCTAssertEqual(PrototypePlayingGlass.rulerShadowOpacities, [0.55, 0.5])
        XCTAssertEqual(PrototypePlayingGlass.rulerShadowRadii, [1.5, 7], "CSS blur 3 and 14 are radius 1.5 and 7")
    }

    #if os(tvOS)
    /// The hero's glass panel: the mockup's 28/32 outsets and 40 radius, scaled by the layout's UI factor (1 at 1080, 0.9 at 4K).
    func testHeroGlassPanelFollowsTheMockupAtBothSizes() {
        XCTAssertEqual([PrototypeGlassHero.backingVerticalOutset, PrototypeGlassHero.backingHorizontalOutset, PrototypeGlassHero.backingCornerRadius], [28, 32, 40])
        XCTAssertEqual(LiveTVGlassLayout.hd1080.ui(PrototypeGlassHero.backingCornerRadius), 40)
        XCTAssertEqual(LiveTVGlassLayout.uhd4K.ui(PrototypeGlassHero.backingCornerRadius), 36, accuracy: 0.001)
        XCTAssertEqual(LiveTVGlassLayout.uhd4K.ui(PrototypeGlassHero.backingHorizontalOutset), 28.8, accuracy: 0.001)
    }

    /// The row host carries the glass flag into every row, so a row's glass and its cells agree.
    func testRowHostCarriesTheGlassFlag() {
        var environment = EnvironmentValues()
        XCTAssertFalse(PrototypeNativeGuideList<Int, EmptyView>.RowEnvironment(environment).glassRows)
        environment.prototypeGuideGlassRows = true
        XCTAssertTrue(PrototypeNativeGuideList<Int, EmptyView>.RowEnvironment(environment).glassRows)
    }
    #endif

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

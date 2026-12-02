import CoreGraphics
import XCTest
@testable import FeatureLiveTV

final class GlassPanelLogicTests: XCTestCase {
    // MARK: Quick menu

    private func entry(
        _ id: String, _ kind: LiveTVGlassQuickMenuKind, selected: Bool = false
    ) -> LiveTVGlassQuickMenuEntry {
        LiveTVGlassQuickMenuEntry(id: id, kind: kind, title: id, isSelected: selected)
    }

    func testTrayLayoutMatchesMockupGeometry() {
        let layout = LiveTVGlassQuickMenuLayout(
            entries: [
                entry("f1", .favoriteFilter, selected: true), entry("f2", .favoriteFilter),
                entry("all", .allChannels),
                entry("groups", .facet), entry("providers", .facet),
                entry("search", .tool), entry("mv", .tool), entry("new", .newFilter), entry("manage", .tool)
            ],
            headingWidth: 300
        )
        XCTAssertEqual(layout.width, 560)
        XCTAssertEqual(layout.height, 516)
        XCTAssertEqual(layout.frames["f1"]?.minY, 80)
        XCTAssertEqual(layout.frames["f2"]?.minY, 150)
        XCTAssertEqual(layout.frames["all"], CGRect(x: 14, y: 220, width: 532, height: 60))
        XCTAssertEqual(layout.trayFrame, CGRect(x: 14, y: 296, width: 532, height: 206))
        XCTAssertEqual(layout.frames["groups"]?.minY, 306)
        XCTAssertEqual(layout.frames["providers"]?.minY, 362)
        XCTAssertEqual(layout.frames["search"], CGRect(x: 28, y: 430, width: 58, height: 58))
        XCTAssertEqual(layout.frames["new"]?.minX, 28 + 2 * 72)
        XCTAssertEqual(layout.frames["manage"]?.minX, 28 + 3 * 72)
        XCTAssertEqual(layout.initialFocusID, "f1")
    }

    func testEventsRowFollowsAllChannelsAsARowAboveTheTray() {
        let layout = LiveTVGlassQuickMenuLayout(
            entries: [entry("all", .allChannels), entry("events", .events), entry("search", .tool)], headingWidth: 0)
        XCTAssertEqual(layout.frames["all"], CGRect(x: 14, y: 80, width: 532, height: 60))
        XCTAssertEqual(layout.frames["events"], CGRect(x: 14, y: 140, width: 532, height: 60))
        XCTAssertEqual(layout.entries.map(\.id), ["all", "events", "search"])
        XCTAssertGreaterThan(layout.trayFrame?.minY ?? 0, 200)
    }

    func testWideHeadingWidensSheet() {
        let layout = LiveTVGlassQuickMenuLayout(entries: [entry("all", .allChannels)], headingWidth: 700)
        XCTAssertEqual(layout.width, 728)
        XCTAssertNil(layout.trayFrame)
        XCTAssertNil(layout.captionFrame)
    }

    func testNewFilterIsLargeRowOnlyWithoutFavoriteFilters() {
        let without = LiveTVGlassQuickMenuLayout(
            entries: [entry("new", .newFilter), entry("all", .allChannels)], headingWidth: 0
        )
        XCTAssertEqual(without.frames["new"]?.height, 70)
        XCTAssertEqual(without.frames["all"]?.minY, 150)
        XCTAssertNil(without.trayFrame)

        let with = LiveTVGlassQuickMenuLayout(
            entries: [entry("f", .favoriteFilter), entry("new", .newFilter)], headingWidth: 0
        )
        XCTAssertEqual(with.frames["new"]?.width, 58)
        XCTAssertNotNil(with.trayFrame)
    }

    func testUnsuppliedEntriesAreNotDrawn() {
        let layout = LiveTVGlassQuickMenuLayout(
            entries: [entry("all", .allChannels), entry("search", .tool)], headingWidth: 0
        )
        XCTAssertEqual(Set(layout.frames.keys), ["all", "search"])
        XCTAssertEqual(layout.entries.map(\.id), ["all", "search"])
        XCTAssertEqual(layout.height, 80 + 60 + 16 + 10 + 12 + 58 + 14 + 14)
        XCTAssertEqual(layout.initialFocusID, "all")
    }

    // MARK: List panel

    func testListPanelHeightAndScrollOffset() {
        let metrics = LiveTVGlassListMetrics(
            width: 560, padding: 14, rowHeight: 62, labelHeight: 52,
            fontSize: 28, cornerRadius: 40, maxHeight: 400
        )
        let rows = (0..<12).map { LiveTVGlassListItem.row(.init(id: "r\($0)", title: "r\($0)")) }
        XCTAssertEqual(metrics.panelHeight(for: Array(rows.prefix(2))), 2 * 62 + 28)
        XCTAssertEqual(metrics.panelHeight(for: rows), 400)
        XCTAssertEqual(metrics.scrollOffset(items: rows, focusedID: "r0"), 0)
        // Visible window is 372; row 11 ends at 744; wants 744 + 124 - 372 capped to total - visible = 372.
        XCTAssertEqual(metrics.scrollOffset(items: rows, focusedID: "r11"), 372)
        XCTAssertEqual(metrics.scrollOffset(items: Array(rows.prefix(3)), focusedID: "r2"), 0)
    }

    func testListItemHeightsAndFocusability() {
        let metrics = LiveTVGlassListMetrics.contextMenu
        XCTAssertEqual(metrics.height(of: .gap(id: "g")), 18)
        XCTAssertEqual(metrics.height(of: .divider(id: "d")), 25)
        XCTAssertEqual(metrics.height(of: .label("x")), 52)
        XCTAssertEqual(metrics.height(of: .spacer(70)), 70)
        XCTAssertTrue(LiveTVGlassListItem.title(id: "t", text: "t").isFocusable)
        XCTAssertFalse(LiveTVGlassListItem.footer("f").isFocusable)
    }

    // MARK: Context menu

    private let canvas = CGSize(width: 1920, height: 1080)

    func testContextMenuHeight() {
        XCTAssertEqual(LiveTVGlassContextMenuGeometry.height(entryCount: 5), 338)
    }

    func testContextMenuOpensBelowCellWhenItFits() {
        let cell = CGRect(x: 600, y: 424, width: 400, height: 82)
        let origin = LiveTVGlassContextMenuGeometry.origin(forCellFrame: cell, canvas: canvas, entryCount: 5)
        XCTAssertEqual(origin, CGPoint(x: 612, y: 520))
    }

    func testContextMenuOpensAboveCellNearBottom() {
        let cell = CGRect(x: 600, y: 900, width: 400, height: 82)
        let origin = LiveTVGlassContextMenuGeometry.origin(forCellFrame: cell, canvas: canvas, entryCount: 5)
        XCTAssertEqual(origin.y, 900 - 338 - 14)
    }

    func testContextMenuClampsHorizontally() {
        let left = LiveTVGlassContextMenuGeometry.origin(
            forCellFrame: CGRect(x: 0, y: 100, width: 300, height: 82), canvas: canvas, entryCount: 4
        )
        XCTAssertEqual(left.x, 144)
        let right = LiveTVGlassContextMenuGeometry.origin(
            forCellFrame: CGRect(x: 1700, y: 100, width: 300, height: 82), canvas: canvas, entryCount: 4
        )
        XCTAssertEqual(right.x, 1920 - 80 - 500)
    }

    // MARK: Channel panel

    private func programs(_ count: Int, tomorrowFrom: Int? = nil) -> [LiveTVGlassUpcomingProgram] {
        (0..<count).map { index in
            LiveTVGlassUpcomingProgram(
                id: "p\(index)", title: "P\(index)", timeText: "\(index):00",
                startsTomorrow: tomorrowFrom.map { index >= $0 } ?? false
            )
        }
    }

    func testUpcomingIsCappedAtSix() {
        let rows = LiveTVGlassChannelPanelLayout.upcomingRows(programs(9), room: 10_000)
        XCTAssertEqual(rows.count, 6)
    }

    func testUpcomingDropsRowsThatDoNotFit() {
        let rows = LiveTVGlassChannelPanelLayout.upcomingRows(programs(6), room: 54 * 3 + 10)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(LiveTVGlassChannelPanelLayout.upcomingRows(programs(3), room: 53).isEmpty)
    }

    func testTomorrowSeparatorAppearsOnceBeforeFirstNextDayProgramme() {
        let rows = LiveTVGlassChannelPanelLayout.upcomingRows(programs(5, tomorrowFrom: 2), room: 10_000)
        XCTAssertEqual(rows.map(\.id), ["p0", "p1", "separator", "p2", "p3", "p4"])
    }

    func testSeparatorCostCountsTowardRoom() {
        let items = programs(4, tomorrowFrom: 1)
        // p0 (54) + separator (42) + p1 (54) = 150 fits; p2 would need 204.
        let rows = LiveTVGlassChannelPanelLayout.upcomingRows(items, room: 150)
        XCTAssertEqual(rows.map(\.id), ["p0", "separator", "p1"])
    }

    func testPanelGeometryAndRoom() {
        XCTAssertEqual(LiveTVGlassChannelPanelLayout.originX(canvasWidth: 1920), 1280)
        XCTAssertEqual(LiveTVGlassChannelPanelLayout.maxHeight(canvasHeight: 1080), 1000)
        let withProgram = LiveTVGlassChannelPanelLayout.upcomingRoom(
            canvasHeight: 1080, hasProviders: false, hasProgram: true
        )
        let withoutProgram = LiveTVGlassChannelPanelLayout.upcomingRoom(
            canvasHeight: 1080, hasProviders: false, hasProgram: false
        )
        XCTAssertGreaterThan(withoutProgram, withProgram)
        let withProviders = LiveTVGlassChannelPanelLayout.upcomingRoom(
            canvasHeight: 1080, hasProviders: true, hasProgram: true
        )
        XCTAssertLessThan(withProviders, withProgram)
    }
}

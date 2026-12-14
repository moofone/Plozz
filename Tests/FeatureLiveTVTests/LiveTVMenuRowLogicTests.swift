import CoreUI
import FeatureLiveTVCore
import XCTest
@testable import FeatureLiveTV

/// Remote-map rows R1–R7 as pure routing: the menu row's stops, where each press goes, and where focus lands on leaving it.
final class LiveTVMenuRowLogicTests: XCTestCase {
    private typealias Row = LiveTVMenuRowNavigation

    private func row(
        showsMultiview: Bool = true, primary: LiveTVHeroActions.Primary = .watch(resumes: false),
        hasChannel: Bool = true, canOpenSidebar: Bool = true, watchIsEnabled: Bool = true
    ) -> Row {
        Row(
            items: Row.items(
                hasChannel: hasChannel, showsMultiview: showsMultiview, primary: primary, watchIsEnabled: watchIsEnabled),
            canOpenSidebar: canOpenSidebar)
    }

    func testRowOrderIsHeadingSearchWatchMultiviewFavouriteInfo() {
        XCTAssertEqual(row().items, [.heading, .search, .watch, .multiview, .favourite, .info])
        XCTAssertEqual(
            Row.items(hasChannel: true, showsMultiview: true, primary: .watch(resumes: false), showsSearch: false),
            [.heading, .watch, .multiview, .favourite, .info], "without Search the heading stands alone")
    }

    func testHiddenStopsAreNotInTheRow() {
        XCTAssertEqual(row(showsMultiview: false).items, [.heading, .search, .watch, .favourite, .info], "no Multiview")
        XCTAssertEqual(row(primary: .none).items, [.heading, .search, .multiview, .favourite, .info], "an ended programme has no Watch")
        XCTAssertEqual(row(watchIsEnabled: false).items, [.heading, .search, .multiview, .favourite, .info], "an idle event cannot be watched")
        XCTAssertEqual(row(hasChannel: false).items, [.heading, .search], "no channel, only the heading and Search")
        XCTAssertEqual(row(primary: .upcoming).items.prefix(3), [.heading, .search, .watch], "a later programme is Watch Live")
    }

    func testR2R3RightAndLeftWalkTheRowAndRightOnInfoStays() {
        let row = row()
        XCTAssertEqual(row.move(from: .heading, .trailing), .focus(.search), "R3 the heading's Search is beside it")
        XCTAssertEqual(row.move(from: .search, .trailing), .focus(.watch), "R3 Search crosses to Watch")
        XCTAssertEqual(row.move(from: .watch, .trailing), .focus(.multiview))
        XCTAssertEqual(row.move(from: .multiview, .trailing), .focus(.favourite))
        XCTAssertEqual(row.move(from: .favourite, .trailing), .focus(.info))
        XCTAssertEqual(row.move(from: .info, .trailing), .stay, "R2 Right on Info stays")
        XCTAssertEqual(row.move(from: .info, .leading), .focus(.favourite))
        XCTAssertEqual(row.move(from: .favourite, .leading), .focus(.multiview))
        XCTAssertEqual(row.move(from: .multiview, .leading), .focus(.watch))
        XCTAssertEqual(row.move(from: .watch, .leading), .focus(.search), "R3 Left from Watch is Search")
        XCTAssertEqual(row.move(from: .search, .leading), .focus(.heading))
    }

    func testR2R3SkipHiddenStopsInBothDirections() {
        let noMultiview = row(showsMultiview: false)
        XCTAssertEqual(noMultiview.move(from: .watch, .trailing), .focus(.favourite))
        XCTAssertEqual(noMultiview.move(from: .favourite, .leading), .focus(.watch))
        let noWatch = row(primary: .none)
        XCTAssertEqual(noWatch.move(from: .search, .trailing), .focus(.multiview), "R3 the first visible hero button")
        XCTAssertEqual(noWatch.move(from: .multiview, .leading), .focus(.search))
        let neither = row(showsMultiview: false, primary: .none)
        XCTAssertEqual(neither.move(from: .search, .trailing), .focus(.favourite))
        XCTAssertEqual(neither.move(from: .favourite, .leading), .focus(.search))
        let alone = row(hasChannel: false)
        XCTAssertEqual(alone.move(from: .search, .trailing), .stay, "no channel, nothing to cross to")
    }

    func testR1LeftFromTheHeadingOpensTheSidebarOnlyWhenThereIsOne() {
        XCTAssertEqual(row().move(from: .heading, .leading), .openSidebar)
        XCTAssertEqual(row(canOpenSidebar: false).move(from: .heading, .leading), .native)
    }

    func testR4DownLeavesForTheGuideFromEveryStop() {
        let row = row()
        for item in row.items { XCTAssertEqual(row.move(from: item, .down), .returnToGuide, "\(item)") }
    }

    func testR5UpFromTheHeadingOrSearchGoesToWatchAndDoesNothingOnTheHerosButtons() {
        let row = row()
        // The heading and Search sit on the guide's time row, below and left of the hero: Up reaches Watch.
        XCTAssertEqual(row.move(from: .heading, .up), .focus(.watch))
        XCTAssertEqual(row.move(from: .search, .up), .focus(.watch))
        for item in row.items where item != .heading && item != .search {
            XCTAssertEqual(row.move(from: item, .up), .stay, "\(item)")
        }
        XCTAssertEqual(row(primary: .none).move(from: .heading, .up), .focus(.multiview), "no Watch: the first hero button")
        // Alone (no channel), Up has nowhere to go.
        let alone = LiveTVMenuRowNavigation(items: [.heading, .search], canOpenSidebar: true)
        XCTAssertEqual(alone.move(from: .heading, .up), .stay)
        XCTAssertEqual(alone.move(from: .search, .up), .stay)
    }

    func testAStopOutsideTheRowIsLeftToTheFocusEngine() {
        XCTAssertEqual(row(showsMultiview: false).move(from: .multiview, .trailing), .native)
    }

    func testReturnToTheCellFocusCameFromWhenItIsAvailableAndOnScreen() {
        let cell = LiveTVGuideFocusTarget.program(channelID: "a", programID: "p")
        let onNow = LiveTVGuideFocusTarget.program(channelID: "a", programID: "now")
        let first = LiveTVGuideRowID(channelID: "z")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: cell, isAvailable: true, isRowVisible: true, rowOnNow: onNow, firstVisibleRow: first), .item(cell))
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: cell, isAvailable: true, isRowVisible: false, rowOnNow: onNow, firstVisibleRow: first), .plate(first),
            "scrolled away")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: nil, isAvailable: false, isRowVisible: false, rowOnNow: nil, firstVisibleRow: first), .plate(first),
            "nothing was focused yet")
        XCTAssertNil(LiveTVMenuRowReturn.resolve(
            last: nil, isAvailable: false, isRowVisible: false, rowOnNow: nil, firstVisibleRow: nil))
    }

    /// The owner's 18:09 state: the remembered programme ended and the guide rolled past it while focus sat on the heading.
    func testReturnToTheRowsProgrammeOnNowWhenTheRememberedProgrammeLeftTheGuide() {
        let ended = LiveTVGuideFocusTarget.program(channelID: "a", programID: "the-context")
        let onNow = LiveTVGuideFocusTarget.program(channelID: "a", programID: "newsnight")
        let first = LiveTVGuideRowID(channelID: "z")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: ended, isAvailable: false, isRowVisible: true, rowOnNow: onNow, firstVisibleRow: first), .item(onNow),
            "the programme left the window: that row's programme on now, not another row's plate")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: ended, isAvailable: false, isRowVisible: false, rowOnNow: onNow, firstVisibleRow: first), .plate(first),
            "the row scrolled away too: the first visible row's plate")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: ended, isAvailable: false, isRowVisible: true, rowOnNow: nil, firstVisibleRow: first), .plate(first),
            "the row left the guide")
    }

    /// A background guide refresh (server EPG reload, reorder or removal) while focus sits on the heading. Down/Back always land
    /// in the guide: the remembered item if it survived; else, with its row still on screen, that row's programme on now; else
    /// the first visible row's plate.
    func testReturnAfterABackgroundGuideRefreshWhileFocusIsOnTheHeading() {
        let held = LiveTVGuideFocusTarget.program(channelID: "a", programID: "held")
        let reloaded = LiveTVGuideFocusTarget.program(channelID: "a", programID: "reloaded-on-now")
        let first = LiveTVGuideRowID(channelID: "z")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: held, isAvailable: true, isRowVisible: true, rowOnNow: reloaded, firstVisibleRow: first), .item(held),
            "the reload kept the programme")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: held, isAvailable: false, isRowVisible: true, rowOnNow: reloaded, firstVisibleRow: first),
            .item(reloaded), "the reload replaced the programme: the row's programme on now")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: held, isAvailable: true, isRowVisible: false, rowOnNow: reloaded, firstVisibleRow: first), .plate(first),
            "a reorder moved the row off screen")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: held, isAvailable: false, isRowVisible: false, rowOnNow: nil, firstVisibleRow: first), .plate(first),
            "the reload removed the channel")
        let plate = LiveTVGuideFocusTarget.channel("a")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(
                last: plate, isAvailable: true, isRowVisible: false, rowOnNow: reloaded, firstVisibleRow: first), .plate(first),
            "a remembered plate whose row moved off screen: the first visible row's plate")
    }

    /// The hand-off gate only governs focus the guide holds: with focus in the menu row or a panel it gates nothing, so the
    /// target Down and Back resolve to is never disabled (the owner's 18:09 no-op).
    func testContentHandOffGatesOnlyFocusTheGuideHolds() {
        func required(holds: Bool, rail: Bool = false, restoring: Bool = false, sameRow: Bool = true, available: Bool = false) -> Bool {
            LiveTVContentFocusHandoff.isRequired(
                guideHoldsFocus: holds, isPresented: true, railActive: rail, isRestoringFocus: restoring,
                rememberedIsOnSelectedRow: sameRow, rememberedIsAvailable: available)
        }
        XCTAssertTrue(required(holds: true), "the focused programme left the guide: hand focus to the row's replacement")
        XCTAssertFalse(required(holds: false), "focus is in the menu row or a panel: nothing in the guide is gated")
        XCTAssertFalse(required(holds: true, available: true), "the remembered item is still there")
        XCTAssertFalse(required(holds: true, sameRow: false))
        XCTAssertFalse(required(holds: true, rail: true))
        XCTAssertFalse(required(holds: true, restoring: true), "restoration has its own gate")
    }

    func testWatchTitleFollowsThePrimaryAction() {
        XCTAssertEqual(LiveTVWatchTitle.resolve(primary: .watch(resumes: false)), .watch)
        XCTAssertEqual(LiveTVWatchTitle.resolve(primary: .watch(resumes: true)), .resume)
        XCTAssertEqual(LiveTVWatchTitle.resolve(primary: .upcoming), .watchLive)
        XCTAssertNil(LiveTVWatchTitle.resolve(primary: .none))
        XCTAssertTrue(LiveTVWatchTitle.watch.showsTimeLeft)
        XCTAssertTrue(LiveTVWatchTitle.resume.showsTimeLeft)
        XCTAssertFalse(LiveTVWatchTitle.watchLive.showsTimeLeft, "a later programme has no time left")
    }

    func testTheHeadingCountIsAlwaysTheShortForm() {
        XCTAssertEqual(LiveTVMenuRowHeading.count(950), "950")
        XCTAssertEqual(LiveTVMenuRowHeading.count(9_612), "9.6k")
        XCTAssertEqual(LiveTVMenuRowHeading.count(12_480), "12.4k")
        XCTAssertEqual(LiveTVMenuRowHeading.count(120_000), "120k")
        XCTAssertNotEqual(LiveTVMenuRowHeading.count(9_612), "9612")
    }

    #if os(tvOS)
    func testTheHeadingIsOneLineOfNameAndChevron() {
        let name = LiveTVGlassTextMeasure.width("My Channels", size: PrototypeGlassHeading.fontSize, weight: .bold)
        XCTAssertEqual(LiveTVGlassQuickMenuLayout.headingWidth(title: "My Channels"),
                       (2 * PrototypeGlassHeading.horizontalPadding + name
                        + PrototypeGlassHeading.chevronGap + PrototypeGlassHeading.chevronSize).rounded(.up))
        // A longer name widens it.
        XCTAssertGreaterThan(LiveTVGlassQuickMenuLayout.headingWidth(title: "French Kids and Family"),
                             LiveTVGlassQuickMenuLayout.headingWidth(title: "Canada"))
        // Watch's height; the name a little larger than Watch's type; the chevron darker than the hero's secondary words.
        XCTAssertEqual(PrototypeGlassHeading.height, PrototypeGlassHero.buttonHeight)
        XCTAssertGreaterThan(PrototypeGlassHeading.fontSize, PrototypeGlassHero.buttonFontSize)
        XCTAssertLessThan(PrototypeGlassHeading.chevronOpacity, PrototypeGlassHero.buttonSecondaryOpacity)
        XCTAssertLessThanOrEqual(PrototypeGlassHeading.fontSize * 1.2, PrototypeGlassHeading.height)
    }

    /// The heading sits at the start of the guide's time row, centred on it, inside the sheet, and may run on to just before the
    /// second time label (the first is left out).
    func testTheHeadingSitsOnTheGuidesTimeRowInsideTheSheet() {
        for glass in [LiveTVGlassLayout.hd1080, .uhd4K] {
            let center = PrototypeGlassHeading.centerY(glass)
            XCTAssertEqual(center, glass.guideTop + glass.rulerHeight / 2)
            let height = glass.ui(PrototypeGlassHeading.height)
            XCTAssertEqual(glass.heroBlockBottom + PrototypeGlassHero.headingDropPoints(glass), center + height / 2, accuracy: 0.001)
            let sheet = PrototypeGuideBacking.placement(glass: glass, canvas: CGSize(width: 1_920, height: 1_080), rowsBottom: 1_000).frame
            XCTAssertLessThanOrEqual(sheet.minY, center - height / 2 - glass.ui(PrototypePlayingGlass.headingTopMargin) + 0.001)
            // Clear of the first row, even scaled up by focus.
            let firstRow = glass.guideTop + glass.rulerHeight + glass.rulerRowGap
            XCTAssertLessThan(center + height * 1.07 / 2, firstRow)
            // Wider than the logo column, short of the second time label.
            let width = PrototypeGlassHeading.maxWidth(glass)
            XCTAssertGreaterThan(width, glass.plateWidth)
            let timelineX = glass.leadingInset + glass.plateWidth + glass.cellGap
            let secondLabelX = timelineX + (1_920 - glass.trailingInset - timelineX) * 1_800 / glass.windowSeconds
                + PrototypeLayout.rulerLabelInset
            XCTAssertLessThan(glass.headingLeadingX + width, secondLabelX)
        }
    }

    /// The time whose half hour holds the timeline's leading edge is left out; the next one shows.
    func testTheFirstTimeLabelIsLeftOut() {
        XCTAssertTrue(PrototypeGuideCellMetrics.isLeadingRulerLabel(offset: 0, tickX: 0, tickWidth: 400))
        XCTAssertFalse(PrototypeGuideCellMetrics.isLeadingRulerLabel(offset: 0, tickX: 400, tickWidth: 400))
        // Paged part-way into a half hour, that half hour's time is the one left out.
        XCTAssertTrue(PrototypeGuideCellMetrics.isLeadingRulerLabel(offset: 650, tickX: 400, tickWidth: 400))
        XCTAssertFalse(PrototypeGuideCellMetrics.isLeadingRulerLabel(offset: 650, tickX: 800, tickWidth: 400))
        XCTAssertFalse(PrototypeGuideCellMetrics.isLeadingRulerLabel(offset: 650, tickX: 0, tickWidth: 400))
    }
    #endif

    func testRowStopIdentifiersAreDistinctAndStable() {
        let ids = LiveTVMenuRowItem.allCases.map(\.accessibilityIdentifier)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(LiveTVMenuRowItem.heading.accessibilityIdentifier, "live-tv-heading")
        XCTAssertEqual(LiveTVMenuRowItem.watch.accessibilityIdentifier, "live-tv-info-watch")
    }

    // MARK: Play/Pause (G8, R7, I2, X1)

    private func route(
        isActive: Bool = true, intro: Bool = false, fullScreen: Bool = false, multiview: Bool = false,
        ownsGuide: Bool = true, presentation: LiveTVPrototypeGlassPresentation = .none, hasWatch: Bool = true
    ) -> LiveTVPlayPauseRoute {
        .resolve(
            isActive: isActive, showsPreviewIntroduction: intro, isFullScreenPicture: fullScreen, isMultiview: multiview,
            ownsGuide: ownsGuide, presentation: presentation, hasWatchAction: hasWatch)
    }

    func testPlayPauseIsTheWatchActionOnTheGuideAndItsInfoPanel() {
        XCTAssertEqual(route(), .watch, "G8 / R7")
        XCTAssertEqual(route(presentation: .rightPanel(channelID: "a")), .watch, "I2")
    }

    func testPlayPauseKeepsItsOldMeaningWhereTheGuideDoesNotOwnThePress() {
        XCTAssertEqual(route(fullScreen: true), .ignore, "X1 full-screen playback has its own")
        XCTAssertEqual(route(fullScreen: true, multiview: true), .multiviewPlayPause, "X1 Multiview")
        XCTAssertEqual(route(multiview: true), .multiviewPlayPause, "X1 Multiview")
        XCTAssertEqual(route(ownsGuide: false), .multiviewPlayPause, "X1 sheets and search")
        XCTAssertEqual(route(intro: true), .ignore)
        XCTAssertEqual(route(isActive: false), .ignore)
        for presentation: LiveTVPrototypeGlassPresentation in [
            .rail, .quickMenu, .filterOptions(rowID: "all"), .filterMove(rowID: "filter:a"), .favouriteFilters,
            .tagPicker(editing: nil, origin: .tray), .lineup, .context(channelID: "a", programID: nil)
        ] {
            XCTAssertEqual(route(presentation: presentation), .multiviewPlayPause, "X1 \(presentation)")
        }
    }

    func testPlayPauseWithNothingToWatchKeepsItsOldMeaning() {
        XCTAssertEqual(route(hasWatch: false), .multiviewPlayPause, "an ended programme has no Watch action")
    }
}

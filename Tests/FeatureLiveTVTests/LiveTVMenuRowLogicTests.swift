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

    func testRowOrderIsHeadingWatchMultiviewFavouriteInfo() {
        XCTAssertEqual(row().items, [.heading, .watch, .multiview, .favourite, .info])
    }

    func testHiddenStopsAreNotInTheRow() {
        XCTAssertEqual(row(showsMultiview: false).items, [.heading, .watch, .favourite, .info], "no Multiview")
        XCTAssertEqual(row(primary: .none).items, [.heading, .multiview, .favourite, .info], "an ended programme has no Watch")
        XCTAssertEqual(row(watchIsEnabled: false).items, [.heading, .multiview, .favourite, .info], "an idle event cannot be watched")
        XCTAssertEqual(row(hasChannel: false).items, [.heading], "no channel, only the heading")
        XCTAssertEqual(row(primary: .upcoming).items.prefix(2), [.heading, .watch], "a later programme is Watch Live")
    }

    func testR2R3RightAndLeftWalkTheRowAndRightOnInfoStays() {
        let row = row()
        XCTAssertEqual(row.move(from: .heading, .trailing), .focus(.watch), "R3 the heading crosses to Watch")
        XCTAssertEqual(row.move(from: .watch, .trailing), .focus(.multiview))
        XCTAssertEqual(row.move(from: .multiview, .trailing), .focus(.favourite))
        XCTAssertEqual(row.move(from: .favourite, .trailing), .focus(.info))
        XCTAssertEqual(row.move(from: .info, .trailing), .stay, "R2 Right on Info stays")
        XCTAssertEqual(row.move(from: .info, .leading), .focus(.favourite))
        XCTAssertEqual(row.move(from: .favourite, .leading), .focus(.multiview))
        XCTAssertEqual(row.move(from: .multiview, .leading), .focus(.watch))
        XCTAssertEqual(row.move(from: .watch, .leading), .focus(.heading), "R3 Left from Watch is the heading")
    }

    func testR2R3SkipHiddenStopsInBothDirections() {
        let noMultiview = row(showsMultiview: false)
        XCTAssertEqual(noMultiview.move(from: .watch, .trailing), .focus(.favourite))
        XCTAssertEqual(noMultiview.move(from: .favourite, .leading), .focus(.watch))
        let noWatch = row(primary: .none)
        XCTAssertEqual(noWatch.move(from: .heading, .trailing), .focus(.multiview), "R3 the first visible hero button")
        XCTAssertEqual(noWatch.move(from: .multiview, .leading), .focus(.heading))
        let neither = row(showsMultiview: false, primary: .none)
        XCTAssertEqual(neither.move(from: .heading, .trailing), .focus(.favourite))
        XCTAssertEqual(neither.move(from: .favourite, .leading), .focus(.heading))
        let alone = row(hasChannel: false)
        XCTAssertEqual(alone.move(from: .heading, .trailing), .stay, "no channel, nothing to cross to")
    }

    func testR1LeftFromTheHeadingOpensTheSidebarOnlyWhenThereIsOne() {
        XCTAssertEqual(row().move(from: .heading, .leading), .openSidebar)
        XCTAssertEqual(row(canOpenSidebar: false).move(from: .heading, .leading), .native)
    }

    func testR4DownLeavesForTheGuideFromEveryStop() {
        let row = row()
        for item in row.items { XCTAssertEqual(row.move(from: item, .down), .returnToGuide, "\(item)") }
    }

    func testR5UpDoesNothingOnEveryStop() {
        let row = row()
        for item in row.items { XCTAssertEqual(row.move(from: item, .up), .stay, "\(item)") }
    }

    func testAStopOutsideTheRowIsLeftToTheFocusEngine() {
        XCTAssertEqual(row(showsMultiview: false).move(from: .multiview, .trailing), .native)
    }

    func testReturnToTheCellFocusCameFromWhenItIsAvailableAndOnScreen() {
        let cell = LiveTVGuideFocusTarget.program(channelID: "a", programID: "p")
        let first = LiveTVGuideRowID(channelID: "z")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(last: cell, isAvailable: true, isRowVisible: true, firstVisibleRow: first), .item(cell))
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(last: cell, isAvailable: false, isRowVisible: true, firstVisibleRow: first), .plate(first),
            "the programme went")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(last: cell, isAvailable: true, isRowVisible: false, firstVisibleRow: first), .plate(first),
            "scrolled away")
        XCTAssertEqual(
            LiveTVMenuRowReturn.resolve(last: nil, isAvailable: false, isRowVisible: false, firstVisibleRow: first), .plate(first),
            "nothing was focused yet")
        XCTAssertNil(LiveTVMenuRowReturn.resolve(last: nil, isAvailable: false, isRowVisible: false, firstVisibleRow: nil))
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
    func testTheHeadingWidthMeasuresTheSmallerCount() {
        // A smaller count makes the pill (and the tray sized from it) narrower than one set in the name's size.
        let width = LiveTVGlassQuickMenuLayout.headingWidth(title: "My Channels", count: "9.6k")
        let atNameSize = (2 * PrototypeGlassHeading.horizontalPadding
            + LiveTVGlassTextMeasure.width("My Channels", size: PrototypeGlassHero.buttonFontSize, weight: .semibold) + 10
            + LiveTVGlassTextMeasure.width("9.6k", size: PrototypeGlassHero.buttonFontSize, weight: .semibold)
            + PrototypeGlassHeading.chevronGap + PrototypeGlassHeading.chevronSize).rounded(.up)
        XCTAssertLessThan(width, atNameSize)
        XCTAssertEqual(PrototypeGlassHeading.countScale, 0.86, accuracy: 0.001)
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

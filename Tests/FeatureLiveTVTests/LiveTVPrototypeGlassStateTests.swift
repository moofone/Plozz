import XCTest
@testable import FeatureLiveTV

final class LiveTVPrototypeGlassStateTests: XCTestCase {
    func testDimmingFollowsThePresentation() {
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.none.dimming, .none)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rail.dimming, .recede)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rightPanel(channelID: "a").dimming, .recede)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.quickMenu.dimming, .menuScrim)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.context(channelID: "a", programID: nil).dimming, .none)
    }

    func testBackClosesOnlyOurPresentations() {
        XCTAssertFalse(LiveTVPrototypeGlassPresentation.none.handlesBack)
        XCTAssertFalse(LiveTVPrototypeGlassPresentation.rail.handlesBack)
        for presentation: LiveTVPrototypeGlassPresentation in [
            .quickMenu, .rightPanel(channelID: "a"), .context(channelID: "a", programID: "p")
        ] {
            XCTAssertTrue(presentation.handlesBack)
            XCTAssertEqual(presentation.backResult, .none)
        }
    }

    func testFocusReturnsToWhereThePresentationOpened() {
        XCTAssertNil(LiveTVPrototypeGlassPresentation.none.focusReturn)
        XCTAssertNil(LiveTVPrototypeGlassPresentation.rail.focusReturn)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.quickMenu.focusReturn, .heading)
        XCTAssertEqual(LiveTVPrototypeGlassPresentation.rightPanel(channelID: "a").focusReturn, .plate(channelID: "a"))
        XCTAssertEqual(
            LiveTVPrototypeGlassPresentation.context(channelID: "a", programID: "p").focusReturn,
            .cell(channelID: "a", programID: "p"))
    }

    // MARK: - Transition table

    private typealias Presentation = LiveTVPrototypeGlassPresentation
    private typealias Event = LiveTVPrototypeGlassEvent

    private let allStates: [Presentation] = [
        .none, .rail, .quickMenu, .rightPanel(channelID: "a"), .context(channelID: "a", programID: "p")
    ]

    func testEveryStateAndEventHasTheDocumentedResult() {
        for state in allStates {
            let presented = state != .none && state != .rail
            // Closing events: from a presentation they land on .none, from .none they are no-ops.
            // The rail belongs to the shell, so only `railClosed` ends it.
            for event in [Event.close, .closeForSheet, .reset, .contentUnavailable] {
                XCTAssertEqual(state.applying(event, canPresent: true),
                               state == .none || state == .rail ? nil : Presentation.none, "\(event) in \(state)")
            }
            // The rail opening from anywhere replaces the state; closing it is valid only from .rail.
            XCTAssertEqual(state.applying(.railOpened, canPresent: true), state == .rail ? nil : Presentation.rail)
            XCTAssertEqual(state.applying(.railClosed, canPresent: true), state == .rail ? Presentation.none : nil)
            XCTAssertEqual(state.applying(.back, canPresent: true), state.handlesBack ? Presentation.none : nil, "back in \(state)")
            // Opening needs .none; a presentation never replaces another.
            XCTAssertEqual(state.applying(.toggleQuickMenu, canPresent: true),
                           state == .none ? .quickMenu : (state == .quickMenu ? Presentation.none : nil))
            XCTAssertEqual(state.applying(.openRightPanel(channelID: "b"), canPresent: true),
                           state == .none ? .rightPanel(channelID: "b") : nil)
            XCTAssertEqual(state.applying(.openContext(channelID: "b", programID: nil), canPresent: true),
                           state == .none ? .context(channelID: "b", programID: nil) : nil)
            XCTAssertEqual(state.trapsFocus, presented)
        }
    }

    func testOpeningIsRefusedWhenTheScreenCannotPresent() {
        let none = Presentation.none
        XCTAssertNil(none.applying(.toggleQuickMenu, canPresent: false))
        XCTAssertNil(none.applying(.openRightPanel(channelID: "a"), canPresent: false))
        XCTAssertNil(none.applying(.openContext(channelID: "a", programID: nil), canPresent: false))
        // Closing is always allowed.
        XCTAssertEqual(Presentation.quickMenu.applying(.toggleQuickMenu, canPresent: false), Presentation.none)
        XCTAssertEqual(Presentation.quickMenu.applying(.reset, canPresent: false), Presentation.none)
    }

    func testEveryPresentedStateHasABackExitThatReturnsFocusToItsAnchor() {
        for state in allStates where state.trapsFocus {
            XCTAssertEqual(state.applying(.back, canPresent: true), Presentation.none)
            XCTAssertNotNil(state.focusReturn, "\(state) must know where focus returns")
        }
    }

    func testOpeningASheetFromTheTrayClosesTheTrayFirst() {
        XCTAssertEqual(Presentation.quickMenu.applying(.closeForSheet, canPresent: true), Presentation.none)
        XCTAssertEqual(Presentation.rightPanel(channelID: "a").applying(.closeForSheet, canPresent: true), Presentation.none)
    }

    func testContentDisappearingWhilePresentedResetsTheState() {
        for state in allStates where state.trapsFocus {
            XCTAssertEqual(state.applying(.contentUnavailable, canPresent: true), Presentation.none)
        }
    }

    func testSceneTabPlaybackCatalogAndProfileChangesResetThePresentation() {
        for state in allStates where state.trapsFocus {
            XCTAssertEqual(state.applying(.reset, canPresent: false), Presentation.none)
        }
    }

    // MARK: - Back on the guide page (mockup: "playing, Back first shows the picture full-screen")

    private typealias BackAction = LiveTVPrototypeBackAction

    func testBackWhilePlayingWithTheGuideOverTheVideoShowsTheVideoFullScreen() {
        XCTAssertEqual(BackAction.resolve(presentation: .none, isPlaying: true, isFullScreen: false), .showVideoFullScreen)
    }

    func testBackWithNothingPlayingIsTheShells() {
        XCTAssertEqual(BackAction.resolve(presentation: .none, isPlaying: false, isFullScreen: false), .shell)
        XCTAssertEqual(BackAction.resolve(presentation: .rail, isPlaying: false, isFullScreen: false), .shell)
    }

    func testBackClosesAnOpenPresentationBeforeAnythingElseWhetherOrNotPlaying() {
        for state in allStates where state.handlesBack {
            for isPlaying in [true, false] {
                XCTAssertEqual(BackAction.resolve(presentation: state, isPlaying: isPlaying, isFullScreen: false),
                               .closePresentation, "\(state) playing=\(isPlaying)")
            }
        }
    }

    func testBackFromTheRailWhilePlayingGoesToTheShellNotTheFullScreenVideo() {
        XCTAssertEqual(BackAction.resolve(presentation: .rail, isPlaying: true, isFullScreen: false), .shell)
    }

    func testBackInFullScreenVideoBelongsToThePlayer() {
        for state in allStates {
            XCTAssertEqual(BackAction.resolve(presentation: state, isPlaying: true, isFullScreen: true), .player)
        }
    }

    func testEveryStateHasExactlyOneBackAction() {
        for state in allStates {
            for isPlaying in [true, false] {
                for isFullScreen in [true, false] {
                    let action = BackAction.resolve(presentation: state, isPlaying: isPlaying, isFullScreen: isFullScreen)
                    XCTAssertEqual(action == .closePresentation, state.handlesBack && !isFullScreen,
                                   "\(state) \(isPlaying) \(isFullScreen)")
                    XCTAssertEqual(action.handledByGuide, action == .closePresentation || action == .showVideoFullScreen)
                }
            }
        }
    }

    // MARK: - Rail (the shell's expanded rail, mirrored by the page)

    func testBackOpensTheRailAndAnyFocusExitFromItClearsStateAndDimming() {
        var state = Presentation.none
        state = state.applying(.railOpened, canPresent: true) ?? state
        XCTAssertEqual(state, .rail)
        XCTAssertEqual(state.dimming, .recede)
        XCTAssertFalse(state.trapsFocus, "Focus is in the rail, so the page must not trap it")
        // →, selecting Live TV again or focus entering content all collapse the rail.
        state = state.applying(.railClosed, canPresent: true) ?? state
        XCTAssertEqual(state, .none)
        XCTAssertEqual(state.dimming, .none)
    }

    func testBackFromTheRailIsTheShellsAndGoesHome() {
        XCTAssertFalse(Presentation.rail.handlesBack, "Back from the rail is the shell's: it goes Home")
        XCTAssertNil(Presentation.rail.applying(.back, canPresent: true))
    }

    func testOpeningTheRailClosesAPresentationItLeft() {
        for state in allStates where state.trapsFocus {
            XCTAssertEqual(state.applying(.railOpened, canPresent: true), Presentation.rail)
            XCTAssertEqual(Presentation.rail.applying(.railClosed, canPresent: true), Presentation.none)
        }
    }

    func testNothingOpensWhileTheRailIsOpenAndReopeningIsANoOp() {
        let rail = Presentation.rail
        XCTAssertNil(rail.applying(.toggleQuickMenu, canPresent: true))
        XCTAssertNil(rail.applying(.openRightPanel(channelID: "a"), canPresent: true))
        XCTAssertNil(rail.applying(.railOpened, canPresent: true))
        XCTAssertNil(Presentation.none.applying(.railClosed, canPresent: true))
    }
}

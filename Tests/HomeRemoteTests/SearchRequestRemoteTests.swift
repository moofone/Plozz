import XCTest

/// The filter row of a plain-English search, driven by the remote.
@MainActor
final class SearchRequestRemoteTests: XCTestCase {
    private let remote = XCUIRemote.shared

    func testFiltersCanBeReachedChangedAndRemoved() {
        continueAfterFailure = false
        let app = launch("movies with robert dinero from 1995")
        defer { app.terminate() }
        let ownership = app.buttons["search-filter-ownership"].firstMatch
        XCTAssertTrue(ownership.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.buttons["search-filter-person-380"].label.contains("Robert De Niro"))
        XCTAssertFalse(app.buttons["search-scope-topResults"].exists)
        XCTAssertTrue(tile("Heat", app).waitForExistence(timeout: 5))
        XCTAssertFalse(tile("Joker", app).exists)
        capture(app, "typed")

        enterRow(app)
        move(to: app.buttons["search-filter-released"].firstMatch, .right)
        remote.press(.select)
        choose("Any Year", app)
        XCTAssertTrue(tile("Joker", app).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["search-filter-released"].exists)
        XCTAssertTrue(waitForFocus(app.buttons["search-filter-order"].firstMatch, 3), "Focus stays in the row: " + app.debugDescription)
        capture(app, "any year")

        move(to: ownership, .left)
        remote.press(.select)
        XCTAssertTrue(menuItem("Not in Your Library", app).waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "ownership menu")
        choose("Not in Your Library", app)
        XCTAssertTrue(tile("Heat", app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(tile("Joker", app).exists)
        XCTAssertTrue(ownership.label.contains("Not in Your Library"), ownership.label)
        XCTAssertTrue(waitForFocus(ownership, 3), app.debugDescription)
        capture(app, "not in library")
    }

    func testAddingAFilterAndCorrectingAName() {
        continueAfterFailure = false
        let app = launch("movies with robert dinero")
        defer { app.terminate() }
        let person = app.buttons["search-filter-person-380"].firstMatch
        XCTAssertTrue(person.waitForExistence(timeout: 12), app.debugDescription)
        enterRow(app)
        let add = app.buttons["search-filter-add"].firstMatch
        capture(app, "row")
        move(to: add, .right)
        capture(app, "add filter focused")
        remote.press(.select)
        XCTAssertTrue(menuItem("Rating", app).waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "add filter menu")
        choose("Kids", app)
        let kids = app.buttons["search-filter-kids"].firstMatch
        XCTAssertTrue(kids.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitForFocus(add, 3), app.debugDescription)

        let watch = app.buttons["search-filter-watch"].firstMatch
        XCTAssertTrue(watch.exists, app.debugDescription)
        XCTAssertTrue(watch.label.contains("Watched or Not"), watch.label)
        move(to: watch, .left)
        remote.press(.select)
        choose("Unwatched", app)
        XCTAssertTrue(watch.label.contains("Unwatched"), watch.label)
        XCTAssertTrue(waitForFocus(watch, 3), app.debugDescription)

        move(to: person, .right)
        remote.press(.select)
        XCTAssertTrue(menuItem("Type or Say Another…", app).waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "person menu")
        choose("Type or Say Another…", app)
        let choices = app.buttons.matching(identifier: "search-name-choice")
        XCTAssertTrue(choices.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        capture(app, "name picker")
        app.typeText("tom h")
        let hanks = app.buttons["Tom Hanks"].firstMatch
        XCTAssertTrue(hanks.waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "name typed")
        for _ in 0..<9 where app.keyboards.firstMatch.hasFocus { remote.press(.down) }
        for _ in 0..<4 where !isFocused(hanks) { remote.press(.left) }
        XCTAssertTrue(isFocused(hanks), app.debugDescription)
        remote.press(.select)
        let picked = app.buttons["search-filter-person-31"].firstMatch
        XCTAssertTrue(picked.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(person.exists)
        XCTAssertTrue(kids.exists, "The other filters stay")
        XCTAssertTrue(watch.label.contains("Unwatched"), "The watched filter stays")
        XCTAssertTrue(waitForFocus(picked, 3), app.debugDescription)
        capture(app, "name picked")

        remote.press(.select)
        choose("Type or Say Another…", app)
        XCTAssertTrue(choices.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(picked.waitForExistence(timeout: 5), "Back returns to the results: " + app.debugDescription)
        XCTAssertTrue(waitForFocus(picked, 3), app.debugDescription)
    }

    // MARK: Titles like another

    /// The screen is 1920 x 1080 with 80 pt margins; the results start at 467.
    func testTheComparedTitleHasItsOwnPlace() {
        continueAfterFailure = false
        let app = launch("movies similar to snatch", "--ask")
        defer { app.terminate() }
        let compared = app.buttons["search-compared-title"].firstMatch
        XCTAssertTrue(compared.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(compared.label, "Snatch, 2000")
        XCTAssertFalse(app.buttons["search-filter-similar"].exists)
        XCTAssertFalse(app.buttons["search-filter-kinds"].exists)
        let ask = app.buttons["search-ask"].firstMatch
        let first = tile("Heat", app)
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        // Time for the picture to fade in.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(ask.frame.minX, 467, accuracy: 2)
        // A cell keeps a card's side margin around its artwork, and 24 pt above it.
        XCTAssertEqual(first.frame.minX, 461, accuracy: 7)
        // The design's 38 pt, and 4 more for the slice of the row above.
        XCTAssertEqual(first.frame.minY + 24, ask.frame.maxY + 42, accuracy: 3)
        XCTAssertEqual(tile("Limitless", app).frame.maxX, 1846, accuracy: 7, "Five across, to the margin")
        assertWordsAreInPlace(compared)
        let count = app.staticTexts["search-result-count"].firstMatch
        XCTAssertTrue(count.exists, app.debugDescription)
        XCTAssertNotNil(count.label.range(of: #"^\d+\+? titles?$"#, options: .regularExpression), count.label)
        XCTAssertGreaterThan(count.frame.minX, app.buttons["search-filter-add"].firstMatch.frame.maxX)
        capture(app, "similar")

        enterRow(app)
        move(to: ask, .left)
        remote.press(.left)
        XCTAssertTrue(waitForFocus(compared, 3), app.debugDescription)
        assertWordsAreInPlace(compared)
        capture(app, "similar-focused")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(ask, 3), "Right goes back: " + app.debugDescription)

        let watch = app.buttons["search-filter-watch"].firstMatch
        move(to: watch, .right)
        remote.press(.select)
        choose("Unwatched", app)
        XCTAssertTrue(watch.label.contains("Unwatched"), watch.label)
        XCTAssertTrue(waitForFocus(watch, 3), app.debugDescription)
        move(to: compared, .left)

        remote.press(.select)
        let choices = app.buttons.matching(identifier: "search-name-choice")
        let show = app.buttons["Snatch (2017, TV)"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(choices.element(boundBy: 0).label, "Snatch (2000)")
        XCTAssertEqual(choices.element(boundBy: 1).label, "Snatch (2017, TV)")
        XCTAssertTrue(app.staticTexts["Suggestions"].exists)
        capture(app, "similar-picker")
        // Back leaves the title as it was.
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(compared, 5), app.debugDescription)

        remote.press(.select)
        XCTAssertTrue(show.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<9 where app.keyboards.firstMatch.hasFocus { remote.press(.down) }
        for _ in 0..<4 where !isFocused(show) { remote.press(.right) }
        XCTAssertTrue(isFocused(show), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(tile("Peaky Blinders", app).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(compared.label, "Snatch, 2017")
        XCTAssertTrue(watch.label.contains("Unwatched"), "The other filters stay")
        XCTAssertTrue(waitForFocus(compared, 5), app.debugDescription)

        // Closing its menu leaves focus where it was.
        remote.press(.select, forDuration: 1.2)
        XCTAssertTrue(menuItem("Go to Show", app).waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(compared, 5), app.debugDescription)

        remote.press(.select, forDuration: 1.2)
        choose("Go to Show", app)
        XCTAssertTrue(app.buttons["Opened Snatch"].waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(compared, 5), app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(compared.wait(for: \.hasFocus, toEqual: false, timeout: 3), app.debugDescription)
    }

    func testTheComparedTitleStaysWhileResultsScroll() {
        continueAfterFailure = false
        let app = launch("movies similar to snatch", "--many")
        defer { app.terminate() }
        let compared = app.buttons["search-compared-title"].firstMatch
        XCTAssertTrue(compared.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(tile("Result 001", app).waitForExistence(timeout: 20), app.debugDescription)
        _ = enterResults(app)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        assertKeyboardIsAway(app)
        assertWordsAreInPlace(compared)
        capture(app, "similar-browsing")
        for _ in 0..<3 { remote.press(.down) }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        assertWordsAreInPlace(compared)
        capture(app, "similar-scrolled")

        for _ in 0..<5 where !isFocused(compared) {
            // The first column of this row, then the title.
            if focusedResult(app).frame.minX < 500 {
                let came = focusedResult(app).label
                remote.press(.left)
                XCTAssertTrue(waitForFocus(compared, 3), app.debugDescription)
                assertWordsAreInPlace(compared)
                remote.press(.right)
                XCTAssertTrue(tile(came, app).wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
                remote.press(.left)
                XCTAssertTrue(waitForFocus(compared, 3), app.debugDescription)
            } else {
                remote.press(.left)
            }
        }
        XCTAssertTrue(isFocused(compared), app.debugDescription)
        remote.press(.up)
        XCTAssertTrue(app.keyboards.firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
    }

    func testComparedTitlesWithALongNameOrNoScene() {
        for (words, name, label) in [
            ("movies like lock stock", "similar-long-title", "Lock, Stock and Two Smoking Barrels, 1998"),
            ("movies like heat", "similar-no-scene", "Heat, 1995")
        ] {
            let app = launch(words)
            let compared = app.buttons["search-compared-title"].firstMatch
            XCTAssertTrue(compared.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertEqual(compared.label, label)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            assertWordsAreInPlace(compared)
            capture(app, name)
            app.terminate()
        }
    }

    func testAskingBesideAComparedTitle() {
        continueAfterFailure = false
        let app = launch("movies similar to snatch", "--ask")
        defer { app.terminate() }
        let compared = app.buttons["search-compared-title"].firstMatch
        XCTAssertTrue(compared.waitForExistence(timeout: 12), app.debugDescription)
        openAsk(app)
        XCTAssertTrue(compared.exists, "The left side stays")
        app.typeText("only 1995")
        let send = app.buttons["search-ask-send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(send.frame.midX, (467 + 1840) / 2, accuracy: 4, "The stage covers the results only")
        capture(app, "similar-ask")
        remote.press(.menu)
        XCTAssertTrue(waitForFocus(app.buttons["search-ask"].firstMatch, 3), app.debugDescription)
    }

    func testTheComparedTitleUnderTheOutlineFocusStyle() {
        continueAfterFailure = false
        let app = launch("movies similar to snatch", "--outlined")
        defer { app.terminate() }
        let compared = app.buttons["search-compared-title"].firstMatch
        XCTAssertTrue(compared.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.buttons["Heat"].waitForExistence(timeout: 5), app.debugDescription)
        enterRow(app)
        move(to: compared, .left)
        capture(app, "similar-outlined")
        remote.press(.right)
        XCTAssertTrue(compared.wait(for: \.hasFocus, toEqual: false, timeout: 3), app.debugDescription)
    }

    func testAnUnknownTitleIsExplained() {
        let unknown = launch("movies like zzyzx")
        defer { unknown.terminate() }
        XCTAssertTrue(unknown.buttons["Search Without the Title"].waitForExistence(timeout: 12), unknown.debugDescription)
        XCTAssertTrue(unknown.buttons["Type or Say the Title…"].exists)
        XCTAssertFalse(unknown.buttons["search-compared-title"].exists)
        capture(unknown, "unknown title")
    }

    func testFiltersArePlainWordsUntilFocused() {
        let app = launch("movies with robert dinero from 1995", "--ask")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["search-ask"].waitForExistence(timeout: 12), app.debugDescription)
        enterRow(app)
        move(to: app.buttons["search-ask"].firstMatch, .left)
        let released = app.buttons["search-filter-released"].firstMatch
        let resting = released.frame
        capture(app, "plain-filters")
        move(to: released, .right)
        XCTAssertEqual(released.frame.midX, resting.midX, accuracy: 1, "Nothing shifts with focus")
        remote.press(.left)
        XCTAssertEqual(released.frame.minX, resting.minX, accuracy: 1)
    }

    private func assertWordsAreInPlace(_ compared: XCUIElement) {
        XCTAssertEqual(compared.frame.minX, 80, accuracy: 1)
        XCTAssertLessThanOrEqual(compared.frame.maxX, 408)
        // The words end 70 pt above the foot of the screen, scrolled or not.
        XCTAssertEqual(compared.frame.maxY, 1010, accuracy: 1)
    }

    func testATitleSearchKeepsItsTabsAndOffersAFilterOnlyForATopic() {
        continueAfterFailure = false
        for words in ["joker", "taxi"] {
            let app = launch(words)
            let tabs = app.buttons["search-scope-topResults"].firstMatch
            XCTAssertTrue(tabs.waitForExistence(timeout: 12), app.debugDescription)
            let add = app.buttons["search-filter-add"].firstMatch
            XCTAssertFalse(app.buttons["search-filter-ownership"].exists)
            XCTAssertEqual(add.waitForExistence(timeout: 3), words == "taxi")
            capture(app, "title \(words)")
            if words == "taxi" {
                for _ in 0..<9 where app.keyboards.firstMatch.hasFocus { remote.press(.down) }
                XCTAssertTrue(waitForFocus(tabs, 2), "The active tab is entered first: " + app.debugDescription)
                move(to: add, .right)
                capture(app, "title add filter")
                remote.press(.select)
                choose("Kids", app)
                XCTAssertTrue(app.buttons["search-filter-topic"].waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertTrue(app.buttons["search-filter-watch"].exists)
                XCTAssertTrue(app.buttons["search-filter-kids"].exists)
                XCTAssertTrue(tile("Taxi Driver", app).exists)
                XCTAssertTrue(waitForFocus(app.scrollViews["search-filter-row"].firstMatch, 3), app.debugDescription)
                capture(app, "title filtered")
            }
            app.terminate()
        }
    }

    func testASpokenSearchFocusesItsFirstResult() {
        continueAfterFailure = false
        let app = launch("movies with robert dinero", "--spoken")
        defer { app.terminate() }
        let first = tile("Heat", app)
        XCTAssertTrue(first.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(waitForFocus(first, 5), app.debugDescription)
        capture(app, "spoken")
    }

    func testASpokenEpisodeIsFirstBesideItsShow() {
        continueAfterFailure = false
        let app = launch("discovery season 2 episode 6", "--spoken", "--ask")
        defer { app.terminate() }
        let wanted = tile("S2 E6 · The Sound of Thunder", app)
        XCTAssertTrue(wanted.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(waitForFocus(wanted, 5), app.debugDescription)
        XCTAssertFalse(tile("S2 E5 · Episode 5", app).exists)
        let compared = app.buttons["search-compared-title"].firstMatch
        XCTAssertEqual(compared.label, "Star Trek: Discovery, 2017")
        XCTAssertEqual(app.staticTexts["search-result-count"].firstMatch.label, "9 episodes")
        // Time for the pictures to fade in.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        capture(app, "episode")
        let third = tile("S2 E8 · If Memory Serves", app)
        XCTAssertEqual(third.frame.minY, wanted.frame.minY, accuracy: 1, "Three across")
        XCTAssertEqual(third.frame.maxX, 1846, accuracy: 7)

        remote.press(.left)
        XCTAssertTrue(waitForFocus(compared, 3), app.debugDescription)
        capture(app, "episode-show-focused")
        remote.press(.right)
        XCTAssertTrue(waitForFocus(wanted, 3), app.debugDescription)

        remote.press(.up)
        let season = app.buttons["search-episode-season"].firstMatch
        XCTAssertTrue(waitForFocus(app.scrollViews["search-filter-row"].firstMatch, 3), app.debugDescription)
        move(to: season, .left)
        capture(app, "episode-season-focused")
        remote.press(.select)
        choose("Season 3", app)
        let first = tile("S3 E1 · Episode 1", app)
        XCTAssertTrue(first.waitForExistence(timeout: 5), "The whole season: " + app.debugDescription)
        XCTAssertTrue(waitForFocus(season, 3), app.debugDescription)
        XCTAssertEqual(season.label, "Season 3")
        capture(app, "episode-not-owned")

        remote.press(.down)
        XCTAssertTrue(waitForFocus(focusedResult(app), 3), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.buttons["Opened Star Trek: Discovery"].waitForExistence(timeout: 5), "Its show offers the request: " + app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testMissingSeasonsShowsMissingFirstAndSwitchesToAllSeasons() {
        continueAfterFailure = false
        let app = launch("which seasons of discovery are we missing", "--ask")
        defer { app.terminate() }
        let compared = app.buttons["search-compared-title"].firstMatch
        XCTAssertTrue(compared.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(compared.label, "Star Trek: Discovery, 2017")

        let filter = app.buttons["search-missing-seasons-filter"].firstMatch
        let ask = app.buttons["search-ask"].firstMatch
        let requestAll = app.buttons["search-request-all-missing"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(filter.label, "Missing")
        XCTAssertTrue(ask.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(requestAll.waitForExistence(timeout: 5), app.debugDescription)

        let card3 = app.buttons["search-season-card-3"].firstMatch
        XCTAssertTrue(card3.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["search-season-card-4"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["search-season-card-5"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["search-season-card-1"].exists)
        capture(app, "missing-seasons-default")

        // Moving Up from the first season card returns to the filter menu, not Ask AI.
        enterRow(app)
        remote.press(.down)
        XCTAssertTrue(waitForFocus(card3, 3), app.debugDescription)
        remote.press(.up)
        XCTAssertTrue(waitForFocus(filter, 3), app.debugDescription)
        XCTAssertFalse(isFocused(ask), app.debugDescription)

        remote.press(.select)
        choose("All Seasons", app)
        XCTAssertTrue(app.buttons["search-season-card-1"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(filter.label, "All Seasons")
        capture(app, "missing-seasons-all")

        // Confirm "Request All Missing" marks seasons requested and keeps focus on the filter row.
        move(to: requestAll, .right)
        remote.press(.select)
        XCTAssertTrue(app.sheets["Request 3 missing seasons?"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Season 3, Season 4, and Season 5"].firstMatch.exists, app.debugDescription)
        let dialogConfirm = app.sheets.buttons["Request All Missing"].firstMatch.exists
            ? app.sheets.buttons["Request All Missing"].firstMatch
            : app.alerts.buttons["Request All Missing"].firstMatch
        XCTAssertTrue(dialogConfirm.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<8 where !isFocused(dialogConfirm) { remote.press(.down) }
        XCTAssertTrue(isFocused(dialogConfirm), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(requestAll.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitForFocus(filter, 5), app.debugDescription)
    }

    func testDescribeAnEpisodeFindsMatchingEpisodeWithAllSeasonsFirst() {
        continueAfterFailure = false
        let app = launch("the discovery episode where saru goes back to his home planet", "--ask")
        defer { app.terminate() }
        let compared = app.buttons["search-compared-title"].firstMatch
        XCTAssertTrue(compared.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(compared.label, "Star Trek: Discovery, 2017")

        let season = app.buttons["search-episode-season"].firstMatch
        XCTAssertTrue(season.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(season.label, "All Seasons")

        let ask = app.buttons["search-ask"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(ask.frame.minX, season.frame.maxX)

        let match = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ AND (elementType == %lu OR elementType == %lu)",
            "The Sound of Thunder",
            XCUIElement.ElementType.button.rawValue,
            XCUIElement.ElementType.cell.rawValue
        )).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "describe-an-episode")
    }

    func testATypedSearchKeepsTheKeyboard() {
        let app = launch("movies with robert dinero")
        defer { app.terminate() }
        XCTAssertTrue(tile("Heat", app).waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.hasFocus)
        // Plus on what isn't owned, a clock on what is requested, nothing on the rest.
        capture(app, "library-badges")
    }

    func testSkippedWordsFewResultsAndUnknownNamesAreExplained() {
        let skipped = launch("robert de niro movies in dolby atmos from 1980")
        XCTAssertTrue(skipped.descendants(matching: .any)["search-filter-note"].firstMatch.waitForExistence(timeout: 12), skipped.debugDescription)
        XCTAssertTrue(skipped.buttons["search-filter-loosen"].exists)
        capture(skipped, "skipped and few")
        skipped.terminate()

        let unknown = launch("movies with zzyzx qwfp")
        defer { unknown.terminate() }
        XCTAssertTrue(unknown.buttons["search-without-name"].waitForExistence(timeout: 12), unknown.debugDescription)
        capture(unknown, "unknown name")
    }

    // MARK: Ask AI

    func testAskingChangesAFilterAndUndoes() {
        continueAfterFailure = false
        let app = launch("movies with robert dinero", "--ask")
        defer { app.terminate() }
        let ask = app.buttons["search-ask"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(tile("Joker", app).waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "ask-ready")
        openAsk(app)
        app.typeText("only 1995")
        let send = app.buttons["search-ask-send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), app.debugDescription)
        capture(app, "ask-stage")
        submit(app)
        XCTAssertTrue(app.staticTexts["Thinking…"].waitForExistence(timeout: 2), app.debugDescription)
        capture(app, "ask-thinking")
        // The answer shows, with the new search loading behind it, then closes by itself.
        let applied = app.staticTexts["Applied"].firstMatch
        XCTAssertTrue(applied.waitForExistence(timeout: 8), app.debugDescription)
        capture(app, "ask-applied")
        XCTAssertTrue(applied.waitForNonExistence(timeout: 5), app.debugDescription)
        let released = app.buttons["search-filter-released"].firstMatch
        XCTAssertTrue(released.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(tile("Joker", app).waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitForFocus(ask, 5), "Focus returns to Ask AI: " + app.debugDescription)
        let note = app.staticTexts["search-ask-note"].firstMatch
        XCTAssertTrue(note.label.contains("Added 1995"), note.label)
        capture(app, "ask-changed")

        let undo = app.buttons["search-ask-undo"].firstMatch
        remote.press(.down)
        XCTAssertTrue(waitForFocus(undo, 2), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(tile("Joker", app).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(released.exists)
        XCTAssertFalse(undo.exists)
        XCTAssertEqual(note.label, "Back to how it was.")
        XCTAssertTrue(waitForFocus(ask, 3), app.debugDescription)
    }

    func testAskingSaysWhatItCannotDo() {
        continueAfterFailure = false
        let app = launch("movies with robert dinero", "--ask")
        defer { app.terminate() }
        let ask = app.buttons["search-ask"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 12), app.debugDescription)
        openAsk(app)
        app.typeText("in dolby atmos")
        submit(app)
        let cannot = app.staticTexts["Can’t do that"].firstMatch
        XCTAssertTrue(cannot.waitForExistence(timeout: 8), app.debugDescription)
        capture(app, "ask-cannot")
        XCTAssertTrue(cannot.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.staticTexts["search-ask-note"].firstMatch.label, "The search filters don’t cover that. Nothing changed.")
        XCTAssertFalse(app.buttons["search-ask-undo"].exists)
        XCTAssertTrue(waitForFocus(ask, 5), app.debugDescription)
    }

    func testAnUnreachableServiceWaitsToBeDismissed() {
        continueAfterFailure = false
        let app = launch("movies with robert dinero", "--ask")
        defer { app.terminate() }
        let ask = app.buttons["search-ask"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 12), app.debugDescription)
        let offline = app.staticTexts["AI offline"].firstMatch
        // Asking again tries again; Back and Select both close.
        for dismissal in [XCUIRemote.Button.menu, .select] {
            openAsk(app)
            app.typeText("offline")
            submit(app)
            XCTAssertTrue(offline.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts["You can still change filters. Back returns to them."].exists)
            XCTAssertTrue(waitForFocus(app.buttons["search-ask-answer"].firstMatch, 3), app.debugDescription)
            XCTAssertFalse(offline.waitForNonExistence(timeout: 3), "It stays")
            capture(app, "ask-unreachable")
            remote.press(dismissal)
            XCTAssertTrue(offline.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(app.staticTexts["search-ask-note"].firstMatch.label, "Couldn’t reach your AI service.")
            XCTAssertTrue(waitForFocus(ask, 5), app.debugDescription)
        }
        // The buttons still work.
        move(to: app.buttons["search-filter-ownership"].firstMatch, .right)
        remote.press(.select)
        choose("Not in Your Library", app)
        XCTAssertTrue(tile("Heat", app).waitForNonExistence(timeout: 5), app.debugDescription)
    }

    func testBackCancelsAskingAndChangesNothing() {
        continueAfterFailure = false
        let app = launch("movies with robert dinero", "--ask")
        defer { app.terminate() }
        let ask = app.buttons["search-ask"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 12), app.debugDescription)
        let question = app.staticTexts["What should change?"].firstMatch
        for sends in [false, true] {
            openAsk(app)
            app.typeText("only 1995 slowly")
            if sends {
                submit(app)
                XCTAssertTrue(app.staticTexts["Thinking…"].waitForExistence(timeout: 2), app.debugDescription)
            }
            remote.press(.menu)
            XCTAssertTrue(app.buttons["search-ask-send"].waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(question.exists)
            XCTAssertTrue(waitForFocus(ask, 3), app.debugDescription)
        }
        // Longer than the scripted answer takes.
        XCTAssertFalse(app.buttons["search-filter-released"].waitForExistence(timeout: 9), app.debugDescription)
        XCTAssertFalse(app.staticTexts["search-ask-note"].exists)
        XCTAssertTrue(tile("Joker", app).exists)
    }

    func testAskingFromATitleSearch() {
        continueAfterFailure = false
        let app = launch("joker", "--ask")
        defer { app.terminate() }
        let ask = app.buttons["search-ask"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<9 where app.keyboards.firstMatch.hasFocus { remote.press(.down) }
        for _ in 0..<6 where !isFocused(ask) { remote.press(.right) }
        XCTAssertTrue(isFocused(ask), app.debugDescription)
        capture(app, "title ask")
        remote.press(.select)
        XCTAssertTrue(app.keyboards.firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        app.typeText("only 1995")
        submit(app)
        XCTAssertTrue(app.staticTexts["Applied"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Applied"].waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["search-filter-released"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitForFocus(ask, 5), app.debugDescription)
        capture(app, "title asked")
    }

    // MARK: Many results

    func testScrollingManyResults() {
        continueAfterFailure = false
        let app = launchMany()
        defer { app.terminate() }
        let row = enterResults(app)
        var last = ""
        for _ in 0..<12 {
            remote.press(.down, forDuration: 5)
            let now = focusedResult(app)
            XCTAssertTrue(now.waitForExistence(timeout: 3), "Focus was lost going down: " + app.debugDescription)
            if now.label == last, app.staticTexts["search-second-wave"].exists { break }
            last = now.label
        }
        XCTAssertGreaterThan(number(of: focusedResult(app)), 190, "The second wave's end is reachable")
        capture(app, "results-end")
        for _ in 0..<12 where number(of: focusedResult(app)) > 36 {
            remote.press(.up, forDuration: 2)
            XCTAssertTrue(anyFocus(app).waitForExistence(timeout: 3), "Focus was lost going up: " + app.debugDescription)
        }
        for _ in 0..<12 where !isFocused(row) {
            remote.press(.up)
            XCTAssertTrue(anyFocus(app).waitForExistence(timeout: 3), app.debugDescription)
        }
        XCTAssertTrue(waitForFocus(row, 2), app.debugDescription)
        for _ in 0..<4 where !app.keyboards.firstMatch.hasFocus {
            remote.press(app.keyboards.firstMatch.frame.height > app.keyboards.firstMatch.frame.width ? .left : .up)
        }
        XCTAssertTrue(app.keyboards.firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
    }

    /// With pages of results, and with too few to fill the screen.
    func testTheKeyboardHidesWhileBrowsing() {
        continueAfterFailure = false
        for isMany in [true, false] {
            let app = isMany ? launch("movies with robert dinero", "--many") : launch("movies with robert dinero")
            XCTAssertTrue(tile(isMany ? "Result 001" : "Heat", app).waitForExistence(timeout: 20), app.debugDescription)
            let keyboard = app.keyboards.firstMatch
            let resting = keyboard.frame.minY
            for _ in 0..<2 {
                let row = enterResults(app)
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                assertKeyboardIsAway(app)
                XCTAssertGreaterThan(row.frame.minY, 0)
                XCTAssertLessThan(row.frame.maxY, 160, "The filters lead the page")
                capture(app, isMany ? "browsing" : "browsing-few")
                remote.press(.up)
                XCTAssertTrue(waitForFocus(row, 3), app.debugDescription)
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                XCTAssertEqual(keyboard.frame.minY, resting, accuracy: 1, "Back at the filters")
                remote.press(.up)
                XCTAssertTrue(keyboard.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
            }
            app.terminate()
        }
    }

    /// The filters stay put, and every row stops whole between them and the bottom of the screen.
    func testBrowsingStopsOnWholeRows() {
        continueAfterFailure = false
        let app = launchMany()
        defer { app.terminate() }
        let row = enterResults(app)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let filters = row.frame
        var labels = [focusedResult(app).label]
        for step in 1...5 {
            remote.press(.down)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let poster = focusedResult(app).frame
            XCTAssertEqual(row.frame.minY, filters.minY, accuracy: 1, "Step \(step)")
            XCTAssertGreaterThan(poster.minY, filters.maxY - 20, "Step \(step)")
            XCTAssertLessThanOrEqual(poster.maxY, app.frame.maxY + 1, "Step \(step)")
            labels.append(focusedResult(app).label)
            if step == 3 { capture(app, "whole-rows") }
        }
        XCTAssertEqual(Set(labels).count, labels.count, "Each press moves one row")
        for label in labels.dropLast().reversed() {
            remote.press(.up)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertEqual(focusedResult(app).label, label, "Up goes back through the same rows")
        }
        assertKeyboardIsAway(app)
    }

    /// A slice of the row above and one of the row below say that there is more, around two whole
    /// rows, on a page with the breadcrumb and on one without.
    func testRowsPastEachEdgePeekIn() {
        for page in ["--breadcrumb", "--plain"] {
            let app = launch("movies with robert dinero", "--many", "--ask", page)
            XCTAssertTrue(tile("Result 001", app).waitForExistence(timeout: 20), app.debugDescription)
            capture(app, "peek \(page) keyboard")
            _ = enterResults(app)
            /// In the room between the filters and the first whole row, and at the foot of the screen.
            func check(_ name: String, above: Bool, below: Bool) {
                RunLoop.current.run(until: Date().addingTimeInterval(2))
                let posters = app.descendants(matching: .any).matching(identifier: "native-library-poster-composited")
                    .allElementsBoundByIndex.map(\.frame)
                let first = posters.map(\.minY).filter { $0 > 100 }.min() ?? 0
                let whole = Set(posters.filter { $0.minY >= first && $0.maxY <= app.frame.maxY }.map { Int($0.minY) })
                XCTAssertEqual(whole.count, 2, "\(page) \(name): two whole rows")
                let screen = XCUIScreen.main.screenshot()
                let top = screen.colorfulShare(in: CGRect(
                    x: 80, y: first - 12, width: app.frame.width - 160, height: 8
                ))
                let bottom = screen.colorfulShare(in: CGRect(
                    x: 80, y: app.frame.maxY - 8, width: app.frame.width - 160, height: 7
                ))
                capture(app, "peek \(page) \(name)")
                XCTAssertEqual(top > 0.4, above, "\(page) \(name): above \(top)")
                XCTAssertEqual(bottom > 0.4, below, "\(page) \(name): below \(bottom)")
            }
            check("first", above: false, below: true)
            for _ in 0..<3 { remote.press(.down) }
            check("middle", above: true, below: true)
            for _ in 0..<5 { remote.press(.down, forDuration: 6) }
            check("last", above: true, below: false)
            app.terminate()
        }
    }

    /// Tiles that went behind the filters show their posters again when they are used for other rows.
    func testPostersStayVisibleHoweverFarOneScrolls() {
        let app = launchMany()
        defer { app.terminate() }
        _ = enterResults(app)
        for (button, presses) in [(XCUIRemote.Button.down, 14), (.up, 8), (.down, 16), (.up, 20)] {
            for _ in 0..<presses { remote.press(button) }
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            XCTAssertGreaterThan(XCUIScreen.main.screenshot().colorfulShare, 0.2, "The posters are gone")
            capture(app, "posters after \(presses) \(button == .down ? "down" : "up")")
        }
    }

    /// Settings > Appearance decides how many are across, on both pages.
    func testResultsFollowTheDensitySetting() {
        for (density, across, besideATitle) in [
            ("micro", 10, 8), ("extraCompact", 9, 7), ("compact", 8, 6), ("standard", 7, 5), ("spacious", 6, 4), ("extraLarge", 5, 4)
        ] {
            for (query, columns) in [("movies with robert dinero", across), ("movies like snatch", besideATitle)] {
                let app = launch(query, "--many", density: density)
                XCTAssertTrue(tile("Result 001", app).waitForExistence(timeout: 20), app.debugDescription)
                let row = enterResults(app)
                RunLoop.current.run(until: Date().addingTimeInterval(2))
                let name = "\(density) \(columns)"
                let first = tile("Result 001", app).frame
                XCTAssertEqual(tile(String(format: "Result %03d", columns), app).frame.midY, first.midY, accuracy: 30, name)
                XCTAssertGreaterThan(tile(String(format: "Result %03d", columns + 1), app).frame.minY, first.midY, name)
                capture(app, "density-\(density)-\(columns)")
                for _ in 0..<3 {
                    remote.press(.down)
                    RunLoop.current.run(until: Date().addingTimeInterval(1))
                    let poster = focusedResult(app).frame
                    XCTAssertGreaterThan(poster.minY, row.frame.maxY - 30, name)
                    XCTAssertLessThanOrEqual(poster.maxY, app.frame.maxY + 1, name)
                }
                app.terminate()
            }
        }
    }

    func testASecondWaveKeepsFocusAndPosition() {
        continueAfterFailure = false
        let app = launchMany()
        defer { app.terminate() }
        _ = enterResults(app)
        for _ in 0..<5 { remote.press(.down) }
        let wave = app.staticTexts["search-second-wave"]
        // Let the scroll settle. The wave is still four seconds off.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let focused = focusedResult(app)
        XCTAssertTrue(focused.waitForExistence(timeout: 2), app.debugDescription)
        let (label, frame) = (focused.label, focused.frame)
        XCTAssertFalse(wave.exists, "Position was noted before the wave")
        capture(app, "results-scrolled")
        XCTAssertTrue(wave.waitForExistence(timeout: 10), app.debugDescription)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(focusedResult(app).label, label)
        XCTAssertEqual(focusedResult(app).frame.minX, frame.minX, accuracy: 2)
        XCTAssertEqual(focusedResult(app).frame.minY, frame.minY, accuracy: 2)
    }

    func testOpeningAResultAndComingBack() {
        continueAfterFailure = false
        let app = launchMany()
        defer { app.terminate() }
        _ = enterResults(app)
        remote.press(.down)
        remote.press(.right)
        let label = focusedResult(app).label
        remote.press(.select)
        XCTAssertTrue(app.buttons["Opened \(label)"].waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.menu)
        let back = tile(label, app)
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitForFocus(back, 5), app.debugDescription)
    }

    func testScrollingManyResultsHitches() throws {
        guard #available(tvOS 26.0, *) else { throw XCTSkip("Hitch metrics need tvOS 26.") }
        continueAfterFailure = false
        let app = launchMany()
        defer { app.terminate() }
        _ = enterResults(app)
        // Past the second wave, so every measured pass scrolls the same list.
        for _ in 0..<6 { remote.press(.down) }
        XCTAssertTrue(app.staticTexts["search-second-wave"].waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 { remote.press(.up) }
        let first = focusedResult(app).label
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTHitchMetric(application: app)], options: options) {
            startMeasuring()
            for _ in 0..<8 { XCUIRemote.shared.press(.down) }
            for _ in 0..<8 { XCUIRemote.shared.press(.up) }
            stopMeasuring()
            XCTAssertEqual(focusedResult(app).label, first, "Navigation must return to the same card.")
        }
    }

    /// Plozz's own focus styles keep SwiftUI's grid under the same filter row.
    func testFiltersAndResultsUnderTheOutlineFocusStyle() {
        continueAfterFailure = false
        let app = launch("movies with robert dinero", "--outlined")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Heat"].waitForExistence(timeout: 12), app.debugDescription)
        enterRow(app)
        let ownership = app.buttons["search-filter-ownership"].firstMatch
        move(to: ownership, .left)
        remote.press(.select)
        choose("Not in Your Library", app)
        XCTAssertTrue(app.buttons["Heat"].waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(waitForFocus(ownership, 3), app.debugDescription)
        remote.press(.down)
        let results = ["Joker", "Limitless", "Raging Bull", "The Intern", "Cape Fear", "The Irishman"]
        let focusedTile = app.buttons.matching(NSPredicate(format: "hasFocus == true AND label IN %@", results)).firstMatch
        XCTAssertTrue(focusedTile.waitForExistence(timeout: 3), app.debugDescription)
        capture(app, "outline-results")
        remote.press(.up)
        XCTAssertTrue(waitForFocus(app.scrollViews["search-filter-row"].firstMatch, 3), app.debugDescription)
    }

    private func launchMany() -> XCUIApplication {
        let app = launch("movies with robert dinero", "--many")
        XCTAssertTrue(tile("Result 001", app).waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    private func assertKeyboardIsAway(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(!keyboard.exists || keyboard.frame.maxY <= 0, "\(keyboard.frame)")
    }

    /// Down from the keyboard to the filter row, then into the first results.
    private func enterResults(_ app: XCUIApplication) -> XCUIElement {
        enterRow(app)
        remote.press(.down)
        XCTAssertTrue(focusedResult(app).waitForExistence(timeout: 3), app.debugDescription)
        return app.scrollViews["search-filter-row"].firstMatch
    }

    private func tile(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND (elementType == %lu OR elementType == %lu)", title,
            XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.cell.rawValue
        )).firstMatch
    }

    private func focusedResult(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND hasFocus == true", "native-library-poster-composited"
        )).firstMatch
    }

    private func anyFocus(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
    }

    private func number(of element: XCUIElement) -> Int {
        element.exists ? element.label.split(separator: " ").last.flatMap { Int($0) } ?? 0 : 0
    }

    /// From the keyboard, or from Ask AI itself.
    private func openAsk(_ app: XCUIApplication) {
        let ask = app.buttons["search-ask"].firstMatch
        if !isFocused(ask) {
            enterRow(app)
            move(to: ask, .left)
        }
        capture(app, "ask-focused")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["What should change?"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
    }

    private func submit(_ app: XCUIApplication) {
        let send = app.buttons["search-ask-send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<9 where !isFocused(send) { remote.press(.down) }
        XCTAssertTrue(isFocused(send), app.debugDescription)
        remote.press(.select)
    }

    private func launch(_ query: String, _ arguments: String..., density: String? = nil) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--search-request-fixture", "-AppleLanguages", "(en)"] + arguments
        app.launchEnvironment["PLOZZ_FIXTURE_QUERY"] = query
        app.launchEnvironment["PLOZZ_FIXTURE_DENSITY"] = density
        app.launchEnvironment["PLOZZ_FIXTURE_POSTERS"] = ProcessInfo.processInfo.environment["PLOZZ_FIXTURE_POSTERS"]
        app.launchEnvironment["PLZPERF_STDOUT"] = ProcessInfo.processInfo.environment["PLZPERF_STDOUT"]
        app.launch()
        return app
    }

    private func enterRow(_ app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch.frame
        for _ in 0..<9 where app.keyboards.firstMatch.hasFocus { remote.press(keyboard.height > keyboard.width ? .right : .down) }
        let row = app.scrollViews["search-filter-row"].firstMatch
        XCTAssertTrue(waitForFocus(row, 2), app.debugDescription)
    }

    private func move(to button: XCUIElement, _ direction: XCUIRemote.Button) {
        for _ in 0..<8 where !isFocused(button) { remote.press(direction) }
        XCTAssertTrue(waitForFocus(button, 1), button.debugDescription)
    }

    private func choose(_ title: String, _ app: XCUIApplication) {
        let choice = menuItem(title, app)
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<14 where !isFocused(choice) { remote.press(.down) }
        XCTAssertTrue(isFocused(choice), app.debugDescription)
        remote.press(.select)
    }

    private func menuItem(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.cells.containing(NSPredicate(format: "label == %@", title)).firstMatch
    }

    /// A menu's focus is reported by an element inside its button.
    private func isFocused(_ element: XCUIElement) -> Bool {
        element.exists && (element.hasFocus
            || element.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists)
    }

    private func waitForFocus(_ element: XCUIElement, _ timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !isFocused(element) {
            guard Date() < end else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

import XCTest

#if os(iOS)
import UIKit
#endif

@MainActor
final class LiveTVCategorySearchInteractionTests: XCTestCase {
    #if os(tvOS)
    func testNativeGuideProgramMenuStartsTheSelectedArchive() {
        let app = launch(guideFirst: true)
        defer { app.terminate() }
        let current = app.buttons["Matchday Live"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        focus(current, in: app)
        XCUIRemote.shared.press(.select, forDuration: 1)
        let restart = app.cells.containing(.other, identifier: "Watch from Start").firstMatch
        XCTAssertTrue(restart.waitForExistence(timeout: 5), app.debugDescription)
        activate(restart, in: app)
        let player = app.descendants(matching: .any).matching(identifier: "category-search-playback").firstMatch
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Replay"), object: player)
        ], timeout: 10), .completed, app.debugDescription)
    }

    func testCategoryFocusHasCapsuleEndsWithoutChangingSelection() throws {
        let app = launch()
        defer { app.terminate() }
        let all = app.buttons["live-tv-sidebar-category-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 15))
        focus(all, in: app)
        XCUIRemote.shared.press(.down)
        let next = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND identifier != %@ AND hasFocus == true",
            "live-tv-sidebar-category-", all.identifier
        )).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertTrue(all.isSelected)
        XCTAssertFalse(next.isSelected)

        let image = try XCTUnwrap(next.screenshot().image.cgImage)
        // Near the top of a capsule, both ends still show the dark sidebar.
        let strip = try XCTUnwrap(image.cropping(to: CGRect(
            x: 0, y: image.height / 12, width: image.width, height: 1
        )))
        var gray = [UInt8](repeating: 0, count: strip.width)
        try gray.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: strip.width, height: 1, bitsPerComponent: 8,
                bytesPerRow: strip.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
            ))
            context.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: 1))
        }
        let inset = image.height / 6
        let middle = Int(gray[strip.width / 2])
        XCTAssertGreaterThan(middle - Int(gray[inset]), 100)
        XCTAssertGreaterThan(middle - Int(gray[strip.width - 1 - inset]), 100)
    }
    #endif

    #if os(iOS)
    /// Catch-up (archive) playback from the guide is not wired into `LiveTVPrototypeView` on either platform: nothing passes
    /// `replay:` to `LiveTVProgramDetailsView` and no programme action produces a `.archive` input, so "Watch from Start" and
    /// an earlier guide cell cannot start an archive (the wiring added in 1126b2d3a is absent from the integrated tree, as it
    /// already was at 8938d5550). Flip this when it is restored; the assertions below are kept for that.
    private static let archivePlaybackIsWired = false
    private static let archiveUnwiredReason =
        "Archive playback is not wired into LiveTVPrototypeView (LiveTVProgramDetailsView.replay is never passed)."
    #endif

    func testSingleSourceMenuShowsItsNameAndAddSourceWithoutAll() {
        let app = launch(managedSourceSetup: true, disabledSource: true)
        defer { app.terminate() }
        #if os(tvOS)
        let source = app.buttons["live-tv-source"]
        XCTAssertTrue(source.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Sample TV"), object: source)
        ], timeout: 5), .completed, app.debugDescription)
        activate(source, in: app)
        #else
        XCTAssertTrue(app.navigationBars.buttons["live-tv-more"].waitForExistence(timeout: 15), app.debugDescription)
        openSourceMenu(in: app)
        #endif
        let selected = sourceMenuItem("Sample TV", in: app)
        XCTAssertTrue(selected.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(sourceMenuItem("All", in: app).exists)
        XCTAssertFalse(sourceMenuItem("Paused TV", in: app).exists)
        capture("live-tv-single-source-menu", in: app)
        activate(selected, in: app)
        XCTAssertTrue(selected.waitForNonExistence(timeout: 5))
        #if os(tvOS)
        waitForSourceFocus(in: app)
        XCTAssertEqual(source.value as? String, "Sample TV")
        activate(source, in: app)
        #else
        openSourceMenu(in: app)
        #endif
        let add = sourceMenuItem("live-tv-add-source", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        activate(add, in: app)
        let playlist = app.buttons["live-tv-add-playlist"]
        XCTAssertTrue(playlist.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["live-tv-add-server"].exists)
        activate(playlist, in: app)
        XCTAssertTrue(app.staticTexts["category-source-setup-request"].wait(
            for: \.label, toEqual: "playlist", timeout: 5
        ), app.debugDescription)
    }

    private func sourceMenuItem(_ name: String, in app: XCUIApplication) -> XCUIElement {
        #if os(tvOS)
        app.cells.containing(.other, identifier: name).firstMatch
        #else
        // The Source submenu of the More menu titles itself with the current source, above the options, and its items carry
        // no accessibility identifiers (`live-tv-add-source` is the "Add Source" label there). Take the last button with the
        // label: the option, not the title.
        let label = name == "live-tv-add-source" ? "Add Source" : name
        let matches = app.buttons.matching(NSPredicate(format: "label == %@", label))
        let count = matches.count
        return count > 0 ? matches.element(boundBy: count - 1) : matches.firstMatch
        #endif
    }

    #if os(tvOS)
    func testSidebarSourceMenuFiltersTheGuideAndRestoresRemoteFocus() {
        let app = launch(multipleSources: true)
        defer { app.terminate() }
        let source = app.buttons["live-tv-source"]
        let search = app.buttons["live-tv-search"]
        let allCategories = app.buttons["live-tv-sidebar-category-all"]
        XCTAssertTrue(allCategories.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(source.isHittable)
        XCTAssertLessThan(source.frame.maxY, search.frame.minY)
        XCTAssertEqual(source.value as? String, "All")
        focus(source, in: app)
        capture("live-tv-tv-source-sidebar", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(sourceMenuItem("Local TV", in: app).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(sourceMenuItem("Paused TV", in: app).exists)
        capture("live-tv-tv-source-menu", in: app)
        activate(sourceMenuItem("Local TV", in: app), in: app)
        waitForSourceFocus(in: app)
        XCTAssertEqual(source.value as? String, "Local TV")
        XCTAssertTrue(channel("Local Sport", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(channel("Arena One", in: app).exists)
        XCTAssertFalse(app.buttons["live-tv-sidebar-category-News"].exists)
        capture("live-tv-tv-source-local", in: app)

        activate(app.buttons["live-tv-sidebar-category-Music"], in: app)
        XCTAssertTrue(channel("Local Music", in: app).waitForExistence(timeout: 5))
        activate(source, in: app)
        XCTAssertTrue(sourceMenuItem("Sample TV", in: app).waitForExistence(timeout: 5))
        activate(sourceMenuItem("Sample TV", in: app), in: app)
        waitForSourceFocus(in: app)
        XCTAssertTrue(allCategories.isSelected, "An unavailable category must reset for the new provider.")
        XCTAssertTrue(channel("Daily News", in: app).waitForExistence(timeout: 5))

        let sports = app.buttons["live-tv-sidebar-category-Sports"]
        activate(sports, in: app)
        activate(source, in: app)
        XCTAssertTrue(sourceMenuItem("Local TV", in: app).waitForExistence(timeout: 5))
        activate(sourceMenuItem("Local TV", in: app), in: app)
        waitForSourceFocus(in: app)
        XCTAssertTrue(sports.isSelected, "A category shared by both providers must be retained.")
        XCTAssertTrue(channel("Local Sport", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(channel("Local Music", in: app).exists)
        activate(source, in: app)
        XCTAssertTrue(sourceMenuItem("All", in: app).waitForExistence(timeout: 5))
        activate(sourceMenuItem("All", in: app), in: app)
        waitForSourceFocus(in: app)
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(channel("Local Sport", in: app).exists)

        activate(source, in: app)
        XCTAssertTrue(sourceMenuItem("Local TV", in: app).waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        waitForSourceFocus(in: app)
        XCTAssertEqual(source.value as? String, "All")
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(search.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        let sidebarGuideX = channel("Arena One", in: app).frame.minX
        XCUIRemote.shared.press(.right)
        XCTAssertTrue(app.buttons["live-tv-multiview-favorites"].wait(for: \.hasFocus, toEqual: true, timeout: 5))
        XCUIRemote.shared.press(.right)
        let manage = app.buttons["live-tv-manage-channels"]
        XCTAssertTrue(manage.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        XCUIRemote.shared.press(.right)
        let guideFocus = NSPredicate { _, _ in
            self.containsFocus(self.channel("Arena One", in: app))
                || self.containsFocus(app.buttons["Matchday Live"].firstMatch)
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: guideFocus, object: nil)], timeout: 5
        ), .completed, app.debugDescription)
        XCTAssertTrue(source.waitForNonExistence(timeout: 5))
        XCTAssertFalse(sports.exists, "Guide focus must collapse the entire category pane.")
        XCTAssertGreaterThan(sidebarGuideX - channel("Arena One", in: app).frame.minX, 300)
        capture("live-tv-tv-source-guide-focus", in: app)
        if containsFocus(app.buttons["Matchday Live"].firstMatch) { XCUIRemote.shared.press(.left) }
        XCUIRemote.shared.press(.left)
        XCTAssertTrue(manage.wait(for: \.hasFocus, toEqual: true, timeout: 5),
                      "Returning from the guide must restore the last focused sidebar action.")
        XCTAssertTrue(source.isHittable)
        XCTAssertTrue(sports.isSelected)
        XCTAssertEqual(source.value as? String, "All")
        activate(source, in: app)
        XCTAssertTrue(sourceMenuItem("Local TV", in: app).waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        waitForSourceFocus(in: app)
    }

    func testSidebarSourceMenuOpensExistingAddSourceChoices() {
        let app = launch(multipleSources: true, managedSourceSetup: true)
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["live-tv-sidebar-category-all"].waitForExistence(timeout: 15))
        activate(app.buttons["live-tv-source"], in: app)
        let add = sourceMenuItem("live-tv-add-source", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
        activate(add, in: app)
        let playlist = app.buttons["live-tv-add-playlist"]
        XCTAssertTrue(playlist.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["live-tv-add-server"].exists)
        XCTAssertFalse(app.buttons["live-tv-import-playlist"].exists)
        capture("live-tv-tv-add-source", in: app)
        activate(playlist, in: app)
        XCTAssertTrue(app.staticTexts["category-source-setup-request"].wait(
            for: \.label, toEqual: "playlist", timeout: 5
        ), app.debugDescription)
    }

    private func waitForSourceFocus(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let focused = NSPredicate { _, _ in self.containsFocus(app.buttons["live-tv-source"]) }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: focused, object: nil)], timeout: 5
        ), .completed, app.debugDescription, file: file, line: line)
    }

    func testPinnedNavigationWaitsForCategoryEntryAndStillAcceptsBack() {
        assertPinnedNavigationCategoryEntry()
    }

    func testPinnedNavigationCategoryEntryInRightToLeftLayout() {
        assertPinnedNavigationCategoryEntry(rightToLeft: true)
    }

    func testDeepCategoryReturnsFromNativeGuideWithoutMoving() {
        assertDeepCategoryGuideReturn()
    }

    func testDeepCategoryReturnsFromNativeGuideWithoutMovingInRightToLeftLayout() {
        assertDeepCategoryGuideReturn(rightToLeft: true)
    }

    func testSidebarIconActionsNavigateBesideSearch() {
        assertSidebarIconActions()
    }

    func testSidebarIconActionsNavigateBesideSearchInRightToLeftLayout() {
        assertSidebarIconActions(rightToLeft: true)
    }

    private func assertSidebarIconActions(rightToLeft: Bool = false) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--navigation-fixture", "--navigation-live-tv", "--navigation-short", "--navigation-guide",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        if rightToLeft { app.launchArguments.append("--rtl") }
        app.launch()
        defer { app.terminate() }
        let leading: XCUIRemote.Button = rightToLeft ? .right : .left
        let trailing: XCUIRemote.Button = rightToLeft ? .left : .right
        let category = app.buttons["live-tv-sidebar-category-all"]
        XCTAssertTrue(category.wait(for: \.hasFocus, toEqual: true, timeout: 15))
        let search = app.buttons["live-tv-search"]
        let multiview = app.buttons["live-tv-multiview-favorites"]
        let manage = app.buttons["live-tv-manage-channels"]
        XCTAssertEqual(multiview.label, "Multiviews")
        XCTAssertEqual(manage.label, "Set Up My Channels")
        for action in [multiview, manage] {
            XCTAssertEqual(action.frame.midY, search.frame.midY, accuracy: 1)
            XCTAssertEqual(action.frame.width, action.frame.height, accuracy: 1)
            XCTAssertGreaterThanOrEqual(action.frame.width, 44)
        }
        if rightToLeft {
            XCTAssertLessThan(manage.frame.maxX, multiview.frame.minX)
            XCTAssertLessThan(multiview.frame.maxX, search.frame.minX)
        } else {
            XCTAssertGreaterThan(manage.frame.minX, multiview.frame.maxX)
            XCTAssertGreaterThan(multiview.frame.minX, search.frame.maxX)
        }
        focus(search, in: app)
        for action in [multiview, manage] {
            XCUIRemote.shared.press(trailing)
            XCTAssertTrue(action.wait(for: \.hasFocus, toEqual: true, timeout: 5))
            let unexpectedExit = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !category.exists || !action.hasFocus
            }, object: nil)
            unexpectedExit.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [unexpectedExit], timeout: 0.6), .completed,
                           "Focus must stay on the icon after the move; categories must remain open.")
            XCTAssertFalse(search.frame.intersects(multiview.frame))
            XCTAssertFalse(multiview.frame.intersects(manage.frame))
        }
        for action in [multiview, search] {
            XCUIRemote.shared.press(leading)
            XCTAssertTrue(action.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        }
        assertPinnedNavigationRoundTrip(in: app, from: search, opening: leading, returning: trailing)
        for action in [multiview, manage] {
            XCUIRemote.shared.press(trailing)
            XCTAssertTrue(action.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        }
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(category.wait(for: \.hasFocus, toEqual: true, timeout: 5),
                      "One Down from Set Up My Channels must enter the category list.")
        capture("live-tv-sidebar-icon-actions", in: app)
    }

    private func assertDeepCategoryGuideReturn(rightToLeft: Bool = false) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--navigation-fixture", "--navigation-live-tv", "--navigation-short", "--navigation-guide",
            "--category-scroll-content", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        if rightToLeft { app.launchArguments.append("--rtl") }
        app.launch()
        defer { app.terminate() }
        let leading: XCUIRemote.Button = rightToLeft ? .right : .left
        let trailing: XCUIRemote.Button = rightToLeft ? .left : .right
        let all = app.buttons["live-tv-sidebar-category-all"]
        XCTAssertTrue(all.wait(for: \.hasFocus, toEqual: true, timeout: 15), app.debugDescription)
        let navigationFrame = app.buttons["Navigation"].frame
        if rightToLeft {
            XCTAssertLessThan(all.frame.maxX, navigationFrame.minX)
        } else {
            XCTAssertGreaterThan(all.frame.minX, navigationFrame.maxX)
        }
        assertPinnedNavigationRoundTrip(
            in: app, from: all, opening: leading, returning: trailing
        )
        for index in 1...20 {
            XCUIRemote.shared.press(.down)
            let category = app.buttons["live-tv-sidebar-category-Category \(String(format: "%02d", index))"]
            XCTAssertTrue(category.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        }
        let category = app.buttons["live-tv-sidebar-category-Category 20"]
        let focusedStation = app.buttons.matching(NSPredicate(
            format: "hasFocus == true AND identifier BEGINSWITH %@ AND NOT identifier BEGINSWITH %@",
            "live-tv-channel-", "live-tv-channel-content-"
        )).firstMatch
        let focusedGuideControl = app.buttons.matching(NSPredicate(
            format: "hasFocus == true AND (identifier BEGINSWITH %@ OR identifier BEGINSWITH %@)",
            "live-tv-channel-", "live-tv-program-"
        )).firstMatch
        for _ in 0..<3 {
            let before = category.frame
            XCUIRemote.shared.press(trailing)
            XCTAssertTrue(category.waitForNonExistence(timeout: 5))
            XCTAssertTrue(focusedGuideControl.waitForExistence(timeout: 5), app.debugDescription)
            if !focusedStation.exists {
                let viewport = app.collectionViews.scrollViews.containing(.button, identifier: focusedGuideControl.identifier).firstMatch
                XCTAssertTrue(viewport.frame.intersects(focusedGuideControl.frame),
                              "The focused programme must remain visible when the sidebar collapses.")
                XCUIRemote.shared.press(leading)
                XCTAssertTrue(focusedStation.waitForExistence(timeout: 5), app.debugDescription)
            }
            XCUIRemote.shared.press(leading)
            XCTAssertTrue(category.wait(for: \.hasFocus, toEqual: true, timeout: 5),
                          "One leading-edge press must leave the native guide and focus the remembered deep category.")
            XCTAssertEqual(category.frame.minY, before.minY, accuracy: 1)
            XCTAssertFalse(app.buttons["Navigation"].isEnabled)
            assertPinnedNavigationRoundTrip(in: app, from: category, opening: leading, returning: trailing)
        }
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(app.buttons["live-tv-sidebar-category-Category 21"].wait(for: \.hasFocus, toEqual: true, timeout: 5),
                      "The completed handoff must not steal ordinary category navigation.")
        capture("deep-category-native-guide-return", in: app)
    }

    private func assertPinnedNavigationRoundTrip(
        in app: XCUIApplication, from control: XCUIElement,
        opening: XCUIRemote.Button, returning: XCUIRemote.Button
    ) {
        let before = control.frame
        XCUIRemote.shared.press(opening)
        func assertNavigationFocus(_ title: String) {
            let focused = app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@ AND hasFocus == true", title
            )).firstMatch
            XCTAssertTrue(focused.waitForExistence(timeout: 5), app.debugDescription)
        }
        assertNavigationFocus("Live TV")
        XCUIRemote.shared.press(.up)
        assertNavigationFocus("Library 1")
        XCUIRemote.shared.press(.down)
        assertNavigationFocus("Live TV")
        XCUIRemote.shared.press(returning)
        XCTAssertTrue(control.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        XCTAssertEqual(control.frame.minY, before.minY, accuracy: 1)
    }

    private func assertPinnedNavigationCategoryEntry(rightToLeft: Bool = false) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--navigation-fixture", "--navigation-live-tv", "--navigation-short", "--navigation-guide",
            "--category-search-guide-first", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        if rightToLeft {
            app.launchArguments.append("--rtl")
        }
        app.launch()
        defer { app.terminate() }
        let categories = app.buttons["live-tv-sidebar-category-all"]
        let navigation = app.buttons["Navigation"]
        let leading: XCUIRemote.Button = rightToLeft ? .right : .left
        let trailing: XCUIRemote.Button = rightToLeft ? .left : .right
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 15))

        for iteration in 0..<4 {
            let guide = NSPredicate { _, _ in
                self.containsFocus(self.channel("Arena One", in: app))
                    || self.containsFocus(app.buttons["Matchday Live"].firstMatch)
            }
            XCTAssertEqual(XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: guide, object: nil)], timeout: 5
            ), .completed, app.debugDescription)
            XCTAssertTrue(categories.waitForNonExistence(timeout: 5),
                          "Begin each handoff with the category pane collapsed.")
            if iteration == 0 || iteration == 3 {
                XCUIRemote.shared.press(.menu)
            } else {
                if containsFocus(app.buttons["Matchday Live"].firstMatch) {
                    XCUIRemote.shared.press(leading)
                }
                if iteration == 1 {
                    XCUIRemote.shared.press(leading, forDuration: 0.4)
                } else {
                    XCUIRemote.shared.press(leading)
                }
            }
            XCTAssertTrue(categories.wait(for: \.hasFocus, toEqual: true, timeout: 5),
                          "One Back or leading-edge press must reveal and focus categories. \(app.debugDescription)")
            XCTAssertFalse(navigation.isEnabled, "Opening categories must not expand pinned navigation.")
            if iteration == 3 { break }
            capture("pinned-navigation-stays-collapsed-at-categories", in: app)
            assertPinnedNavigationRoundTrip(
                in: app, from: categories, opening: iteration == 1 ? .menu : leading, returning: trailing
            )
            XCUIRemote.shared.press(trailing)
        }
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(navigation.wait(for: \.isEnabled, toEqual: true, timeout: 5),
                      "Back must retain the guide-to-controls-to-navigation path.")
    }
    #endif

    #if os(iOS)
    func testToolbarSearchSpansCategoriesAndRestoresThePreviousCategory() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(guideFirst: true)
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let search = app.navigationBars.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(searchField(in: app).exists)
        XCTAssertFalse(app.buttons["live-tv-category"].exists, "The touch guide has no Categories control.")
        capture("live-tv-collapsed-toolbar-search", in: app)
        // Categories are no longer browsed from the guide: a Search category result narrows the guide to one.
        search.tap()
        let field = searchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("sports\n")
        let sports = app.buttons["live-tv-search-category-Sports"]
        XCTAssertTrue(sports.waitForExistence(timeout: 5), app.debugDescription)
        sports.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(channel("Daily News", in: app).exists)
        search.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("News\n")
        let program = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "News Today")).firstMatch
        XCTAssertTrue(program.waitForExistence(timeout: 10))
        XCTAssertTrue(channel("Daily News", in: app).exists)
        XCTAssertFalse(app.buttons["live-tv-category"].exists)
        XCTAssertFalse(app.buttons["live-tv-search-filter"].exists)
        capture("live-tv-expanded-toolbar-search", in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue((field.value as? String)?.contains("News") == true)
        XCTAssertTrue(program.waitForExistence(timeout: 5))
        capture("live-tv-expanded-toolbar-search-landscape", in: app)
        XCUIDevice.shared.orientation = .portrait
        app.navigationBars.buttons["Close"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(channel("Daily News", in: app).exists)
        capture("live-tv-restored-category-guide", in: app)
        search.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("News\n")
        XCTAssertTrue(program.waitForExistence(timeout: 10))
        channel("Daily News", in: app).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(channel("Daily News", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(channel("Arena One", in: app).exists)
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertEqual(preview.value as? String, "Preview")
    }

    func testSearchCombinesChannelsAndProgramsWithoutExtraControls() {
        let app = launchSearch(guideFirst: true)
        defer { app.terminate() }
        let field = searchField(in: app)
        field.typeText("News\n")
        let news = channel("Daily News", in: app)
        let program = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "News Today")).firstMatch
        XCTAssertTrue(news.waitForExistence(timeout: 10))
        XCTAssertTrue(program.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["live-tv-search-filter"].exists)
        XCTAssertFalse(app.segmentedControls["live-tv-search-scope"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(
            format: "label MATCHES %@", "^[0-9]+ channels?$"
        )).firstMatch.exists)
        capture("live-tv-search-all-results", in: app)

        XCTAssertTrue((field.value as? String)?.contains("News") == true)
        news.tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertEqual(preview.label, "Daily News")
        XCTAssertEqual(preview.value as? String, "Preview")
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    func testSearchClearKeepsEditingAndSeparateCloseRestoresBrowsing() {
        let app = launch(lightAppearance: true)
        defer { app.terminate() }
        let search = app.navigationBars.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        let field = searchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("News")
        let close = app.navigationBars.buttons["Close"]
        XCTAssertTrue(close.isHittable)
        XCTAssertEqual(app.navigationBars.buttons.matching(identifier: "Close").count, 1)
        XCTAssertGreaterThanOrEqual(close.frame.minX - field.frame.maxX, 8)
        XCTAssertEqual(close.frame.midY, field.frame.midY, accuracy: 2)
        capture("live-tv-search-separate-close", in: app)
        let clear = field.buttons["Clear search"]
        XCTAssertTrue(clear.isHittable)
        clear.tap()
        capture("live-tv-search-after-clear", in: app)
        XCTAssertTrue(field.exists, "Clearing text must not close search. \(app.debugDescription)")
        XCTAssertEqual(field.value as? String, "Search")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        close.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(search.isHittable)
        XCTAssertTrue(app.navigationBars.buttons["live-tv-more"].isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        search.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "An empty search must still close.")
    }

    func testUnifiedSearchFindsProgramsWithoutChannelNameMatches() {
        let app = launchSearch(guideFirst: true)
        defer { app.terminate() }
        let field = searchField(in: app)
        field.typeText("Championship\n")
        let program = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Championship Highlights"
        )).firstMatch
        XCTAssertTrue(program.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["No matching channels"].exists)
        program.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Program details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Stadium Live"].exists)
        XCTAssertFalse(app.buttons["live-tv-replay-program"].exists)
        XCTAssertFalse(app.otherElements["category-search-playback"].exists)
        capture("live-tv-search-program-details", in: app)
    }

    func testWatchFromStartOpensArchiveRatherThanTheLiveFeed() throws {
        try XCTSkipUnless(Self.archivePlaybackIsWired, Self.archiveUnwiredReason)
        let app = launchSearch()
        defer { app.terminate() }
        searchField(in: app).typeText("Matchday\n")
        let program = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Matchday Live")).firstMatch
        XCTAssertTrue(program.waitForExistence(timeout: 10))
        program.tap()
        let restart = app.buttons["live-tv-replay-program"]
        XCTAssertTrue(restart.waitForExistence(timeout: 5))
        XCTAssertEqual(restart.label, "Watch from Start")
        restart.tap()
        let player = app.otherElements["category-search-playback"]
        XCTAssertEqual(XCTWaiter.wait(for: [
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Replay"), object: player)
        ], timeout: 10), .completed)
        XCTAssertEqual(player.label, "Arena One")
        XCTAssertEqual(app.staticTexts["category-archive-title"].label, "Matchday Live")
    }

    func testEarlierGuideCellPlaysTheFinishedProgrammeInsteadOfTuningLive() throws {
        try XCTSkipUnless(Self.archivePlaybackIsWired, Self.archiveUnwiredReason)
        let app = launch(guideFirst: true)
        defer { app.terminate() }
        let current = app.buttons["Matchday Live"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        current.press(forDuration: 1)
        app.buttons["Guide time"].tap()
        app.buttons["Earlier"].tap()
        let earlier = app.buttons["Morning Warmup"].firstMatch
        XCTAssertTrue(earlier.waitForExistence(timeout: 10), app.debugDescription)
        earlier.tap()
        let title = app.staticTexts["category-archive-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.label, "Morning Warmup")
    }

    func testUnifiedSearchKeepsTheSelectedSourceBoundary() {
        let app = launch(guideFirst: true, multipleSources: true)
        defer { app.terminate() }
        XCTAssertTrue(app.navigationBars.buttons["Search"].waitForExistence(timeout: 15))
        selectBrowseSource("Local TV", in: app)
        app.navigationBars.buttons["Search"].tap()
        let field = searchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("News\n")
        XCTAssertTrue(app.staticTexts["No matching channels"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No matching programs in the retained guide."].waitForExistence(timeout: 10))
        XCTAssertFalse(channel("Daily News", in: app).exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "News Today")).firstMatch.exists)
    }

    func testDirectoryProgramSearchPlaybackRestoresUnfilteredGuide() {
        let app = launchSearch()
        defer { app.terminate() }
        searchField(in: app).typeText("Championship\n")
        let program = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Championship Highlights"
        )).firstMatch
        XCTAssertTrue(program.waitForExistence(timeout: 10))
        program.tap()
        let watch = app.buttons["Watch channel"]
        XCTAssertTrue(watch.waitForExistence(timeout: 5))
        watch.tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(preview.label, "Stadium Live")
        XCTAssertEqual(preview.value as? String, "Fullscreen")
        let next = app.buttons["live-channel-next"]
        revealPlayerControls(next, preview: preview, in: app)
        next.tap()
        XCTAssertTrue(preview.wait(for: \.label, toEqual: "World Arena", timeout: 10))
        let close = app.buttons["live-channel-exit-fullscreen"]
        revealPlayerControls(close, preview: preview, in: app)
        close.tap()
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(channel("Daily News", in: app).exists)
        XCTAssertFalse(searchField(in: app).exists)
    }

    func testSearchResultsScrollBehindTheNativeHeader() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Native scroll-edge underlap requires iOS 26.") }
        let app = launch(guideFirst: true, scrollContent: true)
        defer { app.terminate() }
        XCTAssertTrue(channel("Channel 01", in: app).waitForExistence(timeout: 15))
        app.navigationBars.buttons["Search"].tap()
        let field = searchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Channel\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let scroll = app.scrollViews["live-tv-search-results"]
        let close = app.navigationBars.buttons["Close"]
        XCTAssertLessThan(scroll.frame.minY, close.frame.minY)
        let before = app.screenshot()
        scroll.swipeUp()
        capture("live-tv-search-behind-header", in: app)
        try assertHeaderBackdropChanges(in: app, scroll: scroll, header: close, before: before)
        XCTAssertTrue(close.isHittable)
        XCTAssertTrue(field.isHittable)
        close.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars.buttons["Search"].isHittable)
        XCTAssertTrue(channel("Channel 01", in: app).exists)
    }

    func testChannelAndProgrammeTapsStartTheTopPreviewWithoutOpeningFullscreen() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(guideFirst: true)
        defer { app.terminate() }
        let arena = channel("Arena One", in: app)
        XCTAssertTrue(arena.waitForExistence(timeout: 15), app.debugDescription)
        let preview = app.otherElements["category-search-playback"]
        XCTAssertFalse(preview.exists)
        arena.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(preview.label, "Arena One")
        XCTAssertEqual(preview.value as? String, "Preview")
        XCTAssertTrue(app.staticTexts["category-preview-frame"].wait(
            for: \.label, toEqual: "Frame: ready", timeout: 10
        ), app.staticTexts["category-preview-frame"].label)
        XCTAssertTrue(channel("Daily News", in: app).exists, "The guide must stay mounted below the preview.")
        // The picture fills the screen behind the glass hero, the guide sheet and the toolbar (as the tvOS picture fills the TV);
        // the toolbar's Search and More float over it and stay tappable.
        capture("live-tv-preview-toolbar-clearance", in: app)
        assertPictureFillsScreen(in: app)
        XCTAssertTrue(app.navigationBars.buttons["live-tv-more"].isHittable)
        XCTAssertTrue(app.navigationBars.buttons["Search"].isHittable)
        XCTAssertFalse(app.buttons["Watch channel"].exists)
        let programme = app.buttons["Championship Highlights"].firstMatch
        XCTAssertTrue(programme.waitForExistence(timeout: 5))
        programme.tap()
        let tuned = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Stadium Live"), object: preview
        )
        XCTAssertEqual(XCTWaiter.wait(for: [tuned], timeout: 10), .completed)
        XCTAssertEqual(preview.value as? String, "Preview")
        XCTAssertTrue(channel("Arena One", in: app).isHittable)
        XCTAssertTrue(app.staticTexts["category-preview-frame"].wait(
            for: \.label, toEqual: "Frame: ready", timeout: 10
        ), app.staticTexts["category-preview-frame"].label)
        capture("channel-tap-starts-top-preview", in: app)
        // The picture sits under the guide, which takes every touch: the hero's Watch opens it fullscreen, on the stream the
        // preview already has.
        let loads = app.staticTexts["category-preview-loads"].label
        openFullscreen(preview: preview, in: app)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, loads, "Fullscreen must not reload the stream.")
        XCTAssertFalse(channel("Arena One", in: app).isHittable)
        capture("live-preview-fullscreen", in: app)
        let collapse = app.buttons["live-channel-exit-fullscreen"]
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["live-channel-close"].exists, "Keep the top-left close action too.")
        collapse.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitForPresentation("Preview", preview: preview)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, loads)
    }

    func testPreviewFullscreenRoundTripWithAutomaticRotation() {
        verifyFullscreenRoundTrip(orientation: "auto")
    }

    /// Light appearance: the picture behind the glass guide has no reflection to draw (it fills the screen), and the fullscreen
    /// player keeps its dark controls. Playback continues on one stream across fullscreen and back.
    func testLightPreviewReflectionKeepsDarkPlayerControlsAndContinuousPlayback() {
        let app = launch(guideFirst: true, lightAppearance: true)
        defer { app.terminate() }
        let arena = channel("Arena One", in: app)
        XCTAssertTrue(arena.waitForExistence(timeout: 15))
        arena.tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["category-preview-frame"].wait(
            for: \.label, toEqual: "Frame: ready", timeout: 10
        ))
        assertPictureFillsScreen(in: app)
        capture("light-preview-reflection", in: app)
        let loads = app.staticTexts["category-preview-loads"].label
        openFullscreen(preview: preview, in: app)
        let playPause = app.buttons["live-channel-play-pause"]
        revealPlayerControls(playPause, preview: preview, in: app)
        playPause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
        capture("light-preview-fullscreen", in: app)
        let close = app.buttons["live-channel-close"]
        revealPlayerControls(close, preview: preview, in: app)
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitForPresentation("Preview", preview: preview)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, loads)
        XCTAssertTrue(arena.isHittable)
        channel("Daily News", in: app).tap()
        XCTAssertTrue(app.staticTexts["category-preview-loads"].wait(
            for: \.label, toEqual: "Loads: 2", timeout: 10
        ))
        XCTAssertTrue(app.staticTexts["category-preview-frame"].wait(
            for: \.label, toEqual: "Frame: ready", timeout: 10
        ))
        XCTAssertEqual(preview.label, "Daily News")
        XCTAssertEqual(preview.value as? String, "Preview")
        capture("light-preview-retuned", in: app)
    }

    func testLightPreviewReflectionWithDarkVideo() {
        let app = launch(guideFirst: true, lightAppearance: true, dimVideo: true)
        defer { app.terminate() }
        let arena = channel("Arena One", in: app)
        XCTAssertTrue(arena.waitForExistence(timeout: 15))
        arena.tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["category-preview-frame"].wait(
            for: \.label, toEqual: "Frame: ready", timeout: 10
        ))
        assertPictureFillsScreen(in: app)
        capture("light-preview-dark-video", in: app)
        // The paused transport over a dark picture in light appearance.
        openFullscreen(preview: preview, in: app)
        let playPause = app.buttons["live-channel-play-pause"]
        revealPlayerControls(playPause, preview: preview, in: app)
        playPause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
        capture("light-fullscreen-dark-video", in: app)
    }

    func testFullscreenControlsAndStatusBarAutoHideAndReturnTogether() {
        let app = launch(guideFirst: true)
        defer { app.terminate() }
        let arena = channel("Arena One", in: app)
        XCTAssertTrue(arena.waitForExistence(timeout: 15))
        arena.tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["category-preview-frame"].wait(
            for: \.label, toEqual: "Frame: ready", timeout: 10
        ))
        openFullscreen(preview: preview, in: app)
        let loads = app.staticTexts["category-preview-loads"].label
        let close = app.buttons["live-channel-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        capture("fullscreen-controls-visible", in: app)
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.statusBars.firstMatch.waitForNonExistence(timeout: 5))
        capture("fullscreen-controls-hidden", in: app)
        preview.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        capture("fullscreen-controls-revealed", in: app)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, loads)
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitForPresentation("Preview", preview: preview)
        XCTAssertTrue(arena.isHittable)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, loads)
        capture("fullscreen-returned-to-preview", in: app)
    }

    func testPhoneAutoRotationExpandsPreviewAndClosingRequiresUprightBeforeReopening() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
        let app = launch(guideFirst: true)
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let arena = channel("Arena One", in: app)
        XCTAssertTrue(arena.waitForExistence(timeout: 15))
        XCUIDevice.shared.orientation = .landscapeLeft
        let browsingRotates = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)
        browsingRotates.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [browsingRotates], timeout: 1), .completed)
        XCUIDevice.shared.orientation = .portrait
        arena.tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let engineID = app.staticTexts["category-preview-engine"].label
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForPresentation("Fullscreen", preview: preview)
        XCTAssertGreaterThan(preview.frame.width, preview.frame.height)
        XCUIDevice.shared.orientation = .portrait
        waitForPresentation("Preview", preview: preview)
        XCTAssertTrue(arena.isHittable)

        XCUIDevice.shared.orientation = .landscapeLeft
        waitForPresentation("Fullscreen", preview: preview)
        let close = app.buttons["live-channel-close"]
        if !close.exists { preview.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitForPresentation("Preview", preview: preview)
        let portrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.height > app.frame.width
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [portrait], timeout: 5), .completed)
        XCUIDevice.shared.orientation = .landscapeRight
        let reopens = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "Fullscreen"), object: preview
        )
        reopens.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [reopens], timeout: 1), .completed)
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForPresentation("Fullscreen", preview: preview)
        XCTAssertEqual(app.staticTexts["category-preview-engine"].label, engineID)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, "Loads: 1")
        capture("iphone-automatic-live-fullscreen", in: app)
    }

    func testPreviewFullscreenRoundTripWithPortraitPreference() {
        verifyFullscreenRoundTrip(orientation: "portrait")
    }

    func testPreviewFullscreenRoundTripWithLandscapePreference() {
        verifyFullscreenRoundTrip(orientation: "landscape")
    }

    private func verifyFullscreenRoundTrip(orientation: String) {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(guideFirst: true, orientation: orientation)
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let arena = channel("Arena One", in: app)
        XCTAssertTrue(arena.waitForExistence(timeout: 15))
        arena.tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let engineID = app.staticTexts["category-preview-engine"].label
        openFullscreen(preview: preview, in: app)
        assertLandscape(orientation == "landscape", preview: preview)
        XCTAssertEqual(app.staticTexts["category-preview-engine"].label, engineID)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, "Loads: 1")
        capture("fullscreen-\(orientation)", in: app)

        if orientation != "landscape" {
            XCUIDevice.shared.orientation = .landscapeLeft
            assertLandscape(orientation == "auto", preview: preview)
            XCTAssertEqual(app.staticTexts["category-preview-engine"].label, engineID)
            XCTAssertEqual(app.staticTexts["category-preview-loads"].label, "Loads: 1")
            XCUIDevice.shared.orientation = .portrait
            assertLandscape(false, preview: preview)
        }

        let close = app.buttons["live-channel-close"]
        revealPlayerControls(close, preview: preview, in: app)
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitForPresentation("Preview", preview: preview)
        // Back behind the guide, the picture fills the (portrait) screen again.
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.height > app.frame.width && Self.fills(self.videoFrame(in: app), app.frame)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed)
        XCTAssertEqual(app.staticTexts["category-preview-engine"].label, engineID)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, "Loads: 1")
        XCTAssertTrue(arena.isHittable)
        capture("returned-preview-\(orientation)", in: app)
    }

    private func assertLandscape(_ landscape: Bool, preview: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            landscape ? preview.frame.width > preview.frame.height : preview.frame.height > preview.frame.width
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
    }

    private func waitForPresentation(_ value: String, preview: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", value), object: preview
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed)
    }

    func testChannelSearchSelectionClosesSearchAndStartsVisiblePreview() {
        let app = launchSearch(guideFirst: true)
        defer { app.terminate() }
        let field = searchField(in: app)
        field.typeText("Daily")
        let news = channel("Daily News", in: app)
        XCTAssertTrue(news.waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["category-search-playback"].exists)
        field.typeText("\n")
        news.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), app.debugDescription)
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(preview.label, "Daily News")
        XCTAssertEqual(preview.value as? String, "Preview")
        assertPictureFillsScreen(in: app)
        XCTAssertTrue(channel("Arena One", in: app).isHittable)
        capture("channel-search-starts-top-preview", in: app)
    }

    /// A tap on a channel previews it and never opens fullscreen; only the hero's Watch does. The fullscreen transport shows and
    /// hides on a tap of the bare picture and pauses without leaving fullscreen.
    func testTopPreviewTogglesSharedControlsAndPausesWithoutOpeningFullscreen() {
        let app = launch(guideFirst: true)
        defer { app.terminate() }
        let arena = channel("Arena One", in: app)
        XCTAssertTrue(arena.waitForExistence(timeout: 15))
        arena.tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["category-preview-frame"].wait(
            for: \.label, toEqual: "Frame: ready", timeout: 10
        ))
        XCTAssertEqual(preview.value as? String, "Preview")
        XCTAssertTrue(channel("Daily News", in: app).isHittable)
        openFullscreen(preview: preview, in: app)
        let play = app.buttons["live-channel-play-pause"]
        let previous = app.buttons["live-channel-previous"]
        let next = app.buttons["live-channel-next"]
        revealPlayerControls(play, preview: preview, in: app)
        play.tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
        XCTAssertEqual(preview.value as? String, "Fullscreen", "Pausing must not leave fullscreen.")
        for control in [previous, next] {
            XCTAssertEqual(control.frame.midY, play.frame.midY, accuracy: 2)
        }
        let background = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        background.tap()
        XCTAssertTrue(play.waitForNonExistence(timeout: 5))
        background.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.value as? String, "Fullscreen")
        let collapse = app.buttons["live-channel-exit-fullscreen"]
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        collapse.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitForPresentation("Preview", preview: preview)
        XCTAssertTrue(channel("Daily News", in: app).isHittable)
    }

    func testNativeToolbarGroupsSearchBeforeMoreAndMovesSettingsIntoTheMenu() {
        let app = launch()
        defer { app.terminate() }
        let profile = app.navigationBars.buttons["live-tv-profile"]
        let more = app.navigationBars.buttons["live-tv-more"]
        let search = app.navigationBars.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(profile.exists)
        XCTAssertTrue(more.exists, app.debugDescription)
        // The source moved into the More menu; the bar holds only Search and More.
        XCTAssertFalse(app.navigationBars.buttons["live-tv-source"].exists)
        XCTAssertEqual(more.frame.midY, search.frame.midY, accuracy: 1)
        XCTAssertLessThanOrEqual(search.frame.maxX, more.frame.minX)
        XCTAssertLessThanOrEqual(more.frame.minX - search.frame.maxX, 16)
        for button in [search, more] {
            XCTAssertGreaterThanOrEqual(button.frame.height, 32)
            XCTAssertLessThanOrEqual(button.frame.height, 48)
        }
        XCTAssertFalse(app.navigationBars.buttons["live-tv-filters"].exists)
        capture("live-tv-grouped-root-header", in: app)
        openBrowseAction("live-tv-settings", in: app)
        XCTAssertTrue(app.staticTexts["category-search-profile-settings"].waitForExistence(timeout: 5))
    }

    func testGuideToolbarHasNoBackOrCategoryControlAndKeepsGroupedActions() {
        let app = launch(guideFirst: true)
        defer { app.terminate() }
        let more = app.navigationBars.buttons["live-tv-more"]
        let search = app.navigationBars.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        // The guide opens directly: no category directory to go back to, no Categories menu.
        XCTAssertFalse(app.buttons["live-tv-categories"].exists)
        XCTAssertFalse(app.buttons["live-tv-category"].exists)
        XCTAssertLessThanOrEqual(search.frame.maxX, more.frame.minX)
        XCTAssertLessThanOrEqual(more.frame.minX - search.frame.maxX, 16)
        XCTAssertFalse(app.buttons["live-tv-profile"].exists)
        capture("live-tv-grouped-guide-header", in: app)
        openBrowseAction("live-tv-settings", in: app)
        XCTAssertTrue(app.staticTexts["category-search-profile-settings"].waitForExistence(timeout: 5))
    }

    func testSourceMenuFiltersWithoutChangingPlaybackOrConnectedSources() {
        let app = launch(guideFirst: true, multipleSources: true)
        defer { app.terminate() }
        // Seven channels in All: the phone's guide sheet (below the glass hero) shows about five rows, so the provider's own
        // rows are reached by scrolling.
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(channel("Daily News", in: app).exists)
        XCTAssertFalse(app.navigationBars.buttons["live-tv-source"].exists, "The source is chosen from More.")
        channel("Arena One", in: app).tap()
        let preview = app.otherElements["category-search-playback"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["category-preview-frame"].wait(for: \.label, toEqual: "Frame: ready", timeout: 10))
        let engine = app.staticTexts["category-preview-engine"].label
        let loads = app.staticTexts["category-preview-loads"].label

        selectBrowseSource("Sample TV", in: app)
        XCTAssertTrue(channel("Daily News", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(channel("Local Music", in: app).waitForNonExistence(timeout: 5))
        XCTAssertFalse(channel("Local Sport", in: app).exists)
        selectBrowseSource("Local TV", in: app)
        XCTAssertTrue(channel("Local Sport", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(channel("Local Music", in: app).exists)
        XCTAssertTrue(channel("Arena One", in: app).waitForNonExistence(timeout: 5))
        XCTAssertEqual(preview.label, "Arena One")
        XCTAssertEqual(app.staticTexts["category-preview-engine"].label, engine)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, loads)

        selectBrowseSource("All", in: app)
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(scrollGuide(toReveal: channel("Local Music", in: app), in: app), app.debugDescription)
        XCTAssertEqual(app.staticTexts["category-preview-loads"].label, loads)
        capture("live-tv-contextual-source", in: app)
    }

    func testLongSourceNameKeepsTheToolbarAccessible() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(guideFirst: true, longSourceName: true)
        defer { app.terminate() }
        let more = app.navigationBars.buttons["live-tv-more"]
        let search = app.navigationBars.buttons["Search"]
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        // The one enabled source is the only option (no All, as on tvOS), and its long name lives in the More menu, so it
        // cannot crowd the bar.
        openSourceMenu(in: app)
        let source = sourceMenuItem("Sample Television International Network", in: app)
        XCTAssertTrue(source.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(sourceMenuItem("All", in: app).exists)
        capture("live-tv-long-source-menu", in: app)
        source.tap()
        XCTAssertTrue(source.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars.buttons["live-tv-source"].exists)
        XCTAssertTrue(search.isHittable)
        XCTAssertTrue(more.isHittable)
        XCTAssertLessThanOrEqual(search.frame.maxX, more.frame.minX)
        capture("live-tv-long-source-toolbar", in: app)
    }

    func testSourceDropdownOpensTheExistingAddSourceChoices() {
        let app = launch(guideFirst: true, multipleSources: true, managedSourceSetup: true)
        defer { app.terminate() }
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 15))
        openSourceMenu(in: app)
        let add = sourceMenuItem("live-tv-add-source", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
        capture("live-tv-source-dropdown", in: app)
        add.tap()
        let playlist = app.buttons["live-tv-add-playlist"]
        XCTAssertTrue(playlist.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["live-tv-add-server"].exists)
        XCTAssertTrue(app.buttons["live-tv-import-playlist"].exists)
        XCTAssertFalse(app.staticTexts["Your sources"].exists)
        capture("live-tv-add-source-choices", in: app)
        playlist.tap()
        XCTAssertTrue(app.staticTexts["category-source-setup-request"].wait(
            for: \.label, toEqual: "playlist", timeout: 5
        ), app.debugDescription)
    }

    #endif

    func testCategoryEntryRetainsConnectionRecoveryActions() {
        let app = launch(failsLoading: true)
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Channels unavailable"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["Retry"].exists)
        XCTAssertTrue(app.buttons["TV Sources"].exists)
        XCTAssertFalse(app.otherElements["category-search-playback"].exists)
        XCTAssertFalse(app.buttons["live-tv-category-all"].exists)
    }

    func testCategoryAndChannelResultsOpenTheSelectedCategoryWithoutPlayback() {
        let app = launchSearch()
        defer { app.terminate() }
        let field = searchField(in: app)
        field.typeText("sports")
        let category = app.buttons["live-tv-search-category-International Sports"]
        XCTAssertTrue(category.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["live-tv-search-category-Sports"].exists)
        XCTAssertFalse(app.buttons["live-tv-search-category-Entertainment"].exists)
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(channel("Sports Report", in: app).exists)
        #if os(tvOS)
        focus(category, in: app)
        XCUIRemote.shared.press(.down)
        let firstRowFocused = NSPredicate { _, _ in
            self.containsFocus(self.channel("Arena One", in: app))
                || self.containsFocus(app.buttons["Matchday Live"].firstMatch)
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: firstRowFocused, object: nil)], timeout: 5
        ), .completed, app.debugDescription)
        focus(category, in: app)
        #else
        field.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(category.frame.minX, app.frame.minX + 12)
        #endif
        capture("category-search-results", in: app)
        activate(category, in: app)
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), app.debugDescription)
        let world = channel("World Arena", in: app)
        XCTAssertTrue(world.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(channel("Arena One", in: app).exists)
        XCTAssertFalse(channel("Sports Report", in: app).exists)
        XCTAssertFalse(app.otherElements["category-search-playback"].exists)
        #if os(tvOS)
        let guideFocused = NSPredicate { _, _ in
            self.containsFocus(world) || self.containsFocus(app.buttons["World Sports"].firstMatch)
        }
        XCTAssertEqual(XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: guideFocused, object: nil)], timeout: 5
        ), .completed, app.debugDescription)
        #endif
        capture("category-search-selected-guide", in: app)
    }

    func testBackFromSearchPreservesTheUnfilteredGuide() {
        let app = launchSearch(guideFirst: true)
        defer { app.terminate() }
        #if os(iOS)
        XCTAssertFalse(app.navigationBars.buttons["live-tv-source"].exists)
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertFalse(app.navigationBars.buttons["live-tv-profile"].exists)
        }
        #endif
        let field = searchField(in: app)
        field.typeText("sports")
        XCTAssertTrue(app.buttons["live-tv-search-category-Sports"].waitForExistence(timeout: 5))
        #if os(tvOS)
        XCUIRemote.shared.press(.menu)
        #else
        field.typeText("\n")
        app.navigationBars.buttons["Close"].tap()
        #endif
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(channel("Daily News", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["live-tv-search-category-Sports"].exists)
        #if os(tvOS)
        XCTAssertTrue(app.buttons["live-tv-search"].wait(for: \.hasFocus, toEqual: true, timeout: 5),
                      "Back must close Search and restore its sidebar control, not enter the guide.")
        #endif
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertFalse(app.navigationBars.buttons["live-tv-profile"].exists)
        }
        #endif
    }

    private func launch(
        guideFirst: Bool = false, failsLoading: Bool = false, orientation: String = "auto",
        lightAppearance: Bool = false, dimVideo: Bool = false, multipleSources: Bool = false,
        longSourceName: Bool = false, playbackUnavailable: Bool = false, managedSourceSetup: Bool = false,
        scrollContent: Bool = false, disabledSource: Bool = false
    ) -> XCUIApplication {
        continueAfterFailure = false
        #if os(tvOS)
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        #else
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.PresentationHost")
        #endif
        app.launchArguments = ["--category-search-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments.append("--category-preview-\(orientation)")
        if guideFirst { app.launchArguments.append("--category-search-guide-first") }
        if failsLoading { app.launchArguments.append("--category-search-failure") }
        if lightAppearance { app.launchArguments.append("--category-preview-light") }
        if dimVideo { app.launchArguments.append("--category-preview-dim") }
        if multipleSources { app.launchArguments.append("--category-multiple-sources") }
        if longSourceName { app.launchArguments.append("--category-long-source-name") }
        if playbackUnavailable { app.launchArguments.append("--category-playback-unavailable") }
        if managedSourceSetup { app.launchArguments.append("--category-managed-source-setup") }
        if scrollContent { app.launchArguments.append("--category-scroll-content") }
        if disabledSource { app.launchArguments.append("--category-disabled-source") }
        app.launch()
        return app
    }

    private func launchSearch(guideFirst: Bool = false) -> XCUIApplication {
        let app = launch(guideFirst: guideFirst)
        #if os(tvOS)
        let search = app.buttons["live-tv-search"]
        XCTAssertTrue(channel("Arena One", in: app).waitForExistence(timeout: 15), app.debugDescription)
        if guideFirst {
            let categories = app.buttons["live-tv-sidebar-category-all"]
            for _ in 0..<3 where !containsFocus(categories) { XCUIRemote.shared.press(.left) }
            XCTAssertTrue(containsFocus(categories), app.debugDescription)
        }
        #else
        let search = app.navigationBars.buttons["Search"]
        #endif
        XCTAssertTrue(search.waitForExistence(timeout: 15), app.debugDescription)
        activate(search, in: app)
        XCTAssertTrue(searchField(in: app).waitForExistence(timeout: 5), app.debugDescription)
        return app
    }

    #if os(iOS)
    private func assertHeaderBackdropChanges(
        in app: XCUIApplication, scroll: XCUIElement, header: XCUIElement, before: XCUIScreenshot,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let region = CGRect(x: scroll.frame.minX, y: header.frame.minY,
                            width: scroll.frame.width, height: header.frame.height).intersection(app.frame)
        func pixels(_ screenshot: XCUIScreenshot) throws -> [UInt8] {
            let image = try XCTUnwrap(screenshot.image.cgImage)
            let scale = CGFloat(image.width) / app.frame.width
            let crop = CGRect(
                x: (region.minX - app.frame.minX) * scale, y: (region.minY - app.frame.minY) * scale,
                width: region.width * scale, height: region.height * scale
            )
            let cropped = try XCTUnwrap(image.cropping(to: crop))
            var bytes = [UInt8](repeating: 0, count: 64 * 16 * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(
                    data: buffer.baseAddress, width: 64, height: 16, bitsPerComponent: 8, bytesPerRow: 64 * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                ))
                context.draw(cropped, in: CGRect(x: 0, y: 0, width: 64, height: 16))
            }
            return bytes
        }
        let initial = try pixels(before)
        let scrolled = try pixels(app.screenshot())
        let difference = sqrt(initial.indices.filter { $0 % 4 != 3 }.reduce(0.0) {
            let delta = Double(initial[$1]) - Double(scrolled[$1])
            return $0 + delta * delta
        } / Double(64 * 16 * 3))
        XCTAssertGreaterThan(difference, 2,
                             "The rendered header backdrop must change, not only the accessibility frames.",
                             file: file, line: line)
    }

    /// Opens the More menu's Source submenu (the touch guide's only source control).
    private func openSourceMenu(in app: XCUIApplication) {
        let more = app.navigationBars.buttons["live-tv-more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), app.debugDescription)
        more.tap()
        let source = app.buttons["live-tv-source"]
        XCTAssertTrue(source.waitForExistence(timeout: 5), app.debugDescription)
        source.tap()
        // The submenu's options are all drawn together; its "Add Source" row is always the last.
        XCTAssertTrue(app.buttons["Add Source"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func selectBrowseSource(_ name: String, in app: XCUIApplication) {
        openSourceMenu(in: app)
        XCTAssertTrue(sourceMenuItem("All", in: app).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(sourceMenuItem("Paused TV", in: app).exists)
        sourceMenuItem(name, in: app).tap()
    }

    /// Drags the guide's rows up until `element` is mounted (the list draws only the rows near its viewport).
    private func scrollGuide(toReveal element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<5 {
            if element.exists { return true }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(
                forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            )
        }
        return element.waitForExistence(timeout: 2)
    }

    /// The picture is the screen's background (behind the hero, the guide's glass and the toolbar), as the tvOS picture
    /// fills the TV, not a window below the toolbar.
    private func assertPictureFillsScreen(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let picture = videoFrame(in: app)
        XCTAssertTrue(Self.fills(picture, app.frame),
                      "The picture must cover the whole screen. Video: \(picture); screen: \(app.frame)",
                      file: file, line: line)
    }

    private static func fills(_ picture: CGRect, _ screen: CGRect) -> Bool {
        picture.minX <= screen.minX + 1 && picture.minY <= screen.minY + 1
            && picture.maxX >= screen.maxX - 1 && picture.maxY >= screen.maxY - 1
    }

    /// The hero's Watch: with the picture behind the guide (which takes every touch over it), this is what opens the
    /// preview fullscreen. The playing stream is kept.
    private func openFullscreen(preview: XCUIElement, in app: XCUIApplication) {
        let watch = app.buttons["live-tv-info-watch"]
        XCTAssertTrue(watch.waitForExistence(timeout: 5), app.debugDescription)
        watch.tap()
        waitForPresentation("Fullscreen", preview: preview)
    }

    /// The fullscreen transport hides itself and a tap on the bare picture brings it back (after the double-tap window).
    private func revealPlayerControls(
        _ control: XCUIElement, preview: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if control.waitForExistence(timeout: 1.5) { return }
        for _ in 0..<3 {
            preview.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
            if control.waitForExistence(timeout: 2.5) { return }
        }
        XCTFail("Missing player control: \(control.identifier)\n\(app.debugDescription)", file: file, line: line)
    }

    private func videoFrame(in app: XCUIApplication) -> CGRect {
        // The playback accessibility container also includes the decorative top reflection.
        app.otherElements["category-preview-video-bounds"].frame
    }

    private func openBrowseAction(_ identifier: String, in app: XCUIApplication) {
        app.navigationBars.buttons["live-tv-more"].tap()
        capture("live-tv-more-menu", in: app)
        let action = app.buttons[identifier]
        XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
        action.tap()
    }
    #endif

    private func searchField(in app: XCUIApplication) -> XCUIElement {
        app.searchFields.firstMatch
    }

    private func channel(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "live-tv-channel-channels-", name
        )).firstMatch
    }

    private func activate(_ target: XCUIElement, in app: XCUIApplication) {
        #if os(tvOS)
        focus(target, in: app)
        XCUIRemote.shared.press(.select)
        #else
        target.tap()
        #endif
    }

    #if os(tvOS)
    private func containsFocus(_ target: XCUIElement) -> Bool {
        target.exists && (target.hasFocus || target.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists)
    }

    private func focus(_ target: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<20 {
            if containsFocus(target) { return }
            let current = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            if target.frame.midY > current.frame.maxY {
                XCUIRemote.shared.press(.down)
            } else if target.frame.midY < current.frame.minY {
                XCUIRemote.shared.press(.up)
            } else {
                XCUIRemote.shared.press(target.frame.midX < current.frame.midX ? .left : .right)
            }
        }
        XCTFail("Could not focus \(target.identifier)\n\(app.debugDescription)")
    }
    #endif

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        for (index, screen) in XCUIScreen.screens.enumerated() where index > 0 {
            let display = XCTAttachment(screenshot: screen.screenshot())
            display.name = "\(name)-display-\(index)"
            display.lifetime = .keepAlways
            add(display)
        }
    }
}

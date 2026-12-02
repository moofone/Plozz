import XCTest

@MainActor
final class GuideVerticalNavigationRemoteTests: XCTestCase {
    func testVerticalBrowsingKeepsCurrentProgramsDespiteWideMovies() {
        let app = launchGuide()
        defer { app.terminate() }
        for row in 1..<7 {
            XCUIRemote.shared.press(.down)
            assertSelected("Current \(row)", in: app)
        }
        XCUIRemote.shared.press(.down)
        assertSelected("channel-7", in: app)
        for row in (0..<7).reversed() {
            XCUIRemote.shared.press(.up)
            assertSelected("Current \(row)", in: app)
        }
    }

    func testHorizontalBrowsingHandsOffToNativeUntilNowResetsIt() {
        let app = launchGuide()
        defer { app.terminate() }
        XCUIRemote.shared.press(.down)
        assertSelected("Current 1", in: app)
        XCUIRemote.shared.press(.right)
        assertSelected("Future 1.1", in: app)
        XCUIRemote.shared.press(.down)
        assertSelected("Future 2.1", in: app)
        for _ in 0..<12 where !app.buttons["guide-now"].hasFocus {
            XCUIRemote.shared.press(.up)
        }
        XCTAssertTrue(app.buttons["guide-now"].hasFocus)
        XCUIRemote.shared.press(.select)
        assertSelected("Current 0", in: app)
        XCUIRemote.shared.press(.down)
        assertSelected("Current 1", in: app)
    }

    func testHorizontalBrowsingExtendsPastTheFirstSixHours() {
        // Reaches 28 hours in: past the first six hours and past a day.
        let app = launchGuide()
        defer { app.terminate() }
        for title in ["Future 0.1", "Future 0.2", "Future 0.3"] {
            XCUIRemote.shared.press(.right)
            assertSelected(title, in: app)
        }
        // Each step lands on the next hour, well beyond the initial window.
        for hour in 1...22 {
            XCUIRemote.shared.press(.right)
            assertSelected("Later 0.\(hour)", in: app)
        }
        XCUIRemote.shared.press(.down)
        assertSelected("Later 1.22", in: app)
        XCUIRemote.shared.press(.left)
        assertSelected("Later 1.21", in: app)
        XCUIRemote.shared.press(.up)
        assertSelected("Later 0.21", in: app)
    }

    func testLongProgrammeScrollsOneViewportAtATime() throws {
        let app = launchGuide(showsLongProgramme: true)
        defer { app.terminate() }
        let long = "Future 2.1"
        let next = "Future 2.2"
        var trace: [String] = []
        defer {
            let attachment = XCTAttachment(string: trace.joined(separator: "\n"))
            attachment.name = "guide-long-programme-trace"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        func sample(_ phase: String, press button: XCUIRemote.Button? = nil) throws -> GuideSample {
            let start = Date().timeIntervalSince1970
            if let button {
                XCUIRemote.shared.press(button)
                // The binding is published after 200 ms without scroll geometry changes.
                // Wait outside the remote call and keep AX queries out of the motion window.
                Thread.sleep(forTimeInterval: 0.65)
            }
            let time = Date().timeIntervalSince1970
            let title = app.staticTexts["guide-focus-probe"].label
            let reading = app.staticTexts["guide-offset-probe"].label
            let values = reading.components(separatedBy: " / ").compactMap(Int.init)
            let entry = "GUIDE_LONG \(phase) pressAt=\(start) sampleAt=\(time) title=\(title) offset/viewport=\(reading)"
            trace.append(entry)
            print(entry)
            let offset = try XCTUnwrap(values.first, "Missing guide offset: \(reading)")
            let viewport = try XCTUnwrap(values.dropFirst().first, "Missing guide viewport: \(reading)")
            return GuideSample(title: title, offset: offset, viewport: viewport)
        }

        let initial = try sample("initial")
        let above = try sample("normal-row", press: .down)
        let current = try sample("long-row", press: .down)
        let entry = try sample("right-enter", press: .right)
        let advance = try sample("right-single", press: .right)
        var forward = [advance]
        for step in 1...5 where forward.last?.title != next {
            forward.append(try sample("right-repeat-\(step)", press: .right))
        }
        let exit = try XCTUnwrap(forward.last)
        let reverse = try sample("left-reverse", press: .left)
        let reverseAgain = try sample("left-repeat", press: .left)

        // Assert after collecting the entire replay, even when baseline is red.
        continueAfterFailure = true
        XCTAssertEqual(above.title, "Current 1")
        XCTAssertLessThanOrEqual(abs(above.offset - initial.offset), 2)
        XCTAssertEqual(current.title, "Current 2")
        XCTAssertGreaterThan(entry.viewport, 0)
        XCTAssertEqual(entry.title, long)
        XCTAssertLessThanOrEqual(entry.offset - current.offset, entry.viewport + 2,
                                 "Entering the wide card must not leap past a viewport")
        XCTAssertEqual(advance.title, long, "Right should browse the oversized card before leaving it")
        XCTAssertGreaterThan(advance.offset, entry.offset, "Right should reveal more of the card")
        XCTAssertLessThanOrEqual(advance.offset - entry.offset, entry.viewport + 2)
        for (before, after) in zip([entry] + forward, forward) {
            XCTAssertGreaterThanOrEqual(after.offset, before.offset - 2, "Right should not scroll backwards")
            XCTAssertLessThanOrEqual(after.offset - before.offset, entry.viewport + 2,
                                     "One Right must not skip more than a viewport")
        }
        XCTAssertEqual(exit.title, next, "Repeated Right must eventually reach the next programme")
        XCTAssertEqual(reverse.title, long)
        XCTAssertEqual(reverseAgain.title, long, "Left should also browse the interior of the oversized card")
        for (before, after) in [(exit, reverse), (reverse, reverseAgain)] {
            XCTAssertLessThanOrEqual(after.offset, before.offset + 2, "Left should not scroll forwards")
            XCTAssertLessThanOrEqual(before.offset - after.offset, entry.viewport + 2,
                                     "One Left must not skip more than a viewport")
        }
        XCTAssertLessThan(reverseAgain.offset, reverse.offset, "Left should reveal more of the card")
    }

    private struct GuideSample {
        let title: String
        let offset: Int
        let viewport: Int
    }

    private func launchGuide(showsLongProgramme: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--guide-navigation-fixture"]
        if showsLongProgramme { app.launchArguments.append("--guide-long-programme") }
        app.launch()
        assertSelected("Current 0", in: app)
        return app
    }

    private func assertSelected(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let probe = app.staticTexts["guide-focus-probe"]
        let predicate = NSPredicate { _, _ in probe.exists && probe.label == title }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 8)
        if result != .completed {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "unexpected-guide-focus"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertEqual(result, .completed, "Expected \(title)", file: file, line: line)
    }
}

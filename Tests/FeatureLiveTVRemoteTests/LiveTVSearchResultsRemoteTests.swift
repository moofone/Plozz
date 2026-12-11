import XCTest

/// The All search results on the real Live TV screen: Down from the keyboard enters the results and each further Down
/// moves to the next result, in order, without jumping back or leaving them.
final class LiveTVSearchResultsRemoteTests: XCTestCase {
    @MainActor
    func testDownWalksTheAllResultsInOrder() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--live-root-fixture", "--live-root-heading-nav", "--live-root-search=Row 2"]
        app.launch()
        defer { app.terminate() }

        let firstChannel = app.buttons["live-tv-search-channel-row-2"]
        XCTAssertTrue(firstChannel.waitForExistence(timeout: 20), app.debugDescription)
        let firstOnNow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'live-tv-search-on-now-'")).firstMatch
        XCTAssertTrue(firstOnNow.waitForExistence(timeout: 20), app.debugDescription)

        // Down from the keyboard passes the All / Channels / Programs picker, then enters the first result.
        for _ in 0..<3 where !firstChannel.hasFocus {
            XCUIRemote.shared.press(.down)
            Thread.sleep(forTimeInterval: 0.6)
        }
        XCTAssertTrue(firstChannel.hasFocus, "Down never reached the first result. \(app.debugDescription)")

        var visited = ["live-tv-search-channel-row-2"]
        // Channels (6), then On now (6), then later programmes.
        for press in 0..<17 {
            XCUIRemote.shared.press(.down)
            let focused = waitForFocusedResult(in: app, after: visited.last)
            XCTAssertNotNil(focused, "Press \(press + 1): focus left the results. Path: \(visited). \(app.debugDescription)")
            guard let focused else { return }
            XCTAssertFalse(visited.contains(focused), "Press \(press + 1): focus jumped back to \(focused). Path: \(visited)")
            if let last = visited.last {
                XCTAssertGreaterThanOrEqual(Self.section(of: focused), Self.section(of: last),
                                            "Press \(press + 1): focus jumped up a section. Path: \(visited + [focused])")
            }
            visited.append(focused)
        }
        XCTAssertEqual(visited.prefix(6).map { Self.section(of: $0) }, Array(repeating: 0, count: 6), "\(visited)")
        XCTAssertEqual(Array(visited.dropFirst(6).prefix(6)).map { Self.section(of: $0) },
                       Array(repeating: 1, count: 6), "\(visited)")
        XCTAssertTrue(visited.dropFirst(12).allSatisfy { Self.section(of: $0) == 2 }, "\(visited)")
    }

    private static func section(of identifier: String) -> Int {
        if identifier.hasPrefix("live-tv-search-channel-") { return 0 }
        if identifier.hasPrefix("live-tv-search-on-now-") { return 1 }
        return 2
    }

    /// The identifier of the focused result once focus has settled on one other than `previous`; nil if it never does.
    @MainActor
    private func waitForFocusedResult(in app: XCUIApplication, after previous: String?) -> String? {
        let deadline = Date().addingTimeInterval(4)
        repeat {
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            if focused.exists, focused.identifier.hasPrefix("live-tv-search-"),
               focused.identifier != "live-tv-search-scope", focused.identifier != previous {
                // Settled: still the same a moment later.
                let identifier = focused.identifier
                Thread.sleep(forTimeInterval: 0.4)
                let again = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
                if again.exists, again.identifier == identifier { return identifier }
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return nil
    }
}

import XCTest

/// Explicit-only driver for measuring Live TV guide channel switches in the INSTALLED
/// Plozz app with whatever source it already has. It presses Down through the guide
/// and leaves timing to the app's own `LIVE_TV event=zap` diagnostics, which the
/// caller captures with `simctl spawn … log stream`. Skipped unless the runner sets
/// `PLOZZ_LIVE_ZAP=1` (`TEST_RUNNER_PLOZZ_LIVE_ZAP=1` through xcodebuild).
final class LiveTVZapLatencyRemoteTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    func testZapDownThroughGuide() throws {
        guard environment["PLOZZ_LIVE_ZAP"] == "1" else {
            throw XCTSkip("Measurement driver; set PLOZZ_LIVE_ZAP=1 to run against the installed app.")
        }
        let zaps = Int(environment["PLOZZ_LIVE_ZAP_COUNT"] ?? "") ?? 15
        let dwell = Double(environment["PLOZZ_LIVE_ZAP_DWELL"] ?? "") ?? 8

        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz")
        app.launch()
        let guideRow = NSPredicate(format: "identifier BEGINSWITH 'live-tv-channel-content-'")
        let rows = app.buttons.matching(guideRow)
        if !rows.firstMatch.waitForExistence(timeout: 8) { openLiveTV(in: app) }
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30), "Live TV guide did not appear")
        attach(app, "launch")

        // Enter the guide from wherever focus starts (category list or station column).
        var entered = false
        for _ in 0..<4 {
            if rows.matching(NSPredicate(format: "hasFocus == true")).count > 0 { entered = true; break }
            XCUIRemote.shared.press(.right)
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(entered, "Focus never reached a guide row")
        // Let the first row's own preview finish, so every measured zap replaces a playing preview.
        Thread.sleep(forTimeInterval: dwell)
        attach(app, "start")

        for index in 0..<zaps {
            XCUIRemote.shared.press(.down)
            Thread.sleep(forTimeInterval: dwell)
            if index == 0 || index == zaps - 1 { attach(app, "zap-\(index + 1)") }
        }
    }

    /// TEMPORARY screenshot helper: presses `PLOZZ_REMOTE_PRESSES` (comma list: up/down/left/right/select/menu/playpause, wN = N s) on the running app.
    func testPressSequence() throws {
        guard let sequence = environment["PLOZZ_REMOTE_PRESSES"] else { throw XCTSkip("set PLOZZ_REMOTE_PRESSES") }
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz")
        app.activate()
        for token in sequence.split(separator: ",").map(String.init) {
            switch token {
            case "up": XCUIRemote.shared.press(.up)
            case "down": XCUIRemote.shared.press(.down)
            case "left": XCUIRemote.shared.press(.left)
            case "right": XCUIRemote.shared.press(.right)
            case "select": XCUIRemote.shared.press(.select)
            case "menu": XCUIRemote.shared.press(.menu)
            case "playpause": XCUIRemote.shared.press(.playPause)
            default:
                if token.hasPrefix("w"), let s = Double(token.dropFirst()) { Thread.sleep(forTimeInterval: s) }
            }
            Thread.sleep(forTimeInterval: 0.6)
        }
    }

    /// From Home: open the sidebar and select its Live TV destination.
    private func openLiveTV(in app: XCUIApplication) {
        let liveTV = app.buttons.matching(NSPredicate(format: "label == 'Live TV'")).firstMatch
        XCTAssertTrue(liveTV.waitForExistence(timeout: 20), "No Live TV destination in the sidebar")
        XCUIRemote.shared.press(.left)
        Thread.sleep(forTimeInterval: 1)
        for _ in 0..<10 where !liveTV.hasFocus {
            XCUIRemote.shared.press(liveTV.frame.midY > focusedY(in: app) ? .down : .up)
            Thread.sleep(forTimeInterval: 0.6)
        }
        XCTAssertTrue(liveTV.hasFocus, "Could not focus Live TV in the sidebar")
        XCUIRemote.shared.press(.select)
    }

    private func focusedY(in app: XCUIApplication) -> CGFloat {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return focused.exists ? focused.frame.midY : 0
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

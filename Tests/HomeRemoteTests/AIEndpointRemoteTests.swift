import XCTest

/// Settings > AI Service against a stand-in server, whose answer follows the model's name.
/// Set `TEST_RUNNER_PLOZZ_FIXTURE_AI_ADDRESS` to its address.
@MainActor
final class AIEndpointRemoteTests: XCTestCase {
    private let remote = XCUIRemote.shared

    func testEveryAnswerIsExplained() throws {
        let address = ProcessInfo.processInfo.environment["PLOZZ_FIXTURE_AI_ADDRESS"]
        try XCTSkipUnless(address != nil, "Needs the stand-in server")
        continueAfterFailure = false
        for (name, model, expected) in [
            ("success", "ok", "It works."),
            ("401", "unauthorized", "The server rejected the key."),
            ("unknown-model", "missing", "The server doesn’t have that model."),
            ("html", "html", "Something answered, but not like the OpenAI API.")
        ] {
            let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--ai-endpoint-fixture", "-AppleLanguages", "(en)"]
            app.launchEnvironment["PLOZZ_FIXTURE_AI_ADDRESS"] = address
            app.launchEnvironment["PLOZZ_FIXTURE_AI_MODEL"] = model
            app.launch()
            defer { app.terminate() }

            let save = app.buttons["Save"].firstMatch, test = app.buttons["Test"].firstMatch
            XCTAssertTrue(test.waitForExistence(timeout: 12), app.debugDescription)
            capture(app, "settings-\(name)-before")
            for _ in 0..<8 where !save.hasFocus && !test.hasFocus { remote.press(.down) }
            for _ in 0..<2 where !test.hasFocus { remote.press(.right) }
            XCTAssertTrue(test.wait(for: \.hasFocus, toEqual: true, timeout: 2), app.debugDescription)
            remote.press(.select)

            let status = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == 'ai-endpoint-status' AND label CONTAINS %@", expected)
            ).firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
            capture(app, "settings-\(name)")
        }
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

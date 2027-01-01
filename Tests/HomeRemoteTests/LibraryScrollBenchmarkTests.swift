import XCTest

/// Scrolls `LibraryScrollBenchmark` at every speed people use. It runs on the TV itself, so no
/// network delay gets between presses, and reads the screen only between measured stretches.
///
/// Started by `tools/library-scroll-benchmark.py`, which launches the app and records it.
@MainActor
final class LibraryScrollBenchmarkTests: XCTestCase {
    private let remote = XCUIRemote.shared

    func testScrollAtEverySpeed() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let bundle = environment["PLOZZ_BENCHMARK_APP"], !bundle.isEmpty else {
            throw XCTSkip("Run tools/library-scroll-benchmark.py.")
        }
        continueAfterFailure = false
        executionTimeAllowance = 600
        let app = XCUIApplication(bundleIdentifier: bundle)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60), "The benchmark app is not on screen")
        if ["search", "filters"].contains(environment["PLOZZ_BENCHMARK_SCREEN"]) { return try scrollSearch(app) }
        let first = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "00000")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 90), "The library did not load")
        for _ in 0..<8 where !first.hasFocus { remote.press(.down); pause(0.5) }
        XCTAssertTrue(first.hasFocus, "The first title never had focus")
        // One row down, so nothing measured includes the page's header leaving.
        remote.press(.down)
        pause(4)

        measure(.idle) { pause(4) }

        measure(.slowNew) { presses(.down, 8, every: 1) }
        measure(.slowSeen) { presses(.up, 8, every: 1) }
        skipAhead()
        measure(.normalNew) { presses(.down, 20, every: 0.35) }
        measure(.normalSeen) { presses(.up, 20, every: 0.35) }
        skipAhead()
        measure(.quickNew) { presses(.down, 40, every: 0) }
        picture("after quick-new")
        measure(.quickSeen) { presses(.up, 40, every: 0) }
        skipAhead()
        measure(.holdNew) { remote.press(.down, forDuration: 5) }
        picture("after hold-new")
        measure(.holdSeen) { remote.press(.up, forDuration: 4) }
        measure(.reversals) {
            for _ in 0..<8 { presses(.down, 2, every: 0); presses(.up, 2, every: 0) }
        }
        measure(.sidewaysSlow) {
            for _ in 0..<2 { presses(.right, 5, every: 0.7); presses(.left, 5, every: 0.7) }
        }
        measure(.sidewaysQuick) {
            for _ in 0..<4 { presses(.right, 5, every: 0); presses(.left, 5, every: 0) }
        }
        measure(.longHold) { remote.press(.down, forDuration: 20) }
        picture("after long-hold")
        for _ in 0..<12 {
            guard let poster = focus(in: app), poster.maxX + poster.width < app.frame.maxX else { break }
            remote.press(.right)
            pause(0.7)
        }
        measure(.jump) { remote.press(.right); pause(2) }
        XCTAssertLessThan(try XCTUnwrap(focus(in: app)).width, 100, "The letters never had focus")

        XCTAssertEqual(app.state, .runningForeground, "The benchmark app left the screen")
        LibraryScrollBenchmarkPhase.post(LibraryScrollBenchmarkPhase.finished)
        pause(3)
    }

    /// Search shows a few hundred results at most, so its stretches are shorter.
    private func scrollSearch(_ app: XCUIApplication) throws {
        let poster = NSPredicate(format: "label CONTAINS 'Title'")
        XCTAssertTrue(app.descendants(matching: .any).matching(poster).firstMatch.waitForExistence(timeout: 90), "No results")
        for _ in 0..<12 where try !focusedLabel(in: app).contains("Title") { remote.press(.down); pause(1) }
        XCTAssertTrue(try focusedLabel(in: app).contains("Title"), "No result ever had focus")
        remote.press(.down)
        pause(4)

        measure(.idle) { pause(4) }
        measure(.slowNew) { presses(.down, 8, every: 1) }
        measure(.slowSeen) { presses(.up, 8, every: 1) }
        presses(.down, 8, every: 0.5)
        pause(2)
        measure(.normalNew) { presses(.down, 14, every: 0.35) }
        picture("after normal-new")
        measure(.normalSeen) { presses(.up, 14, every: 0.35) }
        measure(.quickNew) { presses(.down, 14, every: 0) }
        measure(.quickSeen) { presses(.up, 14, every: 0) }
        measure(.reversals) {
            for _ in 0..<8 { presses(.down, 2, every: 0); presses(.up, 2, every: 0) }
        }
        measure(.sidewaysSlow) {
            for _ in 0..<2 { presses(.right, 5, every: 0.7); presses(.left, 5, every: 0.7) }
        }
        measure(.sidewaysQuick) {
            for _ in 0..<4 { presses(.right, 5, every: 0); presses(.left, 5, every: 0) }
        }
        XCTAssertTrue(try focusedLabel(in: app).contains("Title"), "Focus left the results")
        XCTAssertEqual(app.state, .runningForeground, "The benchmark app left the screen")
        LibraryScrollBenchmarkPhase.post(LibraryScrollBenchmarkPhase.finished)
        pause(3)
    }

    private func focusedLabel(in app: XCUIApplication) throws -> String {
        func find(_ element: any XCUIElementSnapshot) -> String? {
            for child in element.children { if let found = find(child) { return found } }
            return element.hasFocus ? element.label : nil
        }
        return find(try app.snapshot()) ?? ""
    }

    private func focus(in app: XCUIApplication) -> CGRect? {
        func find(_ element: any XCUIElementSnapshot) -> CGRect? {
            for child in element.children { if let found = find(child) { return found } }
            return element.hasFocus && !element.frame.isEmpty ? element.frame : nil
        }
        return (try? app.snapshot()).flatMap(find)
    }

    private func measure(_ phase: LibraryScrollBenchmarkPhase, _ input: () -> Void) {
        LibraryScrollBenchmarkPhase.post(phase.notification(.begin))
        pause(0.5)
        input()
        pause(1)
        LibraryScrollBenchmarkPhase.post(phase.notification(.end))
        pause(0.7)
    }

    /// Unmeasured, past the titles already seen.
    private func skipAhead() {
        remote.press(.down, forDuration: 3)
        pause(2)
    }

    private func presses(_ button: XCUIRemote.Button, _ count: Int, every interval: TimeInterval) {
        let start = ProcessInfo.processInfo.systemUptime
        for index in 0..<count {
            remote.press(button)
            pause(start + Double(index + 1) * interval - ProcessInfo.processInfo.systemUptime)
        }
    }

    private func pause(_ seconds: TimeInterval) {
        if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
    }

    /// Scrolling costs little when the posters are missing, so each picture must have them.
    private func picture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        XCTAssertGreaterThan(screenshot.colorfulShare, 0.2, "No posters on screen \(name)")
        let attachment = XCTAttachment(screenshot: screenshot, quality: .medium)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        pause(1)
    }
}

extension XCUIScreenshot {
    /// How much of the screen is in color, from 0 to 1. The fixtures' posters are, their pages are not.
    var colorfulShare: Double { image.cgImage.map(Self.colorfulShare) ?? 0 }

    /// The same for a part of it, in points of a screen 1,920 wide, whatever the picture's size.
    func colorfulShare(in area: CGRect) -> Double {
        guard let picture = image.cgImage else { return 0 }
        let scale = CGFloat(picture.width) / 1_920
        return picture.cropping(to: area.applying(.init(scaleX: scale, y: scale))).map(Self.colorfulShare) ?? 0
    }

    private static func colorfulShare(_ picture: CGImage) -> Double {
        let width = 96, height = 54
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        let colorful = stride(from: 0, to: pixels.count, by: 4).filter { start in
            let color = pixels[start..<start + 3]
            return Int(color.max() ?? 0) - Int(color.min() ?? 0) > 40
        }
        return Double(colorful.count) / Double(width * height)
    }
}

import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVSearchInboxTests: XCTestCase {
    func testOnlyVisibleAuthorizedGuideCanConsumeRequest() throws {
        let inbox = LiveTVSearchInbox()
        XCTAssertTrue(inbox.submit("  Star Trek\n"))
        let request = try XCTUnwrap(inbox.pending)

        XCTAssertNil(inbox.take(id: request.id, isAuthorized: false, isVisible: true))
        XCTAssertNil(inbox.take(id: request.id, isAuthorized: true, isVisible: false))
        let delivered = inbox.take(id: request.id, isAuthorized: true, isVisible: true)
        XCTAssertEqual(delivered?.title, "Star Trek")
        XCTAssertNil(inbox.take(id: request.id, isAuthorized: true, isVisible: true))
    }

    func testInvalidRequestDoesNotReplaceNewestTitle() throws {
        let inbox = LiveTVSearchInbox()
        XCTAssertTrue(inbox.submit("Old title"))
        let previous = try XCTUnwrap(inbox.pending)
        XCTAssertTrue(inbox.submit("New title"))
        XCTAssertFalse(inbox.submit(" ... "))
        XCTAssertNil(inbox.take(id: previous.id, isAuthorized: true, isVisible: true))
        XCTAssertEqual(inbox.pending?.title, "New title")
    }

    func testBoundsSearchTextAtTheExistingMatcherLimit() throws {
        let inbox = LiveTVSearchInbox()
        XCTAssertTrue(inbox.submit(String(repeating: "a", count: 2_050)))
        let request = try XCTUnwrap(inbox.pending)
        XCTAssertEqual(request.title.count, 2_048)
    }
}

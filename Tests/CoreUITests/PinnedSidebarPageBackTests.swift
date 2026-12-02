import XCTest
@testable import CoreUI

/// The shell asks the page to close an open panel before it treats Back, or Select on the current destination, as its own.
@MainActor
final class PinnedSidebarPageBackTests: XCTestCase {
    func testPageBackIsNotHandledWithoutAPageHandler() {
        XCTAssertFalse(PlozzPinnedSidebarInteraction().performPageBack())
    }

    func testPageBackReportsWhetherThePageClosedAPanel() {
        let interaction = PlozzPinnedSidebarInteraction()
        var panelOpen = true
        interaction.pageBackHandler = {
            guard panelOpen else { return false }
            panelOpen = false
            return true
        }
        XCTAssertTrue(interaction.performPageBack())
        XCTAssertFalse(interaction.performPageBack(), "nothing left to close: the shell may treat the press as its own")
    }

    func testPageHoldIsReleasedExplicitly() {
        let interaction = PlozzPinnedSidebarInteraction()
        interaction.setPageHoldsFocus(true)
        XCTAssertTrue(interaction.pageHoldsFocus)
        interaction.setPageHoldsFocus(false)
        XCTAssertFalse(interaction.pageHoldsFocus)
    }
}

import XCTest
@testable import FeatureLiveTVCore

final class LiveTVChannelLogoPolicyTests: XCTestCase {
    func testProviderLogoIsNeverDisplayed() throws {
        let channel = LiveTVPrototypeChannel(
            id: "a", number: 7, name: "ADULT SWIM", category: "Entertainment", symbol: "tv", accent: 0,
            source: .iptv, tagline: "", logoURL: try XCTUnwrap(URL(string: "https://logos.example/adult-swim.jpg")))
        XCTAssertNotNil(channel.logoURL, "The provider URL stays available for non-display uses")
        XCTAssertNil(channel.displayedLogoURL)
    }
}

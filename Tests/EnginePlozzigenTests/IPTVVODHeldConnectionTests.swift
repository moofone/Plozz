import AetherEngine
import CoreModels
@testable import EnginePlozzigen
import Foundation
import XCTest

@MainActor
final class IPTVVODHeldConnectionTests: XCTestCase {
    func testIPTVVODUsesHeldSourceConnectionAndSharedBytes() throws {
        let engine = try PlozzigenVideoEngine()
        let item = MediaItem(id: "episode:25700:1100000", title: "Digital Circus", kind: .episode)
        let iptvRequest = PlaybackRequest(
            item: item,
            streamURL: URL(string: "https://provider.test/series/user/pass/1100000.mkv")!,
            sourceProvider: .iptv
        )
        let iptvOptions = engine.onDemandLoadOptions(for: iptvRequest)
        XCTAssertTrue(iptvOptions.heldSourceConnection)
        XCTAssertTrue(iptvOptions.sharesSourceBytes)
        XCTAssertEqual(iptvOptions.maxConcurrentSourceRequests, 1)

        let jellyfinRequest = PlaybackRequest(
            item: item,
            streamURL: URL(string: "https://jellyfin.test/Videos/1/stream.mkv")!,
            sourceProvider: .jellyfin
        )
        let jellyfinOptions = engine.onDemandLoadOptions(for: jellyfinRequest)
        XCTAssertFalse(jellyfinOptions.heldSourceConnection)
        XCTAssertFalse(jellyfinOptions.sharesSourceBytes)
        XCTAssertNil(jellyfinOptions.maxConcurrentSourceRequests)

        var trailerItem = item
        trailerItem.isTrailer = true
        let trailerRequest = PlaybackRequest(
            item: trailerItem,
            streamURL: URL(string: "https://provider.test/trailer.mp4")!,
            sourceProvider: .iptv
        )
        let trailerOptions = engine.onDemandLoadOptions(for: trailerRequest)
        XCTAssertFalse(trailerOptions.heldSourceConnection)
    }
}

@testable import AppRuntime
import CoreModels
import XCTest

@MainActor
final class MediaUpgradeMenuRuntimeTests: XCTestCase {
    func testVerifiedHomeMovieResolvesOwnedFileAndSuppressesMatchingAlternative() {
        let target = MediaUpgradeQualityTarget(video: .uhd4K, audio: .bestAvailable)
        let hd = MediaVersion(id: "hd", width: 1920, height: 1080)
        let uhd = MediaVersion(id: "uhd", width: 3840, height: 2160)
        let plex = MediaSourceRef(accountID: "plex", itemID: "owned", kind: .movie, versions: [hd])
        let jellyfin = MediaSourceRef(accountID: "jellyfin", itemID: "other", kind: .movie, versions: [uhd])
        var movie = MediaItem(id: "featured", title: "Movie", kind: .movie)
        movie.locallyValidatedPlayableSource = true
        movie.sources = [plex]
        func offer(_ accounts: Set<String>) -> MediaItem? {
            MediaUpgradeMenuRuntime.belowTargetItem(
                movie, target: target, additionalSources: [jellyfin], activeAccountIDs: accounts
            )
        }
        XCTAssertEqual(offer(["plex"])?.id, "owned")
        XCTAssertEqual(offer(["plex"])?.sourceAccountID, "plex")
        XCTAssertNil(offer(["plex", "jellyfin"]))
        XCTAssertNil(offer([]))
        movie.locallyValidatedPlayableSource = false
        XCTAssertNil(offer(["plex"]))
        movie.locallyValidatedPlayableSource = true
        movie.sources = []
        XCTAssertNil(offer(["plex"]))
    }
}

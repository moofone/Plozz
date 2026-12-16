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

    func testSeasonNumbersAreUniqueSortedAndSeasonOnly() {
        let children = [
            MediaItem(id: "s2", title: "S2", kind: .season, seasonNumber: 2),
            MediaItem(id: "s0", title: "Specials", kind: .season, seasonNumber: 0),
            MediaItem(id: "s1", title: "S1", kind: .season, seasonNumber: 1),
            MediaItem(id: "s1b", title: "S1 again", kind: .season, seasonNumber: 1),
            MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: 5),
            MediaItem(id: "x", title: "No number", kind: .season),
        ]
        XCTAssertEqual(MediaUpgradeMenuRuntime.seasonNumbers(in: children), [0, 1, 2])
        XCTAssertEqual(MediaUpgradeMenuRuntime.seasonNumbers(in: []), [])
    }
}

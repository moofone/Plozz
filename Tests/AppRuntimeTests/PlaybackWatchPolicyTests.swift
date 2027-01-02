import XCTest
import CoreModels
@testable import AppRuntime

final class PlaybackWatchPolicyTests: XCTestCase {
    private func movie(resume: TimeInterval? = nil) -> MediaItem {
        MediaItem(
            id: "movie", title: "Movie", kind: .movie, runtime: 7_200,
            resumePosition: resume, providerIDs: ["Tmdb": "123"], sourceAccountID: "origin"
        )
    }

    func testShortProgressIsDurableEvenBeforeContinueWatchingAdmission() {
        let item = movie()
        for position in [0.0, 1] {
            XCTAssertNil(WatchMutationFactory.playbackStop(
                item: item, position: position, watchedPercent: position / 72,
                primaryAccountID: "origin", reportTraktProgress: true
            ))
        }
        for position in [2.0, 10, 30, 59.999, 60, 120] {
            let mutation = WatchMutationFactory.playbackStop(
                item: item, position: position, watchedPercent: position / 72,
                primaryAccountID: "origin", reportTraktProgress: true
            )
            XCTAssertEqual(mutation?.resumePosition, position)
            XCTAssertNotNil(mutation?.traktProgress)
        }
    }

    func testExistingResumeAndCompletedShortContentAreNotDiscarded() {
        XCTAssertEqual(WatchMutationFactory.playbackStop(
            item: movie(resume: 15), position: 20, watchedPercent: 1,
            primaryAccountID: "origin"
        )?.resumePosition, 20)
        XCTAssertEqual(WatchMutationFactory.playbackStop(
            item: movie(), position: 45, watchedPercent: 100,
            primaryAccountID: "origin"
        )?.played, true)
    }

    func testShortUnresumedStopDoesNotClobberOtherServersViaCrossServerSync() throws {
        let episode = MediaItem(
            id: "iptv-s1e1", title: "Pilot", kind: .episode,
            seasonNumber: 1, episodeNumber: 1, seriesID: "iptv-series",
            runtime: 2700, providerIDs: ["Tmdb": "999"], sourceAccountID: "iptv"
        )
        let jellyfinCopy = MediaSourceRef(accountID: "jellyfin", itemID: "jf-s1e1", providerKind: .jellyfin)

        // A 3-second play on IPTV must remain durable locally on IPTV without triggering
        // cross-server episode expansion that would overwrite Jellyfin's S3 E1 resume point.
        let brief = try XCTUnwrap(WatchMutationFactory.playbackStop(
            item: episode, position: 3, watchedPercent: 0.1,
            primaryAccountID: "iptv", additionalSources: [jellyfinCopy], crossServerSync: true
        ))
        XCTAssertEqual(brief.resumePosition, 3)
        XCTAssertEqual(brief.targets.map(\.id), ["iptv:iptv-s1e1"])
        XCTAssertNil(brief.episodeOrigin)
        XCTAssertFalse(brief.expansionPending)
        XCTAssertTrue(brief.identities.isEmpty)

        // Once watched past the cross-server floor (30s), episode resume expands across servers.
        let real = try XCTUnwrap(WatchMutationFactory.playbackStop(
            item: episode, position: 35, watchedPercent: 1.3,
            primaryAccountID: "iptv", additionalSources: [jellyfinCopy], crossServerSync: true
        ))
        XCTAssertEqual(real.episodeOrigin, EpisodeOrigin(accountID: "iptv", itemID: "iptv-s1e1"))
        XCTAssertTrue(real.expansionPending)

        // An episode that already had >= 30s resume still syncs even if stopped early.
        var resumedEpisode = episode
        resumedEpisode.resumePosition = 60
        let updated = try XCTUnwrap(WatchMutationFactory.playbackStop(
            item: resumedEpisode, position: 10, watchedPercent: 0.4,
            primaryAccountID: "iptv", additionalSources: [jellyfinCopy], crossServerSync: true
        ))
        XCTAssertEqual(updated.episodeOrigin, EpisodeOrigin(accountID: "iptv", itemID: "iptv-s1e1"))
        XCTAssertTrue(updated.expansionPending)

        // Movies also suppress direct additionalSources fan-out below the 30s floor.
        let movieCopy = MediaSourceRef(accountID: "jellyfin", itemID: "jf-movie", providerKind: .jellyfin)
        let briefMovie = try XCTUnwrap(WatchMutationFactory.playbackStop(
            item: movie(), position: 3, watchedPercent: 0.04,
            primaryAccountID: "origin", additionalSources: [movieCopy], crossServerSync: true
        ))
        XCTAssertEqual(briefMovie.targets.map(\.id), ["origin:movie"])
        XCTAssertFalse(briefMovie.expansionPending)
        let realMovie = try XCTUnwrap(WatchMutationFactory.playbackStop(
            item: movie(), position: 35, watchedPercent: 0.5,
            primaryAccountID: "origin", additionalSources: [movieCopy], crossServerSync: true
        ))
        XCTAssertEqual(Set(realMovie.targets.map(\.id)), ["origin:movie", "jellyfin:jf-movie"])
        XCTAssertTrue(realMovie.expansionPending)
    }

    func testDurableTrackerReportRetainsAbsoluteOrderingAndCombinedEpisodeBoundary() throws {
        let item = MediaItem(
            id: "episode", title: "Fixture", kind: .episode, seasonNumber: 2, episodeNumber: 13,
            episodeNumberEnd: 14, episodeOrdering: .absolute, providerIDs: ["Mal": "123"], sourceAccountID: "origin"
        )
        let mutation = try XCTUnwrap(WatchMutationFactory.playbackStop(
            item: item, position: 1200, watchedPercent: 100, primaryAccountID: "origin"
        ))
        let restored = try JSONDecoder().decode(WatchMutation.self, from: JSONEncoder().encode(mutation))
        var replay = try XCTUnwrap(restored.trakt).makeScrobbleItem()
        XCTAssertNil(AnimeListPlay(replay), "A combined file must not become a single episode on replay")
        replay.episodeNumberEnd = nil
        XCTAssertEqual(AnimeListPlay(replay), .episode(13), "Explicit absolute numbering must survive replay")
    }

    func testTrailerUpdatesOnlyItselfWithoutParentExpansionOrTrackerWrites() throws {
        var trailer = movie().markingAsTrailer()
        trailer.id = "trailer"
        let otherCopy = MediaSourceRef(accountID: "other", itemID: "movie-copy", providerKind: .plex)
        for percent in [10.0, 100] {
            let mutation = try XCTUnwrap(WatchMutationFactory.playbackStop(
                item: trailer, position: 120, watchedPercent: percent,
                primaryAccountID: "origin", additionalSources: [otherCopy], reportTraktProgress: true
            ))
            XCTAssertEqual(mutation.targets.map(\.id), ["origin:trailer"])
            XCTAssertFalse(mutation.expansionPending)
            XCTAssertTrue(mutation.identities.isEmpty)
            XCTAssertNil(mutation.trakt)
            XCTAssertNil(mutation.traktProgress)
            XCTAssertEqual(mutation.played, percent == 100 ? true : nil)
            XCTAssertEqual(mutation.resumePosition, percent == 100 ? nil : 120)
            XCTAssertNotEqual(mutation.canonicalMediaID, WatchMutationFactory.playbackStop(
                item: movie(), position: 120, watchedPercent: percent, primaryAccountID: "origin"
            )?.canonicalMediaID)
        }
    }

    func testTrailerClassificationSurvivesPersistenceAndLegacyItemsStillDecode() throws {
        let encoded = try JSONEncoder().encode(movie().markingAsTrailer())
        XCTAssertTrue(try JSONDecoder().decode(MediaItem.self, from: encoded).isTrailer)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "isTrailer")
        legacy.removeValue(forKey: "isExtra")
        let restored = try JSONDecoder().decode(
            MediaItem.self, from: JSONSerialization.data(withJSONObject: legacy)
        )
        XCTAssertFalse(restored.isTrailer)
        XCTAssertFalse(restored.isExtra)
        XCTAssertTrue(MediaExtra(item: restored, kind: .trailer).playbackItem.isTrailer)
        XCTAssertFalse(MediaExtra(item: restored, kind: .featurette).playbackItem.isTrailer)
        XCTAssertTrue(MediaExtra(item: restored, kind: .featurette).playbackItem.isExtra)
    }

    func testSpecialFeatureNeverPropagatesParentIdentityOrTrackerWrites() throws {
        var item = movie()
        item.id = "featurette"
        let feature = MediaExtra(item: item, kind: .featurette).playbackItem
        for percent in [10.0, 100] {
            let mutation = try XCTUnwrap(WatchMutationFactory.playbackStop(
                item: feature, position: 15, watchedPercent: percent, primaryAccountID: "origin",
                additionalSources: [.init(accountID: "other", itemID: "movie-copy", providerKind: .plex)],
                reportTraktProgress: true
            ))
            XCTAssertEqual(mutation.targets.map(\.id), ["origin:featurette"])
            XCTAssertNil(mutation.trakt)
            XCTAssertNil(mutation.traktProgress)
            XCTAssertFalse(mutation.expansionPending)
            XCTAssertTrue(mutation.identities.isEmpty)
        }
    }

    func testManualTrailerWatchedToggleStaysOnItsOwnOrigin() throws {
        var trailer = movie().markingAsTrailer()
        trailer.id = "trailer"
        let mutation = try XCTUnwrap(WatchMutationFactory.playedToggle(
            item: trailer, played: true, primaryAccountID: "origin",
            additionalSources: [.init(accountID: "other", itemID: "movie-copy", providerKind: .plex)]
        ))
        XCTAssertEqual(mutation.targets.map(\.id), ["origin:trailer"])
        XCTAssertEqual(mutation.played, true)
        XCTAssertNil(mutation.trakt)
        XCTAssertNil(mutation.traktProgress)
        XCTAssertFalse(mutation.expansionPending)
        XCTAssertTrue(mutation.identities.isEmpty)
    }
}

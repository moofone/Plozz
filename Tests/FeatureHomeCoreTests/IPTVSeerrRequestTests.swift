import CoreModels
import XCTest
@testable import FeatureHomeCore

final class IPTVSeerrRequestTests: XCTestCase {
    private func movie(tmdb: String? = "603") -> MediaItem {
        MediaItem(
            id: "movie:1", title: "Movie", kind: .movie,
            providerIDs: tmdb.map { ["tmdb": $0] } ?? [:]
        )
    }

    private func series(tmdb: String? = "1399") -> MediaItem {
        MediaItem(
            id: "series:7", title: "Show", kind: .series,
            providerIDs: tmdb.map { ["tmdb": $0] } ?? [:]
        )
    }

    /// An IPTV episode's own TMDB id identifies the episode, not the show.
    private func episode(season: Int? = 2) -> MediaItem {
        MediaItem(
            id: "episode:7:9", title: "Episode", kind: .episode,
            seasonNumber: season, seriesID: "series:7", providerIDs: ["tmdb": "99999"]
        )
    }

    private func seasonState(
        _ number: Int, status: MediaAvailabilityStatus = .unknown,
        requestStatus: MediaSeasonRequestStatus? = nil, downloading: Bool = false
    ) -> MediaSeasonRequestState {
        MediaSeasonRequestState(
            number: number, title: "Season \(number)", status: status,
            requestStatus: requestStatus, hasDownloadActivity: downloading
        )
    }

    // MARK: Gating

    func testIPTVMovieAndEpisodeAreEligible() {
        XCTAssertTrue(IPTVSeerrRequestState.isEligible(kind: .movie, providerKind: .iptv))
        XCTAssertTrue(IPTVSeerrRequestState.isEligible(kind: .episode, providerKind: .iptv))
    }

    func testOtherProvidersAreNotEligible() {
        for provider in [ProviderKind.jellyfin, .plex, .emby, .silo, .mediaShare, .subsonic] {
            XCTAssertFalse(IPTVSeerrRequestState.isEligible(kind: .movie, providerKind: provider))
            XCTAssertNil(IPTVSeerrRequestState.subject(
                for: movie(), providerKind: provider, seerConnected: true, parentSeries: nil
            ))
        }
        XCTAssertFalse(IPTVSeerrRequestState.isEligible(kind: .movie, providerKind: nil))
    }

    func testLiveChannelsAndExtrasAreNotEligible() {
        for kind in [MediaItemKind.video, .season, .collection, .folder] {
            XCTAssertFalse(IPTVSeerrRequestState.isEligible(kind: kind, providerKind: .iptv))
        }
        let channel = MediaItem(id: "live:1", title: "Channel", kind: .video, providerIDs: ["tmdb": "5"])
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: channel, providerKind: .iptv, seerConnected: true, parentSeries: nil
        ))
    }

    func testDeniedDiscoveryPolicyHidesTheButtonSubject() {
        // A profile that may not use discovery (e.g. kids) never gets the Seerr button,
        // even with Seerr connected; the same inputs with the policy allowed do.
        XCTAssertNotNil(IPTVSeerrRequestState.subject(
            for: movie(), providerKind: .iptv, seerConnected: true, parentSeries: nil, allowsDiscovery: true
        ))
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: movie(), providerKind: .iptv, seerConnected: true, parentSeries: nil, allowsDiscovery: false
        ))
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: series(), providerKind: .iptv, seerConnected: true, parentSeries: nil, allowsDiscovery: false
        ))
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: episode(), providerKind: .iptv, seerConnected: true, parentSeries: series(),
            allowsDiscovery: false
        ))
        // No parent-series lookup is made for a denied profile.
        XCTAssertTrue(IPTVSeerrRequestState.needsParentSeries(
            for: episode(), providerKind: .iptv, seerConnected: true, allowsDiscovery: true
        ))
        XCTAssertFalse(IPTVSeerrRequestState.needsParentSeries(
            for: episode(), providerKind: .iptv, seerConnected: true, allowsDiscovery: false
        ))
    }

    func testPolicyChangeDuringLookupDropsTheSubject() {
        // The view re-evaluates the subject after its async lookup; flipping the policy
        // in between must yield no subject, so the stale result is discarded.
        var allowed = true
        let before = IPTVSeerrRequestState.subject(
            for: movie(), providerKind: .iptv, seerConnected: true, parentSeries: nil, allowsDiscovery: allowed
        )
        allowed = false
        let after = IPTVSeerrRequestState.subject(
            for: movie(), providerKind: .iptv, seerConnected: true, parentSeries: nil, allowsDiscovery: allowed
        )
        XCTAssertNotNil(before)
        XCTAssertNil(after)
    }

    func testSeerrMustBeConnected() {
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: movie(), providerKind: .iptv, seerConnected: false, parentSeries: nil
        ))
        XCTAssertFalse(IPTVSeerrRequestState.needsParentSeries(
            for: episode(), providerKind: .iptv, seerConnected: false
        ))
    }

    func testMovieNeedsATMDBID() {
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: movie(tmdb: nil), providerKind: .iptv, seerConnected: true, parentSeries: nil
        ))
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: movie(tmdb: "0"), providerKind: .iptv, seerConnected: true, parentSeries: nil
        ))
        let item = movie()
        XCTAssertEqual(
            IPTVSeerrRequestState.subject(for: item, providerKind: .iptv, seerConnected: true, parentSeries: nil)?.id,
            item.id
        )
    }

    func testEpisodeUsesItsSeriesNotItsOwnTMDBID() {
        let parent = series()
        let subject = IPTVSeerrRequestState.subject(
            for: episode(), providerKind: .iptv, seerConnected: true, parentSeries: parent
        )
        XCTAssertEqual(subject?.id, parent.id)
        XCTAssertEqual(subject?.requestTMDbID, 1399)
        // Without the series (or without its TMDB id) there is nothing to ask about.
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: episode(), providerKind: .iptv, seerConnected: true, parentSeries: nil
        ))
        XCTAssertNil(IPTVSeerrRequestState.subject(
            for: episode(), providerKind: .iptv, seerConnected: true, parentSeries: series(tmdb: nil)
        ))
    }

    func testSpecialsAndSeasonlessEpisodesAreHidden() {
        for season in [nil, 0] as [Int?] {
            XCTAssertNil(IPTVSeerrRequestState.subject(
                for: episode(season: season), providerKind: .iptv, seerConnected: true, parentSeries: series()
            ))
            XCTAssertFalse(IPTVSeerrRequestState.needsParentSeries(
                for: episode(season: season), providerKind: .iptv, seerConnected: true
            ))
        }
        XCTAssertTrue(IPTVSeerrRequestState.needsParentSeries(
            for: episode(), providerKind: .iptv, seerConnected: true
        ))
    }

    // MARK: Movie status

    func testUntrackedMovieIsRequestable() {
        for status in [MediaAvailabilityStatus.unknown, .deleted] {
            XCTAssertEqual(
                IPTVSeerrRequestState.presentation(
                    for: movie(), availability: MediaRequestAvailability(status: status)
                ),
                .request
            )
        }
    }

    func testRequestedMovieIsInert() {
        let pending = IPTVSeerrRequestState.presentation(
            for: movie(), availability: MediaRequestAvailability(status: .pending)
        )
        XCTAssertEqual(pending, .requested(awaitingRelease: false))
        XCTAssertEqual(pending?.isActionable, false)
        XCTAssertEqual(
            IPTVSeerrRequestState.presentation(
                for: movie(), availability: MediaRequestAvailability(status: .processing)
            ),
            .requested(awaitingRelease: false)
        )
    }

    func testUnreleasedApprovedMovieAwaitsRelease() {
        var item = movie()
        item.releaseDate = Date().addingTimeInterval(60 * 86_400)
        XCTAssertEqual(
            IPTVSeerrRequestState.presentation(
                for: item, availability: MediaRequestAvailability(status: .processing)
            ),
            .requested(awaitingRelease: true)
        )
    }

    func testDownloadingMovieShowsProgress() {
        let availability = MediaRequestAvailability(
            status: .processing, downloadProgress: 0.4, hasDownloadActivity: true
        )
        XCTAssertEqual(
            IPTVSeerrRequestState.presentation(for: movie(), availability: availability),
            .downloading(progress: 0.4)
        )
    }

    func testAvailableMovieHides() {
        for status in [MediaAvailabilityStatus.available, .partiallyAvailable] {
            XCTAssertNil(IPTVSeerrRequestState.presentation(
                for: movie(), availability: MediaRequestAvailability(status: status)
            ))
        }
    }

    func testLookupFailureHides() {
        XCTAssertNil(IPTVSeerrRequestState.presentation(for: movie(), availability: nil))
        XCTAssertNil(IPTVSeerrRequestState.presentation(for: episode(), availability: nil))
    }

    func testOptimisticStatusOnlyBridgesAnUntrackedMovie() {
        XCTAssertEqual(
            IPTVSeerrRequestState.presentation(
                for: movie(), availability: MediaRequestAvailability(status: .unknown),
                optimisticStatus: .pending
            ),
            .requested(awaitingRelease: false)
        )
        XCTAssertNil(IPTVSeerrRequestState.presentation(
            for: movie(), availability: MediaRequestAvailability(status: .available),
            optimisticStatus: .pending
        ))
    }

    // MARK: Episode status

    func testEpisodeFollowsItsOwnSeason() {
        let availability = MediaRequestAvailability(
            status: .partiallyAvailable,
            seasons: [
                seasonState(1, status: .available),
                seasonState(2),
                seasonState(3, status: .pending, requestStatus: .pending),
            ]
        )
        XCTAssertEqual(
            IPTVSeerrRequestState.presentation(for: episode(season: 1), availability: availability), nil
        )
        XCTAssertEqual(
            IPTVSeerrRequestState.presentation(for: episode(season: 2), availability: availability), .request
        )
        XCTAssertEqual(
            IPTVSeerrRequestState.presentation(for: episode(season: 3), availability: availability),
            .requested(awaitingRelease: false)
        )
    }

    func testEpisodeSeasonMissingFromSeerrHides() {
        let availability = MediaRequestAvailability(status: .unknown, seasons: [seasonState(1)])
        XCTAssertNil(IPTVSeerrRequestState.presentation(for: episode(season: 5), availability: availability))
    }

    func testDownloadingSeasonShowsProgress() {
        let availability = MediaRequestAvailability(
            status: .processing, downloadProgress: 0.75, hasDownloadActivity: true,
            seasons: [seasonState(2, status: .processing, requestStatus: .processing, downloading: true)]
        )
        XCTAssertEqual(
            IPTVSeerrRequestState.presentation(for: episode(season: 2), availability: availability),
            .downloading(progress: 0.75)
        )
    }

    func testFailedOrDeclinedSeasonHides() {
        let availability = MediaRequestAvailability(
            status: .unknown,
            seasons: [
                seasonState(1, requestStatus: .failed),
                seasonState(2, requestStatus: .declined),
            ]
        )
        XCTAssertNil(IPTVSeerrRequestState.presentation(for: episode(season: 1), availability: availability))
        XCTAssertNil(IPTVSeerrRequestState.presentation(for: episode(season: 2), availability: availability))
    }

    func testPresentationMapsToTheSharedRequestStatus() {
        XCTAssertEqual(IPTVSeerrRequestState.Presentation.requested(awaitingRelease: false).heroCTA, .requested)
        XCTAssertEqual(IPTVSeerrRequestState.Presentation.requested(awaitingRelease: true).heroCTA, .awaitingRelease)
        XCTAssertEqual(IPTVSeerrRequestState.Presentation.downloading(progress: 0.2).heroCTA, .downloading(progress: 0.2))
        XCTAssertTrue(IPTVSeerrRequestState.Presentation.request.isActionable)
    }
}

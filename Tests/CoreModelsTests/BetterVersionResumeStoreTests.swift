import CoreModels
import Foundation
import XCTest

final class BetterVersionResumeStoreTests: XCTestCase {
    private enum Constants {
        static let validPosition: TimeInterval = 420
        static let exactMinimumPosition: TimeInterval = 15
        static let belowMinimumPosition: TimeInterval = 14.9
        static let durationSeconds: TimeInterval = 3_600
        static let withinEndMarginPosition: TimeInterval = 3_570
        static let nearEndPosition: TimeInterval = 3_585
        static let justBeforeEndMarginPosition: TimeInterval = 3_569
        static let retentionDays = 14
        static let secondsPerDay: TimeInterval = 24 * 60 * 60

        static let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        static let tmdbID = "693134"
        static let imdbID = "tt15239678"
        static let seriesTMDBID = "1399"
        static let movieYear = 2024
        static let otherYear = 2021

        static let profileANamespace = "profile-alpha"
        static let profileBNamespace = "profile-beta"
    }

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "better-version-resume-store-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testSavePendingPositionAndConsumeKeyedByTMDB() {
        let store = BetterVersionResumeStore(defaults: defaults, namespace: Constants.profileANamespace)
        let origin = MediaItem(
            id: "iptv-movie",
            title: "Dune: Part Two",
            kind: .movie,
            productionYear: Constants.movieYear,
            providerIDs: ["Tmdb": Constants.tmdbID],
            sourceAccountID: "iptv"
        )
        let upgraded = MediaItem(
            id: "plex-movie-4k",
            title: "Dune Part Two (4K)",
            kind: .movie,
            productionYear: Constants.movieYear,
            providerIDs: ["tmdb": Constants.tmdbID],
            sourceAccountID: "plex"
        )

        store.save(for: origin, position: Constants.validPosition, duration: Constants.durationSeconds)
        XCTAssertEqual(store.pendingPosition(for: upgraded), Constants.validPosition)

        store.consume(for: upgraded)
        XCTAssertNil(store.pendingPosition(for: upgraded))
        XCTAssertNil(store.pendingPosition(for: origin))
    }

    func testSavePendingPositionAndConsumeKeyedByIMDB() {
        let store = BetterVersionResumeStore(defaults: defaults, namespace: Constants.profileANamespace)
        let origin = MediaItem(
            id: "iptv-imdb-1",
            title: "Dune: Part Two",
            kind: .movie,
            providerIDs: ["Imdb": Constants.imdbID],
            sourceAccountID: "iptv"
        )
        let upgraded = MediaItem(
            id: "jf-imdb-4k",
            title: "Dune: Part Two",
            kind: .movie,
            providerIDs: ["imdb": Constants.imdbID],
            sourceAccountID: "jellyfin"
        )

        store.save(for: origin, position: Constants.validPosition, duration: Constants.durationSeconds)
        XCTAssertEqual(store.pendingPosition(for: upgraded), Constants.validPosition)

        store.consume(for: upgraded)
        XCTAssertNil(store.pendingPosition(for: upgraded))
    }

    func testSavePendingPositionAndConsumeKeyedByEpisodeSeriesSeasonAndNumber() {
        let store = BetterVersionResumeStore(defaults: defaults, namespace: Constants.profileANamespace)
        let originEpisode = MediaItem(
            id: "iptv-ep-s2e5",
            title: "First of His Name",
            kind: .episode,
            seasonNumber: 2,
            episodeNumber: 5,
            providerIDs: ["SeriesTmdb": Constants.seriesTMDBID],
            sourceAccountID: "iptv"
        )
        let upgradedSameEpisode = MediaItem(
            id: "plex-ep-s2e5",
            title: "First of His Name",
            kind: .episode,
            seasonNumber: 2,
            episodeNumber: 5,
            providerIDs: ["seriesTmdb": Constants.seriesTMDBID],
            sourceAccountID: "plex"
        )
        let nextEpisode = MediaItem(
            id: "plex-ep-s2e6",
            title: "The Old Gods and the New",
            kind: .episode,
            seasonNumber: 2,
            episodeNumber: 6,
            providerIDs: ["SeriesTmdb": Constants.seriesTMDBID],
            sourceAccountID: "plex"
        )

        store.save(for: originEpisode, position: Constants.validPosition, duration: Constants.durationSeconds)
        XCTAssertEqual(store.pendingPosition(for: upgradedSameEpisode), Constants.validPosition)
        XCTAssertNil(store.pendingPosition(for: nextEpisode))

        store.consume(for: upgradedSameEpisode)
        XCTAssertNil(store.pendingPosition(for: upgradedSameEpisode))
    }

    func testSavePendingPositionAndConsumeKeyedByMovieTitleAndYearFallback() {
        let store = BetterVersionResumeStore(defaults: defaults, namespace: Constants.profileANamespace)
        let origin = MediaItem(
            id: "iptv-no-id",
            title: "Dune: Part Two",
            kind: .movie,
            productionYear: Constants.movieYear,
            providerIDs: [:],
            sourceAccountID: "iptv"
        )
        let upgraded = MediaItem(
            id: "nas-no-id",
            title: "Dune Part Two",
            kind: .movie,
            productionYear: Constants.movieYear,
            providerIDs: [:],
            sourceAccountID: "nas"
        )
        let differentYear = MediaItem(
            id: "nas-other-year",
            title: "Dune: Part Two",
            kind: .movie,
            productionYear: Constants.otherYear,
            providerIDs: [:],
            sourceAccountID: "nas"
        )

        store.save(for: origin, position: Constants.validPosition, duration: Constants.durationSeconds)
        XCTAssertEqual(store.pendingPosition(for: upgraded), Constants.validPosition)
        XCTAssertNil(store.pendingPosition(for: differentYear))

        store.consume(for: upgraded)
        XCTAssertNil(store.pendingPosition(for: upgraded))
    }

    func testIgnoresPositionsBelowMinimumAndWithinThirtySecondsOfEnd() {
        let store = BetterVersionResumeStore(defaults: defaults, namespace: Constants.profileANamespace)
        let movie = MediaItem(
            id: "movie-bounds",
            title: "Arrival",
            kind: .movie,
            providerIDs: ["Tmdb": "329865"],
            sourceAccountID: "plex"
        )

        store.save(
            for: movie,
            position: Constants.belowMinimumPosition,
            duration: Constants.durationSeconds,
            now: Constants.baseDate
        )
        XCTAssertNil(store.pendingPosition(for: movie, now: Constants.baseDate))

        store.save(
            for: movie,
            position: Constants.withinEndMarginPosition,
            duration: Constants.durationSeconds,
            now: Constants.baseDate
        )
        XCTAssertNil(store.pendingPosition(for: movie, now: Constants.baseDate))

        store.save(
            for: movie,
            position: Constants.nearEndPosition,
            duration: Constants.durationSeconds,
            now: Constants.baseDate
        )
        XCTAssertNil(store.pendingPosition(for: movie, now: Constants.baseDate))

        store.save(
            for: movie,
            position: Constants.exactMinimumPosition,
            duration: Constants.durationSeconds,
            now: Constants.baseDate
        )
        XCTAssertEqual(store.pendingPosition(for: movie, now: Constants.baseDate), Constants.exactMinimumPosition)

        store.save(
            for: movie,
            position: Constants.justBeforeEndMarginPosition,
            duration: Constants.durationSeconds,
            now: Constants.baseDate
        )
        XCTAssertEqual(
            store.pendingPosition(for: movie, now: Constants.baseDate),
            Constants.justBeforeEndMarginPosition
        )
    }

    func testExpiresRecordsOlderThanFourteenDaysDeterministically() {
        let store = BetterVersionResumeStore(defaults: defaults, namespace: Constants.profileANamespace)
        let movie = MediaItem(
            id: "movie-expiry",
            title: "Interstellar",
            kind: .movie,
            providerIDs: ["Tmdb": "157336"],
            sourceAccountID: "plex"
        )

        store.save(
            for: movie,
            position: Constants.validPosition,
            duration: Constants.durationSeconds,
            now: Constants.baseDate
        )

        let retention = TimeInterval(Constants.retentionDays) * Constants.secondsPerDay
        let justBeforeExpiry = Constants.baseDate.addingTimeInterval(retention - 1)
        let exactExpiry = Constants.baseDate.addingTimeInterval(retention)
        let afterExpiry = Constants.baseDate.addingTimeInterval(retention + 60)

        XCTAssertEqual(store.pendingPosition(for: movie, now: justBeforeExpiry), Constants.validPosition)
        XCTAssertNil(store.pendingPosition(for: movie, now: exactExpiry))
        XCTAssertNil(store.pendingPosition(for: movie, now: afterExpiry))
    }

    func testProfileNamespaceIsolation() {
        let storeA = BetterVersionResumeStore(defaults: defaults, namespace: Constants.profileANamespace)
        let storeB = BetterVersionResumeStore(defaults: defaults, namespace: Constants.profileBNamespace)
        let movie = MediaItem(
            id: "movie-shared",
            title: "Blade Runner 2049",
            kind: .movie,
            providerIDs: ["Tmdb": "335984"],
            sourceAccountID: "plex"
        )

        storeA.save(for: movie, position: Constants.validPosition, duration: Constants.durationSeconds)
        XCTAssertEqual(storeA.pendingPosition(for: movie), Constants.validPosition)
        XCTAssertNil(storeB.pendingPosition(for: movie))

        storeB.consume(for: movie)
        XCTAssertEqual(storeA.pendingPosition(for: movie), Constants.validPosition)
    }
}

import CoreModels
import CoreNetworking
import XCTest
@testable import SeerService

@MainActor
final class SeerBetterVersionTests: XCTestCase {
    private enum Constants {
        static let seerURL = URL(string: "https://requests.example.test/seerr")!
        static let managerAddress = "https://manager.example.test"
        static let fixtureAPIKey = "fixture-only-key"

        static let primaryProfile = Profile(id: "profile-primary", name: "Primary")
        static let secondaryProfile = Profile(id: "profile-secondary", name: "Secondary")

        static let movieTMDBID = 604
        static let iptvMovieTMDBID = 693_134
        static let movieTitle = "Dune: Part Two"
        static let movieYear = 2024
        static let seriesTMDBID = 1_399
        static let episodeTVDBID = 300
    }

    private var movie: MediaItem {
        MediaItem(
            id: "owned-movie-604",
            title: "The Matrix Revolutions",
            kind: .movie,
            productionYear: 2003,
            providerIDs: ["Tmdb": String(Constants.movieTMDBID)],
            sourceAccountID: "plex"
        )
    }

    private var series: MediaItem {
        MediaItem(
            id: "owned-series-1399",
            title: "Game of Thrones",
            kind: .series,
            providerIDs: ["Tmdb": String(Constants.seriesTMDBID)],
            sourceAccountID: "plex"
        )
    }

    private var episode: MediaItem {
        MediaItem(
            id: "owned-episode-300",
            title: "Winter Is Coming",
            kind: .episode,
            seasonNumber: 1,
            episodeNumber: 1,
            seriesID: series.id,
            providerIDs: [
                "Tvdb": String(Constants.episodeTVDBID),
                "SeriesTmdb": String(Constants.seriesTMDBID)
            ],
            sourceAccountID: "plex"
        )
    }

    // MARK: - Separate Movie vs TV defaults & backwards-compatible fallback

    func testSeparateMovieAndTVVideoDefaultsPersistenceAndLegacyFallback() throws {
        let http = SeerRecordingHTTPClient()
        let accountStore = InMemorySeerAccountConnectionStore()
        let service = try makeSessionService(http: http, accountStore: accountStore)

        XCTAssertEqual(service.requestVideoDefault, .bestAvailable)
        XCTAssertEqual(service.requestTVVideoDefault, .bestAvailable)

        // Setting movie default when requestTVVideo is nil falls back for TV (legacy compatibility).
        try service.setRequestVideoDefault(.uhd4K)
        XCTAssertEqual(service.profileConnections.requestVideo, MediaRequestVideo.uhd4K.rawValue)
        XCTAssertNil(service.profileConnections.requestTVVideo)
        XCTAssertEqual(service.requestVideoDefault, .uhd4K)
        XCTAssertEqual(service.requestTVVideoDefault, .uhd4K)
        XCTAssertEqual(service.requestVideo(for: movie), .uhd4K)
        XCTAssertEqual(service.requestVideo(for: series), .uhd4K)
        XCTAssertEqual(service.requestVideo(for: episode), .uhd4K)

        // Setting an explicit TV default decouples TV from Movies.
        try service.setRequestTVVideoDefault(.fullHD1080p)
        XCTAssertEqual(service.profileConnections.requestVideo, MediaRequestVideo.uhd4K.rawValue)
        XCTAssertEqual(service.profileConnections.requestTVVideo, MediaRequestVideo.fullHD1080p.rawValue)
        XCTAssertEqual(service.requestVideoDefault, .uhd4K)
        XCTAssertEqual(service.requestTVVideoDefault, .fullHD1080p)
        XCTAssertEqual(service.requestVideo(for: movie), .uhd4K)
        XCTAssertEqual(service.requestVideo(for: series), .fullHD1080p)
        XCTAssertEqual(service.requestVideo(for: episode), .fullHD1080p)

        // Reloading into a fresh service restores both separate defaults.
        let reloaded = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        reloaded.configureProfiles(
            store: accountStore,
            profiles: [Constants.primaryProfile],
            current: { Constants.primaryProfile }
        )
        XCTAssertEqual(reloaded.requestVideoDefault, .uhd4K)
        XCTAssertEqual(reloaded.requestTVVideoDefault, .fullHD1080p)

        // Explicit .bestAvailable for TV stays .bestAvailable rather than reverting to movie's .uhd4K.
        try service.setRequestTVVideoDefault(.bestAvailable)
        XCTAssertEqual(service.profileConnections.requestTVVideo, MediaRequestVideo.bestAvailable.rawValue)
        XCTAssertEqual(service.requestVideoDefault, .uhd4K)
        XCTAssertEqual(service.requestTVVideoDefault, .bestAvailable)
    }

    // MARK: - upgradeQualityTarget with BetterVersionQualityTarget

    func testUpgradeQualityTargetHonorsPreferredBetterVersionTargetsAndExcludeDiscImages() throws {
        let http = SeerRecordingHTTPClient()
        let upgradeStore = BetterVersionUpgradeSecureStore()
        let service = try makeSessionService(http: http, upgradeStore: upgradeStore)

        try service.saveUpgradeConnection(
            .radarr,
            address: Constants.managerAddress,
            apiKey: Constants.fixtureAPIKey,
            expectedProfileID: Constants.primaryProfile.id
        )
        try service.saveUpgradeConnection(
            .sonarr,
            address: Constants.managerAddress,
            apiKey: Constants.fixtureAPIKey,
            expectedProfileID: Constants.primaryProfile.id
        )
        try service.setRequestVideoDefault(.uhd4K)
        try service.setRequestTVVideoDefault(.fullHD1080p)

        let moviePreferred = BetterVersionQualityTarget(
            video: .uhd4K,
            audio: .dolbyAtmos,
            preferHDR: true,
            excludeDiscImages: true
        )
        let movieTarget = try XCTUnwrap(service.upgradeQualityTarget(for: movie, preferredTarget: moviePreferred))
        XCTAssertEqual(movieTarget.video, .uhd4K)
        XCTAssertEqual(movieTarget.audio, .dolbyAtmos)
        XCTAssertTrue(movieTarget.excludeDiscImages)

        // TV target honors video and excludeDiscImages while keeping audio as .bestAvailable.
        let tvPreferred = BetterVersionQualityTarget(
            video: .fullHD1080p,
            audio: .dolbyAtmos,
            preferHDR: false,
            excludeDiscImages: true
        )
        let episodeTarget = try XCTUnwrap(service.upgradeQualityTarget(for: episode, preferredTarget: tvPreferred))
        XCTAssertEqual(episodeTarget.video, .fullHD1080p)
        XCTAssertEqual(episodeTarget.audio, .bestAvailable)
        XCTAssertTrue(episodeTarget.excludeDiscImages)

        // Best-available preferred video falls back to the per-kind profile default.
        let bestAvailablePreferred = BetterVersionQualityTarget(
            video: .bestAvailable,
            audio: .bestAvailable,
            preferHDR: false,
            excludeDiscImages: true
        )
        XCTAssertEqual(service.upgradeQualityTarget(for: movie, preferredTarget: bestAvailablePreferred)?.video, .uhd4K)
        XCTAssertEqual(service.upgradeQualityTarget(for: episode, preferredTarget: bestAvailablePreferred)?.video, .fullHD1080p)

        // Nil preferredTarget leaves excludeDiscImages false.
        let defaultTarget = try XCTUnwrap(service.upgradeQualityTarget(for: movie, preferredTarget: nil))
        XCTAssertFalse(defaultTarget.excludeDiscImages)
        XCTAssertEqual(defaultTarget.video, .uhd4K)
    }

    // MARK: - lookupBetterVersionOption

    func testLookupBetterVersionOptionResolvesMovieByTMDBID() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(
            pathSuffix: "/api/v1/movie/\(Constants.movieTMDBID)",
            json: #"{"id":\#(Constants.movieTMDBID),"mediaInfo":{"status":1}}"#
        )
        let service = try makeSessionService(http: http)
        let target = BetterVersionQualityTarget(
            video: .uhd4K,
            audio: .dolbyAtmos,
            preferHDR: true,
            excludeDiscImages: true
        )

        let option = await service.lookupBetterVersionOption(
            for: movie,
            target: target,
            replacesExisting: true
        )
        let resolved = try XCTUnwrap(option)

        XCTAssertEqual(resolved.video, .uhd4K)
        XCTAssertEqual(resolved.audio, .dolbyAtmos)
        XCTAssertTrue(resolved.replacesExisting)
        if case let .seer(tmdbID, mediaType, _, availability) = resolved.channel {
            XCTAssertEqual(tmdbID, Constants.movieTMDBID)
            XCTAssertEqual(mediaType, "movie")
            XCTAssertEqual(availability, .unknown)
        } else {
            XCTFail("Expected Seerr channel.")
        }
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/search") })
        XCTAssertTrue(http.sentPaths.contains { $0.hasSuffix("/movie/\(Constants.movieTMDBID)") })
    }

    func testLookupBetterVersionOptionFallsBackToTitleYearSearchForIPTVMovieWithoutTMDBID() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/api/v1/search", json: """
        {"page":1,"totalPages":1,"totalResults":3,"results":[
          {"id":841,"mediaType":"movie","title":"Dune: Part Two","releaseDate":"1984-12-14"},
          {"id":999999,"mediaType":"tv","name":"Dune: Part Two","firstAirDate":"2024-03-01"},
          {"id":\(Constants.iptvMovieTMDBID),"mediaType":"movie","title":"Dune: Part Two","releaseDate":"2024-02-27"}
        ]}
        """)
        http.stub(
            pathSuffix: "/api/v1/movie/\(Constants.iptvMovieTMDBID)",
            json: #"{"id":\#(Constants.iptvMovieTMDBID),"mediaInfo":{"status":1}}"#
        )
        let service = try makeSessionService(http: http)
        let iptvMovie = MediaItem(
            id: "iptv-dune-2",
            title: Constants.movieTitle,
            kind: .movie,
            productionYear: Constants.movieYear,
            providerIDs: [:],
            sourceAccountID: "iptv"
        )

        let option = await service.lookupBetterVersionOption(
            for: iptvMovie,
            target: .defaultMovie,
            replacesExisting: false
        )
        let resolved = try XCTUnwrap(option)

        XCTAssertEqual(resolved.video, .uhd4K)
        XCTAssertEqual(resolved.audio, .bestAvailable)
        XCTAssertFalse(resolved.replacesExisting)
        if case let .seer(tmdbID, mediaType, _, availability) = resolved.channel {
            XCTAssertEqual(tmdbID, Constants.iptvMovieTMDBID)
            XCTAssertEqual(mediaType, "movie")
            XCTAssertEqual(availability, .unknown)
        } else {
            XCTFail("Expected Seerr channel.")
        }
        XCTAssertTrue(http.sentPaths.contains { $0.hasSuffix("/search") })
        XCTAssertTrue(http.sentPaths.contains { $0.hasSuffix("/movie/\(Constants.iptvMovieTMDBID)") })

        // Ambiguous title+year results (2 matching movies) must return nil rather than guessing.
        let ambiguousHTTP = SeerRecordingHTTPClient()
        ambiguousHTTP.stub(pathSuffix: "/api/v1/search", json: """
        {"page":1,"totalPages":1,"totalResults":2,"results":[
          {"id":101,"mediaType":"movie","title":"Dune: Part Two","releaseDate":"2024-02-27"},
          {"id":102,"mediaType":"movie","title":"Dune Part Two","releaseDate":"2024-05-01"}
        ]}
        """)
        let ambiguousService = try makeSessionService(http: ambiguousHTTP)
        let ambiguousResult = await ambiguousService.lookupBetterVersionOption(
            for: iptvMovie,
            target: .defaultMovie,
            replacesExisting: false
        )
        XCTAssertNil(ambiguousResult)
    }

    func testLookupBetterVersionOptionFencesAgainstConnectionDisconnectAndProfileSwitchMidFlight() async throws {
        // 1. Disconnecting Seerr while mediaDetails is suspended discards the response.
        let disconnectHTTP = SeerRecordingHTTPClient()
        let detailsPath = "/api/v1/movie/\(Constants.movieTMDBID)"
        disconnectHTTP.stub(pathSuffix: detailsPath, json: #"{"id":\#(Constants.movieTMDBID),"mediaInfo":{"status":1}}"#)
        disconnectHTTP.suspend(pathSuffix: detailsPath, onRequestNumber: 1)
        let disconnectService = try makeSessionService(http: disconnectHTTP)

        let disconnectedLookup = Task {
            await disconnectService.lookupBetterVersionOption(
                for: self.movie,
                target: .defaultMovie,
                replacesExisting: true
            )
        }
        await disconnectHTTP.waitUntilSuspended(pathSuffix: detailsPath)
        disconnectService.disconnect()
        disconnectHTTP.resume(pathSuffix: detailsPath)

        let disconnectedResult = await disconnectedLookup.value
        XCTAssertNil(disconnectedResult)

        // 2. Switching profiles while title-search fallback is suspended discards the match.
        let switchHTTP = SeerRecordingHTTPClient()
        let searchPath = "/api/v1/search"
        switchHTTP.stub(pathSuffix: searchPath, json: """
        {"page":1,"totalPages":1,"totalResults":1,"results":[
          {"id":\(Constants.iptvMovieTMDBID),"mediaType":"movie","title":"Dune: Part Two","releaseDate":"2024-02-27"}
        ]}
        """)
        switchHTTP.stub(
            pathSuffix: "/api/v1/movie/\(Constants.iptvMovieTMDBID)",
            json: #"{"id":\#(Constants.iptvMovieTMDBID),"mediaInfo":{"status":1}}"#
        )
        switchHTTP.suspend(pathSuffix: searchPath, onRequestNumber: 1)

        var activeProfile = Constants.primaryProfile
        let switchService = SeerService(connectionStore: InMemorySeerConnectionStore(), http: switchHTTP)
        switchService.configureProfiles(
            store: InMemorySeerAccountConnectionStore(),
            profiles: [Constants.primaryProfile, Constants.secondaryProfile],
            current: { activeProfile }
        )
        try saveSession(on: switchService, for: Constants.primaryProfile)

        let iptvMovie = MediaItem(
            id: "iptv-switch",
            title: Constants.movieTitle,
            kind: .movie,
            productionYear: Constants.movieYear,
            providerIDs: [:],
            sourceAccountID: "iptv"
        )
        let switchedLookup = Task {
            await switchService.lookupBetterVersionOption(
                for: iptvMovie,
                target: .defaultMovie,
                replacesExisting: false
            )
        }
        await switchHTTP.waitUntilSuspended(pathSuffix: searchPath)
        activeProfile = Constants.secondaryProfile
        switchService.synchronizeProfile()
        switchHTTP.resume(pathSuffix: searchPath)

        let switchedResult = await switchedLookup.value
        XCTAssertNil(switchedResult)
        XCTAssertFalse(switchHTTP.sentPaths.contains { $0.hasSuffix("/movie/\(Constants.iptvMovieTMDBID)") })
    }

    // MARK: - Fixtures

    private func makeSessionService(
        http: SeerRecordingHTTPClient,
        accountStore: SeerAccountConnectionStoring = InMemorySeerAccountConnectionStore(),
        upgradeStore: (any SecureStoring)? = nil
    ) throws -> SeerService {
        let profile = Constants.primaryProfile
        let service = SeerService(
            connectionStore: InMemorySeerConnectionStore(),
            http: http,
            upgradeStore: upgradeStore
        )
        service.configureProfiles(store: accountStore, profiles: [profile], current: { profile })
        try saveSession(on: service, for: profile)
        return service
    }

    private func saveSession(on service: SeerService, for profile: Profile) throws {
        let credential = SeerSessionCredential(
            cookie: "connect.sid=fixture-session",
            csrfToken: "fixture-csrf",
            userID: 10,
            name: "Fixture User",
            permissions: 8224,
            expiresAt: .distantFuture
        )
        try service.saveAccount(
            SeerAuthenticatedAccount(
                baseURL: Constants.seerURL,
                credential: .session(credential),
                user: SeerUser(id: 10, name: "Fixture User")
            ),
            expectedProfileID: profile.id,
            expectedRevision: service.connectionRevision
        )
    }
}

private final class BetterVersionUpgradeSecureStore: SecureStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func setString(_ value: String, for key: String) throws { lock.withLock { values[key] = value } }
    func string(for key: String) -> String? { lock.withLock { values[key] } }
    func readString(for key: String) throws -> String? { string(for: key) }
    func removeValue(for key: String) throws { lock.withLock { values[key] = nil } }
}

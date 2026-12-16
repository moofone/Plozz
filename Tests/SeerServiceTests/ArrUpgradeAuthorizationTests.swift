import CoreModels
import Foundation
import XCTest
@testable import SeerService

@MainActor
final class ArrUpgradeAuthorizationTests: XCTestCase {
    private let movie = MediaItem(id: "movie", title: "Owned", kind: .movie, providerIDs: ["Tmdb": "113"])
    private let owner = Profile(id: "owner", name: "Owner")
    private let other = Profile(id: "other", name: "Other")
    private let server = "https://manager.example.test"

    func testCredentialStaysWithItsProfileAndKidsCannotUseOrEditIt() async throws {
        let http = SeerRecordingHTTPClient()
        let store = UpgradeSecureStore()
        var active = owner
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, upgradeStore: store)
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [owner, other], current: { active })
        try service.saveUpgradeConnection(.radarr, address: server, apiKey: "fixture-only", expectedProfileID: owner.id)
        XCTAssertEqual(service.upgradeAddress(for: .radarr), server)
        XCTAssertNil(service.upgradeAddress(for: .sonarr))
        XCTAssertFalse(service.isConfigured, "The manager connection does not configure Seerr")
        let restored = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, upgradeStore: store)
        restored.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [owner, other], current: { active })
        XCTAssertEqual(restored.upgradeAddress(for: .radarr), server)

        active = other
        service.synchronizeProfile()
        XCTAssertNil(service.upgradeAddress(for: .radarr))
        await assertDenied(service, profileID: owner.id)

        active = owner
        service.synchronizeProfile()
        active.isKids = true
        XCTAssertNil(service.upgradeAddress(for: .radarr))
        XCTAssertThrowsError(try service.removeUpgradeConnection(.radarr, expectedProfileID: owner.id))
        await assertDenied(service, profileID: owner.id)
        XCTAssertEqual(http.sentPaths, [])
    }

    func testSourceAuthorizationAndOwnershipAreRequiredBeforeAnyLookup() async throws {
        let http = SeerRecordingHTTPClient()
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, upgradeStore: UpgradeSecureStore())
        let profile = owner
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        try service.saveUpgradeConnection(.radarr, address: server, apiKey: "fixture-only", expectedProfileID: profile.id)
        await assertDenied(service, profileID: profile.id, sourceIsAuthorized: false)
        let placeholder = MediaItem(id: "episode", title: "Placeholder", kind: .episode,
                                    seasonNumber: 1, episodeNumber: 2, seriesID: "show",
                                    providerIDs: ["Tvdb": "300"], locallyValidatedPlayableSource: false)
        XCTAssertNil(ArrManager(ownedItem: placeholder))
        XCTAssertEqual(http.sentPaths, [])
    }

    func testLockedViewerCannotEditOrSendAndMismatchTargetUsesProfileDefault() async throws {
        let http = SeerRecordingHTTPClient()
        let profile = owner
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, upgradeStore: UpgradeSecureStore())
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        var unlocked = true
        service.allowsUpgradeManagement = { unlocked }
        try service.saveUpgradeConnection(.radarr, address: server, apiKey: "fixture-only", expectedProfileID: profile.id)
        try service.setRequestVideoDefault(.uhd4K)
        XCTAssertEqual(service.upgradeQualityTarget(for: movie)?.video, .uhd4K)
        service.selectRequestVideo(.fullHD1080p, for: movie)
        XCTAssertEqual(service.upgradeQualityTarget(for: movie)?.video, .fullHD1080p)

        unlocked = false
        XCTAssertNil(service.upgradeQualityTarget(for: movie))
        XCTAssertThrowsError(try service.removeUpgradeConnection(.radarr, expectedProfileID: profile.id))
        await assertDenied(service, profileID: profile.id)
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testUnconfirmedAndAcceptedCommandsCannotBeResentFromAnotherCopy() async throws {
        for status in [201, 500] {
            let http = SeerRecordingHTTPClient()
            http.stub(pathSuffix: "/api/v3/movie", json: #"[{"id":47,"tmdbId":113,"hasFile":true}]"#)
            http.stub(pathSuffix: "/api/v3/command", json: #"{"id":99}"#, status: status)
            let profile = owner
            let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, upgradeStore: UpgradeSecureStore())
            service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
            try service.saveUpgradeConnection(.radarr, address: server, apiKey: "fixture-only", expectedProfileID: profile.id)

            var starts = 0
            func send(_ item: MediaItem) async -> ArrUpgradeFailure? {
                do {
                    try await service.searchForUpgrade(
                        of: item, expectedProfileID: profile.id, sourceIsAuthorized: { true }, onStarted: { starts += 1 }
                    ) { _ in throw AppError.notFound }
                    return nil
                } catch let failure as ArrUpgradeFailure {
                    return failure
                } catch {
                    XCTFail("Unexpected error: \(error)")
                    return nil
                }
            }
            let result = await send(movie)
            XCTAssertEqual(result, status == 201 ? nil : .commandUnconfirmed)
            var anotherCopy = movie
            anotherCopy.id = "another-library-item"
            let duplicate = await send(anotherCopy)
            XCTAssertEqual(duplicate, .recentlySubmitted)
            XCTAssertEqual(starts, 1)
            XCTAssertEqual(http.sentPaths, ["/api/v3/movie", "/api/v3/command"])
        }
    }

    func testSeriesRouteRechecksParentalAuthorizationAfterResolvingParent() async throws {
        let http = SeerRecordingHTTPClient()
        let profile = owner
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, upgradeStore: UpgradeSecureStore())
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        var unlocked = true
        service.allowsUpgradeManagement = { unlocked }
        try service.saveUpgradeConnection(.sonarr, address: server, apiKey: "fixture-only", expectedProfileID: profile.id)
        let episode = MediaItem(id: "episode", title: "Owned episode", kind: .episode,
                                seasonNumber: 1, episodeNumber: 2, seriesID: "show", providerIDs: ["Tvdb": "300"])
        do {
            try await service.searchForUpgrade(of: episode, expectedProfileID: profile.id, sourceIsAuthorized: { true }) { id in
                XCTAssertEqual(id, "show")
                unlocked = false
                return MediaItem(id: id, title: "Show", kind: .series, providerIDs: ["Tvdb": "200"])
            }
            XCTFail("Revoked authorization must not queue a search")
        } catch {
            XCTAssertEqual(error as? ArrUpgradeFailure, .cancelled)
        }
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testOwnedSeriesNeedsTVDBIDAndValidatedSourceAndUsesSonarrOnly() {
        var series = MediaItem(id: "show", title: "Show", kind: .series, providerIDs: ["Tvdb": "200"])
        XCTAssertEqual(ArrManager(ownedSeries: series), .sonarr)
        XCTAssertNil(ArrManager(ownedItem: series), "Item-level upgrades never accept a series")
        series.locallyValidatedPlayableSource = false
        XCTAssertNil(ArrManager(ownedSeries: series))
        XCTAssertNil(ArrManager(ownedSeries: MediaItem(id: "show", title: "Show", kind: .series)))
        XCTAssertNil(ArrManager(ownedSeries: MediaItem(id: "movie", title: "M", kind: .movie, providerIDs: ["Tvdb": "200"])))
    }

    func testSeriesEligibilityNeedsSonarrAndNoQualityAssessment() throws {
        let profile = owner
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: SeerRecordingHTTPClient(), upgradeStore: UpgradeSecureStore())
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        let series = MediaItem(id: "show", title: "Show", kind: .series, providerIDs: ["Tvdb": "200"])
        XCTAssertNil(service.upgradeSearchProfile(forSeries: series))
        try service.saveUpgradeConnection(.radarr, address: server, apiKey: "fixture-only", expectedProfileID: profile.id)
        XCTAssertNil(service.upgradeSearchProfile(forSeries: series), "Radarr alone does not enable a series")
        try service.saveUpgradeConnection(.sonarr, address: server, apiKey: "fixture-only", expectedProfileID: profile.id)
        XCTAssertEqual(service.upgradeSearchProfile(forSeries: series), profile.id)
    }

    func testSeriesSearchGuardsDuplicatesPerSeriesAndScope() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/api/v3/series", json: #"[{"id":20,"tvdbId":200,"seasons":[{"seasonNumber":1},{"seasonNumber":2}]}]"#)
        http.stub(pathSuffix: "/api/v3/command", json: #"{"id":99}"#, status: 201)
        let profile = owner
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, upgradeStore: UpgradeSecureStore())
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        try service.saveUpgradeConnection(.sonarr, address: server, apiKey: "fixture-only", expectedProfileID: profile.id)
        let series = MediaItem(id: "show", title: "Show", kind: .series, providerIDs: ["Tvdb": "200"])
        func send(_ scope: SeriesUpgradeScope) async -> ArrUpgradeFailure? {
            do {
                try await service.searchForUpgrade(ofSeries: series, scope: scope, expectedProfileID: profile.id, sourceIsAuthorized: { true })
                return nil
            } catch { return error as? ArrUpgradeFailure }
        }
        let first = await send(.season(1))
        let repeated = await send(.season(1))
        let other = await send(.season(2))
        let all = await send(.allSeasons)
        XCTAssertNil(first)
        XCTAssertEqual(repeated, .recentlySubmitted)
        XCTAssertNil(other)
        XCTAssertNil(all)
        let commands = http.sent.filter { $0.path.hasSuffix("/api/v3/command") }
        XCTAssertEqual(commands.count, 3)
        let denied = await { () -> ArrUpgradeFailure? in
            do {
                try await service.searchForUpgrade(ofSeries: series, scope: .allSeasons, expectedProfileID: "someone-else", sourceIsAuthorized: { true })
                return nil
            } catch { return error as? ArrUpgradeFailure }
        }()
        XCTAssertEqual(denied, .unauthorized)
    }

    private func assertDenied(_ service: SeerService, profileID: String, sourceIsAuthorized: Bool = true) async {
        do {
            try await service.searchForUpgrade(of: movie, expectedProfileID: profileID, sourceIsAuthorized: { sourceIsAuthorized }) { _ in
                throw AppError.notFound
            }
            XCTFail("Unauthorized search must fail")
        } catch {
            XCTAssertEqual(error as? ArrUpgradeFailure, .unauthorized)
        }
    }
}

private final class UpgradeSecureStore: SecureStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func setString(_ value: String, for key: String) throws { lock.withLock { values[key] = value } }
    func string(for key: String) -> String? { lock.withLock { values[key] } }
    func readString(for key: String) throws -> String? { string(for: key) }
    func removeValue(for key: String) throws { lock.withLock { values[key] = nil } }
}

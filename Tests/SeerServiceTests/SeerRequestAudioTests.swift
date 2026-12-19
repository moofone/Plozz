import CoreModels
import CoreNetworking
import XCTest
@testable import SeerService

/// Movie requests' audio choice: a specific format is the Radarr profile named
/// for it; Best Available keeps Seerr's default profile.
@MainActor
final class SeerRequestAudioTests: XCTestCase {
    private let sessionURL = URL(string: "https://requests.example.test/seerr")!
    private let movie = MediaItem(id: "seer:8587", title: "Holes", kind: .movie, providerIDs: ["Tmdb": "8587"])

    func testAtmosPickSendsTheAtmosProfileAndIsClearedAfterTheRequest() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/request", json: #"{"id":42,"media":{"tmdbId":8587,"status":2}}"#, status: 201)
        let service = try sessionService(http)
        service.selectRequestAudio(.dolbyAtmos, for: movie)

        let outcome = await service.request(movie)

        XCTAssertEqual(outcome, .success(.pending))
        let body = http.lastSent(pathSuffix: "/request")?.json
        XCTAssertEqual(body?["serverId"] as? Int, 1)
        XCTAssertEqual(body?["profileId"] as? Int, 9)
        XCTAssertEqual(body?["rootFolder"] as? String, "/data/movies")
        XCTAssertEqual(service.requestAudio(for: movie), .bestAvailable, "A pick applies to one request only")
    }

    func testBestAvailableKeepsTodaysBodyWithoutReadingRadarrProfiles() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)
        // Saved defaults skip the first-request introduction picker, which nothing here answers.
        try service.setRequestDefaults(
            .init(), connectionID: try XCTUnwrap(service.profileConnections.defaultID),
            isTV: false, expectedRevision: service.connectionRevision
        )

        _ = await service.request(movie)

        let body = http.lastSent(pathSuffix: "/request")?.json
        XCTAssertNil(body?["profileId"])
        XCTAssertNil(body?["serverId"])
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/service/radarr") })
    }

    func testProfileDefaultAppliesToEveryRequestOfThatProfile() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)

        try service.setRequestAudioDefault(.dtsHDMA)
        _ = await service.request(movie)

        XCTAssertEqual(service.requestAudioDefault, .dtsHDMA)
        XCTAssertEqual(service.profileConnections.requestAudio, "dtsHDMA")
        XCTAssertEqual(http.lastSent(pathSuffix: "/request")?.json?["profileId"] as? Int, 11)
        try service.setRequestAudioDefault(.bestAvailable)
        XCTAssertNil(service.profileConnections.requestAudio)
    }

    func testFormatWithoutARadarrProfileFailsInsteadOfDownloadingOtherAudio() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)
        service.selectRequestAudio(.dtsX, for: movie)

        let outcome = await service.request(movie)

        guard case .failure(.unknown) = outcome else { return XCTFail("Unexpected outcome: \(outcome)") }
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testAccountWithoutAdvancedRequestsCannotRequestAFormat() async throws {
        let http = radarrStubs(permissions: 32)
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)
        service.selectRequestAudio(.dolbyAtmos, for: movie)

        let outcome = await service.request(movie)

        XCTAssertEqual(outcome, .failure(.noPermission))
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
        let state = await service.requestAudioState(for: movie)
        XCTAssertNil(state, "No menu for an account that can't choose")
    }

    func testStateListsFormatsWithAProfileAndTheOpenRequestsFormat() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/movie/8587", json: """
        {"id":8587,"mediaInfo":{"status":3,"requests":[
          {"id":42,"status":2,"is4k":false,"serverId":1,"profileId":9}]}}
        """)
        let service = try sessionService(http)

        let loaded = await service.requestAudioState(for: movie)
        let state = try XCTUnwrap(loaded)

        XCTAssertEqual(state.choices, [.bestAvailable, .dolbyAtmos, .dtsHDMA])
        XCTAssertEqual(state.selected, .bestAvailable)
        XCTAssertEqual(state.requested, .dolbyAtmos)
        XCTAssertFalse(state.requestIsPending)
        XCTAssertFalse(state.canSwitchToBestAvailable, "Seerr won't change an approved request")
    }

    func testPendingRequestForAFormatCanSwitchToBestAvailable() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/movie/8587", json: """
        {"id":8587,"mediaInfo":{"status":2,"requests":[
          {"id":42,"status":1,"is4k":false,"serverId":1,"profileId":9}]}}
        """)
        let service = try sessionService(http)

        let loaded = await service.requestAudioState(for: movie)
        let state = try XCTUnwrap(loaded)

        XCTAssertEqual(state.requested, .dolbyAtmos)
        XCTAssertTrue(state.requestIsPending)
        XCTAssertTrue(state.canSwitchToBestAvailable)
    }

    func testSwitchToBestAvailableMovesThePendingRequestToTheDefaultProfileInPlace() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/movie/8587", json: """
        {"id":8587,"mediaInfo":{"status":2,"requests":[
          {"id":42,"status":1,"is4k":false,"serverId":1,"profileId":9}]}}
        """)
        http.stub(pathSuffix: "/request/42", json: #"{"id":42,"media":{"tmdbId":8587,"status":2}}"#)
        let service = try sessionService(http)

        let outcome = await service.switchToBestAvailable(movie)

        XCTAssertEqual(outcome, .success(.pending))
        let sent = try XCTUnwrap(http.lastSent(pathSuffix: "/request/42"))
        XCTAssertEqual(sent.method, .put)
        XCTAssertEqual(sent.json?["mediaType"] as? String, "movie")
        XCTAssertEqual(sent.json?["serverId"] as? Int, 1)
        XCTAssertEqual(sent.json?["profileId"] as? Int, 4)
        XCTAssertEqual(sent.json?["rootFolder"] as? String, "/data/movies")
        XCTAssertNil(http.lastSent(pathSuffix: "/request"), "No second request is created")
    }

    func testSwitchLeavesAnApprovedRequestAloneAndSaysWhy() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/movie/8587", json: """
        {"id":8587,"mediaInfo":{"status":3,"requests":[
          {"id":42,"status":2,"is4k":false,"serverId":1,"profileId":9}]}}
        """)
        let service = try sessionService(http)

        let outcome = await service.switchToBestAvailable(movie)

        guard case let .failure(.unknown(message)) = outcome else { return XCTFail("Unexpected outcome: \(outcome)") }
        XCTAssertTrue(message?.contains("already approved") == true)
        XCTAssertNil(http.lastSent(pathSuffix: "/request/42"), "Seerr answers 409 to a PUT on an approved request")
    }

    func testRequestApprovedBeforeTheSwitchLandsReportsApprovalNotAlreadyRequested() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/movie/8587", json: """
        {"id":8587,"mediaInfo":{"status":2,"requests":[
          {"id":42,"status":1,"is4k":false,"serverId":1,"profileId":9}]}}
        """)
        http.stub(pathSuffix: "/request/42", json: #"{"message":"Only pending requests can be modified."}"#, status: 409)
        let service = try sessionService(http)

        let outcome = await service.switchToBestAvailable(movie)

        guard case let .failure(.unknown(message)) = outcome else { return XCTFail("Unexpected outcome: \(outcome)") }
        XCTAssertTrue(message?.contains("already approved") == true)
    }

    func testSwitchWithoutAnOpenRequestChangesNothing() async throws {
        let http = radarrStubs()
        http.stub(pathSuffix: "/movie/8587", json: #"{"id":8587,"mediaInfo":{"status":5,"requests":[]}}"#)
        let service = try sessionService(http)

        let outcome = await service.switchToBestAvailable(movie)

        guard case .failure(.unknown) = outcome else { return XCTFail("Unexpected outcome: \(outcome)") }
        XCTAssertFalse(http.sentPaths.contains { $0.hasPrefix("/api/v1/request/") })
    }

    // MARK: - Fixtures

    /// One default Radarr server with a best-audio default (4), an Atmos (9)
    /// and a DTS-HD MA (11) profile.
    private func radarrStubs(permissions: Int = 8224) -> SeerRecordingHTTPClient {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":\#(permissions)}"#)
        http.stub(pathSuffix: "/service/radarr", json: """
        [{"id":1,"name":"Radarr","is4k":false,"isDefault":true,"activeProfileId":4,"activeDirectory":"/data/movies"},
         {"id":2,"name":"Radarr 4K","is4k":true,"isDefault":true}]
        """)
        http.stub(pathSuffix: "/service/radarr/1", json: """
        {"server":{"id":1,"name":"Radarr","activeProfileId":4,"activeDirectory":"/data/movies"},
         "profiles":[{"id":4,"name":"Best audio"},{"id":9,"name":"1080p · Atmos"},{"id":11,"name":"DTS-HD MA"}],
         "rootFolders":[{"id":1,"path":"/data/movies"}]}
        """)
        return http
    }

    private func sessionService(_ http: SeerRecordingHTTPClient) throws -> SeerService {
        let profile = Profile(id: "first", name: "First")
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        let credential = SeerSessionCredential(
            cookie: "connect.sid=fixture-session", csrfToken: "fixture-csrf",
            userID: 10, name: "User 10", permissions: 8224, expiresAt: .distantFuture
        )
        try service.saveAccount(
            SeerAuthenticatedAccount(baseURL: sessionURL, credential: .session(credential),
                                     user: SeerUser(id: 10, name: "User 10")),
            expectedProfileID: profile.id,
            expectedRevision: service.connectionRevision
        )
        // Saved defaults skip the first-request introduction picker, which nothing here answers.
        for isTV in [false, true] {
            try service.setRequestDefaults(
                .init(), connectionID: try XCTUnwrap(service.profileConnections.defaultID),
                isTV: isTV, expectedRevision: service.connectionRevision
            )
        }
        return service
    }
}

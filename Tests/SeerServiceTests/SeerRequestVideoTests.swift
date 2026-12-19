import CoreModels
import CoreNetworking
import XCTest
@testable import SeerService

/// Requests' resolution choice: a specific resolution is the Radarr/Sonarr
/// profile named for it; Best Available keeps Seerr's default profile.
@MainActor
final class SeerRequestVideoTests: XCTestCase {
    private let sessionURL = URL(string: "https://requests.example.test/seerr")!
    private let movie = MediaItem(id: "seer:604", title: "The Matrix Revolutions", kind: .movie, providerIDs: ["Tmdb": "604"])
    private let series = MediaItem(id: "seer:tv:1399", title: "Game of Thrones", kind: .series, providerIDs: ["Tmdb": "1399"])

    func testFourKPickSendsTheFourKProfileWhenTheDefaultIs1080p() async throws {
        let http = stubs(radarrDefault: 8)
        http.stub(pathSuffix: "/request", json: #"{"id":42,"media":{"tmdbId":604,"status":2}}"#, status: 201)
        let service = try sessionService(http)
        service.selectRequestVideo(.uhd4K, for: movie)

        let outcome = await service.request(movie)

        XCTAssertEqual(outcome, .success(.pending))
        let body = http.lastSent(pathSuffix: "/request")?.json
        XCTAssertEqual(body?["serverId"] as? Int, 1)
        XCTAssertEqual(body?["profileId"] as? Int, 9, "Plozz 4K, not the earlier Ultra-HD")
        XCTAssertEqual(body?["rootFolder"] as? String, "/data/movies")
        XCTAssertEqual(body?["is4k"] as? Bool, false)
        XCTAssertEqual(service.requestVideo(for: movie), .bestAvailable, "A pick applies to one request only")
    }

    func testDefaultResolutionMatchingSeerrsDefaultSendsNoProfile() async throws {
        let http = stubs(radarrDefault: 9)
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)

        try service.setRequestVideoDefault(.uhd4K)
        _ = await service.request(movie)

        XCTAssertEqual(service.profileConnections.requestVideo, "uhd4K")
        XCTAssertNil(http.lastSent(pathSuffix: "/request")?.json?["profileId"], "Seerr's default already is 4K")
        try service.setRequestVideoDefault(.bestAvailable)
        XCTAssertNil(service.profileConnections.requestVideo)
    }

    func testLowerResolutionWithAudioFormatSendsTheProfileNamedForBoth() async throws {
        let http = stubs(radarrDefault: 9)
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)
        service.selectRequestVideo(.fullHD1080p, for: movie)
        service.selectRequestAudio(.dolbyAtmos, for: movie)

        _ = await service.request(movie)

        XCTAssertEqual(http.lastSent(pathSuffix: "/request")?.json?["profileId"] as? Int, 10)
    }

    func testAudioFormatWithoutAProfileAtTheDefaultResolutionFails() async throws {
        let http = stubs(radarrDefault: 9)
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)
        service.selectRequestAudio(.dolbyAtmos, for: movie)

        let outcome = await service.request(movie)

        guard case let .failure(.unknown(message)) = outcome else { return XCTFail("Unexpected outcome: \(outcome)") }
        XCTAssertTrue(message?.contains("Radarr has no Atmos profile") == true, message ?? "")
        XCTAssertNil(http.lastSent(pathSuffix: "/request"), "Never downloads 1080p Atmos for a 4K default")
    }

    func testSeriesFourKPickSendsTheSonarrFourKProfile() async throws {
        let http = stubs(radarrDefault: 9)
        http.stub(pathSuffix: "/request", json: #"{"id":43}"#, status: 201)
        let service = try sessionService(http)
        service.selectRequestVideo(.uhd4K, for: series)

        _ = await service.request(series, seasons: [1])

        let body = http.lastSent(pathSuffix: "/request")?.json
        XCTAssertEqual(body?["mediaType"] as? String, "tv")
        XCTAssertEqual(body?["serverId"] as? Int, 3)
        XCTAssertEqual(body?["profileId"] as? Int, 29)
        XCTAssertEqual(body?["rootFolder"] as? String, "/data/tv")
    }

    func testSeriesResolutionWithoutASonarrProfileFails() async throws {
        let http = stubs(radarrDefault: 9, sonarrHas4K: false)
        http.stub(pathSuffix: "/request", json: #"{"id":43}"#, status: 201)
        let service = try sessionService(http)
        try service.setRequestVideoDefault(.uhd4K)

        let outcome = await service.request(series, seasons: [1])

        guard case let .failure(.unknown(message)) = outcome else { return XCTFail("Unexpected outcome: \(outcome)") }
        XCTAssertTrue(message?.contains("Sonarr has no 4K profile") == true, message ?? "")
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testMovieStateOffersOtherResolutionsAndNamesTheOpenRequests() async throws {
        let http = stubs(radarrDefault: 9)
        http.stub(pathSuffix: "/movie/604", json: """
        {"id":604,"mediaInfo":{"status":3,"requests":[
          {"id":42,"status":2,"is4k":false,"serverId":1,"profileId":8}]}}
        """)
        let service = try sessionService(http)

        let loaded = await service.requestAudioState(for: movie)
        let state = try XCTUnwrap(loaded)

        XCTAssertEqual(state.videoChoices, [.bestAvailable, .fullHD1080p, .hd720p])
        XCTAssertEqual(state.bestAvailableVideo, .uhd4K)
        XCTAssertEqual(state.effectiveVideo, .uhd4K)
        XCTAssertEqual(state.choices, [.bestAvailable], "No 4K audio profiles")
        XCTAssertEqual(state.audioChoicesByVideo[.fullHD1080p]?.contains(.dolbyAtmos), true)
        XCTAssertEqual(state.requestedVideo, .fullHD1080p)
        XCTAssertEqual(state.requested, .bestAvailable)
    }

    func testSeriesStateOffersResolutionsWithoutAudio() async throws {
        let http = stubs(radarrDefault: 9)
        let service = try sessionService(http)

        let loaded = await service.requestAudioState(for: series)
        let state = try XCTUnwrap(loaded)

        XCTAssertEqual(state.bestAvailableVideo, .hd720p)
        XCTAssertEqual(state.videoChoices, [.bestAvailable, .uhd4K, .fullHD1080p])
        XCTAssertEqual(state.choices, [.bestAvailable])
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/tv/1399") }, "No open-request lookup for series")
    }

    func testAccountWithoutAdvancedRequestsCannotRequestAResolution() async throws {
        let http = stubs(radarrDefault: 8, permissions: 32)
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)
        service.selectRequestVideo(.uhd4K, for: movie)

        let outcome = await service.request(movie)

        XCTAssertEqual(outcome, .failure(.noPermission))
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    func testLivePlozzBestServerSendsPlozzProfilesNotBuiltIns() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/radarr", json: """
        [{"id":0,"name":"Radarr","is4k":false,"isDefault":true,"activeProfileId":14,"activeDirectory":"/data/movies"}]
        """)
        http.stub(pathSuffix: "/service/radarr/0", json: """
        {"server":{"id":0,"name":"Radarr","activeProfileId":14,"activeDirectory":"/data/movies"},
         "profiles":[{"id":3,"name":"HD-720p"},{"id":4,"name":"HD-1080p"},{"id":5,"name":"Ultra-HD"},
           {"id":7,"name":"Plozz 720p"},{"id":8,"name":"Plozz 1080p"},{"id":9,"name":"Plozz 4K"},
           {"id":10,"name":"Plozz Best · Atmos"},{"id":14,"name":"Plozz Best"}],
         "rootFolders":[{"id":1,"path":"/data/movies"}]}
        """)
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)
        // Saved defaults skip the first-request introduction picker, which nothing here answers.
        try service.setRequestDefaults(
            .init(), connectionID: try XCTUnwrap(service.profileConnections.defaultID),
            isTV: false, expectedRevision: service.connectionRevision
        )

        service.selectRequestVideo(.uhd4K, for: movie)
        _ = await service.request(movie)
        XCTAssertEqual(http.lastSent(pathSuffix: "/request")?.json?["profileId"] as? Int, 9, "Plozz 4K, not Ultra-HD")

        service.selectRequestAudio(.dolbyAtmos, for: movie)
        _ = await service.request(movie)
        XCTAssertEqual(http.lastSent(pathSuffix: "/request")?.json?["profileId"] as? Int, 10, "Plozz Best · Atmos")

        _ = await service.request(movie)
        XCTAssertNil(http.lastSent(pathSuffix: "/request")?.json?["profileId"], "Best Available keeps Plozz Best")
    }

    // MARK: - Fixtures

    /// The live server's Radarr profiles (default `radarrDefault`) and a
    /// Sonarr whose default is "Plozz 720p".
    private func stubs(radarrDefault: Int, sonarrHas4K: Bool = true, permissions: Int = 8224) -> SeerRecordingHTTPClient {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":\#(permissions)}"#)
        http.stub(pathSuffix: "/service/radarr", json: """
        [{"id":1,"name":"Radarr","is4k":false,"isDefault":true,"activeProfileId":\(radarrDefault),"activeDirectory":"/data/movies"}]
        """)
        http.stub(pathSuffix: "/service/radarr/1", json: """
        {"server":{"id":1,"name":"Radarr","activeProfileId":\(radarrDefault),"activeDirectory":"/data/movies"},
         "profiles":[{"id":1,"name":"Any"},{"id":4,"name":"HD-1080p"},{"id":5,"name":"Ultra-HD"},
           {"id":6,"name":"HD - 720p/1080p"},{"id":7,"name":"Plozz 720p"},{"id":8,"name":"Plozz 1080p"},
           {"id":9,"name":"Plozz 4K"},{"id":10,"name":"Plozz 1080p · Atmos"},{"id":11,"name":"Plozz 1080p · TrueHD"}],
         "rootFolders":[{"id":1,"path":"/data/movies"}]}
        """)
        http.stub(pathSuffix: "/service/sonarr", json: """
        [{"id":3,"name":"Sonarr","is4k":false,"isDefault":true,"activeProfileId":27,"activeDirectory":"/data/tv"}]
        """)
        let fourK = sonarrHas4K ? #",{"id":29,"name":"Plozz 4K"}"# : ""
        http.stub(pathSuffix: "/service/sonarr/3", json: """
        {"server":{"id":3,"name":"Sonarr","activeProfileId":27,"activeDirectory":"/data/tv"},
         "profiles":[{"id":27,"name":"Plozz 720p"},{"id":28,"name":"Plozz 1080p"}\(fourK)],
         "rootFolders":[{"id":1,"path":"/data/tv"}]}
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

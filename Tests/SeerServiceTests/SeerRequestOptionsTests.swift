import CoreModels
import CoreNetworking
import XCTest
@testable import SeerService

/// Explicit server / quality-profile / folder choice for Seerr requests.
@MainActor
final class SeerRequestOptionsTests: XCTestCase {
    private let apiKeyURL = URL(string: "https://requests.example.com")!
    private let sessionURL = URL(string: "https://requests.example.test/seerr")!
    private let movie = MediaItem(id: "seer:8587", title: "Holes", kind: .movie, providerIDs: ["Tmdb": "8587"])

    // MARK: - Listing destinations

    func testDestinationsListNonFourKServersWithProfilesAndDefaultFirst() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":1,"permissions":2}"#)
        http.stub(pathSuffix: "/service/radarr", json: """
        [{"id":0,"name":"Radarr Kids","is4k":false,"isDefault":false},
         {"id":1,"name":"Radarr","is4k":false,"isDefault":true},
         {"id":2,"name":"Radarr 4K","is4k":true,"isDefault":true}]
        """)
        http.stub(pathSuffix: "/service/radarr/0", json: """
        {"server":{"id":0,"name":"Radarr Kids","activeProfileId":3,"activeDirectory":"/kids"},
         "profiles":[{"id":3,"name":"HD-720p"}],"rootFolders":[{"id":1,"path":"/kids"}]}
        """)
        http.stub(pathSuffix: "/service/radarr/1", json: """
        {"server":{"id":1,"name":"Radarr","activeProfileId":4,"activeDirectory":"/data/movies"},
         "profiles":[{"id":4,"name":"HD-1080p"},{"id":7,"name":"1080p+ · prefer French"}],
         "rootFolders":[{"id":1,"path":"/data/movies"},{"id":2,"path":"/data/french"}]}
        """)
        let service = legacyService(http)

        let result = await service.requestDestinations(for: movie)

        guard case let .available(destinations) = result else { return XCTFail("Unexpected result: \(result)") }
        XCTAssertEqual(destinations.map(\.name), ["Radarr", "Radarr Kids"], "Default first; 4K servers excluded")
        let radarr = destinations[0]
        XCTAssertEqual(radarr.profiles.map(\.name), ["HD-1080p", "1080p+ · prefer French"])
        XCTAssertEqual(radarr.rootFolders, ["/data/movies", "/data/french"])
        XCTAssertEqual(radarr.defaultProfileID, 4)
        XCTAssertEqual(radarr.defaultRootFolder, "/data/movies")
        XCTAssertFalse(http.sentPaths.contains("/api/v1/service/radarr/2"), "4K server details are never read")
    }

    func testDestinationsAreNotOfferedWithoutAdvancedRequests() async {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":9,"permissions":32}"#)
        let service = legacyService(http)

        let result = await service.requestDestinations(for: movie)

        XCTAssertEqual(result, .notPermitted)
        XCTAssertEqual(http.sentPaths, ["/api/v1/auth/me"], "No *arr catalog read for a plain requester")
    }

    func testAdvancedRequestsAndManageRequestsBothAllowOptions() {
        XCTAssertTrue(SeerPermission.allowsRequestOptions(8192 | 32))
        XCTAssertTrue(SeerPermission.allowsRequestOptions(16))
        XCTAssertTrue(SeerPermission.allowsRequestOptions(2))
        XCTAssertFalse(SeerPermission.allowsRequestOptions(32 | 1024))
    }

    func testDestinationOptionsRejectProfilesAndFoldersTheServerDoesNotOffer() throws {
        let destination = SeerRequestDestination(
            seerServer: try XCTUnwrap(SeerServerIdentity(baseURL: apiKeyURL)),
            id: 1, name: "Radarr", isDefault: true,
            profiles: [.init(id: 7, name: "1080p+ · prefer French")],
            rootFolders: ["/data/movies"],
            defaultProfileID: 4, defaultRootFolder: "/data/movies", defaultLanguageProfileID: nil
        )

        XCTAssertNil(destination.options(profileID: 99))
        XCTAssertNil(destination.options(profileID: 7, rootFolder: "/elsewhere"))
        let options = try XCTUnwrap(destination.options(profileID: 7))
        XCTAssertEqual(options.serverID, 1)
        XCTAssertEqual(options.profileID, 7)
        XCTAssertEqual(options.rootFolder, "/data/movies", "Unspecified folder uses the server default")
    }

    // MARK: - Sending options

    func testRequestWithOptionsSendsChosenProfileAndSkipsDefaultLookup() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/service/radarr", json: """
        [{"id":1,"isDefault":true,"activeDirectory":"/data/movies","activeProfileId":4}]
        """)
        http.stub(pathSuffix: "/request", json: #"{"id":42,"media":{"tmdbId":8587,"status":2}}"#, status: 201)
        let service = legacyService(http)

        let outcome = await service.request(movie, options: try options(server: apiKeyURL, folder: "/data/french"))

        XCTAssertEqual(outcome, .success(.pending))
        let body = http.lastSent(pathSuffix: "/request")?.json
        XCTAssertEqual(body?["mediaId"] as? Int, 8587)
        XCTAssertEqual(body?["serverId"] as? Int, 1)
        XCTAssertEqual(body?["profileId"] as? Int, 7)
        XCTAssertEqual(body?["rootFolder"] as? String, "/data/french")
        XCTAssertEqual(body?["is4k"] as? Bool, false)
        XCTAssertTrue(http.sentPaths.filter { $0.hasSuffix("/service/radarr") }.isEmpty,
                      "Explicit options replace the default-server lookup")
    }

    func testOptionsFromAnotherSeerServerAreRefusedBeforeAnyRequest() async throws {
        let http = SeerRecordingHTTPClient()
        let service = legacyService(http)

        let outcome = await service.request(
            movie,
            options: try options(server: URL(string: "https://other.example.com")!)
        )

        guard case .failure(.unknown) = outcome else { return XCTFail("Unexpected outcome: \(outcome)") }
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testLegacyMappedUserCannotSendOptions() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = legacyService(http)

        let outcome = await service.request(
            movie,
            identity: .user(id: 9, server: SeerServerIdentity(baseURL: apiKeyURL)),
            options: try options(server: apiKeyURL)
        )

        XCTAssertEqual(outcome, .failure(.noPermission))
        XCTAssertNil(http.lastSent(pathSuffix: "/request"), "Never sent with a quality the user may not choose")
    }

    func testSessionWithoutAdvancedRequestsCannotSendOptions() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)

        let outcome = await service.request(movie, options: try options(server: sessionURL))

        XCTAssertEqual(outcome, .failure(.noPermission))
        XCTAssertEqual(http.sentPaths, ["/api/v1/auth/me"])
    }

    func testSessionWithAdvancedRequestsSendsOptions() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":42,"media":{"tmdbId":8587,"status":2}}"#, status: 201)
        let service = try sessionService(http)

        let outcome = await service.request(movie, options: try options(server: sessionURL))

        XCTAssertEqual(outcome, .success(.pending))
        let body = http.lastSent(pathSuffix: "/request")?.json
        XCTAssertEqual(body?["serverId"] as? Int, 1)
        XCTAssertEqual(body?["profileId"] as? Int, 7)
    }

    func testSessionRequestWithoutOptionsStillOmitsServerFields() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":42}"#, status: 201)
        let service = try sessionService(http)
        // Saved defaults skip the first-request introduction picker, which nothing here answers.
        try service.setRequestDefaults(
            .init(), connectionID: try XCTUnwrap(service.profileConnections.defaultID),
            isTV: false, expectedRevision: service.connectionRevision
        )

        _ = await service.request(movie)

        let body = http.lastSent(pathSuffix: "/request")?.json
        XCTAssertNil(body?["serverId"])
        XCTAssertNil(body?["profileId"])
        XCTAssertNil(body?["rootFolder"])
    }

    // MARK: - Fixtures

    private func options(server: URL, folder: String? = nil) throws -> SeerRequestOptions {
        SeerRequestOptions(
            seerServer: try XCTUnwrap(SeerServerIdentity(baseURL: server)),
            serverID: 1,
            profileID: 7,
            rootFolder: folder
        )
    }

    private func legacyService(_ http: SeerRecordingHTTPClient) -> SeerService {
        SeerService(
            connectionStore: InMemorySeerConnectionStore(connection: SeerConnection(baseURL: apiKeyURL, apiKey: "KEY")),
            http: http
        )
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
        return service
    }
}

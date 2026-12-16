import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import SeerService

@MainActor
final class ArrUpgradeSearchTests: XCTestCase {
    private let movieRoute = "/api/v3/movie"
    private let seriesRoute = "/api/v3/series"
    private let episodeRoute = "/api/v3/episode"
    private let commandRoute = "/api/v3/command"
    private let address = "https://manager.example.test/proxy"
    private let fakeKey = "fixture-key"
    private let movie = #"{"id":47,"tmdbId":113,"hasFile":true,"qualityProfileId":7}"#
    private let episode = #"{"id":51,"seriesId":20,"tvdbId":300,"seasonNumber":1,"episodeNumber":2,"hasFile":true}"#
    private let movieTarget: ArrUpgradeSearch.Target = .movie(tmdbID: 113)
    private let episodeTarget: ArrUpgradeSearch.Target = .episode(seriesTVDBID: 200, episodeTVDBID: 300, season: 1, number: 2)

    func testRadarrPostsOnlyResolvedMovieID() async throws {
        let http = recorder()
        http.stub(pathSuffix: movieRoute, json: "[\(movie)]")
        try await client(http).submit(movieTarget, authorize: {})

        XCTAssertEqual(http.sentPaths, [movieRoute, commandRoute])
        let lookup = try XCTUnwrap(http.lastSent(pathSuffix: movieRoute))
        XCTAssertEqual(lookup.queryItems, [URLQueryItem(name: "tmdbId", value: "113")])
        try assertCommand(http, name: "MoviesSearch", idsKey: "movieIds", id: 47)
    }

    func testSonarrPostsOnlyExactOwnedEpisodeID() async throws {
        let http = sonarrRecorder(episodes: "[\(episode)]")
        try await client(http).submit(episodeTarget, authorize: {})

        XCTAssertEqual(http.sentPaths, [seriesRoute, episodeRoute, commandRoute])
        XCTAssertEqual(http.lastSent(pathSuffix: seriesRoute)?.queryItems, [URLQueryItem(name: "tvdbId", value: "200")])
        XCTAssertEqual(http.lastSent(pathSuffix: episodeRoute)?.queryItems, [URLQueryItem(name: "seriesId", value: "20")])
        try assertCommand(http, name: "EpisodeSearch", idsKey: "episodeIds", id: 51)
    }

    func testSonarrPostsSeriesSearchWithoutEpisodeLookup() async throws {
        let http = recorder()
        http.stub(pathSuffix: seriesRoute, json: seriesJSON)
        try await client(http).submit(.series(tvdbID: 200, scope: .allSeasons), authorize: {})

        XCTAssertEqual(http.sentPaths, [seriesRoute, commandRoute])
        XCTAssertEqual(http.lastSent(pathSuffix: seriesRoute)?.queryItems, [URLQueryItem(name: "tvdbId", value: "200")])
        let body = try XCTUnwrap(http.lastSent(pathSuffix: commandRoute)?.json)
        XCTAssertEqual(Set(body.keys), Set(["name", "seriesId"]))
        XCTAssertEqual(body["name"] as? String, "SeriesSearch")
        XCTAssertEqual(body["seriesId"] as? Int, 20)
    }

    func testSonarrPostsSeasonSearchForOneSeason() async throws {
        let http = recorder()
        http.stub(pathSuffix: seriesRoute, json: seriesJSON)
        try await client(http).submit(.series(tvdbID: 200, scope: .season(2)), authorize: {})

        XCTAssertEqual(http.sentPaths, [seriesRoute, commandRoute])
        let command = try XCTUnwrap(http.lastSent(pathSuffix: commandRoute))
        XCTAssertEqual(command.method, .post)
        let body = try XCTUnwrap(command.json)
        XCTAssertEqual(Set(body.keys), Set(["name", "seriesId", "seasonNumber"]))
        XCTAssertEqual(body["name"] as? String, "SeasonSearch")
        XCTAssertEqual(body["seriesId"] as? Int, 20)
        XCTAssertEqual(body["seasonNumber"] as? Int, 2)
    }

    func testSeriesSearchRejectsWrongDuplicateEmptyOrUnknownSeason() async throws {
        let cases: [(String, ArrUpgradeSearch.Target)] = [
            ("[]", .series(tvdbID: 200, scope: .allSeasons)),
            (#"[{"id":20,"tvdbId":201}]"#, .series(tvdbID: 200, scope: .allSeasons)),
            ("[\(seriesJSON.dropFirst().dropLast()),\(seriesJSON.dropFirst().dropLast())]", .series(tvdbID: 200, scope: .allSeasons)),
            (#"[{"id":20,"tvdbId":200,"statistics":{"episodeFileCount":0}}]"#, .series(tvdbID: 200, scope: .allSeasons)),
            (seriesJSON, .series(tvdbID: 200, scope: .season(9))),
            (seriesJSON, .series(tvdbID: 200, scope: .season(3))),
            (seriesJSON, .series(tvdbID: 200, scope: .season(-1))),
            (seriesJSON, .series(tvdbID: 0, scope: .allSeasons)),
        ]
        for (payload, target) in cases {
            let http = recorder()
            http.stub(pathSuffix: seriesRoute, json: payload)
            await expect(.noExactMatch) { try await self.client(http).submit(target, authorize: {}) }
            XCTAssertFalse(http.sentPaths.contains(commandRoute))
        }
    }

    func testRadarrRejectsMissingDuplicateWrongOrFilelessMovie() async throws {
        for payload in ["[]", "[\(movie),\(movie)]", "[\(movie.replacingOccurrences(of: "113", with: "114"))]",
                        "[\(movie.replacingOccurrences(of: "true", with: "false"))]"] {
            let http = recorder()
            http.stub(pathSuffix: movieRoute, json: payload)
            await expect(.noExactMatch) { try await self.client(http).submit(self.movieTarget, authorize: {}) }
            XCTAssertEqual(http.sentPaths, [movieRoute])
        }
    }

    func testSonarrRejectsWrongSeriesEpisodeCoordinatesOrMissingFile() async throws {
        for payload in ["[]", "[\(episode),\(episode)]", "[\(episode.replacingOccurrences(of: "\"seriesId\":20", with: "\"seriesId\":21"))]",
                        "[\(episode.replacingOccurrences(of: "300", with: "301"))]", "[\(episode.replacingOccurrences(of: "\"episodeNumber\":2", with: "\"episodeNumber\":3"))]",
                        "[\(episode.replacingOccurrences(of: "true", with: "false"))]"] {
            let http = sonarrRecorder(episodes: payload)
            await expect(.noExactMatch) { try await self.client(http).submit(self.episodeTarget, authorize: {}) }
            XCTAssertEqual(http.sentPaths, [seriesRoute, episodeRoute])
        }
        let wrongSeries = sonarrRecorder(episodes: "[\(episode)]")
        wrongSeries.stub(pathSuffix: seriesRoute, json: #"[{"id":20,"tvdbId":201}]"#)
        await expect(.noExactMatch) { try await self.client(wrongSeries).submit(self.episodeTarget, authorize: {}) }
        XCTAssertEqual(wrongSeries.sentPaths, [seriesRoute])
    }

    func testAuthorizationIsRecheckedBeforePost() async throws {
        let http = recorder()
        http.stub(pathSuffix: movieRoute, json: "[\(movie)]")
        var checks = 0
        await expect(.cancelled) {
            try await self.client(http).submit(self.movieTarget) {
                checks += 1
                if checks == 2 { throw ArrUpgradeFailure.cancelled }
            }
        }
        XCTAssertEqual(http.sentPaths, [movieRoute])
    }

    func testUnauthorizedCallerSendsNothingAndInvalidKeyCannotBeSaved() async throws {
        let http = recorder()
        await expect(.unauthorized) {
            try await self.client(http).submit(self.movieTarget) { throw ArrUpgradeFailure.unauthorized }
        }
        XCTAssertEqual(http.sentPaths, [])
        XCTAssertThrowsError(try ArrUpgradeCredential(address: address, apiKey: "bad\r\nheader"))
        XCTAssertThrowsError(try ArrUpgradeCredential(address: "https://user:pass@manager.example.test", apiKey: fakeKey))
        XCTAssertThrowsError(try ArrUpgradeCredential(address: "https://manager.example.test?apiKey=test", apiKey: fakeKey))
    }

    func testLookupDenialDoesNotDispatchAndUncertainCommandIsNotRetried() async throws {
        let denied = recorder()
        denied.stub(pathSuffix: movieRoute, json: "{}", status: 403)
        await expect(.rejected) { try await self.client(denied).submit(self.movieTarget, authorize: {}) }
        XCTAssertEqual(denied.sentPaths, [movieRoute])

        for (status, body, expected): (Int, String, ArrUpgradeFailure) in [(403, "{}", .rejected), (302, "{}", .commandUnconfirmed),
                                                    (500, "{}", .commandUnconfirmed), (201, "{}", .commandUnconfirmed)] {
            let http = recorder()
            http.stub(pathSuffix: movieRoute, json: "[\(movie)]")
            http.stub(pathSuffix: commandRoute, json: body, status: status)
            await expect(expected) { try await self.client(http).submit(self.movieTarget, authorize: {}) }
            XCTAssertEqual(http.sentPaths, [movieRoute, commandRoute])
        }
    }

    /// Season 3 exists in Sonarr but has no files; season 2 has files.
    private var seriesJSON: String {
        #"[{"id":20,"tvdbId":200,"statistics":{"episodeFileCount":12},"seasons":[{"seasonNumber":1,"statistics":{"episodeFileCount":10}},{"seasonNumber":2,"statistics":{"episodeFileCount":2}},{"seasonNumber":3,"statistics":{"episodeFileCount":0}}]}]"#
    }

    private func expect(_ failure: ArrUpgradeFailure, _ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("Expected \(failure)")
        } catch {
            XCTAssertEqual(error as? ArrUpgradeFailure, failure)
        }
    }

    private func client(_ http: SeerRecordingHTTPClient) throws -> ArrUpgradeSearch {
        try ArrUpgradeSearch(credential: ArrUpgradeCredential(address: address, apiKey: fakeKey), http: http)
    }

    private func recorder() -> SeerRecordingHTTPClient {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: commandRoute, json: #"{"id":99}"#, status: 201)
        return http
    }

    private func sonarrRecorder(episodes: String) -> SeerRecordingHTTPClient {
        let http = recorder()
        http.stub(pathSuffix: seriesRoute, json: #"[{"id":20,"tvdbId":200}]"#)
        http.stub(pathSuffix: episodeRoute, json: episodes)
        return http
    }

    private func assertCommand(_ http: SeerRecordingHTTPClient, name: String, idsKey: String, id: Int) throws {
        let command = try XCTUnwrap(http.lastSent(pathSuffix: commandRoute))
        XCTAssertEqual(command.method, .post)
        XCTAssertEqual(command.queryItems, [])
        let body = try XCTUnwrap(command.json)
        XCTAssertEqual(Set(body.keys), Set(["name", idsKey]))
        XCTAssertEqual(body["name"] as? String, name)
        XCTAssertEqual(body[idsKey] as? [Int], [id])
        for request in http.sent {
            XCTAssertEqual(request.baseURL.absoluteString, address)
            XCTAssertEqual(request.headers["X-Api-Key"], fakeKey)
            XCTAssertNil(request.headers["X-API-User"])
            XCTAssertEqual(request.redirectPolicy, .doNotFollow)
            XCTAssertFalse(request.allowsAutomaticAddressRetry)
        }
    }
}

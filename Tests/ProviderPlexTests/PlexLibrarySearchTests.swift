import CoreModels
import Foundation
import XCTest
@testable import ProviderPlex

final class PlexLibrarySearchTests: XCTestCase {
    private func provider(_ http: StubHTTPClient) -> PlexProvider {
        PlexProvider(session: UserSession(
            server: MediaServer(id: "plex", name: "Plex", baseURL: URL(string: "https://plex.test")!, provider: .plex),
            userID: "user", userName: "User", deviceID: "device", accessToken: "test"
        ), http: http)
    }

    private func values(_ name: String, _ query: [URLQueryItem]?) -> [String] {
        (query ?? []).filter { $0.name == name }.compactMap(\.value)
    }

    func testUnwatchedAnimatedSciFiIn4KRequiresEveryGenre() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/genre", json: """
        {"MediaContainer":{"Directory":[{"key":"5","title":"Animation"},{"key":"7","title":"Science Fiction"},
          {"key":"9","title":"Sci-Fi"},{"key":"11","title":"Drama"}]}}
        """)
        http.stub(pathSuffix: "/library/sections/1/all", json: """
        {"MediaContainer":{"totalSize":4,"Metadata":[
          {"ratingKey":"1","type":"movie","title":"Fits","duration":5400000,"originallyAvailableAt":"2008-06-26"},
          {"ratingKey":"2","type":"movie","title":"Too long","duration":9000000,"originallyAvailableAt":"2008-06-26"}
        ]}}
        """)
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(
                genres: [.animation, .scienceFiction], released: MediaSearchFilters.years(2008...2009),
                isForKids: false, maximumRuntimeMinutes: 120, isUnwatched: true, is4K: true
            ), in: "1", kind: .movie, page: .init(limit: 2)
        )
        XCTAssertEqual(page.items.map(\.title), ["Fits"])
        XCTAssertEqual(page.nextStartIndex, 2)
        let query = http.queryItems(forPathSuffix: "/library/sections/1/all")
        XCTAssertEqual(values("genre", query), ["5", "7,9"])
        XCTAssertEqual(values("resolution", query), ["4k"])
        XCTAssertEqual(values("unwatched", query), ["1"])
        XCTAssertEqual(values("year", query), ["2008,2009"])
    }

    func testExcludedGenresAndLowRatingsAreLeftOut() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/genre", json: #"{"MediaContainer":{"Directory":[{"key":"5","title":"Animation"},{"key":"11","title":"Drama"}]}}"#)
        http.stub(pathSuffix: "/library/sections/1/all", json: """
        {"MediaContainer":{"totalSize":3,"Metadata":[
          {"ratingKey":"1","type":"movie","title":"Good","audienceRating":8.4,"audienceRatingImage":"themoviedb://image.rating"},
          {"ratingKey":"2","type":"movie","title":"Poor","audienceRating":5.1,"audienceRatingImage":"themoviedb://image.rating"},
          {"ratingKey":"3","type":"movie","title":"Unrated"}
        ]}}
        """)
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(excludedGenres: [.animation, .western], stars: 4...5), in: "1", kind: .movie, page: .init()
        )
        XCTAssertEqual(page.items.map(\.title), ["Good"])
        let query = http.queryItems(forPathSuffix: "/library/sections/1/all")
        XCTAssertEqual(values("genre!", query), ["5"], "A genre the library doesn't have needs no excluding")
        XCTAssertEqual(values("genre", query), [])
    }

    func testAMissingGenreOrPersonFindsNothingInsteadOfTheWholeLibrary() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/genre", json: #"{"MediaContainer":{"Directory":[{"key":"11","title":"Drama"}]}}"#)
        http.stub(pathSuffix: "/hubs/search", json: """
        {"MediaContainer":{"Hub":[{"type":"actor","Directory":[{"type":"tag","id":4,"tag":"Robert De Niro Sr."}]}]}}
        """)
        for filters in [MediaSearchFilters(genres: [.western]),
                        MediaSearchFilters(people: [.init(tmdbID: 380, name: "Robert De Niro")])] {
            let page = try await provider(http).libraryItems(matching: filters, in: "1", kind: .movie, page: .init())
            XCTAssertTrue(page.items.isEmpty)
        }
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/all") })
    }

    func testPersonUsesTheServersTagForTheRequestedRole() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/hubs/search", json: """
        {"MediaContainer":{"Hub":[{"type":"actor","Directory":[{"type":"tag","id":4,"tag":"Robert De Niro"}]},
          {"type":"director","Directory":[{"type":"tag","id":8,"tag":"Robert De Niro"}]}]}}
        """)
        http.stub(pathSuffix: "/library/sections/1/all", json: #"{"MediaContainer":{"totalSize":0}}"#)
        _ = try await provider(http).libraryItems(
            matching: MediaSearchFilters(people: [.init(tmdbID: 380, name: "Robert De Niro", role: .director)]),
            in: "1", kind: .movie, page: .init()
        )
        let query = http.queryItems(forPathSuffix: "/library/sections/1/all")
        XCTAssertEqual(values("director", query), ["8"])
        XCTAssertEqual(values("actor", query), [])
    }

    func testWatchedInProgressAnyGenresAndWriterCredits() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/genre", json: """
        {"MediaContainer":{"Directory":[{"key":"1","title":"Action"},{"key":"3","title":"Comedy"},{"key":"7","title":"Drama"}]}}
        """)
        http.stub(pathSuffix: "/hubs/search", json: """
        {"MediaContainer":{"Hub":[{"type":"writer","Directory":[{"type":"tag","id":12,"tag":"Aaron Sorkin"}]}]}}
        """)
        http.stub(pathSuffix: "/library/sections/1/all", json: #"{"MediaContainer":{"totalSize":0}}"#)

        _ = try await provider(http).libraryItems(
            matching: MediaSearchFilters(
                genres: [.action], anyGenres: [.comedy, .drama],
                people: [.init(tmdbID: 13520, name: "Aaron Sorkin", role: .writer)],
                watchState: .watched
            ), in: "1", kind: .movie, page: .init()
        )
        let watchedQuery = http.queryItems(forPathSuffix: "/library/sections/1/all")
        XCTAssertEqual(values("genre", watchedQuery), ["1", "3,7"])
        XCTAssertEqual(values("writer", watchedQuery), ["12"])
        XCTAssertEqual(values("unwatched", watchedQuery), ["0"])

        _ = try await provider(http).libraryItems(
            matching: MediaSearchFilters(watchState: .inProgress), in: "1", kind: .movie, page: .init()
        )
        let progressQuery = http.queryItems(forPathSuffix: "/library/sections/1/all")
        XCTAssertEqual(values("inProgress", progressQuery), ["1"])
    }

    func testMultiGenreAnyMatchIsNotDroppedWhenPlexTruncatesGenres() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/genre", json: """
        {"MediaContainer":{"Directory":[{"key":"3","title":"Comedy"},{"key":"7","title":"Drama"}]}}
        """)
        http.stub(pathSuffix: "/library/sections/1/all", json: """
        {"MediaContainer":{"totalSize":1,"Metadata":[
          {"ratingKey":"1","type":"movie","title":"Truncated Genre List","Genre":[{"tag":"Action"}]}
        ]}}
        """)
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(anyGenres: [.comedy, .drama]),
            in: "1", kind: .movie, page: .init()
        )
        XCTAssertEqual(page.items.map(\.title), ["Truncated Genre List"])
        let query = http.queryItems(forPathSuffix: "/library/sections/1/all")
        XCTAssertEqual(values("genre", query), ["3,7"])
    }

    func testAServerWithoutPersonLookupSaysSoInsteadOfFindingNothing() async {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/hubs/search", json: "{}", status: 404)
        do {
            _ = try await provider(http).libraryItems(
                matching: MediaSearchFilters(people: [.init(tmdbID: 380, name: "Robert De Niro")]),
                in: "1", kind: .movie, page: .init()
            )
            XCTFail("An unanswered person filter is not an empty library")
        } catch { XCTAssertEqual(error as? MediaSearchFilterError, .unsupportedFilter) }
    }
}

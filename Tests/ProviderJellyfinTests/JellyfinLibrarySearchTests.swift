import CoreModels
import Foundation
import XCTest
@testable import ProviderJellyfin

final class JellyfinLibrarySearchTests: XCTestCase {
    private let empty = #"{"Items":[],"TotalRecordCount":0}"#

    private func provider(
        _ http: StubHTTPClient, kind: ProviderKind = .jellyfin, history: TrackerWatchHistory? = nil
    ) -> JellyfinProvider {
        JellyfinProvider(session: UserSession(
            server: MediaServer(id: "server", name: "Server", baseURL: URL(string: "https://jellyfin.test")!, provider: kind),
            userID: "user", userName: "User", deviceID: "device", accessToken: "test"
        ), trackerWatchHistory: history, http: http)
    }

    private func value(_ name: String, in query: [URLQueryItem]?) -> String? {
        query?.first { $0.name == name }?.value
    }

    func testUnwatchedKidsMoviesIn4KIsOneServerQuery() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Items", json: """
        {"Items":[
          {"Id":"1","Name":"Match","Type":"Movie","Genres":["Family","Animation"],"OfficialRating":"PG"},
          {"Id":"2","Name":"Not animated","Type":"Movie","Genres":["Family"],"OfficialRating":"G"},
          {"Id":"3","Name":"Unrated","Type":"Movie","Genres":["Family","Animation"]}
        ],"TotalRecordCount":9}
        """)
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(genres: [.animation], isForKids: true, isUnwatched: true, is4K: true, order: .topRated),
            in: "movies", kind: .movie, page: .init(limit: 3)
        )
        XCTAssertEqual(page.items.map(\.title), ["Match"], "The server matches any genre; every requested one is needed")
        XCTAssertEqual(page.nextStartIndex, 3, "Paging counts server records, not the ones that passed")
        XCTAssertEqual(http.sentPaths.count, 1)
        let query = http.queryItems(forPathSuffix: "/Items")
        for (name, expected) in [("Is4K", "true"), ("IsPlayed", "false"), ("MaxOfficialRating", "PG"),
                                 ("HasOfficialRating", "true"), ("Genres", "Animation"), ("ParentId", "movies"),
                                 ("SortBy", "CommunityRating"), ("SortOrder", "Descending")] {
            XCTAssertTrue(value(name, in: query)?.hasPrefix(expected) == true, "\(name) = \(value(name, in: query) ?? "nil")")
        }
    }

    func testExcludedGenresAndLowRatingsAreLeftOut() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Items", json: """
        {"Items":[
          {"Id":"1","Name":"Good","Type":"Movie","Genres":["Drama"],"CommunityRating":8.4},
          {"Id":"2","Name":"Poor","Type":"Movie","Genres":["Drama"],"CommunityRating":5.1},
          {"Id":"3","Name":"Animated","Type":"Movie","Genres":["Drama","animation"],"CommunityRating":9}
        ],"TotalRecordCount":3}
        """)
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(excludedGenres: [.animation], stars: 4...5), in: "movies", kind: .movie, page: .init()
        )
        XCTAssertEqual(page.items.map(\.title), ["Good"])
        XCTAssertEqual(value("MinCommunityRating", in: http.queryItems(forPathSuffix: "/Items")), "7.0")
    }

    func testLowStarsAndAgeRatings() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Items", json: """
        {"Items":[
          {"Id":"1","Name":"Fits","Type":"Movie","CommunityRating":5.9,"OfficialRating":"PG-13"},
          {"Id":"2","Name":"Too good","Type":"Movie","CommunityRating":6,"OfficialRating":"PG"},
          {"Id":"3","Name":"Too strong","Type":"Movie","CommunityRating":5,"OfficialRating":"R"},
          {"Id":"4","Name":"Unrated","Type":"Movie","OfficialRating":"PG"}
        ],"TotalRecordCount":4}
        """)
        let mild = try await provider(http).libraryItems(
            matching: MediaSearchFilters(stars: 1...2, ageRatings: .g ... .pg13), in: "movies", kind: .movie, page: .init()
        )
        XCTAssertEqual(mild.items.map(\.title), ["Fits"])
        XCTAssertEqual(value("OfficialRatings", in: http.queryItems(forPathSuffix: "/Items")), "G|PG|PG-13")
    }

    func testPersonAndDecadeCheckTheCreditedRole() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Items", json: """
        {"Items":[
          {"Id":"1","Name":"Acted","Type":"Movie","People":[{"Id":"p","Name":"Robert De Niro","Type":"Actor"}]},
          {"Id":"2","Name":"Produced","Type":"Movie","People":[{"Id":"p","Name":"Robert De Niro","Type":"Producer"}]}
        ],"TotalRecordCount":2}
        """)
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(
                released: MediaSearchFilters.years(1990...1992), people: [.init(tmdbID: 380, name: "Robert De Niro")]
            ), in: "movies", kind: .movie, page: .init()
        )
        XCTAssertEqual(page.items.map(\.title), ["Acted"])
        XCTAssertNil(page.nextStartIndex)
        let query = http.queryItems(forPathSuffix: "/Items")
        XCTAssertEqual(value("Person", in: query), "Robert De Niro")
        XCTAssertEqual(value("Years", in: query), "1990,1991,1992")
        XCTAssertNil(value("IsPlayed", in: query))
    }

    func testAnUnknownStudioFindsNothingInsteadOfTheWholeLibrary() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Studios", json: empty)
        http.stub(pathSuffix: "/Items", json: empty)
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(studio: .init(tmdbIDs: [3], name: "Pixar")),
            in: "11111111111111111111111111111111", kind: .movie, page: .init()
        )
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/Items") })
    }

    func testFiltersTheServerCannotApplyNeverReachIt() async {
        let http = StubHTTPClient()
        let cases: [(ProviderKind, MediaSearchFilters, MediaItemKind)] = [
            (.jellyfin, .init(topicKeywordIDs: [270]), .movie), (.jellyfin, .init(newWithinDays: 30), .movie),
            (.jellyfin, .init(is4K: true), .series), (.emby, .init(is4K: true), .movie)
        ]
        for (server, filters, kind) in cases {
            do {
                _ = try await provider(http, kind: server).libraryItems(matching: filters, in: "x", kind: kind, page: .init())
                XCTFail("\(server) must not silently drop a filter")
            } catch { XCTAssertEqual(error as? MediaSearchFilterError, .unsupportedFilter) }
        }
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testWatchedInProgressAnyGenresAndWriterCredits() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Items", json: """
        {"Items":[
          {"Id":"1","Name":"Comedy Written","Type":"Movie","Genres":["Comedy"],"UserData":{"Played":true},"People":[{"Id":"w","Name":"Aaron Sorkin","Type":"Writer"}]},
          {"Id":"2","Name":"Drama Only","Type":"Movie","Genres":["Drama"],"UserData":{"Played":false,"PlaybackPositionTicks":6000000000},"People":[{"Id":"w","Name":"Aaron Sorkin","Type":"Director"}]}
        ],"TotalRecordCount":2}
        """)
        let watched = try await provider(http).libraryItems(
            matching: MediaSearchFilters(anyGenres: [.comedy, .drama], people: [.init(tmdbID: 13520, name: "Aaron Sorkin", role: .writer)], watchState: .watched),
            in: "movies", kind: .movie, page: .init()
        )
        XCTAssertEqual(watched.items.map(\.title), ["Comedy Written"])
        let watchedQuery = http.queryItems(forPathSuffix: "/Items")
        XCTAssertEqual(value("IsPlayed", in: watchedQuery), "true")
        XCTAssertEqual(value("Genres", in: watchedQuery), "Comedy|Drama")

        let inProgress = try await provider(http).libraryItems(
            matching: MediaSearchFilters(watchState: .inProgress),
            in: "movies", kind: .movie, page: .init()
        )
        XCTAssertEqual(inProgress.items.map(\.title), ["Drama Only"])
        XCTAssertEqual(value("Filters", in: http.queryItems(forPathSuffix: "/Items")), "IsResumable")
    }

    func testInProgressSeriesRequestsChildCountAndCreatorMatchesWriter() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Items", json: """
        {"Items":[
          {"Id":"1","Name":"Half Watched","Type":"Series","ChildCount":10,"UserData":{"Played":false,"UnplayedItemCount":6},"People":[{"Id":"c","Name":"Vince Gilligan","Type":"Creator"}]},
          {"Id":"2","Name":"Unwatched","Type":"Series","ChildCount":10,"UserData":{"Played":false,"UnplayedItemCount":10},"People":[{"Id":"c","Name":"Vince Gilligan","Type":"Creator"}]},
          {"Id":"3","Name":"Finished","Type":"Series","ChildCount":10,"UserData":{"Played":true,"UnplayedItemCount":0},"People":[{"Id":"c","Name":"Vince Gilligan","Type":"Creator"}]}
        ],"TotalRecordCount":3}
        """)
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(
                people: [.init(tmdbID: 66633, name: "Vince Gilligan", role: .writer)],
                watchState: .inProgress
            ),
            in: "shows", kind: .series, page: .init()
        )
        XCTAssertEqual(page.items.map(\.title), ["Half Watched"])
        let query = http.queryItems(forPathSuffix: "/Items")
        XCTAssertEqual(value("IsPlayed", in: query), "false")
        XCTAssertNil(value("Filters", in: query))
        XCTAssertTrue(value("Fields", in: query)?.contains("ChildCount") == true)
    }

    func testNotOwnedAsksNoServer() async throws {
        let http = StubHTTPClient()
        let page = try await provider(http).libraryItems(
            matching: MediaSearchFilters(ownership: .notOwned), in: "movies", kind: .movie, page: .init()
        )
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertTrue(http.sentPaths.isEmpty)
        XCTAssertEqual(MediaSearchFilters().ownership, .any)
    }
}

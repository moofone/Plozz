import CoreModels
import Foundation
import XCTest
@testable import MetadataKit

final class TMDbSearchDiscoveryTests: XCTestCase {
    /// 2026-05-23
    private let now = Date(timeIntervalSince1970: 1_779_494_400)
    private let director = 525

    private func provider(_ fixture: TMDbTVDBDiscoveryFixture) -> TMDbDiscoveryProvider {
        TMDbDiscoveryProvider(access: .directToken("fixture"), http: fixture.http)
    }

    private static func page(_ results: String = "", totalPages: Int = 2) -> TMDbTVDBDiscoveryFixture.Reply {
        .init(json: #"{"page":1,"total_pages":\#(totalPages),"results":[\#(results)]}"#)
    }

    private func query(
        _ filters: MediaSearchFilters, kind: MediaItemKind
    ) async throws -> [String: String] {
        let fixture = TMDbTVDBDiscoveryFixture { _, _ in Self.page() }
        _ = try await provider(fixture).search(filters, kind: kind, now: now)
        let requests = await fixture.recorded()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url!.path, kind == .movie ? "/3/discover/movie" : "/3/discover/tv")
        return TMDbTVDBDiscoveryFixture.query(requests[0])
    }

    func testTopRatedDocumentariesOfAYearAskForBothCatalogsWithAVoteFloor() async throws {
        let filters = MediaSearchFilters(
            genres: [.documentary], released: MediaSearchFilters.years(2025...2025), order: .topRated
        )
        let movie = try await query(filters, kind: .movie), tv = try await query(filters, kind: .series)
        XCTAssertEqual(movie["with_genres"], "99")
        XCTAssertEqual(movie["primary_release_date.gte"], "2025-01-01")
        XCTAssertEqual(movie["primary_release_date.lte"], "2025-12-31")
        XCTAssertEqual(movie["sort_by"], "vote_average.desc")
        XCTAssertEqual(movie["vote_count.gte"], "50")
        XCTAssertEqual(movie["without_keywords"], "50244", "Making-of featurettes are not what was asked for")
        XCTAssertEqual(tv["first_air_date.gte"], "2025-01-01")
        XCTAssertEqual(tv["first_air_date.lte"], "2025-12-31")
        XCTAssertEqual(tv["vote_count.gte"], "20")
    }

    func testMinimumRatingNeedsVotesAndExcludedGenresAreLeftOut() async throws {
        let filters = MediaSearchFilters(excludedGenres: [.animation, .reality], stars: 4...5, isForKids: true)
        let movie = try await query(filters, kind: .movie), tv = try await query(filters, kind: .series)
        XCTAssertEqual(movie["vote_average.gte"], "7.0")
        XCTAssertEqual(movie["vote_count.gte"], "50", "One perfect vote is not a rating")
        XCTAssertEqual(movie["without_genres"], "16")
        XCTAssertEqual(tv["vote_count.gte"], "20")
        XCTAssertEqual(tv["without_genres"], "16,10763,10764,10767")
        let provider = provider(TMDbTVDBDiscoveryFixture { _, _ in Self.page() })
        do {
            _ = try await provider.search(.init(excludedGenres: [.horror]), kind: .series, now: now)
            XCTFail("TMDb has no horror genre for television")
        } catch { XCTAssertEqual(error as? MediaSearchFilterError, .unsupportedFilter) }
    }

    func testExclusionsAgeRatingsAndLowStars() async throws {
        let filters = MediaSearchFilters(
            genres: [.documentary], exclusions: [
                .studio(.init(tmdbIDs: [420], name: "Marvel")), .topic(.init(keywordIDs: [12377], name: "zombies"))
            ], stars: 1...2, ageRatings: .pg ... .pg13, order: .oldest
        )
        let movie = try await query(filters, kind: .movie)
        XCTAssertEqual(movie["without_companies"], "420")
        XCTAssertEqual(movie["without_keywords"], "12377,50244")
        XCTAssertNil(movie["vote_average.gte"])
        XCTAssertEqual(movie["vote_average.lte"], "5.999")
        XCTAssertEqual(movie["certification.gte"], "PG")
        XCTAssertEqual(movie["certification.lte"], "PG-13")
        XCTAssertEqual(movie["sort_by"], "primary_release_date.asc")
    }

    func testAnExcludedPersonsTitlesAreLeftOut() async throws {
        let snatch = MediaSearchFilters.Title(tmdbID: 107, name: "Snatch", kind: .movie)
        let fixture = TMDbTVDBDiscoveryFixture { request, _ in
            request.url!.path.contains("/person/500/")
                ? .init(json: #"{"cast":[{"id":1,"title":"Acted"}],"crew":[{"id":2,"title":"Directed","job":"Director"},{"id":3,"title":"Produced","job":"Producer"}]}"#)
                : Self.page(#"{"id":1,"title":"Acted"},{"id":2,"title":"Directed"},{"id":3,"title":"Produced"},{"id":4,"title":"Other"}"#)
        }
        let cruise = MediaSearchFilters.Exclusion.person(.init(tmdbID: 500, name: "Tom Cruise"))
        for title in [nil, snatch] {
            let page = try await provider(fixture).search(.init(exclusions: [cruise], similarTo: title), kind: .movie, now: now)
            XCTAssertEqual(page.items.map(\.title), ["Produced", "Other"])
        }

        let writerFixture = TMDbTVDBDiscoveryFixture { request, _ in
            request.url!.path.contains("/person/501/")
                ? .init(json: #"{"cast":[],"crew":[{"id":1,"title":"Written","job":"Screenplay"},{"id":2,"title":"Produced","job":"Producer"}]}"#)
                : Self.page(#"{"id":1,"title":"Written"},{"id":2,"title":"Produced"}"#)
        }
        let sorkin = MediaSearchFilters.Exclusion.person(.init(tmdbID: 501, name: "Aaron Sorkin"))
        let writerPage = try await provider(writerFixture).search(.init(exclusions: [sorkin]), kind: .movie, now: now)
        XCTAssertEqual(writerPage.items.map(\.title), ["Produced"])
    }

    func testTitlesLikeAnotherAreFilteredHere() async throws {
        let snatch = MediaSearchFilters.Title(tmdbID: 107, name: "Snatch", year: 2000, kind: .movie)
        let fixture = TMDbTVDBDiscoveryFixture { request, _ in
            guard TMDbTVDBDiscoveryFixture.query(request)["page"] == "1" else { return .init(json: #"{"page":2,"total_pages":1,"results":[]}"#) }
            return Self.page(#"""
            {"id":1,"title":"The Gentlemen","release_date":"2020-01-01","genre_ids":[35,80],"vote_count":900,"vote_average":7.7,"original_language":"en"},
            {"id":107,"title":"Snatch","release_date":"2000-09-01","genre_ids":[35,80],"vote_count":900,"vote_average":8},
            {"id":2,"title":"RocknRolla","release_date":"2008-09-04","genre_ids":[35,80],"vote_count":900,"vote_average":7.9,"original_language":"en"},
            {"id":3,"title":"Unleashed","release_date":"2005-02-02","genre_ids":[28],"vote_count":900,"vote_average":6.8,"original_language":"en"}
            """#)
        }
        func titles(_ filters: MediaSearchFilters, kind: MediaItemKind = .movie) async throws -> [String] {
            try await provider(fixture).search(filters, kind: kind, now: now).items.map(\.title)
        }
        let closest = try await titles(.init(similarTo: snatch, order: .closest))
        XCTAssertEqual(closest, ["The Gentlemen", "RocknRolla", "Unleashed"], "In TMDb's order, without the title itself")
        let paths = await fixture.recorded().map { $0.url!.path }
        XCTAssertEqual(paths, Array(repeating: "/3/movie/107/recommendations", count: 3))
        let comedies = try await titles(.init(genres: [.comedy], similarTo: snatch, order: .topRated))
        XCTAssertEqual(comedies, ["RocknRolla", "The Gentlemen"])
        let recent = try await titles(.init(released: MediaSearchFilters.years(2006...2020), similarTo: snatch, order: .newest))
        XCTAssertEqual(recent, ["The Gentlemen", "RocknRolla"])
        let shows = try await titles(.init(similarTo: snatch), kind: .series)
        XCTAssertEqual(shows, [])
    }

    func testEveryPartNarrowsTheSearch() async throws {
        let movie = try await query(MediaSearchFilters(
            genres: [.romance, .comedy], people: [.init(tmdbID: 380, name: "Robert De Niro"), .init(tmdbID: 31, name: "Tom Hanks")],
            topicKeywordIDs: [9902, 270], minimumRuntimeMinutes: 60, maximumRuntimeMinutes: 120,
            originalLanguage: "ko", order: .bestKnown
        ), kind: .movie)
        XCTAssertEqual(movie["with_genres"], "35,10749")
        XCTAssertEqual(movie["with_cast"], "31,380")
        XCTAssertEqual(movie["with_keywords"], "270|9902", "One topic is spread over several keywords")
        XCTAssertEqual(movie["with_runtime.gte"], "60")
        XCTAssertEqual(movie["with_runtime.lte"], "120")
        XCTAssertEqual(movie["with_original_language"], "ko")
        XCTAssertEqual(movie["sort_by"], "vote_count.desc")
        XCTAssertNil(movie["vote_count.gte"])

        let tv = try await query(MediaSearchFilters(genres: [.drama], networkIDs: [49]), kind: .series)
        XCTAssertEqual(tv["with_networks"], "49")
        XCTAssertEqual(tv["with_genres"], "18")
    }

    func testAnimatedSciFiFromAStudioIsOneRequestPerCatalog() async throws {
        let filters = MediaSearchFilters(genres: [.animation, .scienceFiction], studio: .init(tmdbIDs: [3, 2], name: "Pixar"))
        let movie = try await query(filters, kind: .movie), tv = try await query(filters, kind: .series)
        XCTAssertEqual(movie["with_genres"], "16,878")
        XCTAssertEqual(tv["with_genres"], "16,10765", "Television files science fiction with fantasy")
        XCTAssertEqual(movie["with_companies"], "2|3")
        XCTAssertEqual(tv["with_companies"], "2|3")
    }

    func testKidsUsesAnAgeRatingForMoviesAndTheKidsGenreForTelevision() async throws {
        let movie = try await query(MediaSearchFilters(isForKids: true), kind: .movie)
        XCTAssertEqual(movie["with_genres"], "10751")
        XCTAssertEqual(movie["certification_country"], "US")
        XCTAssertEqual(movie["certification.gte"], "G", "An unrated movie is not known to suit children")
        XCTAssertEqual(movie["certification.lte"], "PG")
        let tv = try await query(MediaSearchFilters(isForKids: true), kind: .series)
        XCTAssertEqual(tv["with_genres"], "10762")
        XCTAssertNil(tv["certification.lte"])
    }

    func testNewMoviesCountOnlyTheirFirstHomeRelease() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { _, _ in Self.page("""
        {"id":1,"title":"New","release_date":"2026-05-01"},
        {"id":2,"title":"Re-released","release_date":"2025-11-19"},
        {"id":3,"title":"First day","release_date":"2026-04-23"},
        {"id":4,"title":"Undated"}
        """) }
        let page = try await provider(fixture).search(
            MediaSearchFilters(newWithinDays: MediaSearchFilters.defaultNewReleaseDays),
            kind: .movie, now: now
        )
        XCTAssertEqual(page.items.map(\.title), ["New", "First day"])
        let sent = TMDbTVDBDiscoveryFixture.query(await fixture.recorded()[0])
        XCTAssertEqual(sent["region"], "US", "Wherever this device is")
        XCTAssertEqual(sent["with_release_type"], "4|5")
        XCTAssertEqual(sent["release_date.gte"], "2026-04-23")
        XCTAssertEqual(sent["release_date.lte"], "2026-05-23")

        let tv = try await query(MediaSearchFilters(newWithinDays: 7), kind: .series)
        XCTAssertEqual(tv["first_air_date.gte"], "2026-05-16")
        XCTAssertNil(tv["with_release_type"])
    }

    func testANarrowTopRatedSearchLowersTheVoteFloorAndKeepsItForLaterPages() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { request, _ in
            let query = TMDbTVDBDiscoveryFixture.query(request)
            if query["page"] == "2" {
                return .init(json: #"{"page":2,"total_pages":2,"results":[{"id":3,"title":"Third"}]}"#)
            }
            return query["vote_count.gte"] == "5"
                ? Self.page(#"{"id":1,"title":"First"},{"id":2,"title":"Second"}"#)
                : Self.page(#"{"id":1,"title":"First"}"#, totalPages: 1)
        }
        let filters = MediaSearchFilters(genres: [.documentary], topicKeywordIDs: [18330], order: .topRated)
        let first = try await provider(fixture).search(filters, kind: .movie, now: now)
        XCTAssertEqual(first.items.map(\.title), ["First", "Second"])
        let second = try await provider(fixture).search(filters, kind: .movie, after: XCTUnwrap(first.next), now: now)
        XCTAssertEqual(second.items.map(\.title), ["Third"])
        XCTAssertNil(second.next)
        let floors = await fixture.recorded().map { TMDbTVDBDiscoveryFixture.query($0)["vote_count.gte"] }
        XCTAssertEqual(floors, ["50", "5", "5"])
    }

    func testDirectedByLeavesOutMoviesThePersonOnlyProduced() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { request, _ in
            request.url!.path.hasPrefix("/3/person")
                ? .init(json: """
                {"cast":[],"crew":[{"id":1,"title":"Directed","job":"Director"},{"id":2,"title":"Produced","job":"Producer"}]}
                """)
                : Self.page(#"{"id":2,"title":"Produced"},{"id":1,"title":"Directed"}"#)
        }
        let page = try await provider(fixture).search(
            MediaSearchFilters(people: [.init(tmdbID: director, name: "Christopher Nolan", role: .director)]), kind: .movie, now: now
        )
        XCTAssertEqual(page.items.map(\.title), ["Directed"])
        let requests = await fixture.recorded()
        XCTAssertEqual(requests.map { $0.url!.path }, ["/3/person/525/movie_credits", "/3/discover/movie"])
        XCTAssertEqual(TMDbTVDBDiscoveryFixture.query(requests[1])["with_crew"], "525")
    }

    func testTelevisionByPersonUsesTheirRolesNotTheirAppearances() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { _, _ in .init(json: """
        {"cast":[
          {"id":1,"name":"Minor","character":"Vincent","genre_ids":[35],"vote_count":10},
          {"id":2,"name":"Talk","character":"Guest","genre_ids":[10767],"vote_count":900},
          {"id":3,"name":"Awards","character":"Self - Presenter","genre_ids":[],"vote_count":800},
          {"id":4,"name":"Known","character":"Harry Selfridge","genre_ids":[18],"vote_count":500}
        ],"crew":[{"id":5,"name":"Produced","job":"Producer","genre_ids":[18]}]}
        """) }
        let page = try await provider(fixture).search(
            MediaSearchFilters(people: [.init(tmdbID: 380, name: "Robert De Niro")], order: .bestKnown), kind: .series, now: now
        )
        XCTAssertEqual(page.items.map(\.title), ["Known", "Minor"])
        XCTAssertNil(page.next)
        let paths = await fixture.recorded().map { $0.url!.path }
        XCTAssertEqual(paths, ["/3/person/380/tv_credits"])

        let dramas = try await provider(fixture).search(
            MediaSearchFilters(genres: [.drama], people: [.init(tmdbID: 380, name: "Robert De Niro")]), kind: .series, now: now
        )
        XCTAssertEqual(dramas.items.map(\.title), ["Known"])
    }

    func testTelevisionByPersonKeepsHostedSeriesAndRanksRegularRolesAboveOneOffCameos() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { _, _ in .init(json: """
        {"cast":[
          {"id":1,"name":"Rescue 911","character":"Self - Host","genre_ids":[18,99],"vote_count":24,"episode_count":185},
          {"id":2,"name":"Cosmos","character":"Self - Host","genre_ids":[99],"vote_count":1800,"episode_count":26},
          {"id":3,"name":"Late Night","character":"Self - Guest","genre_ids":[35,10767],"vote_count":500,"episode_count":13},
          {"id":4,"name":"Awards","character":"Self - Presenter","genre_ids":[],"vote_count":800,"episode_count":1},
          {"id":5,"name":"Archive Clip","character":"Captain (archive footage)","genre_ids":[18],"vote_count":1200,"episode_count":1},
          {"id":6,"name":"Cameo Sitcom","character":"Guest Character","genre_ids":[35],"vote_count":1000,"episode_count":1},
          {"id":7,"name":"Star Series","character":"Captain","genre_ids":[18],"vote_count":100,"episode_count":40}
        ],"crew":[]}
        """) }
        let page = try await provider(fixture).search(
            MediaSearchFilters(people: [.init(tmdbID: 1748, name: "William Shatner")], order: .bestKnown), kind: .series, now: now
        )
        XCTAssertEqual(page.items.map(\.title), ["Cosmos", "Star Series", "Cameo Sitcom", "Rescue 911"])
    }

    func testAnyGenresUsesPipeOrFiltersAlongsideRequiredGenres() async throws {
        let orOnly = try await query(MediaSearchFilters(anyGenres: [.comedy, .drama]), kind: .movie)
        XCTAssertEqual(orOnly["with_genres"], "18|35")

        let fixture = TMDbTVDBDiscoveryFixture { _, _ in
            Self.page(#"""
            {"id":1,"title":"Action Comedy","genre_ids":[28,35]},
            {"id":2,"title":"Action Drama","genre_ids":[28,18]},
            {"id":3,"title":"Action Only","genre_ids":[28]}
            """#)
        }
        let combined = try await provider(fixture).search(
            MediaSearchFilters(genres: [.action], anyGenres: [.comedy, .drama]), kind: .movie, now: now
        )
        XCTAssertEqual(combined.items.map(\.title), ["Action Comedy", "Action Drama"])
        let recordedCombined = await fixture.recorded()
        XCTAssertEqual(TMDbTVDBDiscoveryFixture.query(recordedCombined[0])["with_genres"], "28")

        do {
            _ = try await provider(fixture).search(MediaSearchFilters(anyGenres: [.comedy, .horror]), kind: .series, now: now)
            XCTFail("TMDb has no horror genre for television")
        } catch { XCTAssertEqual(error as? MediaSearchFilterError, .unsupportedFilter) }
    }

    func testWrittenByChecksWritingCreditsForMoviesAndSeries() async throws {
        let sorkin = 13520
        let movieFixture = TMDbTVDBDiscoveryFixture { request, _ in
            request.url!.path.hasPrefix("/3/person")
                ? .init(json: """
                {"cast":[],"crew":[
                  {"id":1,"title":"Screenplay Film","job":"Screenplay"},
                  {"id":2,"title":"Dept Film","job":"Script","department":"Writing"},
                  {"id":3,"title":"Produced Only","job":"Producer","department":"Production"}
                ]}
                """)
                : Self.page(#"{"id":1,"title":"Screenplay Film"},{"id":2,"title":"Dept Film"},{"id":3,"title":"Produced Only"}"#)
        }
        let movies = try await provider(movieFixture).search(
            MediaSearchFilters(people: [.init(tmdbID: sorkin, name: "Aaron Sorkin", role: .writer)]), kind: .movie, now: now
        )
        XCTAssertEqual(movies.items.map(\.title), ["Screenplay Film", "Dept Film"])
        let recordedMovies = await movieFixture.recorded()
        XCTAssertEqual(TMDbTVDBDiscoveryFixture.query(recordedMovies[1])["with_crew"], String(sorkin))

        let tvFixture = TMDbTVDBDiscoveryFixture { _, _ in
            .init(json: """
            {"cast":[],"crew":[
              {"id":10,"name":"Created Show","job":"Creator","genre_ids":[18]},
              {"id":11,"name":"Written Show","department":"Writing","genre_ids":[35]},
              {"id":12,"name":"Directed Show","job":"Director","genre_ids":[18]}
            ]}
            """)
        }
        let shows = try await provider(tvFixture).search(
            MediaSearchFilters(people: [.init(tmdbID: sorkin, name: "Aaron Sorkin", role: .writer)]), kind: .series, now: now
        )
        XCTAssertEqual(Set(shows.items.map(\.title)), ["Created Show", "Written Show"])
    }

    func testAFilterTMDbCannotApplyFailsBeforeAnyRequest() async {
        let fixture = TMDbTVDBDiscoveryFixture { _, _ in Self.page() }
        let unsupported: [(MediaSearchFilters, MediaItemKind)] = [
            (.init(genres: [.horror]), .series),
            (.init(networkIDs: [49]), .movie),
            (.init(ageRatings: .r ... .r), .series),
            (.init(people: [.init(tmdbID: 380, name: "Robert De Niro")], topicKeywordIDs: [270]), .series),
            (.init(people: [.init(tmdbID: 380, name: "Robert De Niro")], studio: .init(tmdbIDs: [3], name: "Pixar")), .series),
            (.init(is4K: true), .movie),
            (.init(), .episode)
        ]
        for (filters, kind) in unsupported {
            do {
                _ = try await provider(fixture).search(filters, kind: kind, now: now)
                XCTFail("\(kind) must not silently drop a filter")
            } catch {
                XCTAssertEqual(error as? MediaSearchFilterError, .unsupportedFilter)
            }
        }
        let requests = await fixture.recorded()
        XCTAssertTrue(requests.isEmpty)
    }
}

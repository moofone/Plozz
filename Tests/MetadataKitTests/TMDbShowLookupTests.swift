import CoreModels
import Foundation
import XCTest
@testable import MetadataKit

final class TMDbShowLookupTests: XCTestCase {
    private func provider(_ fixture: TMDbTVDBDiscoveryFixture) -> TMDbDiscoveryProvider {
        TMDbDiscoveryProvider(access: .directToken("fixture"), http: fixture.http)
    }

    private static func show(_ seasons: Range<Int>, with appended: [Int]) -> TMDbTVDBDiscoveryFixture.Reply {
        let list = seasons.map { #"{"season_number":\#($0),"episode_count":2,"name":"Season \#($0)"}"# }.joined(separator: ",")
        let extra = appended.map { season in
            #","season/\#(season)":{"episodes":[{"id":\#(season * 10 + 1),"season_number":\#(season),"episode_number":1,"name":"One","air_date":"2019-02-21","runtime":58,"still_path":"/a.jpg"},{"id":\#(season * 10 + 2),"season_number":\#(season),"episode_number":2}]}"#
        }.joined()
        return .init(json: #"{"id":7,"name":"Show","first_air_date":"2017-09-24","seasons":[\#(list)],"last_episode_to_air":{"season_number":2,"episode_number":1}\#(extra)}"#)
    }

    /// Answers as TMDb does: only the seasons asked for that exist.
    private func fixture(seasons: Range<Int>) -> TMDbTVDBDiscoveryFixture {
        TMDbTVDBDiscoveryFixture { request, _ in
            if request.url!.path.hasSuffix("search/tv") {
                return .init(json: #"{"page":1,"total_pages":1,"results":[{"id":7,"name":"Show","vote_count":900}]}"#)
            }
            let asked = (TMDbTVDBDiscoveryFixture.query(request)["append_to_response"] ?? "").split(separator: ",")
                .compactMap { Int($0.dropFirst("season/".count)) }
            return Self.show(seasons, with: asked.filter(seasons.contains))
        }
    }

    func testAShowAndItsSeasonTakeTwoRequests() async throws {
        let fixture = fixture(seasons: 0..<4)
        let found = try await provider(fixture).show(.name("show"), wanting: .season(2), language: "en_US")
        let show = try XCTUnwrap(found)
        XCTAssertEqual(show.tmdbID, 7)
        XCTAssertEqual(show.seasons.map(\.number), [1, 2, 3, 0], "Specials last")
        let episode = try XCTUnwrap(show.episodes[2]?.first)
        XCTAssertEqual(episode.title, "One")
        XCTAssertEqual(episode.runtime, 58 * 60)
        XCTAssertEqual(episode.providerIDs, ["Tmdb": "21", "SeriesTmdb": "7"])
        XCTAssertFalse(episode.locallyValidatedPlayableSource)
        let requests = await fixture.recorded()
        XCTAssertEqual(requests.map(\.url!.path), ["/3/search/tv", "/3/tv/7"], "Films are not asked for")
    }

    func testTheNewestAndCountedEpisodesReadTheRightSeason() async throws {
        let latest = try await provider(fixture(seasons: 1..<4)).show(.tmdbID(7), wanting: .latest, language: "en")
        XCTAssertEqual(latest?.episodes.keys.sorted(), [2])
        XCTAssertEqual(latest?.latest?.episode, 1)
        let counted = try await provider(fixture(seasons: 0..<4)).show(.tmdbID(7), wanting: .overall(5), language: "en")
        XCTAssertEqual(counted?.episodes.keys.sorted(), [3])
        XCTAssertEqual(counted?.place(ofOverall: 5)?.episode, 1)
        XCTAssertNil(counted?.place(ofOverall: 7))
    }

    func testEverySeasonOfALongShowTakesOneRequestPerTwenty() async throws {
        let fixture = fixture(seasons: 1..<46)
        let show = try await provider(fixture).show(.tmdbID(7), wanting: .all, language: "en")
        XCTAssertEqual(show?.episodes.count, 45)
        let requests = await fixture.recorded()
        XCTAssertEqual(requests.count, 3)
    }

    func testWithoutAccessNothingIsSent() async throws {
        let fixture = fixture(seasons: 1..<3)
        let show = try await TMDbDiscoveryProvider(access: .disabled, http: fixture.http).show(.name("show"), wanting: .all, language: "en")
        XCTAssertNil(show)
        let requests = await fixture.recorded()
        XCTAssertTrue(requests.isEmpty)
    }
}

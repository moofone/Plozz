import CoreModels
import Foundation
import XCTest
@testable import MetadataKit

final class TMDbSearchNamesTests: XCTestCase {
    private static let nobody = TMDbTVDBDiscoveryFixture.Reply(json: #"{"results":[]}"#)

    private func resolve(
        _ mentions: [MediaSearchMention], into filters: MediaSearchFilters = .init(),
        reply: @escaping @Sendable (URLRequest, Int) -> TMDbTVDBDiscoveryFixture.Reply = { _, _ in nobody }
    ) async throws -> (MediaSearchResolution, [URLRequest]) {
        let fixture = TMDbTVDBDiscoveryFixture(reply: reply)
        let result = try await TMDbDiscoveryProvider(access: .directToken("fixture"), http: fixture.http).resolve(mentions, into: filters)
        return (result, await fixture.recorded())
    }

    func testMisheardNamesFindTheRightPerson() {
        let directory = SearchPersonDirectory.shared
        for (heard, name) in [
            ("robert dinero", "Robert De Niro"), ("scarlet johansen", "Scarlett Johansson"), ("timothy chalamet", "Timothée Chalamet"),
            ("sersha ronan", "Saoirse Ronan"), ("arnold schwarzenager", "Arnold Schwarzenegger"), ("keanu reaves", "Keanu Reeves"),
            ("chris nolan", "Christopher Nolan"), ("clint east wood", "Clint Eastwood"), ("bong jun ho", "Bong Joon Ho"),
            ("nicholas cage", "Nicolas Cage"), ("jake jillenhall", "Jake Gyllenhaal"), ("kate blanchett", "Cate Blanchett"),
            ("silian murphy", "Cillian Murphy"), ("denis villanueva", "Denis Villeneuve"), ("samuel jackson", "Samuel L. Jackson"),
            ("robert downey junior", "Robert Downey Jr."), ("shia lebouf", "Shia LaBeouf"), ("christian bail", "Christian Bale")
        ] {
            XCTAssertEqual((directory.person(named: heard) ?? directory.closest(to: heard, strict: false))?.name, name, heard)
        }
        XCTAssertEqual(directory.person(named: "the rock")?.name, "Dwayne Johnson")
        XCTAssertEqual(directory.person(named: "robert deniro")?.tmdbID, 380)
        XCTAssertEqual(directory.person(named: "clint eastwood")?.isDirector, false, "His own films include the ones he only acts in")
    }

    func testTopicsAndTitlesAreNotPeople() {
        for text in ["sharks", "new york", "batman", "volcanoes", "superman", "jurassic park", "harry potter", "james bond", "old school",
                     "lego", "star wars", "wedding", "end of the world", "godzilla", "trains", "submarines", "cooking competitions"] {
            XCTAssertNil(SearchPersonDirectory.shared.closest(to: text, strict: true), text)
        }
    }

    func testKnownPeopleNeedNoRequest() async throws {
        let (result, requests) = try await resolve([.init("robert deniro", .cast), .init("christopher nolan", .unspecified)])
        XCTAssertEqual(result.filters.people, [
            .init(tmdbID: 380, name: "Robert De Niro"), .init(tmdbID: 525, name: "Christopher Nolan", role: .director)
        ])
        XCTAssertEqual(result.filters.order, .bestKnown)
        XCTAssertTrue(requests.isEmpty)
    }

    func testNamesToLeaveOutNeverNarrowTheSearchToThem() async throws {
        let (result, _) = try await resolve([
            .init("tom cruise", .unspecified, isExcluded: true), .init("volcanoes", .topic, isExcluded: true), .init("qwxz", .topic, isExcluded: true)
        ]) { request, _ in
            .init(json: TMDbTVDBDiscoveryFixture.query(request)["query"] == "volcano" ? #"{"results":[{"id":7,"name":"volcano"}]}"# : #"{"results":[]}"#)
        }
        XCTAssertTrue(result.filters.people.isEmpty)
        XCTAssertTrue(result.filters.topicKeywordIDs.isEmpty)
        XCTAssertEqual(result.filters.order, .popular)
        XCTAssertEqual(Set(result.filters.exclusions.map(\.name)), ["Tom Cruise", "volcanoes"])
        XCTAssertEqual(result.unresolved, ["no qwxz"])
    }

    func testObscureNamesakesDoNotHideTheFamousPerson() async throws {
        let (result, _) = try await resolve([.init("chris nolan", .director)]) { _, _ in
            .init(json: #"{"results":[{"id":1,"name":"Chris Nolan","popularity":0.1,"known_for_department":"Acting"}]}"#)
        }
        XCTAssertEqual(result.filters.people, [.init(tmdbID: 525, name: "Christopher Nolan", role: .director)])
    }

    func testTopicsAreLookedUpInTheSingularAndOnlyOnce() async throws {
        let (result, _) = try await resolve([.init("volcanoes", .topic), .init("geology", .topic)]) { request, _ in
            TMDbTVDBDiscoveryFixture.query(request)["query"] == "volcano"
                ? .init(json: #"{"results":[{"id":2,"name":"volcanologist"},{"id":3,"name":"volcano"},{"id":4,"name":"volcano eruption"}]}"#)
                : Self.nobody
        }
        XCTAssertEqual(result.filters.topicKeywordIDs, [3, 4])
        XCTAssertEqual(result.unresolved, ["geology"], "Keywords widen a search, so a second topic is reported instead")
    }

    func testMisheardWordsAreRemembered() async throws {
        let (result, _) = try await resolve([.init("robert dinero", .cast), .init("volcanos", .topic)])
        XCTAssertEqual(result.filters.people, [.init(tmdbID: 380, name: "Robert De Niro")])
        XCTAssertEqual(result.topic, "Volcano")
        XCTAssertEqual(result.heard, ["Robert De Niro": "robert dinero", "Volcano": "volcanos"])
    }

    func testTitlesAreNotTopics() {
        for text in ["inception", "avatar", "gladiator", "batman", "paddington", "titanic", "matrix", "frozen", "shrek", "oppenheimer",
                     "barbie", "goodfellas", "jaws", "twilight", "casablanca", "succession", "severance", "seinfeld", "ozark"] {
            let match = SearchTopicDirectory.shared.clearMatch(for: text, within: 0.2)
            XCTAssertTrue(match == nil || match?.name.lowercased() == text, "\(text): \(match?.name ?? "")")
        }
    }

    func testNamesToPickFrom() async {
        let bundled = TMDbDiscoveryProvider(access: .disabled)
        func names(_ kind: MediaSearchNameRequest.Kind, _ text: String, typed: Bool = true) async -> [String] {
            await bundled.names(.init(kind: kind, text: text, isTyped: typed)).names
        }
        var found = await names(.topic, "")
        XCTAssertEqual(found.first, "Nature")
        XCTAssertEqual(found.count, 12)
        found = await names(.topic, "nat")
        XCTAssertEqual(found.first, "Nature")
        found = await names(.person, "de ni")
        XCTAssertEqual(found.first, "Robert De Niro")
        found = await names(.topic, "nurture", typed: false)
        XCTAssertTrue(found.prefix(3).contains("Nature"), "\(found)")
        found = await names(.person, "robert dinero", typed: false)
        XCTAssertEqual(found.first, "Robert De Niro")
        let guess = await bundled.names(.init(kind: .person, text: "robert dinero"))
        XCTAssertTrue(guess.isGuess)
        XCTAssertEqual(guess.names.first, "Robert De Niro")
    }

    func testTMDbAddsNamesTheAppDoesNotCarry() async {
        let fixture = TMDbTVDBDiscoveryFixture { request, _ in
            request.url!.path.hasSuffix("person")
                ? .init(json: #"{"results":[{"id":244,"name":"David Attenborough","popularity":1.6},{"id":9,"name":"David Attenborough","popularity":0.02},{"id":7,"name":"Matt Davis","popularity":3}]}"#)
                : .init(json: #"{"results":[{"id":191391,"name":"attenborough"},{"id":2,"name":"future"}]}"#)
        }
        let provider = TMDbDiscoveryProvider(access: .directToken("fixture"), http: fixture.http)
        let people = await provider.names(.init(kind: .person, text: "david attenb", includesOnline: true))
        XCTAssertEqual(people, .init(choices: [.person(.init(tmdbID: 244, name: "David Attenborough"))]))
        let topics = await provider.names(.init(kind: .topic, text: "attenb", includesOnline: true))
        XCTAssertEqual(topics, .init(choices: [.topic(.init(keywordIDs: [191391], name: "attenborough"))]))
        let requests = await fixture.recorded().count
        _ = await provider.names(.init(kind: .topic, text: "nature"))
        let later = await fixture.recorded().count
        XCTAssertEqual(requests, later, "Only when asked to")
    }

    func testWritingDepartmentResolvesAsWriterRole() async throws {
        XCTAssertNil(SearchPersonDirectory.shared.person(named: "diablo cody"))
        let (result, _) = try await resolve([.init("diablo cody", .unspecified)]) { _, _ in
            .init(json: #"{"results":[{"id":72303,"name":"Diablo Cody","popularity":8.4,"known_for_department":"Writing"}]}"#)
        }
        XCTAssertEqual(result.filters.people, [
            .init(tmdbID: 72303, name: "Diablo Cody", role: .writer)
        ])
        let (bundledWriter, _) = try await resolve([.init("taylor sheridan", .writer)])
        XCTAssertEqual(bundledWriter.filters.people, [
            .init(tmdbID: 1215399, name: "Taylor Sheridan", role: .writer)
        ])
    }

    func testMatchingIsQuick() async {
        let provider = TMDbDiscoveryProvider(access: .disabled)
        _ = await provider.names(.init(kind: .person, text: "warm"))
        _ = await provider.names(.init(kind: .topic, text: "warm"))
        let clock = ContinuousClock()
        for (kind, text) in [(MediaSearchNameRequest.Kind.person, "robert dinero"), (.topic, "nurture")] {
            let elapsed = await clock.measure { _ = await provider.names(.init(kind: kind, text: text, isTyped: false)) }
            print("SearchNameIndex \(kind): \(elapsed)")
        }
    }

    func testATitleToFindOthersLike() async throws {
        let movies = #"""
        {"id":1,"title":"Snatch","release_date":"2023-01-01","vote_count":2},{"id":107,"title":"Snatch","release_date":"2000-09-01","vote_count":10624},
        {"id":3,"title":"Snatch Up","release_date":"2018-01-01","vote_count":90}
        """#
        let shows = #"{"id":9,"name":"Snatch","first_air_date":"2017-03-16","vote_count":96}"#
        func similar(_ text: String, kinds: Set<MediaItemKind> = [], movies: String = movies, shows: String = shows) async throws -> MediaSearchResolution {
            let fixture = TMDbTVDBDiscoveryFixture { request, _ in
                .init(json: #"{"page":1,"total_pages":1,"results":[\#(request.url!.path.hasSuffix("tv") ? shows : movies)]}"#)
            }
            return try await TMDbDiscoveryProvider(access: .directToken("fixture"), http: fixture.http)
                .resolve([.init(text, .similar, kinds: kinds)], into: .init())
        }
        let known = try await similar("snatch")
        XCTAssertEqual(known.filters.similarTo, .init(tmdbID: 107, name: "Snatch", year: 2000, kind: .movie), "The one people have seen")
        XCTAssertEqual(known.filters.order, .closest)
        XCTAssertEqual(known.heard, [:])
        let show = try await similar("snatch", kinds: [.series])
        XCTAssertEqual(show.filters.similarTo?.tmdbID, 9)
        let wrongKind = try await similar("breaking bad", kinds: [.movie], movies: #"{"id":5,"title":"Breaking Bad","vote_count":1}"#,
                                          shows: #"{"id":1396,"name":"Breaking Bad","vote_count":19388}"#)
        XCTAssertEqual(wrongKind.filters.similarTo?.tmdbID, 1396, "Nobody means the fan film")
        let partial = try await similar("matrix", movies: #"{"id":603,"title":"The Matrix","vote_count":29599},{"id":604,"title":"The Matrix Reloaded","vote_count":12704}"#, shows: "")
        XCTAssertEqual(partial.filters.similarTo?.tmdbID, 603)
        let saga = try await similar("lord of the rings", movies: #"""
        {"id":123,"title":"The Lord of the Rings","vote_count":1116},{"id":120,"title":"The Lord of the Rings: The Fellowship of the Ring","vote_count":29195}
        """#, shows: "")
        XCTAssertEqual(saga.filters.similarTo?.tmdbID, 120, "Not the little-seen cartoon of exactly that name")
        let number = try await similar("twelve angry men", movies: #"""
        {"id":1,"title":"Twelve Angry Men","vote_count":49},{"id":389,"title":"12 Angry Men","vote_count":10777}
        """#, shows: "")
        XCTAssertEqual(number.filters.similarTo?.tmdbID, 389)
        let unknown = try await similar("snoodle", movies: #"{"id":8,"title":"Snood","vote_count":1}"#, shows: "")
        XCTAssertNil(unknown.filters.similarTo)
        XCTAssertEqual(unknown.unresolved, ["snoodle"])
    }

    func testUnknownNamesAreReported() async throws {
        let (result, _) = try await resolve([.init("zxqv plorp", .cast), .init("batman", .unspecified)])
        XCTAssertEqual(result, .init(filters: .init(), unresolved: ["zxqv plorp", "batman"]))
    }
}

private extension MediaSearchNameList {
    var names: [String] {
        choices.map { choice in
            switch choice {
            case let .person(person): person.name
            case let .topic(topic): topic.name
            default: ""
            }
        }
    }
}

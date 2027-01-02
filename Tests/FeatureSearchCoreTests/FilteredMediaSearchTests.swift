import CoreModels
import XCTest
@testable import FeatureSearchCore

@MainActor
final class FilteredMediaSearchTests: XCTestCase {
    private let heat = title("Heat", 1), joker = title("Joker", 2), casino = title("Casino", 3), ronin = title("Ronin", 4)
    private let deNiro = MediaSearchFilters.Person(tmdbID: 380, name: "Robert De Niro")

    // MARK: Order

    func testOwnedTitlesLeadInCatalogOrderAndUnownedOnesFollow() async {
        let server = LibraryStub(owned: [libraryCopy("local-ronin", ronin), libraryCopy("local-heat", heat)])
        let model = model([server], discover: [heat, joker, casino])
        await search(model, "crime movies")
        XCTAssertEqual(top(model), ["Heat", "Ronin", "Joker", "Casino"])
        XCTAssertEqual(section(model, .notInLibrary), ["Joker", "Casino"])
        XCTAssertEqual(model.state.value?.first?.items.first?.id, "local-heat")
        XCTAssertEqual(server.requests.map { $0.library }, ["films"], "A search for movies must not read the shows library.")
    }

    func testAnOwnedTitleTheServerCannotFilterIsRecognisedByTheCatalogMatch() async {
        // The server throws for a topic; the catalog finds it and the library match says who owns it.
        let model = model([LibraryStub(error: MediaSearchFilterError.unsupportedFilter)], discover: [joker, heat],
                          owned: [heat.id: libraryCopy("local-heat", heat)])
        await search(model, "nature documentaries")
        XCTAssertEqual(top(model), ["Heat", "Joker"])
        XCTAssertFalse(model.hasSourceFailures)
        XCTAssertFalse(model.discoveryFailed)
    }

    func testMoviesAndShowsAlternateWhenNeitherWasAskedFor() async {
        let show = title("Dark", 9, kind: .series), other = title("Lost", 10, kind: .series)
        let model = model([], discover: [heat, joker, show, other])
        await search(model, "sci fi")
        XCTAssertEqual(top(model), ["Heat", "Dark", "Joker", "Lost"])
        XCTAssertEqual(section(model, .tvShows), ["Dark", "Lost"])
    }

    // MARK: Ownership and watched

    func testOwnedAndNotOwned() async {
        let server = LibraryStub(owned: [libraryCopy("local-ronin", ronin)])
        for (words, expected, asksServer) in [
            ("crime movies i own", ["Heat", "Ronin"], true), ("crime movies i dont own", ["Joker"], false)
        ] {
            server.requests = []
            let model = model([server], discover: [joker, heat], owned: [heat.id: libraryCopy("local-heat", heat)])
            await search(model, words)
            XCTAssertEqual(top(model), expected, words)
            XCTAssertEqual(!server.requests.isEmpty, asksServer, words)
        }
    }

    func testSiriGetsOnlyOwnedTitlesAndNothingForATitleOrAnEpisode() async throws {
        let server = LibraryStub(owned: [libraryCopy("local-ronin", ronin)])
        let heat = heat, joker = joker, copy = libraryCopy("local-heat", heat)
        func ask(_ words: String, isCurrent: Bool = true, fails: Bool = false) async throws -> [String] {
            try await OwnedMediaSearch.items(
                for: words, accounts: [server.account], scope: .unrestricted,
                catalog: MediaSearchCatalog(
                    resolve: { mentions, filters in
                        if fails { throw AppError.serverUnreachable }
                        return .init(filters: filters, unresolved: mentions.map(\.text))
                    },
                    discover: { _, kind, _ in .init(items: [joker, heat].filter { $0.kind == kind }, next: nil) },
                    matchLibrary: { $0.map { $0.id == heat.id ? copy : $0 } }
                ),
                identitySources: { _ in [] }, limit: 12, isCurrent: { isCurrent }
            ).map(\.title)
        }
        let owned = try await ask("crime movies")
        XCTAssertEqual(owned, ["Heat", "Ronin"])
        for words in ["heat", "breaking bad season 3 episode 10", "crime movies i dont own", "movies with zzyzx nobody"] {
            let found = try await ask(words)
            XCTAssertEqual(found, [], words)
        }
        for (isCurrent, fails) in [(false, false), (true, true)] {
            do {
                _ = try await ask("crime movies", isCurrent: isCurrent, fails: fails)
                XCTFail("A changed profile or a failed lookup is not an empty library.")
            } catch {}
        }
    }

    func testUnwatchedDropsAWatchedCopyAndAWatchTheServerHasNotReceived() async {
        var seen = libraryCopy("local-heat", heat)
        seen.isPlayed = true
        let server = LibraryStub(owned: [libraryCopy("local-ronin", ronin), libraryCopy("local-casino", casino)])
        let model = model([server], discover: [heat, joker], owned: [heat.id: seen]) { items in
            items.map { item in
                var item = item
                if item.id == "local-casino" { item.isPlayed = true }
                return item
            }
        }
        await search(model, "crime movies we havent watched yet")
        XCTAssertEqual(top(model), ["Ronin", "Joker"])
        XCTAssertEqual(model.interpretation?.filters.isUnwatched, true)
    }

    func testWatchedAndInProgressExcludeUnownedItemsWithoutProgress() async {
        var watched = libraryCopy("local-heat", heat)
        watched.isPlayed = true
        var partial = libraryCopy("local-ronin", ronin)
        partial.resumePosition = 600
        let server = LibraryStub(owned: [watched, partial, libraryCopy("local-casino", casino)])
        let model = model([server], discover: [heat, joker], owned: [heat.id: watched])

        await search(model, "watched crime movies")
        XCTAssertEqual(top(model), ["Heat"])
        XCTAssertEqual(model.interpretation?.filters.watchState, .watched)

        await search(model, "crime movies in progress")
        XCTAssertEqual(top(model), ["Ronin"])
        XCTAssertEqual(model.interpretation?.filters.watchState, .inProgress)
    }

    func testPartiallyWatchedSeriesMatchesInProgressAndNotWatched() throws {
        var partialSeries = title("Slow Horses", 42, kind: .series)
        partialSeries.isPlayed = false
        partialSeries.hasBeenPlayed = true
        let inProgress = MediaSearchFilters(watchState: .inProgress)
        let watched = MediaSearchFilters(watchState: .watched)
        XCTAssertTrue(inProgress.acceptsWatchState(partialSeries))
        XCTAssertFalse(watched.acceptsWatchState(partialSeries))

        let tracker = TrackerWatchHistory(enabled: true)
        let observation = try TrackerHistoryObservation(
            recordID: "trakt-99",
            kind: .series,
            identities: [.external(source: "tmdb", value: "99")],
            fact: .episodeCount(watched: 2, repeats: nil)
        )
        let snapshot = try TrackerHistorySnapshot(
            trackerID: "trakt", connectionID: "conn-1", observations: [observation], expectedCount: 1
        )
        tracker.replace(snapshots: [snapshot])
        var discoverySeries = title("Severance", 99, kind: .series)
        discoverySeries.librarySortValues = nil
        let projected = tracker.project(discoverySeries)
        XCTAssertEqual(projected.librarySortValues?.episodeWatchRollup, true)
        XCTAssertTrue(inProgress.acceptsWatchState(projected))
        XCTAssertFalse(watched.acceptsWatchState(projected))
    }

    func testOwnedMediaSearchRejectsEpisodeDescriptionsMissingSeasonsAndLibraryFailures() async throws {
        let failingServer = LibraryStub(error: AppError.serverUnreachable)
        let catalog = MediaSearchCatalog(
            resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
            discover: { _, _, _ in .init(items: [], next: nil) }
        )
        for words in [
            "which episode of the office has the fire drill",
            "missing seasons of breaking bad"
        ] {
            let found = try await OwnedMediaSearch.items(
                for: words, accounts: [failingServer.account], scope: .unrestricted, catalog: catalog,
                identitySources: { _ in [] }, limit: 12, isCurrent: { true }
            )
            XCTAssertEqual(found, [], words)
        }
        do {
            _ = try await OwnedMediaSearch.items(
                for: "crime movies", accounts: [failingServer.account], scope: .unrestricted, catalog: catalog,
                identitySources: { _ in [] }, limit: 12, isCurrent: { true }
            )
            XCTFail("Library failure with empty owned results must throw")
        } catch {}

        var unplayable = libraryCopy("local-unplayable", heat)
        unplayable.locallyValidatedPlayableSource = false
        var extra = libraryCopy("local-extra", joker)
        extra.isExtra = true
        var upcoming = libraryCopy("local-upcoming", casino)
        upcoming.scheduledAirDate = Date().addingTimeInterval(86_400)
        let playable = libraryCopy("local-ronin", ronin)
        let mixedServer = LibraryStub(owned: [unplayable, extra, upcoming, playable])
        let owned = try await OwnedMediaSearch.items(
            for: "crime movies", accounts: [mixedServer.account], scope: .unrestricted, catalog: catalog,
            identitySources: { _ in [] }, limit: 12, isCurrent: { true }
        )
        XCTAssertEqual(owned.map(\.title), ["Ronin"])
    }

    func testMorePagesAreReadWhenMostTitlesAreFilteredOut() async {
        let pages = Counter()
        let model = model([], discover: { _, _, cursor in
            pages.add()
            let page = cursor?.page ?? 1
            return .init(items: [title("Film \(page)", 100 + page)], next: .init(page: page + 1, minimumVotes: nil))
        })
        await search(model, "crime movies")
        XCTAssertEqual(pages.value, 3, "An endless list must stop.")
        XCTAssertEqual(top(model), ["Film 1", "Film 2", "Film 3"])
        XCTAssertTrue(model.hasMoreTitles, "Three are listed, but the catalog had more.")
    }

    func testTheNumberOfTitlesIsExactOnlyWhenEverythingWasRead() async {
        let all = model([LibraryStub(owned: [libraryCopy("local-heat", heat)])], discover: [heat, joker])
        await search(all, "crime movies")
        XCTAssertFalse(all.hasMoreTitles)

        let many = (1...41).map { title("Film \($0)", 100 + $0) }
        let cut = model([], discover: many)
        await search(cut, "crime movies")
        XCTAssertEqual(top(cut).count, 40)
        XCTAssertTrue(cut.hasMoreTitles)

        let failing = model([], discover: { _, _, _ in throw AppError.invalidResponse })
        await search(failing, "crime movies")
        XCTAssertTrue(failing.hasMoreTitles, "What was missed can't be counted.")
        await search(failing, "Heat")
        XCTAssertFalse(failing.hasMoreTitles)
    }

    // MARK: Boundaries

    func testDisabledLibrariesAreNeverRead() async {
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)])
        let model = model([server], discover: [joker], disabled: ["home:films"])
        await search(model, "crime movies")
        XCTAssertEqual(top(model), ["Joker"])
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testWithoutDiscoveryOnlyTheLibraryAnswers() async {
        let model = model([LibraryStub(owned: [libraryCopy("local-heat", heat)])], discover: nil)
        await search(model, "kids movies")
        XCTAssertEqual(top(model), ["Heat"])
        XCTAssertFalse(model.discoveryFailed)
    }

    // MARK: Titles

    func testAnExactTitleLeadsTheFilters() async {
        let scary = libraryCopy("local-scary", title("Scary Movie", 50))
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)], titles: [scary])
        let model = model([server], discover: [joker])
        await search(model, "scary movie")
        XCTAssertEqual(top(model), ["Scary Movie", "Heat", "Joker"])
    }

    func testANameThatIsATopicIsSearchedAsATitleFirst() async {
        let batman = libraryCopy("local-batman", title("Batman Begins", 60))
        let server = LibraryStub(titles: [batman], error: MediaSearchFilterError.unsupportedFilter)
        let model = model([server], discover: [title("Who Am I?", 61)]) { mentions, filters in
            XCTAssertEqual(mentions, [.init("batman", .unspecified)])
            var filters = filters
            filters.topicKeywordIDs = [849]
            return .init(filters: filters)
        }
        await search(model, "batman movies")
        XCTAssertEqual(top(model), ["Batman Begins", "Who Am I?"])
    }

    func testACommandBeforeATitleFindsTheTitle() async {
        let matrix = libraryCopy("local-matrix", title("The Matrix", 70)), guilty = libraryCopy("local-guilty", title("Find Me Guilty", 71))
        for (words, expected) in [("find the matrix", "The Matrix"), ("find me guilty", "Find Me Guilty")] {
            let server = LibraryStub()
            server.search = { query in
                [matrix, guilty].filter { $0.title.localizedCaseInsensitiveContains(query) }
            }
            let model = model([server], discover: { _, _, _ in
                XCTFail("A title is not a request")
                return .init(items: [], next: nil)
            })
            await search(model, words)
            XCTAssertEqual(top(model), [expected], words)
            XCTAssertNil(model.interpretation)
        }
    }

    func testPeopleReachBothSides() async {
        let person = deNiro
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)])
        let model = model([server], discover: [joker]) { mentions, filters in
            var filters = filters
            filters.people = [person]
            return .init(filters: filters)
        }
        await search(model, "find movies with robert deniro")
        XCTAssertEqual(server.requests.first?.filters.people, [person])
        XCTAssertEqual(top(model), ["Heat", "Joker"])
        XCTAssertEqual(model.interpretation?.filters.people, [person])
    }

    func testStructuredActorAndSimilarRequestsSkipBroadLiteralServerSearch() async {
        let person = deNiro
        let joker = joker
        let literalSearches = Counter()
        let seerrSearches = Counter()
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)])
        server.search = { _ in
            literalSearches.add()
            return []
        }
        let vm = SearchViewModel(
            accounts: [server.account],
            debounceMilliseconds: 0,
            seerSearch: { _ in
                seerrSearches.add()
                return .init()
            },
            catalog: MediaSearchCatalog(
                resolve: { mentions, filters in
                    var filters = filters
                    if mentions.contains(where: { $0.role == .cast }) { filters.people = [person] }
                    return .init(filters: filters)
                },
                discover: { _, _, _ in .init(items: [joker], next: nil) },
                matchLibrary: { $0 }
            )
        )
        await search(vm, "movies starring robert de niro")
        XCTAssertEqual(top(vm), ["Heat", "Joker"])
        XCTAssertEqual(literalSearches.value, 0, "Structured actor requests must not run literal server title search")
        XCTAssertEqual(seerrSearches.value, 0, "Structured actor requests must not run literal Seerr title search")

        // Short ambiguous phrases like "scary movie" still run literal title search.
        await search(vm, "scary movie")
        XCTAssertGreaterThan(literalSearches.value, 0)
        XCTAssertGreaterThan(seerrSearches.value, 0)
    }

    func testAnUnknownNameNeverBecomesAnUnfilteredList() async {
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)])
        let model = model([server], discover: [joker]) { mentions, filters in
            .init(filters: filters, unresolved: mentions.map(\.text))
        }
        await search(model, "comedies with zzyzx qwfp")
        XCTAssertTrue(server.requests.isEmpty)
        guard case .empty = model.state else { return XCTFail("Expected no results") }
        XCTAssertEqual(model.interpretation?.unapplied, ["zzyzx qwfp"])
    }

    // MARK: Correcting

    func testCorrectingAFilterSearchesAgainAndKeepsTheRest() async throws {
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)])
        let model = model([server], discover: [heat, joker], owned: [heat.id: libraryCopy("local-heat", heat)])
        await search(model, "top rated crime movies from 1995")
        XCTAssertEqual(top(model), ["Heat", "Joker"])

        for (ownership, expected) in [(MediaSearchFilters.Ownership.owned, ["Heat"]), (.notOwned, ["Joker"]), (.any, ["Heat", "Joker"])] {
            model.refine(try XCTUnwrap(model.interpretation).applying(.ownership(ownership)))
            await model.search()
            XCTAssertEqual(top(model), expected)
        }
        model.refine(try XCTUnwrap(model.interpretation).removing(.released))
        await model.search()
        let filters = try XCTUnwrap(server.requests.last).filters
        XCTAssertNil(filters.released)
        XCTAssertEqual(filters.genres, [.crime])
        XCTAssertEqual(filters.order, .topRated)
    }

    func testOtherWordsDropTheCorrection() async throws {
        let model = model([LibraryStub(owned: [libraryCopy("local-heat", heat)])], discover: [joker])
        await search(model, "crime movies")
        model.refine(try XCTUnwrap(model.interpretation).applying(.ownership(.owned)))
        await search(model, "drama movies")
        XCTAssertNil(model.refinement)
        XCTAssertEqual(top(model), ["Heat", "Joker"])
    }

    func testChoosingShowsDropsAnExactMovieTitle() async throws {
        let scary = libraryCopy("local-scary", title("Scary Movie", 50)), dark = title("Dark", 9, kind: .series)
        let model = model([LibraryStub(titles: [scary])], discover: [dark])
        await search(model, "scary movie")
        XCTAssertEqual(top(model), ["Scary Movie"])
        model.refine(try XCTUnwrap(model.interpretation).applying(.kinds([.series])))
        await model.search()
        XCTAssertEqual(top(model), ["Dark"])
    }

    func testAnExactTitleMustFitAnAddedFilter() async throws {
        let scary = libraryCopy("local-scary", title("Scary Movie", 50))
        let model = model([LibraryStub(titles: [scary])], discover: [joker])
        await search(model, "scary movie")
        let understood = try XCTUnwrap(model.interpretation)
        model.refine(understood.applying(.order(.topRated)))
        await model.search()
        XCTAssertEqual(top(model), ["Scary Movie", "Joker"], "Sorting and ownership don't rule it out")
        model.refine(understood.applying(.stars(5...5)))
        await model.search()
        XCTAssertEqual(top(model), ["Joker"])
    }

    func testATitleSearchCanBeNarrowedWhenItsWordsAreATopic() async throws {
        let resolve: Resolve = { mentions, filters in
            var result = MediaSearchResolution(filters: filters)
            if mentions.map(\.text) == ["clowns"] {
                result.filters.topicKeywordIDs = [1]
                result.topic = "clowns"
            } else if mentions.map(\.text) == ["clown"] {
                result.filters.topicKeywordIDs = [1]
                result.topic = "clowns"
                result.heard["clowns"] = "clown"
            } else {
                result.unresolved = mentions.map(\.text)
            }
            return result
        }
        let seen = LibraryStub(titles: [libraryCopy("local", title("Clowns", 9)), libraryCopy("local2", title("Clown", 10))])
        let titles = model([seen], discover: [joker], resolve: resolve)
        await search(titles, "clown")
        await titles.readTitleAsRequest()
        XCTAssertNil(titles.narrowable, "A guess is not offered")
        await search(titles, "clowns")
        XCTAssertNil(titles.interpretation)
        await titles.readTitleAsRequest()
        let narrowable = try XCTUnwrap(titles.narrowable)
        titles.refine(narrowable.applying(.unwatched))
        await titles.search()
        XCTAssertEqual(titles.interpretation?.parts, [.ownership, .watch, .kinds, .topic, .order])
        XCTAssertEqual(titles.interpretation?.choice(for: .watch), .watch(.unwatched))
        XCTAssertEqual(top(titles), ["Joker"], "Only what fits the filters stays")
        titles.query = "clowns 2"
        XCTAssertNil(titles.narrowable)
    }

    func testAnUnknownNameCanBeLeftOut() async throws {
        let model = model([LibraryStub(owned: [libraryCopy("local-heat", heat)])], discover: [joker])
        await search(model, "comedies with zzyzx qwfp")
        XCTAssertEqual(model.interpretation?.missingName, "zzyzx qwfp")
        model.refine(try XCTUnwrap(model.interpretation).withoutMissingName())
        await model.search()
        XCTAssertEqual(top(model), ["Heat", "Joker"])
    }

    func testPartsNameWhatWasAskedAndCanEachBeRemoved() async throws {
        let person = deNiro
        let model = model([], discover: [joker]) { _, filters in
            var filters = filters
            filters.people = [person]
            return .init(filters: filters)
        }
        await search(model, "unwatched space sci fi movies with robert de niro from the 90s under 2 hours")
        var understood = try XCTUnwrap(model.interpretation)
        XCTAssertEqual(understood.parts, [.ownership, .watch, .kinds, .genre(.scienceFiction), .topic, .person(person), .released,
                                          .runtime, .order])
        XCTAssertEqual(understood.topic, "space")
        XCTAssertEqual(understood.releaseYears, 1990...1999)
        XCTAssertEqual(understood.loosening, .released)
        for part in understood.parts { understood = understood.removing(part) }
        XCTAssertEqual(understood.filters, MediaSearchFilters())
        XCTAssertEqual(understood.parts, [.ownership, .watch, .kinds, .order])
        XCTAssertNil(understood.loosening)
    }

    func testFiltersCanBeAddedAndSwapped() async throws {
        let person = deNiro
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)])
        let model = model([server], discover: [heat, joker])
        await search(model, "crime movies")
        var understood = try XCTUnwrap(model.interpretation)
        XCTAssertTrue(understood.addableFilters(includesCatalog: true).contains(.stars))
        XCTAssertFalse(understood.addableFilters(includesCatalog: true).contains(.network), "Movies have none")

        understood = understood.applying(.stars(4...5)).applying(.person(person)).applying(.watch(.unwatched))
        XCTAssertEqual(understood.parts, [.ownership, .watch, .kinds, .genre(.crime), .person(person), .stars, .order])
        XCTAssertEqual(understood.filters.order, .bestKnown, "As when a person is asked for by name")
        XCTAssertEqual(understood.choice(for: .watch), .watch(.unwatched))
        model.refine(understood)
        await model.search()
        XCTAssertEqual(server.requests.last?.filters, understood.filters)

        let swapped = understood.applying(.genre(.drama), replacing: .genre(.crime))
        XCTAssertEqual(swapped.filters.genres, [.drama])
        let topic = MediaSearchChoice.topic(.init(keywordIDs: [18330], name: "Nature"))
        let asTopic = swapped.applying(topic, replacing: .genre(.drama))
        XCTAssertTrue(asTopic.filters.genres.isEmpty)
        XCTAssertEqual(asTopic.choice(for: .topic), topic)

        let director = MediaSearchFilters.Person(tmdbID: person.tmdbID, name: person.name, role: .director)
        let popular = understood.applying(.order(.popular)).applying(.person(director), replacing: .person(person))
        XCTAssertEqual(popular.filters.people, [director])
        XCTAssertEqual(popular.filters.order, .popular, "Changing the role keeps the chosen order")
        let excluded = understood.applying(.excludedGenre(.crime))
        XCTAssertTrue(excluded.filters.genres.isEmpty)
        XCTAssertEqual(excluded.applying(.genre(.crime)).filters.excludedGenres, [])

        let disjoined = MediaSearchInterpretation(kinds: [.movie], filters: .init(anyGenres: [.comedy, .drama]))
        XCTAssertEqual(disjoined.parts, [.ownership, .watch, .kinds, .anyGenres, .order])
        XCTAssertEqual(disjoined.choice(for: .anyGenres), .anyGenres([.comedy, .drama]))
        let narrowed = disjoined.applying(.genre(.comedy), replacing: .anyGenres)
        XCTAssertEqual(narrowed.filters.anyGenres, [])
        XCTAssertEqual(narrowed.filters.genres, [.comedy])
    }

    func testEveryOfferedValueCanBeAppliedAndShown() {
        for filter in MediaSearchFilterKind.allCases {
            let empty = MediaSearchInterpretation(filters: .init())
            let choices: [MediaSearchChoice] = switch filter.entry() {
            case let .only(choice): [choice]
            case let .list(choices): choices
            case .search: []
            }
            for choice in choices {
                let applied = empty.applying(choice)
                XCTAssertFalse(applied.addableFilters(includesCatalog: true).contains(filter))
                XCTAssertEqual(applied.parts.compactMap(applied.choice(for:)).filter { $0 == choice }, [choice])
            }
            XCTAssertEqual(choices.isEmpty, MediaSearchNamePicker(adding: filter, includesTopics: true) != nil)
        }
        let library = MediaSearchInterpretation(filters: .init()).addableFilters(includesCatalog: false)
        XCTAssertEqual(library, [.genre, .person, .released, .kids, .stars, .ageRatings, .runtime, .studio])
    }

    func testAnExclusionIsAFilterOfItsOwn() {
        let person = MediaSearchFilters.Person(tmdbID: 500, name: "Tom Cruise"), excluded = MediaSearchFilters.Exclusion.person(person)
        let without = MediaSearchInterpretation(kinds: [.movie], filters: .init(people: [person])).applying(.excluded(excluded))
        XCTAssertEqual(without.parts, [.ownership, .watch, .kinds, .excluded(excluded), .order])
        XCTAssertEqual(without.applying(.person(person)).parts, [.ownership, .watch, .kinds, .person(person), .order], "Never both")
        XCTAssertTrue(without.removing(.excluded(excluded)).filters.exclusions.isEmpty)
        let marvel = MediaSearchFilters.Exclusion.studio(.init(tmdbIDs: [420], name: "Marvel"))
        let similar = without.applying(.excluded(marvel)).applying(.similar(.init(tmdbID: 107, name: "Snatch", kind: .movie)))
        XCTAssertEqual(similar.filters.exclusions, [excluded])
        XCTAssertEqual(similar.unapplied, ["no Marvel"], "Named, because nothing was checked against it")
    }

    // MARK: Similar titles

    func testTitlesLikeAnother() async throws {
        let snatch = MediaSearchFilters.Title(tmdbID: 107, name: "Snatch", year: 2000, kind: .movie)
        let server = LibraryStub(owned: [libraryCopy("local-ronin", ronin)])
        let model = model([server], discover: [heat, joker, casino], owned: [casino.id: libraryCopy("local-casino", casino)], resolve: { mentions, filters in
            var filters = filters
            if mentions == [.init("snatch", .similar, kinds: [.movie])] { (filters.similarTo, filters.order) = (snatch, .closest) }
            return .init(filters: filters, unresolved: filters.similarTo == nil ? mentions.map(\.text) : [])
        })
        await search(model, "movies similar to snatch")
        XCTAssertEqual(top(model), ["Casino", "Heat", "Joker"])
        XCTAssertTrue(server.requests.isEmpty, "A server doesn't know what is similar, and must not answer with everything.")
        let understood = try XCTUnwrap(model.interpretation)
        XCTAssertEqual(understood.parts, [.ownership, .watch, .similar, .order])
        XCTAssertEqual(understood.choice(for: .similar), .similar(snatch))
        XCTAssertEqual(understood.unapplied, [])
        XCTAssertEqual(understood.addableFilters(includesCatalog: true), [.genre, .released, .stars, .language])
        XCTAssertEqual(understood.removing(.similar).filters.order, .popular)

        await search(model, "movies like nothing known")
        XCTAssertEqual(model.interpretation?.missingName, "nothing known")
        XCTAssertEqual(model.interpretation?.isMissingTitle, true)
        XCTAssertEqual(top(model), [])
    }

    func testWhatSimilarTitlesCannotAnswerIsReported() {
        let fargo = MediaSearchFilters.Title(tmdbID: 60622, name: "Fargo", year: 2014, kind: .series)
        let asked = MediaSearchInterpretation(kinds: [.movie], filters: .init(
            genres: [.crime], people: [deNiro], isForKids: true, maximumRuntimeMinutes: 90, similarTo: fargo, isUnwatched: true, order: .bestKnown
        )).keepingWhatSimilarTitlesAnswer()
        XCTAssertEqual(asked.kinds, [.series])
        XCTAssertEqual(asked.filters, .init(genres: [.crime, .family], similarTo: fargo, isUnwatched: true, order: .closest))
        XCTAssertEqual(asked.unapplied, ["movies", "Robert De Niro", "kids", "length"])

        let crime = MediaSearchInterpretation(filters: .init(genres: [.crime]))
        XCTAssertTrue(crime.addableFilters(includesCatalog: true).contains(.similar))
        XCTAssertFalse(crime.addableFilters(includesCatalog: false).contains(.similar))
        XCTAssertFalse(crime.applying(.person(deNiro)).addableFilters(includesCatalog: true).contains(.similar), "Adding it would drop the actor")
        let added = crime.applying(.similar(fargo))
        XCTAssertEqual(added.filters, .init(genres: [.crime], similarTo: fargo, order: .closest))
        XCTAssertNil(added.applying(.kinds([.movie])).filters.similarTo, "Fargo is a show")
    }

    func testAPickedNameStandsInForTheUnknownOne() async throws {
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)])
        let model = model([server], discover: [joker])
        await search(model, "comedies with zzyzx qwfp in dolby atmos")
        let understood = try XCTUnwrap(model.interpretation).applying(.person(deNiro))
        XCTAssertNil(understood.missingName)
        XCTAssertEqual(understood.unapplied, ["dolby atmos"])
        model.refine(understood)
        await model.search()
        XCTAssertEqual(server.requests.last?.filters.people, [deNiro])
        XCTAssertEqual(top(model), ["Heat", "Joker"])
    }

    func testPickingANameSearchesGenresAndTopicsTogether() async throws {
        let nature = MediaSearchChoice.topic(.init(keywordIDs: [18330], name: "Nature"))
        let catalog = MediaSearchCatalog(resolve: { .init(filters: $1) }, discover: { _, _, _ in .init(items: [], next: nil) }, names: { request in
            if request.text.isEmpty || request.text == "nurture" { return .init(choices: [nature]) }
            return .init(choices: [nature], isGuess: !"nature".hasPrefix(request.text))
        })
        let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, catalog: catalog)
        var genre = try XCTUnwrap(MediaSearchNamePicker(adding: .genre, includesTopics: true))
        var names = await model.names(genre)
        XCTAssertEqual(names.choices.count, 12)
        XCTAssertEqual(names.choices.first, .genre(.action))
        genre.text = "com"
        names = await model.names(genre)
        XCTAssertEqual(names, .init(choices: [.genre(.comedy)]))
        genre.text = "nat"
        names = await model.names(genre)
        XCTAssertEqual(names, .init(choices: [nature]))
        genre.text = "horrer"
        names = await model.names(genre)
        XCTAssertTrue(names.isGuess)
        XCTAssertEqual(names.choices.first, .genre(.horror))
        var studio = try XCTUnwrap(MediaSearchNamePicker(adding: .studio, includesTopics: true))
        studio.text = "pix"
        names = await model.names(studio)
        XCTAssertEqual(names.choices, [.studio(.init(tmdbIDs: [3], name: "Pixar"))])

        let understood = MediaSearchInterpretation(
            filters: .init(genres: [.action], topicKeywordIDs: [1]), topic: "Torture", heard: ["Torture": "nurture"]
        )
        let topics = await model.alternatives(to: .topic, in: understood)
        XCTAssertEqual(topics, [nature])
        let genres = await model.alternatives(to: .genre(.action), in: understood)
        XCTAssertEqual(genres, [.genre(.comedy), .genre(.drama), .genre(.animation)])
    }

    func testMoviesHaveNoNetwork() {
        let shows = MediaSearchInterpretation(kinds: [.series], filters: .init(networkIDs: [49]), network: "hbo")
        XCTAssertTrue(shows.applying(.kinds([.movie])).filters.networkIDs.isEmpty)
        XCTAssertNil(shows.applying(.kinds([.movie])).network)
        XCTAssertEqual(shows.applying(.kinds([.series])), shows)
    }

    // MARK: Failure

    func testOneSideFailingKeepsTheOther() async {
        let offline = model([LibraryStub(error: AppError.serverUnreachable)], discover: [joker])
        await search(offline, "crime movies")
        XCTAssertEqual(top(offline), ["Joker"])
        XCTAssertTrue(offline.hasSourceFailures)

        let noCatalog = model([LibraryStub(owned: [libraryCopy("local-heat", heat)])], discover: { _, _, _ in throw AppError.serverUnreachable })
        await search(noCatalog, "crime movies")
        XCTAssertEqual(top(noCatalog), ["Heat"])
        XCTAssertTrue(noCatalog.discoveryFailed)
    }

    func testAProfileChangeDiscardsTheAnswer() async {
        let current = Flag(true)
        let model = model([], discover: { _, _, _ in
            await MainActor.run { current.value = false }
            return .init(items: [title("Private", 99)], next: nil)
        }, isCurrent: { current.value })
        await search(model, "crime movies")
        XCTAssertNil(model.state.value)
    }

    func testWithoutACatalogEverySearchStaysATitleSearch() async {
        let server = LibraryStub(owned: [libraryCopy("local-heat", heat)], titles: [libraryCopy("local-joker", joker)])
        let model = SearchViewModel(accounts: [server.account], debounceMilliseconds: 0)
        await search(model, "crime movies")
        XCTAssertEqual(top(model), ["Joker"])
        XCTAssertEqual(server.searched, ["crime movies"])
        XCTAssertTrue(server.requests.isEmpty)
    }

    // MARK: Support

    private typealias Resolve = @Sendable ([MediaSearchMention], MediaSearchFilters) async throws -> MediaSearchResolution

    private func model(
        _ servers: [LibraryStub], discover items: [MediaItem], owned: [String: MediaItem] = [:], disabled: Set<String> = [],
        pending: @escaping @Sendable ([MediaItem]) async -> [MediaItem] = { $0 }
    ) -> SearchViewModel {
        model(servers, discover: { _, kind, _ in .init(items: items.filter { $0.kind == kind }, next: nil) },
              owned: owned, disabled: disabled, pending: pending)
    }

    private func model(
        _ servers: [LibraryStub], discover items: [MediaItem], owned: [String: MediaItem] = [:], resolve: @escaping Resolve
    ) -> SearchViewModel {
        model(servers, discover: { _, kind, _ in .init(items: items.filter { $0.kind == kind }, next: nil) }, owned: owned, resolve: resolve)
    }

    private func model(
        _ servers: [LibraryStub], discover: MediaSearchCatalog.Discover?, owned: [String: MediaItem] = [:],
        disabled: Set<String> = [], isCurrent: @escaping @MainActor () -> Bool = { true },
        pending: @escaping @Sendable ([MediaItem]) async -> [MediaItem] = { $0 },
        resolve: @escaping Resolve = { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) }
    ) -> SearchViewModel {
        SearchViewModel(
            accounts: servers.map(\.account), debounceMilliseconds: 0, disabledLibraryKeys: { disabled },
            libraryIsCurrent: isCurrent,
            catalog: MediaSearchCatalog(
                resolve: resolve, discover: discover,
                matchLibrary: { items in items.map { owned[$0.id] ?? $0 } }, applyPendingWatches: pending
            )
        )
    }

    private func search(_ model: SearchViewModel, _ words: String) async {
        model.query = words
        await model.search()
    }

    private func top(_ model: SearchViewModel) -> [String] { section(model, .topResults) }

    func testFilteredSearchPaginatesSeamlesslyPast20ResultsForChristmasAndTypo() async throws {
        let allMovies = (1...55).map { title("Holiday Film \($0)", 10_000 + $0) }
        let pages: [[MediaItem]] = [
            Array(allMovies[0..<20]),
            Array(allMovies[20..<40]),
            Array(allMovies[40..<55])
        ]
        let viewModel = model([], discover: { filters, kind, cursor in
            XCTAssertEqual(kind, .movie)
            XCTAssertEqual(filters.topicKeywordIDs, [207317])
            let pageIndex = cursor?.page ?? 0
            guard pages.indices.contains(pageIndex) else { return .init(items: [], next: nil) }
            let next: MediaSearchDiscoveryPage.Cursor? = (pageIndex + 1 < pages.count)
                ? .init(page: pageIndex + 1, minimumVotes: nil) : nil
            return .init(items: pages[pageIndex], next: next)
        })

        // Typo "chrismtas movies" resolves to the Christmas topic and loads page 1 (20 titles) with hasMoreTitles = true.
        await search(viewModel, "chrismtas movies")
        XCTAssertEqual(top(viewModel).count, 20)
        XCTAssertEqual(top(viewModel).first, "Holiday Film 1")
        XCTAssertEqual(top(viewModel).last, "Holiday Film 20")
        XCTAssertTrue(viewModel.hasMoreTitles)

        // Seamless pagination loads page 2 (items 21...40) without reordering page 1.
        viewModel.loadMoreResults()
        let deadline1 = ContinuousClock.now + .seconds(3)
        while (viewModel.isLoadingMoreTitles || top(viewModel).count < 40) && ContinuousClock.now < deadline1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(top(viewModel).count, 40)
        XCTAssertEqual(top(viewModel).prefix(20), Array(allMovies[0..<20]).map(\.title)[...])
        XCTAssertEqual(top(viewModel).last, "Holiday Film 40")
        XCTAssertTrue(viewModel.hasMoreTitles)

        // Page 3 loads the remaining 15 titles (41...55) and clears hasMoreTitles.
        viewModel.loadMoreResults()
        let deadline2 = ContinuousClock.now + .seconds(3)
        while (viewModel.isLoadingMoreTitles || top(viewModel).count < 55) && ContinuousClock.now < deadline2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(top(viewModel).count, 55)
        XCTAssertEqual(top(viewModel).last, "Holiday Film 55")
        XCTAssertFalse(viewModel.hasMoreTitles)
    }

    func testDensityAwareConcurrentLookaheadScalesAndPreservesPageOrder() async throws {
        // Spacious/standard densities prefetch 2 pages concurrently; compact (7+ columns) prefetches 3.
        XCTAssertEqual(SearchViewModel.lookaheadPageCount(forColumns: 4), 2)
        XCTAssertEqual(SearchViewModel.lookaheadPageCount(forColumns: 6), 2)
        XCTAssertEqual(SearchViewModel.lookaheadPageCount(forColumns: 7), 3)
        XCTAssertEqual(SearchViewModel.lookaheadPageCount(forColumns: 8), 3)
        XCTAssertEqual(SearchViewModel.prefetchThreshold(forColumns: 4), 16)
        XCTAssertEqual(SearchViewModel.prefetchThreshold(forColumns: 6), 24)
        XCTAssertEqual(SearchViewModel.prefetchThreshold(forColumns: 8), 32)
        XCTAssertEqual(SearchViewModel.initialArtworkPreheatCount(forColumns: 6), 18)
        XCTAssertNotNil(SearchViewModel.initialPrefetchDeferralDelay(itemCount: 20, columns: 6))
        XCTAssertNil(SearchViewModel.initialPrefetchDeferralDelay(itemCount: 60, columns: 6))
        XCTAssertNil(SearchViewModel.initialPrefetchDeferralDelay(itemCount: 0, columns: 6))

        // 5 pages total (95 titles): page 1 paints immediately (20), then compact density (8 cols)
        // concurrently fetches pages 2, 3, and 4 (60 more -> 80 total) in strict page order,
        // and the next refill finishes with page 5 (15 more -> 95 total) and clears hasMoreTitles.
        let allMovies = (1...95).map { title("Holiday Film \($0)", 20_000 + $0) }
        let pages: [[MediaItem]] = [
            Array(allMovies[0..<20]),
            Array(allMovies[20..<40]),
            Array(allMovies[40..<60]),
            Array(allMovies[60..<80]),
            Array(allMovies[80..<95])
        ]
        let viewModel = model([], discover: { _, _, cursor in
            let pageIndex = (cursor?.page ?? 1) - 1
            guard pages.indices.contains(pageIndex) else { return .init(items: [], next: nil) }
            // Stagger later pages to arrive faster to verify strict ordering is preserved.
            if pageIndex == 1 { try? await Task.sleep(for: .milliseconds(30)) }
            let next: MediaSearchDiscoveryPage.Cursor? = (pageIndex + 1 < pages.count)
                ? .init(page: pageIndex + 2, minimumVotes: nil) : nil
            return .init(items: pages[pageIndex], next: next)
        })

        await search(viewModel, "christmas movies")
        XCTAssertEqual(top(viewModel).count, 20)
        XCTAssertTrue(viewModel.hasMoreTitles)

        viewModel.loadMoreResults(columns: 8)
        let deadline1 = ContinuousClock.now + .seconds(3)
        while (viewModel.isLoadingMoreTitles || top(viewModel).count < 80) && ContinuousClock.now < deadline1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(top(viewModel), Array(allMovies[0..<80]).map(\.title))
        XCTAssertTrue(viewModel.hasMoreTitles)

        viewModel.loadMoreResults(columns: 8)
        let deadline2 = ContinuousClock.now + .seconds(3)
        while (viewModel.isLoadingMoreTitles || top(viewModel).count < 95) && ContinuousClock.now < deadline2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(top(viewModel), allMovies.map(\.title))
        XCTAssertFalse(viewModel.hasMoreTitles)
    }

    private func section(_ model: SearchViewModel, _ kind: SearchSection.Kind) -> [String] {
        model.state.value?.first { $0.kind == kind }?.items.map(\.title) ?? []
    }
}

private func title(_ name: String, _ tmdb: Int, kind: MediaItemKind = .movie) -> MediaItem {
    MediaItem(id: "tmdb:\(kind.rawValue):\(tmdb)", title: name, kind: kind, providerIDs: ["Tmdb": String(tmdb)],
              availability: .unknown, locallyValidatedPlayableSource: false)
}

/// The library's own record of a catalog title.
private func libraryCopy(_ id: String, _ item: MediaItem) -> MediaItem {
    MediaItem(id: id, title: item.title, kind: item.kind, providerIDs: item.providerIDs, sourceAccountID: "home")
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

@MainActor
private final class Flag {
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

private final class LibraryStub: LibrarySearchFiltering, @unchecked Sendable {
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(id: "server", name: "Home", baseURL: URL(string: "http://host:8096")!, provider: .jellyfin),
        userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "fixture"
    )
    private let owned: [MediaItem]
    private let titles: [MediaItem]
    private let error: (any Error)?
    private let lock = NSLock()
    private var recorded: [(filters: MediaSearchFilters, library: String)] = []
    private var queries: [String] = []
    var search: (@Sendable (String) -> [MediaItem])?

    init(owned: [MediaItem] = [], titles: [MediaItem] = [], error: (any Error)? = nil) {
        self.owned = owned
        self.titles = titles
        self.error = error
    }

    var account: ResolvedAccount { ResolvedAccount(account: .init(id: "home", from: session), provider: self) }
    var searched: [String] { lock.withLock { queries } }
    var requests: [(filters: MediaSearchFilters, library: String)] {
        get { lock.withLock { recorded } }
        set { lock.withLock { recorded = newValue } }
    }

    func libraryItems(
        matching filters: MediaSearchFilters, in libraryID: String, kind: MediaItemKind, page: PageRequest
    ) async throws -> LibrarySearchPage {
        lock.withLock { recorded.append((filters, libraryID)) }
        if let error { throw error }
        return .init(items: owned.filter { $0.kind == kind }, nextStartIndex: nil)
    }

    func search(query: String, limit: Int) async throws -> [MediaItem] {
        lock.withLock { queries.append(query) }
        return search?(query) ?? titles
    }

    func libraries() async throws -> [MediaLibrary] {
        [.init(id: "films", title: "Films", kind: .movie), .init(id: "shows", title: "Shows", kind: .series),
         .init(id: "songs", title: "Songs", kind: .folder, isMusic: true)]
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

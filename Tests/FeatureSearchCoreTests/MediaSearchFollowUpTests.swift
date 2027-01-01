import CoreModels
import XCTest
@testable import CoreNetworking
@testable import FeatureSearchCore

@MainActor
final class MediaSearchFollowUpTests: XCTestCase {
    private typealias Filters = MediaSearchFilters

    private let now = MediaItem.calendarDayReleaseDate(from: "2026-12-23")!.addingTimeInterval(43_200)

    private var documentaries: MediaSearchInterpretation {
        .init(kinds: [.movie], filters: .init(
            genres: [.documentary], released: Filters.years(2025...2025), topicKeywordIDs: [18330], order: .topRated
        ), topic: "nature")
    }
    private var deNiroMovies: MediaSearchInterpretation {
        .init(kinds: [.movie], filters: .init(people: [deNiro], order: .bestKnown))
    }
    private var kidsMovies: MediaSearchInterpretation {
        .init(kinds: [.movie], filters: .init(isForKids: true, isUnwatched: true))
    }

    // MARK: The sixteen sentences

    /// Replies recorded from three models, in the order of the sentences.
    private let recorded: [(sentence: String, replies: [String])] = [
        ("change documentary to action", same(#"{"change":{"genres":["action"]}}"#)),
        ("show me the most recent movies not just 2025", same(#"{"change":{"years":null,"sort":"newest"}}"#)),
        ("change the rating to 4 or better", same(#"{"change":{"stars":[4,null]}}"#)),
        ("only ones i dont own", same(#"{"change":{"library":"not owned"}}"#)),
        ("also with al pacheeno", same(#"{"change":{"people":["Robert De Niro","Al Pacino"]}}"#)),
        ("no cartoons", same(#"{"change":{"without_genres":["animation"]}}"#)),
        ("under 90 minutes", same(#"{"change":{"minutes":[null,90]}}"#)),
        ("make it tv shows", same(#"{"change":{"kind":"show"}}"#)),
        ("forget the actor just crime movies from the 90s", same(#"{"change":{"people":null,"genres":["crime"],"years":[1990,1999]}}"#)),
        ("movies similar to snatch", [
            #"{"new":true,"change":{"similar_to":"Snatch (2000)","sort":"most similar"}}"#,
            #"{"new":true,"change":{"kind":"movie","similar_to":"Snatch"}}"#,
            #"{"new":true,"change":{"kind":"movie","similar_to":"Snatch"}}"#
        ]),
        ("go back", same(#"{"undo": true}"#)),
        ("play the first one", [
            #"{"cannot": "I can't play titles. I can only change the search filters."}"#,
            #"{"cannot":"Cannot play titles."}"#, #"{"cannot":"I cannot play titles, only change search filters."}"#
        ]),
        ("in dolby atmos", [
            #"{"cannot": "No audio format filter exists"}"#, #"{"cannot":"Dolby Atmos is not an available filter"}"#,
            #"{"cannot":"Cannot filter by Dolby Atmos or audio format."}"#
        ]),
        ("what was that movie where a guy relives the same day over and over in a small town",
         same(#"{"suggest": ["Groundhog Day (1993)"]}"#)),
        ("include the ones weve seen too", same(#"{"change":{"watched":null}}"#)),
        ("korean ones from the last five years in hdr", [
            #"{"change":{"language":"ko","years":[2022,2026]},"skipped":"hdr"}"#,
            #"{"change":{"language":"ko","years":[2022,2026]},"skipped":"in hdr"}"#,
            #"{"change":{"language":"ko","years":[2022,2026]},"skipped":"in hdr"}"#
        ])
    ]

    func testRecordedRepliesToEverySentence() async throws {
        let currents = [
            documentaries, documentaries, documentaries, deNiroMovies, deNiroMovies, kidsMovies, kidsMovies, documentaries,
            deNiroMovies, documentaries, deNiroMovies, deNiroMovies, deNiroMovies, documentaries, kidsMovies, deNiroMovies
        ]
        XCTAssertEqual(recorded.count, 16)
        for (index, (sentence, replies)) in recorded.enumerated() {
            let current = currents[index]
            for reply in replies {
                let outcome = await read(reply, sentence, current: current)
                var expected = current.filters
                var kinds = current.kinds
                switch index {
                case 0: expected.genres = [.action]
                case 1: (expected.released, expected.order) = (nil, .newest)
                case 2: expected.stars = 4...5
                case 3: expected.ownership = .notOwned
                case 4: expected.people = [deNiro, pacino]
                case 5: expected.excludedGenres = [.animation]
                case 6: expected.maximumRuntimeMinutes = 90
                case 7: kinds = [.series]
                case 8: expected = .init(genres: [.crime], released: Filters.years(1990...1999))
                case 9: expected = .init(similarTo: snatch, order: .closest)
                case 10:
                    XCTAssertEqual(outcome, .undone, sentence)
                    continue
                case 11, 12:
                    guard case let .cannot(reason, skipped) = outcome else { return XCTFail("\(sentence): \(outcome)") }
                    XCTAssertNotNil(reason)
                    XCTAssertEqual(skipped, [])
                    continue
                case 13:
                    XCTAssertEqual(outcome, .title("Groundhog Day"), sentence)
                    continue
                case 14: expected.isUnwatched = false
                default: (expected.originalLanguage, expected.released) = ("ko", Filters.years(2022...2026))
                }
                guard case let .changed(result, skipped) = outcome else { return XCTFail("\(sentence): \(outcome)") }
                XCTAssertEqual(result.filters, expected, sentence)
                XCTAssertEqual(result.kinds, kinds, sentence)
                XCTAssertEqual(skipped.map { $0.replacingOccurrences(of: "in ", with: "") }, index == 15 ? ["hdr"] : [], sentence)
                XCTAssertEqual(result.unapplied, skipped, sentence)
            }
        }
    }

    // MARK: The request

    func testTheFiltersAreNamedAsTheInstructionsNameThem() {
        let reader = reader("{}")
        func user(_ current: MediaSearchInterpretation?) -> String {
            reader.messages("go", current: current)[1].content.components(separatedBy: "\n")[1]
        }
        XCTAssertEqual(user(documentaries),
                       #"Current: {"genres":["documentary"],"kind":"movie","sort":"top rated","topic":"nature","years":[2025,2025]}"#)
        XCTAssertEqual(user(deNiroMovies), #"Current: {"kind":"movie","people":["Robert De Niro"],"sort":"best known"}"#)
        XCTAssertEqual(user(kidsMovies), #"Current: {"kids":true,"kind":"movie","watched":false}"#)
        XCTAssertEqual(user(nil), "Current: {}")
        let everything = MediaSearchInterpretation(kinds: [.series], filters: .init(
            excludedGenres: [.scienceFiction], exclusions: [.person(deNiro)], stars: 1...2.5, newWithinDays: 30, maximumRuntimeMinutes: 45,
            originalLanguage: "ko", studio: .init(tmdbIDs: [3], name: "Pixar"), networkIDs: [49], ownership: .owned, is4K: true
        ), network: "HBO")
        XCTAssertEqual(user(everything), #"Current: {"kind":"show","language":"ko","library":"owned","minutes":[null,45],"network":"HBO","#
                       + #""new":true,"stars":[null,2.5],"studio":"Pixar","without":["Robert De Niro"],"without_genres":["science fiction"]}"#)
    }

    func testOnlyTheInstructionsDateFiltersAndSentenceAreSent() async throws {
        let server = SecretServer()
        let sent = Box<[AIChatMessage]>([])
        let model = SearchViewModel(accounts: [server.account], debounceMilliseconds: 0, catalog: catalog())
        await search(model, "crime movies")
        XCTAssertNotNil(model.state.value, "The library's titles are on screen")
        model.refine(try XCTUnwrap(model.interpretation).applying(.person(deNiro))
            .applying(.topic(.init(keywordIDs: [424_242], name: "heist"))))
        _ = await model.followUp("  under two hours \n") { messages in
            await MainActor.run { sent.value = messages }
            return "{}"
        }
        let today = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        XCTAssertEqual(sent.value, [
            .init(.system, MediaSearchFollowUpInstructions.text),
            .init(.user, "Today: \(today)\nCurrent: "
                  + #"{"genres":["crime"],"kind":"movie","people":["Robert De Niro"],"sort":"best known","topic":"heist"}"#
                  + "\nViewer: under two hours")
        ])
    }

    // MARK: Reading replies

    func testJSONIsFoundInsideOtherText() async {
        for reply in [
            "```json\n{\"change\":{\"genres\":[\"action\"]}}\n```",
            "Sure {not json}. Here: {\"change\":{\"genres\":[\"Action\"]}} Enjoy {the} films!",
            "{\"note\":\"ignored\"} then {\"change\":{\"genres\":\"action\"},\"why\":\"a } brace\"}"
        ] {
            guard case let .changed(result, _) = await read(reply, current: documentaries) else { return XCTFail(reply) }
            XCTAssertEqual(result.filters.genres, [.action], reply)
        }
    }

    func testBadJSONCannotBeDone() async {
        for reply in ["", "I can do that!", "{\"change\":", "[1,2]", "{\"answer\":\"yes\"}", "{}", "{\"change\":{}}",
                      "{\"change\":\"action\"}", String(repeating: "{", count: 100_000)] {
            let outcome = await read(reply, current: documentaries)
            XCTAssertEqual(outcome, .cannot(reason: nil, skipped: []), String(reply.prefix(40)))
        }
    }

    func testDisallowedValuesAreDroppedAndReported() async {
        let invalid = #""kind":"opera","genres":["anime"],"stars":[4,15],"minutes":[120,60],"years":[3000,null],"#
            + #""language":"korean","sort":"most similar","library":"rented","watched":"maybe","kids":"yes","resolution":"8k""#
        let refused = ["opera", "anime", "years", "stars", "minutes", "korean", "yes", "maybe", "rented", "most similar", "8k"]
        guard case let .cannot(_, skipped) = await read("{\"change\":{\(invalid)}}", current: documentaries) else {
            return XCTFail("Nothing allowed was asked for")
        }
        XCTAssertEqual(skipped, refused)
        guard case let .changed(result, added) = await read("{\"change\":{\(invalid),\"new\":true}}", current: documentaries) else {
            return XCTFail("One value is allowed")
        }
        var expected = documentaries.filters
        expected.newWithinDays = 30
        XCTAssertEqual(result.filters, expected)
        XCTAssertEqual(added, refused)

        for reply in [#"{"new":true,"change":{"stars":"high"}}"#, #"{"change":{"minutes":90}}"#, #"{"change":{"years":[2025]}}"#,
                      #"{"change":{"stars":true}}"#, #"{"change":{"minutes":[1.5,null]}}"#, #"{"change":{"people":[1]}}"#] {
            guard case .cannot = await read(reply, current: documentaries) else { return XCTFail(reply) }
        }
        guard case let .changed(partial, _) = await read(#"{"change":{"genres":["comedy","anime"]}}"#, current: documentaries)
        else { return XCTFail("Comedy is allowed") }
        XCTAssertEqual(partial.filters.genres, [.documentary, .comedy], "With one value refused, nothing is taken away")
    }

    func testWatchedAnyGenresAndWritersFollowUpParity() async {
        for (json, expected) in [
            ("true", MediaSearchFilters.WatchState.watched),
            ("false", .unwatched),
            (#""in_progress""#, .inProgress),
            ("null", .any)
        ] {
            guard case let .changed(result, skipped) = await read(#"{"change":{"watched":\#(json)}}"#, current: kidsMovies) else {
                return XCTFail(json)
            }
            XCTAssertEqual(result.filters.watchState, expected, json)
            XCTAssertEqual(skipped, [], json)
        }
        guard case let .changed(disjoined, skippedAny) = await read(
            #"{"change":{"any_genres":["comedy","drama"]}}"#, current: deNiroMovies
        ) else { return XCTFail("any_genres") }
        XCTAssertEqual(disjoined.filters.anyGenres, [.comedy, .drama])
        XCTAssertEqual(skippedAny, [])

        guard case let .changed(clearedAny, _) = await read(
            #"{"change":{"any_genres":null}}"#, current: disjoined
        ) else { return XCTFail("clear any_genres") }
        XCTAssertTrue(clearedAny.filters.anyGenres.isEmpty)

        let writer = MediaSearchFilters.Person(tmdbID: 13520, name: "Aaron Sorkin", role: .writer)
        let writerCatalog = MediaSearchCatalog(resolve: { mentions, filters in
            var result = MediaSearchResolution(filters: filters)
            for mention in mentions {
                if mention.text == "Aaron Sorkin", mention.role == .writer {
                    result.filters.people.insert(writer)
                } else {
                    result.unresolved.append(mention.text)
                }
            }
            return result
        }, discover: { _, _, _ in .init(items: [], next: nil) })
        guard case let .changed(written, skippedWriter) = await read(
            #"{"change":{"writers":["Aaron Sorkin"]}}"#, current: deNiroMovies, catalog: writerCatalog
        ) else { return XCTFail("writers") }
        XCTAssertEqual(written.filters.people, [deNiro, writer])
        XCTAssertEqual(skippedWriter, [])

        let serialized = reader("{}").messages("go", current: MediaSearchInterpretation(
            kinds: [.movie],
            filters: .init(anyGenres: [.comedy, .drama], people: [deNiro, writer], watchState: .inProgress)
        ))[1].content
        XCTAssertTrue(serialized.contains(#""any_genres":["comedy","drama"]"#), serialized)
        XCTAssertTrue(serialized.contains(#""people":["Robert De Niro"]"#), serialized)
        XCTAssertTrue(serialized.contains(#""writers":["Aaron Sorkin"]"#), serialized)
        XCTAssertTrue(serialized.contains(#""watched":"in_progress""#), serialized)

        guard case let .changed(hyphenated, _) = await read(#"{"change":{"watched":"in-progress"}}"#, current: kidsMovies) else {
            return XCTFail("in-progress")
        }
        XCTAssertEqual(hyphenated.filters.watchState, .inProgress)

        let sorkinCast = MediaSearchFilters.Person(tmdbID: 13520, name: "Aaron Sorkin", role: .cast)
        let castSearch = MediaSearchInterpretation(kinds: [.movie], filters: .init(people: [sorkinCast]))
        guard case let .changed(switchedRole, _) = await read(
            #"{"change":{"writers":["Aaron Sorkin"]}}"#, current: castSearch, catalog: writerCatalog
        ) else { return XCTFail("switch role to writer") }
        XCTAssertEqual(switchedRole.filters.people, [writer])

        let comedy = MediaSearchInterpretation(kinds: [.movie], filters: .init(genres: [.comedy]))
        let comedyOrDrama = comedy.applying(.anyGenres([.comedy, .drama]))
        XCTAssertEqual(comedyOrDrama.filters.genres, [])
        XCTAssertEqual(comedyOrDrama.filters.anyGenres, [.comedy, .drama])

        let singleAny = comedy.applying(.anyGenres([.drama]))
        XCTAssertEqual(singleAny.filters.genres, [.comedy, .drama])
        XCTAssertEqual(singleAny.filters.anyGenres, [])

        let collapsedByExclude = comedyOrDrama.applying(.excludedGenre(.drama))
        XCTAssertEqual(collapsedByExclude.filters.genres, [.comedy])
        XCTAssertEqual(collapsedByExclude.filters.anyGenres, [])
        XCTAssertEqual(collapsedByExclude.filters.excludedGenres, [.drama])

        guard case let .changed(partialAny, partialSkipped) = await read(
            #"{"change":{"any_genres":["action","anime"]}}"#, current: comedyOrDrama
        ) else { return XCTFail("partial any_genres") }
        XCTAssertEqual(partialAny.filters.anyGenres, [.comedy, .drama, .action])
        XCTAssertEqual(partialSkipped, ["anime"])
    }

    func testOpenEndedYears() async {
        for (years, expected) in [("[2020,null]", 2020...2026), ("[null,1979]", 1900...1979), ("[2028,null]", 2028...2028)] {
            guard case let .changed(result, _) = await read("{\"change\":{\"years\":\(years)}}", current: nil) else {
                return XCTFail(years)
            }
            XCTAssertEqual(result.releaseYears, expected)
        }
    }

    // MARK: Names

    func testAnUnknownNameIsReportedAndNeverWidens() async {
        for (change, current) in [
            (#""people":["Zzyzx Qwfp"]"#, deNiroMovies), (#""people":["Robert De Niro","Zzyzx Qwfp"]"#, deNiroMovies),
            (#""people":["Zzyzx Qwfp"],"genres":["comedy"]"#, documentaries), (#""studio":"Zzyzx Qwfp""#, documentaries),
            (#""network":"Zzyzx Qwfp""#, documentaries), (#""similar_to":"Zzyzx Qwfp""#, documentaries),
            (#""topic":"Zzyzx Qwfp""#, deNiroMovies)
        ] {
            let outcome = await read("{\"change\":{\(change)}}", current: current)
            XCTAssertEqual(outcome, .cannot(reason: nil, skipped: ["Zzyzx Qwfp"]), change)
        }
        let cleared = await read(#"{"new":true,"change":{"people":["Zzyzx Qwfp"],"genres":["comedy"]}}"#, current: deNiroMovies)
        XCTAssertEqual(cleared, .cannot(reason: nil, skipped: ["Zzyzx Qwfp"]))

        // With something still standing in the name's place, the rest of the sentence applies.
        guard case let .changed(result, skipped) = await read(
            #"{"change":{"people":["Zzyzx Qwfp"],"genres":["crime"]}}"#, current: deNiroMovies
        ) else { return XCTFail("The actor stays") }
        XCTAssertEqual(result.filters.people, [deNiro])
        XCTAssertEqual(result.filters.genres, [.crime])
        XCTAssertEqual(skipped, ["Zzyzx Qwfp"])
        guard case let .changed(added, _) = await read(#"{"change":{"people":["Al Pacino","Zzyzx Qwfp"]}}"#, current: deNiroMovies)
        else { return XCTFail("One name is known") }
        XCTAssertEqual(added.filters.people, [deNiro, pacino])
    }

    func testAFailedLookupIsAnUnknownName() async {
        let failing = MediaSearchCatalog(resolve: { _, _ in throw AppError.serverUnreachable }, discover: catalog().discover)
        let outcome = await read(#"{"change":{"people":["Al Pacino"]}}"#, current: documentaries, catalog: failing)
        XCTAssertEqual(outcome, .cannot(reason: nil, skipped: ["Al Pacino"]))
    }

    func testStudiosNetworksAndTopicsUseTheKnownNames() async {
        guard case let .changed(result, skipped) = await read(
            #"{"change":{"studio":"Studio Ghibli","network":"Disney+","topic":"time travel"}}"#, current: documentaries
        ) else { return XCTFail("All are known") }
        XCTAssertEqual(result.filters.studio?.tmdbIDs, [10342])
        XCTAssertEqual(result.filters.networkIDs, [2739])
        XCTAssertEqual(result.network, "Disney+")
        XCTAssertEqual(result.kinds, [.series], "Networks mean shows")
        XCTAssertEqual(result.filters.topicKeywordIDs, [4379])
        XCTAssertEqual(result.topic, "time travel")
        XCTAssertEqual(skipped, [])
    }

    func testExistingRulesHoldForSimilarTitles() async {
        let like = MediaSearchInterpretation(filters: .init()).applying(.similar(snatch))
        guard case let .changed(shows, _) = await read(#"{"change":{"kind":"show"}}"#, current: like) else { return XCTFail("kind") }
        XCTAssertNil(shows.filters.similarTo)
        guard case let .changed(result, skipped) = await read(#"{"change":{"similar_to":"Snatch"}}"#, current: documentaries)
        else { return XCTFail("similar") }
        XCTAssertNil(result.topic)
        XCTAssertEqual(skipped, ["nature"])
    }

    func testADescribedTitleThatDoesNotExistCannotBeDone() async {
        let outcome = await read(#"{"suggest":["No Such Film (1999)","Groundhog Day (1960)"]}"#, current: documentaries)
        XCTAssertEqual(outcome, .cannot(reason: nil, skipped: ["No Such Film (1999)"]))
        let second = await read(#"{"suggest":["No Such Film","Groundhog Day"]}"#, current: documentaries)
        XCTAssertEqual(second, .title("Groundhog Day"))
    }

    // MARK: A kids profile

    func testAKidsProfileStaysInTheLibraryWhateverTheReplySays() async {
        let lookups = Box(0)
        let libraryOnly = MediaSearchCatalog(resolve: { mentions, filters in
            await MainActor.run { lookups.value += 1 }
            return .init(filters: filters, unresolved: mentions.map(\.text))
        }, discover: nil, names: { _ in
            await MainActor.run { lookups.value += 1 }
            return .init()
        })
        let reply = #"{"change":{"library":"not owned","topic":"heist","similar_to":"Snatch","network":"HBO","new":true,"#
            + #""language":"ko","genres":["action"]}}"#
        guard case let .changed(result, skipped) = await read(reply, current: kidsMovies, catalog: libraryOnly) else {
            return XCTFail("The genre applies")
        }
        var expected = kidsMovies.filters
        expected.genres = [.action]
        XCTAssertEqual(result.filters, expected)
        XCTAssertEqual(result.kinds, [.movie])
        XCTAssertEqual(skipped, ["Snatch", "heist", "HBO", "new", "ko", "not owned"])
        let suggested = await read(#"{"suggest":["Heat (1995)"]}"#, current: kidsMovies, catalog: libraryOnly)
        XCTAssertEqual(suggested, .title("Heat"), "Searched for in the library only")
        XCTAssertEqual(lookups.value, 0)
    }

    // MARK: On screen

    func testASentenceIsOneStepForUndo() async throws {
        let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, catalog: catalog())
        await search(model, "crime movies")
        let first = try XCTUnwrap(model.interpretation)
        XCTAssertFalse(model.canUndoFollowUp)
        _ = await model.followUp("shows under 90 minutes, top rated") { _ in
            #"{"change":{"kind":"show","minutes":[null,90],"sort":"top rated"}}"#
        }
        await model.search()
        let second = try XCTUnwrap(model.interpretation)
        XCTAssertEqual(second.filters.maximumRuntimeMinutes, 90)

        let described = await model.followUp("the groundhog one") { _ in #"{"suggest":["Groundhog Day (1993)"]}"# }
        XCTAssertEqual(described, .title("Groundhog Day"))
        XCTAssertEqual(model.query, "Groundhog Day")
        XCTAssertNil(model.interpretation)

        let undone = await model.followUp("go back") { _ in #"{"undo":true}"# }
        XCTAssertEqual(undone, .undone)
        XCTAssertEqual(model.query, "crime movies")
        XCTAssertEqual(model.interpretation, second)
        XCTAssertEqual(model.refinement, second)
        XCTAssertTrue(model.undoFollowUp())
        XCTAssertEqual(model.interpretation, first)
        XCTAssertNil(model.refinement)
        XCTAssertFalse(model.undoFollowUp())
        let nothing = await model.followUp("go back") { _ in #"{"undo":true}"# }
        XCTAssertEqual(nothing, .nothingToUndo)

        _ = await model.followUp("kids") { _ in #"{"change":{"kids":true}}"# }
        model.query = "something else"
        XCTAssertFalse(model.canUndoFollowUp, "Typing starts over")
    }

    func testAFailureLeavesTheSearchAndSaysWhy() async throws {
        let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, catalog: catalog())
        await search(model, "crime movies")
        let before = model.interpretation
        for reason in [AIEndpointCheck.keyRejected, .unknownModel, .unreachable, .notCompatible, .limitReached] {
            let outcome = await model.followUp("shows") { _ in throw AIEndpointFailure(reason: reason) }
            XCTAssertEqual(outcome, .failed(reason))
        }
        XCTAssertEqual(model.interpretation, before)
        XCTAssertNil(model.refinement)
        XCTAssertFalse(model.canUndoFollowUp)
    }

    func testANewerSentenceAnEditOrTypingCancelsAnOlderRequest() async throws {
        enum Interruption: CaseIterable { case sentence, edit, typing }
        for interruption in Interruption.allCases {
            let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, catalog: catalog())
            await search(model, "crime movies")
            let gate = Gate()
            let older = Task {
                await model.followUp("shows") { _ in
                    await gate.wait() // Ignores cancellation, like a reply already on its way.
                    return #"{"change":{"kind":"show"}}"#
                }
            }
            await gate.entered()
            switch interruption {
            case .sentence: _ = await model.followUp("kids") { _ in #"{"change":{"kids":true}}"# }
            case .edit: model.refine(try XCTUnwrap(model.interpretation).applying(.watch(.unwatched)))
            case .typing: model.query = "drama movies"
            }
            let after = model.interpretation
            gate.open()
            let outcome = await older.value
            XCTAssertEqual(outcome, .cancelled, "\(interruption)")
            XCTAssertEqual(model.interpretation, after, "\(interruption)")
            XCTAssertNotEqual(model.interpretation?.kinds, [.series])
        }
    }

    func testAProfileChangeDiscardsTheReply() async {
        let isCurrent = Box(true)
        let model = SearchViewModel(accounts: [], debounceMilliseconds: 0, libraryIsCurrent: { isCurrent.value }, catalog: catalog())
        await search(model, "crime movies")
        let outcome = await model.followUp("shows") { _ in
            await MainActor.run { isCurrent.value = false }
            return #"{"change":{"kind":"show"}}"#
        }
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(model.refinement)
    }

    // MARK: Support

    private func reader(_ reply: String, catalog: MediaSearchCatalog? = nil) -> MediaSearchFollowUp {
        .init(catalog: catalog ?? self.catalog(), answer: { _ in reply }, now: now)
    }

    private func read(
        _ reply: String, _ sentence: String = "go", current: MediaSearchInterpretation?, catalog: MediaSearchCatalog? = nil
    ) async -> MediaSearchFollowUpOutcome {
        await reader(reply, catalog: catalog).read(sentence, current: current)
    }

    private func catalog() -> MediaSearchCatalog {
        MediaSearchCatalog(resolve: { mentions, filters in
            var result = MediaSearchResolution(filters: filters)
            for mention in mentions {
                if let person = [deNiro, pacino].first(where: { $0.name == mention.text }), mention.role == .unspecified {
                    result.filters.people.insert(person)
                } else if mention.role == .similar, mention.text == "Snatch" {
                    result.filters.similarTo = snatch
                } else {
                    result.unresolved.append(mention.text)
                }
            }
            return result
        }, discover: { _, _, _ in .init(items: [], next: nil) }, names: { request in
            guard request.kind == .title, request.includesOnline, request.text == "Groundhog Day" else { return .init() }
            return .init(choices: [.similar(.init(tmdbID: 137, name: "Groundhog Day", year: 1993, kind: .movie))])
        })
    }

    private func search(_ model: SearchViewModel, _ words: String) async {
        model.query = words
        await model.search()
    }
}

private let deNiro = MediaSearchFilters.Person(tmdbID: 380, name: "Robert De Niro")
private let pacino = MediaSearchFilters.Person(tmdbID: 1158, name: "Al Pacino")
private let snatch = MediaSearchFilters.Title(tmdbID: 107, name: "Snatch", year: 2000, kind: .movie)

private func same(_ reply: String) -> [String] { [reply, reply, reply] }

@MainActor
private final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Holds a reply back until the test lets it go.
private final class Gate: @unchecked Sendable {
    private let arrival = AsyncStream.makeStream(of: Void.self)
    private let release = AsyncStream.makeStream(of: Void.self)

    /// Not cancellable, so the reply arrives after the request was dropped.
    func wait() async {
        arrival.continuation.yield()
        await Task.detached { [stream = release.stream] in for await _ in stream { break } }.value
    }

    func entered() async { for await _ in arrival.stream { break } }
    func open() { release.continuation.yield() }
}

private final class SecretServer: MediaProvider, @unchecked Sendable {
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(id: "secret-server-id", name: "Secret Server Name",
                            baseURL: URL(string: "https://secret.example")!, provider: .jellyfin),
        userID: "secret-user", userName: "Secret Viewer", deviceID: "secret-device", accessToken: "secret-token"
    )
    var account: ResolvedAccount {
        .init(account: Account(id: "home", server: session.server, userID: session.userID,
                               userName: session.userName, deviceID: session.deviceID), provider: self)
    }

    func search(query: String, limit: Int) async throws -> [MediaItem] {
        [MediaItem(id: "secret-item", title: "Crime Movies", kind: .movie)]
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        throw AppError.notFound
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

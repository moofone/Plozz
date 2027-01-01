import CoreModels
import XCTest
@testable import CoreNetworking
@testable import FeatureSearchCore

/// When Ask AI is offered, and what each outcome of a sentence says and shows.
@MainActor
final class MediaSearchAskTests: XCTestCase {
    private typealias Filters = MediaSearchFilters
    private typealias Note = MediaSearchFollowUpNote

    private let endpoint = AIEndpoint(baseURL: URL(string: "https://ai.example.com:8443/v1")!, model: "any")

    // MARK: The button

    func testOfferedOnlyWithASavedServiceAndNeverOnAKidsProfile() {
        XCTAssertEqual(MediaSearchAssistant(endpoint: endpoint, isKids: false)?.host, "ai.example.com")
        XCTAssertNil(MediaSearchAssistant(endpoint: nil, isKids: false))
        XCTAssertNil(MediaSearchAssistant(endpoint: endpoint, isKids: true))
    }

    func testAnEmptySearchBoxOffersNothing() {
        var saved: MediaSearchAssistant?
        let catalog = MediaSearchCatalog(resolve: { _, filters in .init(filters: filters) }, discover: nil)
        let model = SearchViewModel(accounts: [], catalog: catalog, assistant: { saved })
        model.query = "joker"
        XCTAssertNil(model.assistant, "Nothing saved")
        saved = MediaSearchAssistant(endpoint: endpoint, isKids: false)
        XCTAssertNotNil(model.assistant, "A plain title search has it too")
        for empty in ["", "   "] {
            model.query = empty
            XCTAssertNil(model.assistant)
        }
        let titlesOnly = SearchViewModel(accounts: [], assistant: { saved })
        titlesOnly.query = "joker"
        XCTAssertNil(titlesOnly.assistant, "Nothing to filter with")
    }

    // MARK: The line

    private var comedies: MediaSearchInterpretation {
        .init(kinds: [.movie], filters: .init(genres: [.comedy], released: Filters.years(2025...2025)))
    }

    func testAChangeListsWhatWasReplacedAddedAndRemovedAndLightsIt() throws {
        let person = Filters.Person(tmdbID: 1, name: "Al Pacino")
        let after = MediaSearchInterpretation(kinds: [.movie], filters: .init(genres: [.horror], people: [person], order: .newest))
        let note = try XCTUnwrap(note(.changed(after, skipped: []), before: comedies, after: after, canUndo: true))
        XCTAssertEqual(note.changes, [
            .replaced(.genre(.comedy), with: .genre(.horror)), .added(.person(person)),
            .replaced(.order(.popular), with: .order(.newest)), .removed(.released(Filters.years(2025...2025)!))
        ])
        XCTAssertNil(note.message)
        XCTAssertEqual(note.changedParts, [.genre(.horror), .person(person), .order])
        XCTAssertTrue(note.offersUndo)
        XCTAssertFalse(note.isWarning)
        assertShows(note, .applied, .done, for: .seconds(1))
    }

    func testFiltersAddedToATitleSearchAreOnlyAdditions() throws {
        let after = MediaSearchInterpretation(kinds: [.movie], filters: .init(isUnwatched: true))
        let note = try XCTUnwrap(note(.changed(after, skipped: []), before: nil, after: after))
        XCTAssertEqual(note.changes, [.added(.watch(.unwatched)), .added(.kinds([.movie]))])
    }

    func testOwnershipGoesUnmentionedWithoutOutsideTitles() throws {
        let after = MediaSearchInterpretation(filters: .init(isForKids: true, ownership: .owned))
        let note = try XCTUnwrap(note(
            .changed(after, skipped: []), before: .init(filters: .init()), after: after, includesOutsideTitles: false
        ))
        XCTAssertEqual(note.changes, [.added(.kids)])
    }

    func testSkippedWordsAreNamedAfterTheChanges() throws {
        var after = comedies
        after.filters.isUnwatched = true
        let note = try XCTUnwrap(note(.changed(after, skipped: ["in HDR"]), before: comedies, after: after, canUndo: true))
        XCTAssertEqual(note.changes, [.replaced(.watch(.any), with: .watch(.unwatched))])
        XCTAssertEqual(text(note), "Can’t filter by “in HDR”.")
        XCTAssertEqual(note.skipped, ["in HDR"])
        XCTAssertTrue(note.isWarning)
        XCTAssertTrue(note.offersUndo)
        assertShows(note, .cannot, .cannot, for: .milliseconds(1_650))
    }

    func testAskingForWhatAppliesAlreadyOffersNoUndo() throws {
        let note = try XCTUnwrap(note(.changed(comedies, skipped: []), before: comedies, after: comedies, canUndo: true))
        XCTAssertEqual(text(note), "Already set that way.")
        XCTAssertFalse(note.offersUndo)
        XCTAssertNil(note.screen, "Nothing changed, so the screen closes at once")
        XCTAssertEqual(note.mood, .ready)
    }

    func testTitleSearchUndoneAndNothingToUndo() throws {
        let title = try XCTUnwrap(note(.title("Groundhog Day"), before: comedies, after: nil, canUndo: true))
        XCTAssertEqual(text(title), "Searched for “Groundhog Day”.")
        XCTAssertTrue(title.offersUndo)
        assertShows(title, .applied, .done, for: .seconds(1))

        var before = comedies
        before.filters.isUnwatched = true
        let undone = try XCTUnwrap(note(.undone, before: before, after: comedies))
        XCTAssertEqual(text(undone), "Back to how it was.")
        XCTAssertEqual(undone.changes, [])
        XCTAssertFalse(undone.offersUndo, "Nothing left to take back")
        assertShows(undone, .applied, .done, for: .seconds(1))
        XCTAssertTrue(try XCTUnwrap(note(.undone, before: before, after: comedies, canUndo: true)).offersUndo)

        let nothing = try XCTUnwrap(note(.nothingToUndo, before: comedies, after: comedies))
        XCTAssertEqual(text(nothing), "Nothing to undo.")
        XCTAssertFalse(nothing.offersUndo)
        assertShows(nothing, .cannot, .cannot, for: .milliseconds(1_650))
    }

    func testWhatCannotBeDoneSaysSoAndOffersNoUndo() throws {
        for (skipped, expected) in [
            ([], "The search filters don’t cover that. Nothing changed."), (["HDR"], "Can’t filter by “HDR”. Nothing changed.")
        ] {
            // The service's own reason is not shown.
            let note = try XCTUnwrap(note(.cannot(reason: "I can't.", skipped: skipped), before: comedies, after: comedies, canUndo: true))
            XCTAssertEqual(text(note), expected)
            XCTAssertTrue(note.isWarning)
            XCTAssertFalse(note.offersUndo)
            assertShows(note, .cannot, .cannot, for: .milliseconds(1_650))
        }
    }

    func testEveryFailureHasItsOwnMessageAndWaitsToBeDismissed() throws {
        let expected: [(AIEndpointCheck, String, Note.Screen, MediaSearchAskMood)] = [
            (.keyRejected, "Your AI service rejected the key. Check it in Settings.", .cannot, .cannot),
            (.unknownModel, "Your AI service doesn’t have that model. Check it in Settings.", .cannot, .cannot),
            (.notCompatible, "Your AI service didn’t answer as expected. Check its address in Settings.", .cannot, .cannot),
            (.limitReached, "Your AI service is out of credit or asked for a pause.", .cannot, .cannot),
            (.unreachable, "Couldn’t reach your AI service.", .offline, .unreachable)
        ]
        for (check, message, screen, mood) in expected {
            let note = try XCTUnwrap(note(.failed(check), before: comedies, after: comedies, canUndo: true))
            XCTAssertEqual(text(note), message)
            XCTAssertFalse(note.offersUndo)
            assertShows(note, screen, mood, for: nil)
        }
    }

    func testACancelledSentenceSaysNothing() {
        XCTAssertNil(note(.cancelled, before: comedies, after: comedies))
    }

    private func note(
        _ outcome: MediaSearchFollowUpOutcome, before: MediaSearchInterpretation?, after: MediaSearchInterpretation?,
        canUndo: Bool = false, includesOutsideTitles: Bool = true
    ) -> Note? {
        Note(outcome, before: before, after: after, canUndo: canUndo, includesOutsideTitles: includesOutsideTitles,
             locale: Locale(identifier: "en_US"))
    }

    private func assertShows(
        _ note: Note, _ screen: Note.Screen, _ mood: MediaSearchAskMood, for time: Duration?,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(note.screen, screen, file: file, line: line)
        XCTAssertEqual(note.mood, mood, file: file, line: line)
        XCTAssertEqual(note.screenTime, time, file: file, line: line)
    }

    private func text(_ note: Note) -> String? {
        note.message.map { String(localized: $0) }
    }
}

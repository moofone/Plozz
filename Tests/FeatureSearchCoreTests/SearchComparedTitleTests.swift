import CoreModels
import XCTest
@testable import FeatureSearchCore

/// The title that results are compared to: its details, its place outside the filters and
/// swapping it for another.
@MainActor
final class SearchComparedTitleTests: XCTestCase {
    private typealias Title = MediaSearchFilters.Title

    private let snatch = Title(tmdbID: 107, name: "Snatch", year: 2000, kind: .movie)
    private let show = Title(tmdbID: 69, name: "Snatch", year: 2017, kind: .series)

    func testDetailsAreAskedForOncePerTitle() async {
        let gate = Gate()
        let model = model(gate)
        compare(model, to: snatch)
        XCTAssertNil(model.comparedItem)
        await gate.open(snatch.tmdbID)
        await model.loadComparedTitle()
        await model.loadComparedTitle()
        XCTAssertEqual(model.comparedItem?.id, "107")
        let asked = await gate.asked
        XCTAssertEqual(asked, [107])

        compare(model, to: show)
        XCTAssertNil(model.comparedItem, "The last title's details are not this one's")
    }

    func testALateAnswerNeverReplacesANewerTitle() async {
        let gate = Gate()
        let model = model(gate)
        compare(model, to: snatch)
        let first = Task { await model.loadComparedTitle() }
        await gate.waitUntilAsked(snatch.tmdbID)

        compare(model, to: show)
        await gate.open(show.tmdbID)
        await model.loadComparedTitle()
        XCTAssertEqual(model.comparedItem?.id, "69")
        await gate.open(snatch.tmdbID)
        await first.value
        XCTAssertEqual(model.comparedItem?.id, "69")
    }

    func testACancelledRequestLeavesNoDetails() async {
        let gate = Gate()
        let model = model(gate)
        compare(model, to: snatch)
        let request = Task { await model.loadComparedTitle() }
        await gate.waitUntilAsked(snatch.tmdbID)
        request.cancel()
        await gate.open(snatch.tmdbID)
        await request.value
        XCTAssertNil(model.comparedItem)
    }

    func testTheTitleIsNotOneOfTheFilterButtons() {
        let understood = MediaSearchInterpretation(filters: .init(genres: [.crime])).applying(.similar(snatch))
        XCTAssertEqual(understood.buttons(includesOutsideTitles: true), [.ownership, .watch, .genre(.crime), .order])
        XCTAssertEqual(understood.buttons(includesOutsideTitles: false), [.watch, .genre(.crime), .order])
        XCTAssertTrue(understood.parts.contains(.similar), "A sentence or a kind change can still remove it")
        XCTAssertNil(understood.applying(.kinds([.series])).filters.similarTo)
    }

    func testAnotherTitleKeepsEveryOtherFilterItCan() throws {
        let dates = try XCTUnwrap(MediaSearchFilters.years(1990...1999))
        let understood = MediaSearchInterpretation(filters: .init(
            genres: [.crime], stars: 4...5, released: dates, originalLanguage: "en", similarTo: snatch,
            ownership: .owned, isUnwatched: true, order: .topRated
        ))
        let changed = understood.applying(.similar(show), replacing: .similar)
        var expected = understood.filters
        expected.similarTo = show
        XCTAssertEqual(changed.filters, expected)
        XCTAssertEqual(changed.kinds, [.series])
        XCTAssertEqual(changed.unapplied, [])
    }

    func testNamesakesComeFirstLedByTheTitleInUse() async throws {
        let other = Title(tmdbID: 100, name: "Lock, Stock and Two Smoking Barrels", year: 1998, kind: .movie)
        let near = Title(tmdbID: 9, name: "Snatched", year: 2017, kind: .movie)
        let catalog = MediaSearchCatalog(resolve: { .init(filters: $1) }, discover: nil, names: { [snatch, show] request in
            request.text.isEmpty ? .init(choices: [.similar(other), .similar(snatch)])
                : .init(choices: request.includesOnline ? [.similar(show), .similar(snatch), .similar(near)] : [])
        })
        let model = SearchViewModel(accounts: [], catalog: catalog)
        var picker = try XCTUnwrap(MediaSearchNamePicker(replacing: .similar, includesTopics: true))
        picker.comparing = snatch
        let names = await model.names(picker)
        XCTAssertEqual(names.choices, [.similar(snatch), .similar(show), .similar(other)])
    }

    // MARK: Picture

    private let scene = URL(string: "https://art.example/scene.jpg")!
    private let textless = URL(string: "https://art.example/textless.jpg")!
    private let poster = URL(string: "https://art.example/poster.jpg")!
    private let found = URL(string: "https://art.example/found.jpg")!

    func testASceneLeadsAndNothingElseIsLookedUp() async {
        let item = MediaItem(id: "1", title: "Snatch", kind: .movie, posterURL: poster, heroBackdropURL: scene)
        var choice = await picture(item, textless: textless)
        XCTAssertEqual(choice.picture, textless)
        XCTAssertEqual(choice.lookups, 0)
        choice = await picture(item, textless: textless, broken: [textless])
        XCTAssertEqual(choice.picture, scene)
        XCTAssertEqual(choice.lookups, 0)
    }

    func testWithoutASceneTheTitlesPosterArtShows() async {
        let item = MediaItem(id: "1", title: "Heat", kind: .movie, posterURL: poster)
        var choice = await picture(item)
        XCTAssertEqual(choice.picture, found, "The router's pick, often without lettering")
        XCTAssertEqual(choice.lookups, 1)
        choice = await picture(item, broken: [found])
        XCTAssertEqual(choice.picture, poster)
        choice = await picture(item, finds: nil)
        XCTAssertEqual(choice.picture, poster)
        choice = await picture(item, broken: [found, poster])
        XCTAssertNil(choice.picture)
    }

    func testLibraryArtworkIsShownWithoutALookup() async {
        var item = MediaItem(id: "1", title: "Heat", kind: .movie, posterURL: poster)
        var choice = await picture(item, keepsLibraryArt: true)
        XCTAssertEqual(choice.picture, poster)
        XCTAssertEqual(choice.lookups, 0)
        item.posterURL = nil
        choice = await picture(item, keepsLibraryArt: true)
        XCTAssertEqual(choice.picture, found, "Nothing of the library's own to show")
    }

    private func picture(
        _ item: MediaItem, textless: URL? = nil, keepsLibraryArt: Bool = false, broken: Set<URL> = [],
        finds: URL? = URL(string: "https://art.example/found.jpg")
    ) async -> (picture: URL?, lookups: Int) {
        var lookups = 0
        let picture = await SearchComparedPicture.first(
            for: item, textless: textless, keepsLibraryArt: keepsLibraryArt,
            posterArt: {
                lookups += 1
                return finds
            },
            load: { broken.contains($0) ? nil : $0 }
        )
        return (picture, lookups)
    }

    // MARK: Support

    private func model(_ gate: Gate) -> SearchViewModel {
        let catalog = MediaSearchCatalog(resolve: { .init(filters: $1) }, discover: nil, title: { title in
            await gate.wait(title.tmdbID)
            return MediaItem(id: String(title.tmdbID), title: title.name, kind: title.kind)
        })
        return SearchViewModel(accounts: [], catalog: catalog)
    }

    private func compare(_ model: SearchViewModel, to title: Title) {
        model.query = "movies like snatch"
        model.refine(MediaSearchInterpretation(filters: .init()).applying(.similar(title)))
    }
}

/// Holds each title's answer until the test lets it go.
private actor Gate {
    private(set) var asked: [Int] = []
    private var opened = Set<Int>()
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]

    func wait(_ id: Int) async {
        asked.append(id)
        guard !opened.contains(id) else { return }
        await withCheckedContinuation { waiting[id] = $0 }
    }

    func open(_ id: Int) {
        opened.insert(id)
        waiting.removeValue(forKey: id)?.resume()
    }

    func waitUntilAsked(_ id: Int) async {
        while !asked.contains(id) { await Task.yield() }
    }
}

import CoreModels
import Foundation
import XCTest

final class IPTVVODFilterTests: XCTestCase {
    func testClassifierRecognizesRealWorldIPTVVODCategoriesAndEditions() {
        XCTAssertEqual(
            IPTVVODClassifier.classify(
                title: "A Pequena Amélie",
                edition: "PT",
                tags: ["PT/BR - ANIMAÇÃO"]
            ),
            .country("PT")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(
                title: "A Monster in Paris (2011) هیولایی در پاریس",
                edition: "GR",
                tags: ["GR - ΠΑΙΔΙΚΑ"]
            ),
            .country("GR")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Dune", tags: ["EN - 4K MOVIES"]),
            .country("EN")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Inception", tags: ["US | ACTION"]),
            .country("US")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Paddington", tags: ["UK - FAMILY"]),
            .country("GB")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Amélie", tags: ["FR - FILMS 2025"]),
            .country("FR")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Le Film", tags: ["VOSTFR MOVIES"]),
            .country("FR")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "PT-BR Movie", tags: ["PT-BR - FILMES"]),
            .country("PT")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Arabic Drama", tags: ["AR - ARABIC MOVIES"]),
            .region("region.arabic")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Latino Comedy", tags: ["LA - ESTRENOS"]),
            .region("region.latin-america")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Balkan Film", tags: ["EXYU - DOMACI"]),
            .region("region.balkans")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Edition Only", edition: "FR", tags: ["MOVIES"]),
            .country("FR")
        )
    }

    func testClassifierKeepsUncountryTaggedGroupsAndProtectsAdultRules() {
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Interstellar", tags: ["4K MOVIES"]),
            .group("4K MOVIES")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Stranger Things", tags: ["NETFLIX SERIES"]),
            .group("NETFLIX SERIES")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Untagged Movie", tags: []),
            .group("")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Some Film", tags: ["MOVIES"], officialRating: "18+"),
            .adult
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Film", tags: ["XXX ADULT"]),
            .adult
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Teen Book", tags: ["YOUNG ADULT"]),
            .group("YOUNG ADULT")
        )
        XCTAssertEqual(
            IPTVVODClassifier.classify(title: "Rick and Morty", tags: ["ADULT SWIM"]),
            .group("ADULT SWIM")
        )
    }

    func testFilterKeepsSelectedPlacesRegionsGroupsAndFingerprintChanges() {
        let unfiltered = IPTVVODFilter.standard
        XCTAssertFalse(unfiltered.isFiltering)
        XCTAssertEqual(unfiltered.fingerprint, "")
        XCTAssertTrue(unfiltered.keeps(.country("PT")))
        XCTAssertTrue(unfiltered.keeps(.country("GR")))

        let englishOnly = IPTVVODFilter(
            placeIDs: ["EN", "US", "GB"],
            includesEveryPlace: false,
            removedGroupIDs: ["FOREIGN UNTAGGED"],
            includesAdult: false
        )
        XCTAssertTrue(englishOnly.isFiltering)
        XCTAssertFalse(englishOnly.fingerprint.isEmpty)
        XCTAssertTrue(englishOnly.keeps(.country("EN")))
        XCTAssertTrue(englishOnly.keeps(.country("US")))
        XCTAssertTrue(englishOnly.keeps(.country("GB")))
        XCTAssertFalse(englishOnly.keeps(.country("PT")))
        XCTAssertFalse(englishOnly.keeps(.country("GR")))
        XCTAssertFalse(englishOnly.keeps(.country("FR")))
        XCTAssertFalse(englishOnly.keeps(.region("region.arabic")))
        XCTAssertTrue(englishOnly.keeps(.group("4K MOVIES")))
        XCTAssertFalse(englishOnly.keeps(.group("FOREIGN UNTAGGED")))
        XCTAssertFalse(englishOnly.keeps(.adult))

        let europe = IPTVVODFilter(placeIDs: ["region.europe"], includesEveryPlace: false)
        XCTAssertTrue(europe.keeps(.country("FR")))
        XCTAssertTrue(europe.keeps(.country("GR")))
        XCTAssertFalse(europe.keeps(.country("US")))
        XCTAssertNotEqual(englishOnly.fingerprint, europe.fingerprint)
    }

    func testStoreScopesByAccountAndProfileNamespace() throws {
        let suiteName = "IPTVVODFilterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let primaryAccountA = IPTVVODFilterStore(defaults: defaults, accountID: "acct-a", namespace: nil)
        let primaryAccountB = IPTVVODFilterStore(defaults: defaults, accountID: "acct-b", namespace: nil)
        let profile2AccountA = IPTVVODFilterStore(defaults: defaults, accountID: "acct-a", namespace: "profile-2")

        let filter = IPTVVODFilter(placeIDs: ["EN", "US"], includesEveryPlace: false, includesAdult: false)
        try primaryAccountA.save(filter: filter)

        XCTAssertEqual(primaryAccountA.loadFilter(), filter)
        XCTAssertEqual(primaryAccountB.loadFilter(), .standard)
        XCTAssertEqual(profile2AccountA.loadFilter(), .standard)

        let inventory = IPTVVODInventory(
            total: 10, movieCount: 7, seriesCount: 3,
            codeCounts: ["EN": 6, "PT": 4], regionCounts: [:], groups: [], adultCount: 0
        )
        try primaryAccountA.save(inventory: inventory)
        XCTAssertEqual(primaryAccountA.loadInventory(), inventory)
        XCTAssertEqual(profile2AccountA.loadInventory(), .empty)
    }
}

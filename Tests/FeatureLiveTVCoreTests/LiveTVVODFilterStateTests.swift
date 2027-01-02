import CoreModels
import FeatureLiveTVCore
import Foundation
import XCTest

@MainActor
final class LiveTVVODFilterStateTests: XCTestCase {
    func testChipSelectionLiveCountAndSummary() async throws {
        var savedFilter: IPTVVODFilter = .standard
        let inventory = IPTVVODInventory(
            total: 120,
            movieCount: 90,
            seriesCount: 30,
            codeCounts: ["EN": 40, "US": 20, "PT": 25, "GR": 15, "FR": 10],
            regionCounts: ["region.arabic": 5],
            groups: [.init(id: "4K MOVIES", title: "4K MOVIES", count: 3)],
            adultCount: 2
        )

        let model = LiveTVVODFilterModel(
            isSupported: { $0 == "iptv-1" },
            loadFilter: { _ in savedFilter },
            loadCachedInventory: { _ in inventory },
            fetchInventory: { _ in inventory },
            saveFilter: { _, filter in savedFilter = filter }
        )

        XCTAssertTrue(model.isSupported(accountID: "iptv-1"))
        XCTAssertFalse(model.isSupported(accountID: "plex-1"))
        XCTAssertEqual(model.summary(for: "iptv-1", locale: Locale(identifier: "en_US")), "120 titles")

        let state = model.makeState(accountID: "iptv-1", sourceName: "My IPTV")
        XCTAssertEqual(state.draftCount, 120)
        XCTAssertFalse(state.hasChanges)

        let sections = state.sections(locale: Locale(identifier: "en_US"))
        XCTAssertEqual(sections.map(\.kind), [.countries, .regions, .withoutCountry, .adult])
        XCTAssertEqual(sections[0].chips.first?.id, "every-place")
        XCTAssertTrue(sections[0].chips.contains { $0.id == "EN" && $0.title == "English" && $0.count == 40 })

        // Pick English + US only
        state.togglePlace("EN")
        state.togglePlace("US")
        XCTAssertFalse(state.draft.includesEveryPlace)
        // 40 (EN) + 20 (US) + 3 (4K MOVIES) + 2 (Adult) = 65
        XCTAssertEqual(state.draftCount, 65)

        // Turn off Adult and 4K MOVIES group
        let adultChip = try XCTUnwrap(sections.first { $0.kind == .adult }?.chips.first)
        state.toggle(adultChip)
        state.toggleGroup("4K MOVIES")
        XCTAssertEqual(state.draftCount, 60)
        XCTAssertTrue(state.hasChanges)

        XCTAssertTrue(state.apply())
        XCTAssertFalse(state.hasChanges)
        XCTAssertEqual(savedFilter.placeIDs, ["EN", "US"])
        XCTAssertFalse(savedFilter.includesEveryPlace)
        XCTAssertFalse(savedFilter.includesAdult)
        XCTAssertEqual(savedFilter.removedGroupIDs, ["4K MOVIES"])

        let summary = model.summary(for: "iptv-1", locale: Locale(identifier: "en_US"))
        XCTAssertTrue(summary.contains("English"))
        XCTAssertTrue(summary.contains("US"))
        XCTAssertTrue(summary.contains("60 of 120 titles"))

        // Selecting All countries resets placeIDs
        state.selectEveryPlace()
        XCTAssertTrue(state.draft.includesEveryPlace)
        XCTAssertTrue(state.draft.placeIDs.isEmpty)
    }
}

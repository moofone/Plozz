import CoreModels
import FeatureLiveTVCore
import XCTest
@testable import FeatureLiveTV

final class LiveTVGlassFilterLogicTests: XCTestCase {
    private func rows(_ names: [String]) -> [LiveTVGlassFilterRow] {
        names.enumerated().map { LiveTVGlassFilterRow(id: "f\($0.offset)", name: $0.element, count: 7 - $0.offset) }
    }

    // MARK: Favourite Filters page

    func testPageListsNewRowDividerFiltersAndTheHoldHintInTheMockupsOrder() {
        let items = LiveTVGlassFavouriteFiltersPlan.items(rows: rows(["Canada", "Sports · 4K"]))
        XCTAssertEqual(items.map(\.id), [
            "title-filters-back", "filters-new", "divider-filters", "f0", "f1", "footer-Hold Select to move or delete"])
        guard case let .row(first) = items[3], case let .row(new) = items[1] else { return XCTFail("rows") }
        XCTAssertEqual(first.title, "Canada")
        XCTAssertEqual(first.count, "7")
        XCTAssertTrue(first.isFacet, "each filter ends in ›")
        XCTAssertEqual(new.icon, "plus")
        XCTAssertNil(new.count)
    }

    func testPageWithoutFiltersOffersOnlyNewAndNoHoldHint() {
        let items = LiveTVGlassFavouriteFiltersPlan.items(rows: [])
        XCTAssertEqual(items.map(\.id), ["title-filters-back", "filters-new", "divider-filters"])
        XCTAssertFalse(items.contains { if case .footer = $0 { true } else { false } })
    }

    func testPageDoesNotOfferKidsChannels() {
        let texts = LiveTVGlassFavouriteFiltersPlan.items(rows: rows(["Canada"])).compactMap { item -> String? in
            switch item {
            case let .row(row): row.title
            case let .label(text), let .footer(text): text
            default: nil
            }
        }
        XCTAssertFalse(texts.contains { $0.contains("Kids") }, "no Kids' Channels page exists yet")
    }

    /// The mockup's page for Canada and Sports · 4K: 14 + title 62 + new 62 + divider 25 + 2 × 62 + hint 52 + 14.
    func testPageSizeMatchesTheReferenceRender() {
        let size = LiveTVGlassFavouriteFiltersPlan.size(rowCount: 2, maxHeight: 1_000)
        XCTAssertEqual(size.height, 14 + 62 + 62 + 25 + 124 + 52 + 14)
        XCTAssertEqual(size.width, 560 + 16 + 380)
    }

    func testPageScrollsInsteadOfGrowingPastTheCanvas() {
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.size(rowCount: 60, maxHeight: 700).height, 700)
    }

    func testPageOpensOnTheFilterJustWorkedOnThenTheSelectedOneThenNew() {
        let rows = rows(["A", "B", "C"])
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.initialFocusID(preferred: "f2", selected: "f1", rows: rows), "f2")
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.initialFocusID(preferred: "gone", selected: "f1", rows: rows), "f1")
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.initialFocusID(preferred: nil, selected: nil, rows: rows), "filters-new")
    }

    // MARK: Hold menu

    func testHoldMenuOmitsMoveUpOnTheFirstAndMoveDownOnTheLast() {
        func ids(_ index: Int, _ count: Int) -> [String] { LiveTVGlassFilterHoldMenu.content(index: index, count: count).entries.map(\.id) }
        XCTAssertEqual(ids(0, 3), ["edit", "down", "delete"])
        XCTAssertEqual(ids(1, 3), ["edit", "up", "down", "delete"])
        XCTAssertEqual(ids(2, 3), ["edit", "up", "delete"])
        XCTAssertEqual(ids(0, 1), ["edit", "delete"])
    }

    func testDeleteIsDestructiveAndConfirmationFocusesCancel() {
        let menu = LiveTVGlassFilterHoldMenu.content(index: 0, count: 2)
        XCTAssertEqual(menu.entries.last?.isDestructive, true)
        let confirm = LiveTVGlassFilterHoldMenu.confirmation(name: "Sports · 4K")
        XCTAssertEqual(confirm.title, "Delete “Sports · 4K”?")
        XCTAssertEqual(confirm.entries.map(\.id), ["confirm-delete", "cancel"])
        XCTAssertEqual(confirm.initialFocusID, "cancel", "a stray press must not delete")
    }

    func testHoldMenuSitsLevelWithTheHeldRowAndStaysOnTheCanvas() {
        let plain = LiveTVGlassFilterHoldMenu.content(index: 1, count: 3)
        XCTAssertEqual(LiveTVGlassFilterHoldMenu.top(rowTop: 300, content: plain, canvasHeight: 1_080), 286)
        XCTAssertEqual(LiveTVGlassFilterHoldMenu.top(rowTop: 5, content: plain, canvasHeight: 1_080), 24)
        let bottom = LiveTVGlassFilterHoldMenu.top(rowTop: 1_050, content: plain, canvasHeight: 1_080)
        XCTAssertEqual(bottom + LiveTVGlassFilterHoldMenu.height(of: plain), 1_080 - 24)
        let confirm = LiveTVGlassFilterHoldMenu.confirmation(name: "x")
        XCTAssertEqual(LiveTVGlassFilterHoldMenu.top(rowTop: 300, content: confirm, canvasHeight: 1_080), 300 - 14 - 52,
                       "the confirmation's title takes the room above the row")
    }

    func testFocusAfterDeletingGoesToTheFilterThatTookItsPlaceThenTheLastThenNew() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.focusID(afterDeleting: "a", from: ids), "b")
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.focusID(afterDeleting: "b", from: ids), "c")
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.focusID(afterDeleting: "c", from: ids), "b")
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.focusID(afterDeleting: "a", from: ["a"]), "filters-new")
        XCTAssertEqual(LiveTVGlassFavouriteFiltersPlan.focusID(afterDeleting: "zz", from: ids), "filters-new")
    }

    func testHoldMenuStaysOnTheMoveActionAfterAMoveOrFallsBackToEdit() {
        XCTAssertEqual(LiveTVGlassFilterHoldMenu.content(index: 1, count: 3, keeping: "down").initialFocusID, "down")
        XCTAssertEqual(LiveTVGlassFilterHoldMenu.content(index: 1, count: 3, keeping: "up").initialFocusID, "up")
        XCTAssertEqual(LiveTVGlassFilterHoldMenu.content(index: 0, count: 3, keeping: "up").initialFocusID, "edit",
                       "Move Up is gone on the first filter")
        XCTAssertEqual(LiveTVGlassFilterHoldMenu.content(index: 0, count: 3).initialFocusID, "edit")
    }

    func testSaveAndDeleteEndTheTitleLine() {
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.actionsTop, 38)
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.actionsGap, 24)
    }

    // MARK: Save, edit, delete, select against the model

    @MainActor
    private func model(namespace: String, defaults: UserDefaults) -> LiveTVPrototypeModel {
        func channel(_ id: Int, _ name: String, _ group: String) -> LiveTVPrototypeChannel {
            .init(id: "\(id)", number: id, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "", groups: [group])
        }
        return LiveTVPrototypeModel(
            channels: [channel(1, "CA EN: CBC News", "CA| NEWS"), channel(2, "CA EN: TSN 4K", "CA| SPORT")],
            favoriteFilterStore: LiveTVFavoriteFilterStore(defaults: defaults, namespace: namespace))
    }

    @MainActor
    func testSaveNewEditDuplicateAndUnchangedFollowTheMockupsSaveRules() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveTVGlassFilterLogicTests.\(UUID().uuidString)"))
        let model = model(namespace: "a", defaults: defaults)
        XCTAssertEqual(model.checkFavoriteFilter(tagIDs: []), .noTags, "blank")
        let first = try XCTUnwrap(model.createFavoriteFilter(tagIDs: ["canada"]))
        XCTAssertEqual(model.checkFavoriteFilter(tagIDs: ["canada"]), .duplicate, "duplicate refused")
        XCTAssertNil(model.createFavoriteFilter(tagIDs: ["canada"]))
        let second = try XCTUnwrap(model.createFavoriteFilter(tagIDs: ["news"]))
        XCTAssertEqual(model.checkFavoriteFilter(tagIDs: ["canada"], editing: first.id), .unchanged)
        XCTAssertEqual(model.checkFavoriteFilter(tagIDs: ["canada"], editing: second.id), .duplicate)
        XCTAssertFalse(model.updateFavoriteFilter(id: second.id, tagIDs: ["canada"]))
        XCTAssertTrue(model.updateFavoriteFilter(id: second.id, tagIDs: ["news", "canada"]))
        XCTAssertEqual(model.favoriteFilterList.map(\.id), [first.id, second.id], "an edit keeps its place")
    }

    @MainActor
    func testSelectedFilterSurvivesAnEditAndDeleteReturnsToMyChannels() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveTVGlassFilterLogicTests.\(UUID().uuidString)"))
        let model = model(namespace: "a", defaults: defaults)
        let filter = try XCTUnwrap(model.createFavoriteFilter(tagIDs: ["canada"]))
        XCTAssertTrue(model.selectFavoriteFilter(filter.id))
        XCTAssertEqual(model.selectedFavoriteFilterID, filter.id)
        XCTAssertTrue(model.updateFavoriteFilter(id: filter.id, tagIDs: ["news"]))
        XCTAssertEqual(model.selectedFavoriteFilterID, filter.id, "the guide follows the edit")
        XCTAssertTrue(model.deleteFavoriteFilter(id: filter.id))
        XCTAssertNil(model.selectedFavoriteFilterID)
        XCTAssertNil(model.favoriteFilterHeadingTitle)
    }

    @MainActor
    func testFiltersPersistPerProfile() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "LiveTVGlassFilterLogicTests.\(UUID().uuidString)"))
        let one = model(namespace: "profile-1", defaults: defaults)
        XCTAssertNotNil(one.createFavoriteFilter(tagIDs: ["canada"]))
        let reloaded = model(namespace: "profile-1", defaults: defaults)
        XCTAssertEqual(reloaded.favoriteFilterList.map(\.tagIDs), [["canada"]])
        XCTAssertTrue(model(namespace: "profile-2", defaults: defaults).favoriteFilterList.isEmpty)
    }

    // MARK: Tag picker draft

    func testDraftKeepsPickOrderAndTogglesOff() {
        var draft = LiveTVGlassTagPickerDraft(editing: nil)
        XCTAssertEqual(draft.title, "New Favourite Filter")
        draft.toggle("sports")
        draft.toggle("4k")
        XCTAssertEqual(draft.tagIDs, ["sports", "4k"])
        XCTAssertEqual(draft.title, "New Favourite Filter", "the title says what you are doing, not what the filter is called")
        draft.toggle("sports")
        XCTAssertEqual(draft.tagIDs, ["4k"])
        XCTAssertFalse(draft.isPicked("sports"))
    }

    func testDraftStartsFromTheFilterBeingEdited() {
        let draft = LiveTVGlassTagPickerDraft(editing: LiveTVFavoriteFilter(id: "x", tagIDs: ["canada", "news"]))
        XCTAssertEqual(draft.editingID, "x")
        XCTAssertEqual(draft.tagIDs, ["canada", "news"])
        XCTAssertEqual(draft.title, "Edit Favourite Filter")
    }

    func testNoteFollowsTheMockup() {
        var draft = LiveTVGlassTagPickerDraft(editing: nil)
        XCTAssertEqual(draft.note(check: .noTags, matchingCount: 0, saveFailed: false), .pickTags)
        draft.toggle("sports")
        XCTAssertEqual(draft.note(check: .ok, matchingCount: 1, saveFailed: false).text, "1 channel")
        XCTAssertEqual(draft.note(check: .ok, matchingCount: 1_204, saveFailed: false), .channels(1_204))
        XCTAssertEqual(draft.note(check: .duplicate, matchingCount: 5, saveFailed: false), .duplicate)
        XCTAssertEqual(draft.note(check: .ok, matchingCount: 5, saveFailed: true), .saveFailed)
    }

    func testSaveIsOnlyOfferedWhenTheModelAcceptsTheDraft() {
        XCTAssertTrue(LiveTVGlassTagPickerDraft.canSave(.ok))
        for check in [LiveTVFavoriteFilterState.SaveCheck.noTags, .duplicate, .unchanged] {
            XCTAssertFalse(LiveTVGlassTagPickerDraft.canSave(check), "\(check)")
        }
    }

    func testPickerGeometryFollowsTheMockup() {
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.fixedRowTop, 114)
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.fixedHeight, 188)
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.width(leading: 118, canvasWidth: 1_920, scale: 1), 1_180)
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.height(canvasHeight: 1_080, scale: 1), 1_000)
        // At 4K the unit width is what 1180 × 0.9 points hold, and the height is the canvas less the margins in units.
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.width(leading: 100, canvasWidth: 1_000, scale: 0.9), (1_000 - 100 - 40) / 0.9, accuracy: 0.001)
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.width(leading: 100, canvasWidth: 1_920, scale: 0.9), 1_180, accuracy: 0.001)
        XCTAssertEqual(LiveTVGlassTagPickerMetrics.height(canvasHeight: 1_080, scale: 0.9), 1_000 / 0.9, accuracy: 0.001)
    }
}

#if os(iOS)
@testable import FeatureLiveTV
import CoreUI
import FeatureLiveTVCore
import UIKit
import XCTest

/// Touch: a long press on a guide programme cell or a channel plate opens the guide's context menu; a plain tap selects
/// (previews) and opens no menu. The rows are hosted in a real window and the menu is asked for the way UIKit asks it when
/// the press recognises, so no simulator UI automation is needed.
@MainActor
final class LiveTVGuideContextMenuTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let width: CGFloat = 820

    private final class Delegate: PrototypeGuideGlassRowDelegate {
        var touched: [LiveTVGuideFocusTarget] = []
        var glassRowDefersFocusLook: Bool { false }
        func glassRow(_ row: PrototypeGuideGlassRow, focusChanged target: LiveTVGuideFocusTarget, isFocused: Bool) {}
        func glassRow(_ row: PrototypeGuideGlassRow, touched target: LiveTVGuideFocusTarget) { touched.append(target) }
    }

    private struct Fixture {
        let window: UIWindow
        let row: PrototypeGuideGlassRow
        let delegate: Delegate
        let model: PrototypeGuideGlassRowModel
    }

    private func makeProgram(_ id: String, channel: String, from start: TimeInterval, to end: TimeInterval) -> LiveTVPrototypeProgram {
        LiveTVPrototypeProgram(id: id, channelID: channel, title: "Show \(id)", subtitle: "",
                               start: now.addingTimeInterval(start), end: now.addingTimeInterval(end))
    }

    /// A row with one programme airing now, hosted in a window and laid out.
    private func fixture(actions configure: (inout PrototypeGuideGlassRowActions) -> Void) -> Fixture {
        let channel = LiveTVPrototypeChannel(
            id: "ch-1", number: 7, name: "Test One", category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "")
        let programs = [makeProgram("past", channel: channel.id, from: -5_400, to: -1_800),
                        makeProgram("now", channel: channel.id, from: -1_800, to: 1_800),
                        makeProgram("later", channel: channel.id, from: 1_800, to: 5_400)]
        let start = now.addingTimeInterval(-1_800)
        let span: TimeInterval = PrototypeLayout.viewportSeconds(for: width)
        let slots = PrototypeGuideRow.drawnSlots(programs: programs, start: start, span: span, width: width)
        let model = PrototypeGuideGlassRowModel(
            row: LiveTVGuideRowID(channelID: channel.id), channel: channel, programs: programs, slots: slots,
            start: start, span: span, now: now, width: width,
            rowHeight: PrototypeLayout.baseRowHeight(for: width), fontSize: 17,
            favorite: false, playing: false, gapState: nil, selectionAction: nil, selectionMarked: false,
            offersReminders: false, reminders: [], gatesFocus: false, returnTarget: nil,
            plate: PrototypeGuideGlassPlateModel(mark: .unsynced, qualityBadge: nil, isLightTheme: false),
            animatesBars: false, isRightToLeft: false, isEnabled: true,
            locale: Locale(identifier: "en"), timeZone: TimeZone(identifier: "UTC")!, calendar: Calendar(identifier: .gregorian))
        var actions = PrototypeGuideGlassRowActions()
        configure(&actions)
        let row = PrototypeGuideGlassRow()
        let delegate = Delegate()
        row.delegate = delegate
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 400))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        row.stationary.frame = CGRect(x: 0, y: 0, width: width, height: model.rowHeight)
        row.programmes.frame = CGRect(x: 0, y: 0, width: model.timelineWidth, height: model.rowHeight)
        window.addSubview(row.stationary)
        window.addSubview(row.programmes)
        row.apply(model, actions: actions)
        row.layoutPlanes()
        return Fixture(window: window, row: row, delegate: delegate, model: model)
    }

    private func cell(in fixture: Fixture, id: String) throws -> PrototypeGuideGlassCell {
        try XCTUnwrap(fixture.row.programmes.subviews.compactMap { $0 as? PrototypeGuideGlassCell }
            .first { $0.accessibilityIdentifier == "live-tv-programme-\(id)" }, "cell for \(id)")
    }

    private func titles(of elements: [UIMenuElement]) -> [String] {
        elements.flatMap { element -> [String] in
            if let menu = element as? UIMenu { return titles(of: menu.children) }
            return [element.title]
        }
    }

    /// What UIKit shows when the interaction's long press recognises: the delegate offers a configuration (a menu opens),
    /// built from the row's menu for the cell's own target (the configuration's action provider isn't public).
    private func menuItems(_ interaction: UIContextMenuInteraction, cell: PrototypeGuideGlassCell) throws -> [UIMenuElement] {
        let delegate = try XCTUnwrap(interaction.delegate)
        XCTAssertNotNil(
            delegate.contextMenuInteraction(interaction, configurationForMenuAtLocation: CGPoint(x: 4, y: 4)),
            "a long press opens a menu")
        let row = try XCTUnwrap(cell.row)
        return row.menu(for: try XCTUnwrap(cell.target))
    }

    func testLongPressOnAProgrammeCellOpensTheGuideMenu() throws {
        let fixture = fixture { $0.hide = {} }
        let programme = try cell(in: fixture, id: "now")
        let interaction = try XCTUnwrap(programme.interactions.compactMap { $0 as? UIContextMenuInteraction }.first,
                                        "the cell carries a context menu interaction")
        let shown = titles(of: try menuItems(interaction, cell: programme))
        let model = fixture.model
        for expected: LocalizedStringResource in [
            "Program details", "Play channel", "Add to Favorites", "Hide channel", "Search channels", "Guide time",
            "Back to top", "Now"
        ] {
            XCTAssertTrue(shown.contains(model.text(expected)), "\(model.text(expected)) is in \(shown)")
        }
        XCTAssertTrue(shown.contains(model.text(SettingsCopy.tvSources)))
    }

    func testAProgrammeCellsMenuActionsRunTheirHandlers() throws {
        var details: [String] = []
        var tuned = 0
        let fixture = fixture { $0.details = { details.append($0.id) }; $0.tune = { tuned += 1 } }
        let programme = try cell(in: fixture, id: "now")
        let interaction = try XCTUnwrap(programme.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
        let items = try menuItems(interaction, cell: programme).compactMap { $0 as? UIAction }
        let model = fixture.model
        try XCTUnwrap(items.first { $0.title == model.text("Program details") }).performWithSender(nil, target: nil)
        try XCTUnwrap(items.first { $0.title == model.text("Play channel") }).performWithSender(nil, target: nil)
        XCTAssertEqual(details, ["now"])
        XCTAssertEqual(tuned, 1)
    }

    func testLongPressOnTheChannelPlateOpensItsMenu() throws {
        let fixture = fixture { $0.hide = {} }
        let plate = fixture.row.plate
        XCTAssertTrue(plate.isContextMenuInteractionEnabled)
        XCTAssertTrue(plate.showsMenuAsPrimaryAction, "a menu-mode plate opens its menu on a tap or a press")
        let menu = try XCTUnwrap(plate.menu, "the plate has a menu")
        XCTAssertTrue(menu.children.first is UIDeferredMenuElement, "the plate's menu is built when it opens")
        // The deferred provider fills the menu from the row, for the plate's own target.
        let elements = fixture.row.menu(for: try XCTUnwrap(plate.target))
        let shown = titles(of: elements)
        let model = fixture.model
        for expected: LocalizedStringResource in [
            "Play channel", "Add to Favorites", "Hide channel", "Search channels", "Guide time", "Back to top"
        ] {
            XCTAssertTrue(shown.contains(model.text(expected)), "\(model.text(expected)) is in \(shown)")
        }
        XCTAssertFalse(shown.contains(model.text("Program details")), "details belong to programme cells")
    }

    func testAPlainTapOnAProgrammeCellSelectsAndOpensNoMenu() throws {
        var previews = 0
        let fixture = fixture { $0.selectForPreview = { previews += 1 } }
        let programme = try cell(in: fixture, id: "now")
        let recogniser = try XCTUnwrap(programme.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
        XCTAssertEqual(recogniser.numberOfTapsRequired, 1)
        let target = try XCTUnwrap(programme.target)
        fixture.row.touchActivate(target)
        XCTAssertEqual(fixture.delegate.touched, [target], "a tap selects the control")
        XCTAssertEqual(previews, 1, "and previews the channel")
        // The tap never asks for a menu: only the interaction's own long press does, so nothing else is presented.
        XCTAssertNil(fixture.window.rootViewController?.presentedViewController)
    }

    func testALaterProgrammesMenuOffersRemindMeAndRemoveReminder() throws {
        var reminded: [String] = []
        let fixture = fixture { $0.onProgramRemind = { reminded.append($0.id) } }
        let model = fixture.model
        let later = LiveTVGuideFocusTarget.program(channelID: "ch-1", programID: "later", section: model.row.section)
        let actions = fixture.row.menu(for: later).compactMap { $0 as? UIAction }
        let remind = try XCTUnwrap(actions.first { $0.title == model.text("Remind Me") })
        remind.performWithSender(nil, target: nil)
        XCTAssertEqual(reminded, ["later"])
        let now = LiveTVGuideFocusTarget.program(channelID: "ch-1", programID: "now", section: model.row.section)
        XCTAssertFalse(titles(of: fixture.row.menu(for: now)).contains(model.text("Remind Me")), "only later programmes")
        let past = LiveTVGuideFocusTarget.program(channelID: "ch-1", programID: "past", section: model.row.section)
        XCTAssertFalse(titles(of: fixture.row.menu(for: past)).contains(model.text("Remind Me")))
    }

    func testTheMenusOfferMultiviewAndChannelDetailsWhenTheHostDoes() throws {
        var added = 0
        var details = 0
        let fixture = fixture { $0.addToMultiview = { added += 1 }; $0.channelDetails = { details += 1 } }
        let model = fixture.model
        for target in [try XCTUnwrap(fixture.row.plate.target),
                       .program(channelID: "ch-1", programID: "now", section: model.row.section)] {
            let actions = fixture.row.menu(for: target).flatMap { element -> [UIAction] in
                (element as? UIMenu)?.children.compactMap { $0 as? UIAction } ?? [element as? UIAction].compactMap { $0 }
            }
            try XCTUnwrap(actions.first { $0.title == model.text("Add to Multiview") }).performWithSender(nil, target: nil)
            try XCTUnwrap(actions.first { $0.title == model.text("Channel Details") }).performWithSender(nil, target: nil)
        }
        XCTAssertEqual(added, 2)
        XCTAssertEqual(details, 2)
        let bare = self.fixture { _ in }
        XCTAssertFalse(titles(of: bare.row.menu(for: try XCTUnwrap(bare.row.plate.target))).contains(model.text("Add to Multiview")))
        XCTAssertTrue(titles(of: fixture.row.menu(for: try XCTUnwrap(fixture.row.plate.target))).contains(model.text("Now")))
    }

    func testAnEndedProgrammeHasNothingToWatch() throws {
        let fixture = fixture { _ in }
        let model = fixture.model
        let past = LiveTVGuideFocusTarget.program(channelID: "ch-1", programID: "past", section: model.row.section)
        let shown = titles(of: fixture.row.menu(for: past))
        XCTAssertFalse(shown.contains(model.text("Play channel")))
        XCTAssertTrue(shown.contains(model.text("Add to Favorites")))
    }

    func testTappingALaterProgrammeRemindsAndAnEndedOneDoesNothingMore() throws {
        var reminded: [String] = []
        var previews = 0
        let fixture = fixture { $0.onProgramRemind = { reminded.append($0.id) }; $0.selectForPreview = { previews += 1 } }
        let section = fixture.model.row.section
        fixture.row.touchActivate(.program(channelID: "ch-1", programID: "later", section: section))
        fixture.row.touchActivate(.program(channelID: "ch-1", programID: "past", section: section))
        XCTAssertEqual(reminded, ["later"], "Select on a later programme remembers it, as on tvOS")
        XCTAssertEqual(previews, 0)
        fixture.row.touchActivate(.program(channelID: "ch-1", programID: "now", section: section))
        XCTAssertEqual(previews, 1, "the programme airing now still previews")
    }

    func testATapTunesWhereTheHostHasNoPreview() throws {
        var tuned = 0
        let fixture = fixture { $0.tune = { tuned += 1 } }
        let programme = try cell(in: fixture, id: "now")
        fixture.row.touchActivate(try XCTUnwrap(programme.target))
        XCTAssertEqual(tuned, 1, "the player's guide chooses on a tap")
    }

    func testAPlainTapOnAPreviewPlateDoesNotOpenAMenu() throws {
        var previews = 0
        let fixture = fixture { $0.selectForPreview = { previews += 1 } }
        let plate = fixture.row.plate
        XCTAssertFalse(plate.showsMenuAsPrimaryAction, "in preview mode a tap previews; the menu is the long press")
        XCTAssertNil(plate.menu)
        XCTAssertTrue(plate.isContextMenuInteractionEnabled, "the long press still opens the menu")
        plate.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(previews, 1)
        XCTAssertNil(fixture.window.rootViewController?.presentedViewController)
        let titles = titles(of: fixture.row.menu(for: try XCTUnwrap(plate.target)))
        XCTAssertTrue(titles.contains(fixture.model.text("Play channel")))
    }
}
#endif

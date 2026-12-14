import Foundation
import FeatureLiveTVCore

// Pure logic for the guide's menu row and the Play/Pause press. No SwiftUI or UIKit, so it compiles and is tested on every
// platform; the views that use it are tvOS-only (`LiveTVPrototypeHeroGlass.swift`).

/// The stops of the guide's menu row, in logical (leading to trailing) order: the Smart Guide heading and Search beside it on the
/// left, then the hero column's buttons: Watch, Multiview, Favourite, Info.
enum LiveTVMenuRowItem: String, Hashable, CaseIterable, Sendable {
    case heading, search, watch, multiview, favourite, info

    /// The accessibility identifier remote tests read focus by.
    var accessibilityIdentifier: String {
        switch self {
        case .heading: "live-tv-heading"
        case .search: "live-tv-heading-search"
        case .multiview: "live-tv-menu-multiview"
        case .favourite: "live-tv-menu-favourite"
        case .info: "live-tv-menu-info"
        case .watch: "live-tv-info-watch"
        }
    }
}

/// Where a directional press goes while focus is on the menu row (remote map R1–R5).
struct LiveTVMenuRowNavigation: Equatable, Sendable {
    /// The stops that can take focus now, in logical order. A hidden or disabled item is not here, so it is skipped.
    var items: [LiveTVMenuRowItem]
    /// Whether Left from the first stop opens the Plozz sidebar.
    var canOpenSidebar: Bool

    /// A press in logical terms: `leading`/`trailing` follow the layout direction, so RTL needs no second table.
    enum Direction: Equatable, Sendable { case leading, trailing, up, down }

    enum Move: Equatable, Sendable {
        /// Focus this stop.
        case focus(LiveTVMenuRowItem)
        /// The Plozz sidebar (R1).
        case openSidebar
        /// Back to the guide item focus came from (R4).
        case returnToGuide
        /// The press is spent and focus stays where it is (Right on Watch, Up anywhere).
        case stay
        /// Not the row's to decide: leave it to the focus engine.
        case native
    }

    /// R1 Left from the heading: sidebar. R2 Left/Right along the row, skipping hidden stops; Right on the last stop (Info) stays.
    /// R3 Right from the heading is Search, and Right from Search crosses to Watch (or the first visible hero button when there is
    /// no Watch); Left from Watch is Search. R4 Down: the guide. R5 Up: from the heading or Search (on the guide's time row, below
    /// the hero) the hero's first button; from the hero's buttons nothing.
    func move(from item: LiveTVMenuRowItem, _ direction: Direction) -> Move {
        guard let index = items.firstIndex(of: item) else { return .native }
        switch direction {
        case .up:
            guard item == .heading || item == .search else { return .stay }
            return items.first { $0 != .heading && $0 != .search }.map(Move.focus) ?? .stay
        case .down: return .returnToGuide
        case .leading:
            if index > items.startIndex { return .focus(items[items.index(before: index)]) }
            return canOpenSidebar ? .openSidebar : .native
        case .trailing:
            let next = items.index(after: index)
            return next < items.endIndex ? .focus(items[next]) : .stay
        }
    }

    /// The stops the row shows. Multiview is hidden while choosing channels, or when the programme cannot be added; Watch when
    /// the programme has no way to play (an ended one); Multiview, Favourite, Info and Watch need a channel.
    static func items(
        hasChannel: Bool, showsMultiview: Bool, primary: LiveTVHeroActions.Primary, watchIsEnabled: Bool = true,
        showsSearch: Bool = true
    ) -> [LiveTVMenuRowItem] {
        var items: [LiveTVMenuRowItem] = showsSearch ? [.heading, .search] : [.heading]
        guard hasChannel else { return items }
        if primary != .none, watchIsEnabled { items.append(.watch) }
        if showsMultiview { items.append(.multiview) }
        items.append(contentsOf: [.favourite, .info])
        return items
    }
}

/// What the heading pill shows for the filter in effect.
enum LiveTVMenuRowHeading {
    /// The channel count, always human-readable: "950", "9.6k", "12.4k", "120k", never "9600" (also what sizes the tray over it).
    static func count(_ channels: Int) -> String { LiveTVGlassFormatting.shortCount(channels) }
}

/// The words on the Watch button.
enum LiveTVWatchTitle: Equatable, Sendable {
    case watch, resume, watchLive

    /// Nil when there is nothing to watch (the button is not drawn).
    static func resolve(primary: LiveTVHeroActions.Primary) -> Self? {
        switch primary {
        case let .watch(resumes): resumes ? Self.resume : Self.watch
        case .upcoming: Self.watchLive
        case .none: nil
        }
    }

    /// The time left ("8m left") belongs to a programme that is on now.
    var showsTimeLeft: Bool { self != .watchLive }
}

/// What a Play/Pause press does on the Live TV page. Everything the guide owns plays the focused channel (the Watch action:
/// remote map G8, R7, I2); full-screen playback, Multiview, search and sheets keep their own (X1).
enum LiveTVPlayPauseRoute: Equatable, Sendable {
    /// The audible Multiview/preview pane's own play/pause (what the press did before the guide gained a Watch action).
    case multiviewPlayPause
    /// The Watch action for the focused channel.
    case watch
    case ignore

    static func resolve(
        isActive: Bool, showsPreviewIntroduction: Bool, isFullScreenPicture: Bool, isMultiview: Bool,
        ownsGuide: Bool, presentation: LiveTVPrototypeGlassPresentation, hasWatchAction: Bool
    ) -> Self {
        guard isActive, !showsPreviewIntroduction, !isFullScreenPicture || isMultiview else { return .ignore }
        guard !isMultiview, ownsGuide else { return .multiviewPlayPause }
        switch presentation {
        // The guide and its Info panel (the right channel panel). The tray, context menu, pickers and the rail are other
        // surfaces' (X1).
        case .none, .rightPanel: return hasWatchAction ? .watch : .multiviewPlayPause
        case .rail, .quickMenu, .filterOptions, .filterMove, .favouriteFilters, .tagPicker, .lineup, .context, .reminderSetup:
            return .multiviewPlayPause
        }
    }
}

/// Where focus lands when it leaves the menu row for the guide (R4 Down, R6 Back).
enum LiveTVMenuRowReturn: Equatable {
    /// The cell or plate focus came from.
    case item(LiveTVGuideFocusTarget)
    /// The first visible row's channel plate.
    case plate(LiveTVGuideRowID)

    /// The item focus came from if it is still in the guide and its row is on screen; else, with that row still on screen, the
    /// row's programme on now (`rowOnNow`: the remembered programme ended and the window rolled past it; nil when the row left
    /// the guide); otherwise the first visible row's plate. Nil only when the guide has no row to take focus.
    static func resolve(
        last: LiveTVGuideFocusTarget?, isAvailable: Bool, isRowVisible: Bool, rowOnNow: LiveTVGuideFocusTarget?,
        firstVisibleRow: LiveTVGuideRowID?
    ) -> Self? {
        if let last, isRowVisible {
            if isAvailable { return .item(last) }
            if let rowOnNow { return .item(rowOnNow) }
        }
        return firstVisibleRow.map(Self.plate)
    }
}

/// The guide's content hand-off: while the guide holds focus and the content it remembers left the guide (its programme ended
/// and the window rolled on), only that row's replacement may take focus, and focus is moved there. It is a rule about focus
/// the guide holds. With focus outside the guide (the menu row, a panel) nothing in the guide is gated and nothing is moved:
/// whoever sends focus back decides where it enters (R4, R6: `LiveTVMenuRowReturn`), so that target is always enabled.
enum LiveTVContentFocusHandoff {
    static func isRequired(
        guideHoldsFocus: Bool, isPresented: Bool, railActive: Bool, isRestoringFocus: Bool,
        rememberedIsOnSelectedRow: Bool, rememberedIsAvailable: Bool
    ) -> Bool {
        guideHoldsFocus && isPresented && !railActive && !isRestoringFocus && rememberedIsOnSelectedRow
            && !rememberedIsAvailable
    }
}

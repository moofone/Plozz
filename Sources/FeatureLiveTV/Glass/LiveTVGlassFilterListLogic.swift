import FeatureLiveTVCore
import Foundation

// Pure logic for the filter list (remote map LIST, OPTIONS, MOVE): what the rows are and in which order, what each row's options are,
// where a move can go and where focus lands afterwards. No SwiftUI or UIKit, so it compiles and is tested on every platform; the views
// that use it are tvOS-only (`LiveTVGlassQuickMenu`, `LiveTVPrototypeView`).

/// What a row of the filter list stands for, read from its entry identifier.
enum LiveTVFilterListRow: Equatable {
    case myChannels
    case filter(String)
    case newFilter
    case search

    static let myChannelsID = "all"
    static let newFilterID = "newFilter"
    static let searchID = "search"
    static let filterPrefix = "filter:"

    init?(entryID: String) {
        switch entryID {
        case Self.myChannelsID: self = .myChannels
        case Self.newFilterID: self = .newFilter
        case Self.searchID: self = .search
        case let id where id.hasPrefix(Self.filterPrefix) && id.count > Self.filterPrefix.count:
            self = .filter(String(id.dropFirst(Self.filterPrefix.count)))
        default: return nil
        }
    }

    var entryID: String {
        switch self {
        case .myChannels: Self.myChannelsID
        case let .filter(id): Self.filterPrefix + id
        case .newFilter: Self.newFilterID
        case .search: Self.searchID
        }
    }
}

/// A saved filter as the list shows it.
struct LiveTVFilterListFilter: Equatable {
    var id: String
    var name: String
    var channelCount: Int
}

enum LiveTVFilterList {
    /// The rows, in order (owner decision 2): My Channels, the favourite filters, New Favourite Filter, then Search. Counts are always the
    /// short form ("950", "9.6k", "12.4k"), never "9600". A Kids profile has one list (the channels a grown-up approved) and Search:
    /// it cannot make filters.
    static func entries(
        allowsManaging: Bool, myChannelsCount: Int, mergedTotal: Int, showsTotal: Bool,
        filters: [LiveTVFilterListFilter], selectedFilterID: String?, categoryIsSelected: Bool
    ) -> [LiveTVGlassQuickMenuEntry] {
        var entries: [LiveTVGlassQuickMenuEntry]
        if allowsManaging {
            entries = [LiveTVGlassQuickMenuEntry.myChannels(
                id: LiveTVFilterListRow.myChannelsID, title: String(localized: "My Channels"), count: myChannelsCount,
                mergedTotal: mergedTotal, showsTotal: showsTotal,
                isSelected: !categoryIsSelected && selectedFilterID == nil)]
            entries += filters.map { filter in
                LiveTVGlassQuickMenuEntry(
                    id: LiveTVFilterListRow.filter(filter.id).entryID, kind: .favoriteFilter, title: filter.name,
                    count: LiveTVGlassFormatting.shortCount(filter.channelCount), isSelected: filter.id == selectedFilterID)
            }
            entries.append(.init(
                id: LiveTVFilterListRow.newFilterID, kind: .newFilter, title: String(localized: "New Favourite Filter"), glyph: .plus))
        } else {
            entries = [LiveTVGlassQuickMenuEntry(
                id: LiveTVFilterListRow.myChannelsID, kind: .myChannels, title: String(localized: "Kids' Channels"),
                count: LiveTVGlassFormatting.shortCount(myChannelsCount), isSelected: true)]
        }
        entries.append(.init(id: LiveTVFilterListRow.searchID, kind: .search, title: String(localized: "Search"), glyph: .search))
        return entries
    }

    /// Where focus lands in the list after the filter `id` is deleted: the filter now in its place (the last when it was last), else
    /// My Channels (mockup `closeFilter`).
    static func focusEntryID(afterDeleting id: String, filterIDs: [String]) -> String {
        guard let index = filterIDs.firstIndex(of: id) else { return LiveTVFilterListRow.myChannelsID }
        let remaining = filterIDs.filter { $0 != id }
        guard !remaining.isEmpty else { return LiveTVFilterListRow.myChannelsID }
        return LiveTVFilterListRow.filter(remaining[min(index, remaining.count - 1)]).entryID
    }

    /// Where focus lands in the list when it reopens after a page the row opened closes: the row that opened it. Search and the
    /// applied filters leave the list for good, so nothing returns to them.
    static func returnFocusID(afterOpening row: LiveTVFilterListRow) -> String? {
        switch row {
        case .myChannels, .filter, .newFilter: row.entryID
        case .search: nil
        }
    }
}

/// One item of a row's hold menu (OPTIONS).
enum LiveTVFilterOption: String, Equatable {
    case edit, move, delete
    /// My Channels' only option: the existing lineup sheet.
    case setUp

    var title: String {
        switch self {
        case .edit: String(localized: "Edit")
        case .move: String(localized: "Move")
        case .delete: String(localized: "Delete")
        case .setUp: String(localized: "Set Up My Channels")
        }
    }

    /// SF Symbol drawn at the end of the row.
    var icon: String {
        switch self {
        case .edit: "pencil"
        case .move: "arrow.up.arrow.down"
        case .delete: "trash"
        case .setUp: "slider.horizontal.3"
        }
    }

    var entry: LiveTVGlassContextEntry {
        LiveTVGlassContextEntry(id: rawValue, title: title, icon: icon, isDestructive: self == .delete)
    }
}

enum LiveTVFilterOptions {
    /// Filter rows: Edit, Move, Delete. My Channels: only Set Up My Channels (and only where the profile manages channels). New
    /// Favourite Filter and Search have no options: holding them does nothing (L6).
    static func options(for row: LiveTVFilterListRow, allowsManaging: Bool) -> [LiveTVFilterOption] {
        switch row {
        case .filter: [.edit, .move, .delete]
        case .myChannels: allowsManaging ? [.setUp] : []
        case .newFilter, .search: []
        }
    }
}

/// Move mode (MOVE).
enum LiveTVFilterMove {
    /// Whether Up or Down can swap the filter with its neighbour. My Channels is not in the order, so the first filter cannot go above
    /// it (M1), and the last cannot go below the end.
    static func canMove(_ direction: LiveTVFavoriteFilterState.Direction, filterID: String, order: [String]) -> Bool {
        guard let index = order.firstIndex(of: filterID) else { return false }
        switch direction {
        case .up: return index > 0
        case .down: return index < order.count - 1
        }
    }

    /// The order after the swap; unchanged when the move is not possible.
    static func order(
        after direction: LiveTVFavoriteFilterState.Direction, filterID: String, in order: [String]
    ) -> [String] {
        guard canMove(direction, filterID: filterID, order: order), let index = order.firstIndex(of: filterID) else { return order }
        var moved = order
        moved.swapAt(index, direction == .up ? index - 1 : index + 1)
        return moved
    }
}

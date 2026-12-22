#if os(tvOS)
import FeatureLiveTVCore
import Foundation

// Pure logic for the filter list (remote map LIST, OPTIONS, MOVE): what the rows are and in which order, what each row's options are,
// where a move can go and where focus lands afterwards. No SwiftUI or UIKit, so it compiles and is tested on every platform; the views
// that use it are tvOS-only (`LiveTVGlassQuickMenu`, `LiveTVPrototypeView`).

/// What a row of the filter list stands for, read from its entry identifier.
enum LiveTVFilterListRow: Equatable {
    case myChannels
    case filter(String)
    /// One of the provider's groups (Settings → Live TV → Filter channels by → Provider Groups).
    case providerGroup(String)
    case newFilter
    case setUpMyChannels
    case search

    static let myChannelsID = "all"
    static let newFilterID = "newFilter"
    static let setUpMyChannelsID = "setUpMyChannels"
    static let searchID = "search"
    /// The list's search field (not a row: it narrows the rows).
    static let searchFieldID = "findSmartGuide"
    static let filterPrefix = "filter:"
    static let providerGroupPrefix = "group:"

    init?(entryID: String) {
        switch entryID {
        case Self.myChannelsID: self = .myChannels
        case Self.newFilterID: self = .newFilter
        case Self.setUpMyChannelsID: self = .setUpMyChannels
        case Self.searchID: self = .search
        case let id where id.hasPrefix(Self.filterPrefix) && id.count > Self.filterPrefix.count:
            self = .filter(String(id.dropFirst(Self.filterPrefix.count)))
        case let id where id.hasPrefix(Self.providerGroupPrefix) && id.count > Self.providerGroupPrefix.count:
            self = .providerGroup(String(id.dropFirst(Self.providerGroupPrefix.count)))
        default: return nil
        }
    }

    var entryID: String {
        switch self {
        case .myChannels: Self.myChannelsID
        case let .filter(id): Self.filterPrefix + id
        case let .providerGroup(name): Self.providerGroupPrefix + name
        case .newFilter: Self.newFilterID
        case .setUpMyChannels: Self.setUpMyChannelsID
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

/// A provider group as the list shows it.
struct LiveTVFilterListGroup: Equatable {
    var name: String
    var channelCount: Int
}

enum LiveTVFilterList {
    /// The rows, in order: the Find a Smart Guide field, My Channels, the Smart Guides, then New Smart Guide. Set Up My Channels
    /// is My Channels' hold option and a Settings row; Search is the menu row's. Counts are always the short form ("950", "9.6k",
    /// "12.4k"), never "9600". A Kids profile has one list (the channels a grown-up approved): it cannot make filters.
    ///
    /// With `providerGroups` (Settings → Live TV → Filter channels by → Provider Groups) the provider's groups take the place of the
    /// Smart Guides and New Smart Guide; the group in `selectedCategory` is ticked.
    static func entries(
        allowsManaging: Bool, myChannelsCount: Int, mergedTotal: Int, showsTotal: Bool,
        filters: [LiveTVFilterListFilter], selectedFilterID: String?, categoryIsSelected: Bool,
        providerGroups: [LiveTVFilterListGroup]? = nil, selectedCategory: String? = nil, query: String = "",
        locale: Locale = .current
    ) -> [LiveTVGlassQuickMenuEntry] {
        // The quick menu measures the same titles it draws.
        func title(_ copy: LocalizedStringResource) -> String { LiveTVDisplayText.resolve(copy, locale: locale) }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // The search field narrows My Channels and the Smart Guides (or the provider's groups) to the names that match.
        func matches(_ entry: LiveTVGlassQuickMenuEntry) -> Bool {
            guard !words.isEmpty, entry.kind == .myChannels || entry.kind == .favoriteFilter else { return true }
            return entry.title.range(of: words, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil
        }
        var entries: [LiveTVGlassQuickMenuEntry]
        if allowsManaging {
            entries = [LiveTVGlassQuickMenuEntry(
                id: LiveTVFilterListRow.searchFieldID, kind: .searchField,
                title: providerGroups == nil ? title("Find a Smart Guide") : title("Find a Group"),
                glyph: .search)]
            entries.append(LiveTVGlassQuickMenuEntry.myChannels(
                id: LiveTVFilterListRow.myChannelsID, title: title("My Channels"), count: myChannelsCount,
                mergedTotal: mergedTotal, showsTotal: showsTotal,
                isSelected: !categoryIsSelected && selectedFilterID == nil))
            if let providerGroups {
                entries += providerGroups.map { group in
                    LiveTVGlassQuickMenuEntry(
                        id: LiveTVFilterListRow.providerGroup(group.name).entryID, kind: .favoriteFilter, title: group.name,
                        count: LiveTVGlassFormatting.shortCount(group.channelCount),
                        isSelected: selectedFilterID == nil && group.name == selectedCategory)
                }
            } else {
                entries += filters.map { filter in
                    LiveTVGlassQuickMenuEntry(
                        id: LiveTVFilterListRow.filter(filter.id).entryID, kind: .favoriteFilter, title: filter.name,
                        count: LiveTVGlassFormatting.shortCount(filter.channelCount), isSelected: filter.id == selectedFilterID)
                }
                entries.append(.init(
                    id: LiveTVFilterListRow.newFilterID, kind: .newFilter, title: title("New Smart Guide"),
                    glyph: .plus))
            }
            // Set Up My Channels is not a row here: it lives in Settings > Live TV and in My Channels' hold options.
            entries = entries.filter(matches)
        } else {
            entries = [LiveTVGlassQuickMenuEntry(
                id: LiveTVFilterListRow.myChannelsID, kind: .myChannels, title: title("Kids' Channels"),
                count: LiveTVGlassFormatting.shortCount(myChannelsCount), isSelected: true)]
        }
        // Search is beside the heading now, not a row of the list.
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

    /// Where focus lands in the list when it reopens after a page or inline search the row opened closes: the row that opened it.
    static func returnFocusID(afterOpening row: LiveTVFilterListRow) -> String? {
        switch row {
        case .myChannels, .filter, .providerGroup, .newFilter, .setUpMyChannels, .search: row.entryID
        }
    }
}

/// One item of a row's hold menu (OPTIONS).
enum LiveTVFilterOption: String, Equatable {
    case edit, move, delete
    /// My Channels' only option: the existing lineup sheet.
    case setUp

    var title: LocalizedStringResource {
        switch self {
        case .edit: "Edit"
        case .move: "Move"
        case .delete: "Delete"
        case .setUp: "Set Up My Channels"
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
    /// Smart Guide and Search have no options: holding them does nothing (L6).
    static func options(for row: LiveTVFilterListRow, allowsManaging: Bool) -> [LiveTVFilterOption] {
        switch row {
        case .filter: [.edit, .move, .delete]
        case .myChannels: allowsManaging ? [.setUp] : []
        case .providerGroup, .newFilter, .setUpMyChannels, .search: []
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

    /// One swap with a neighbour.
    struct Step: Equatable {
        let filterID: String
        let direction: LiveTVFavoriteFilterState.Direction
    }

    /// A touch list's drag (`onMove`: rows at `source` dropped before `destination`) as the swaps the model makes one at a time. Each
    /// moved row walks to its place, so the result is the order `Array.move(fromOffsets:toOffset:)` gives.
    static func steps(from source: IndexSet, to destination: Int, order: [String]) -> [Step] {
        var current = order
        let valid = source.filter { order.indices.contains($0) }
        var target = order.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        let insertAt = min(max(0, destination - valid.filter { $0 < destination }.count), target.count)
        target.insert(contentsOf: valid.sorted().map { order[$0] }, at: insertAt)
        var steps: [Step] = []
        for (index, id) in target.enumerated() {
            guard var position = current.firstIndex(of: id) else { continue }
            while position > index {
                steps.append(Step(filterID: id, direction: .up))
                current.swapAt(position, position - 1)
                position -= 1
            }
        }
        return steps
    }
}
#endif

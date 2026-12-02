import CoreGraphics
import Foundation

// Pure layout and entry logic for the Live TV glass panels. No SwiftUI, so it
// compiles and is tested on every platform; the views that use it are tvOS-only.

// MARK: - List panel entries

/// One row in `LiveTVGlassListPanel`.
struct LiveTVGlassRow: Identifiable, Equatable {
    let id: String
    var title: String
    /// Preformatted count, right-aligned before the accessory column.
    var count: String?
    /// Value text such as an active group name. Ignored when `count` is set.
    var value: String?
    var isSelected = false
    /// SF Symbol drawn in the accessory column when the row is neither selected nor a facet.
    var icon: String?
    /// Draws a trailing chevron instead of the icon.
    var isFacet = false
}

/// The kinds of entry a glass list mixes: rows and the spacing/labels between them.
enum LiveTVGlassListItem: Identifiable, Equatable {
    case row(LiveTVGlassRow)
    case spacer(CGFloat)
    case gap(id: String)
    case divider(id: String)
    case label(String)
    case footer(String)
    /// "‹ title" row that pops a sub-page.
    case title(id: String, text: String)

    var id: String {
        switch self {
        case let .row(row): row.id
        case let .spacer(height): "spacer-\(height)"
        case let .gap(id): "gap-\(id)"
        case let .divider(id): "divider-\(id)"
        case let .label(text): "label-\(text)"
        case let .footer(text): "footer-\(text)"
        case let .title(id, _): "title-\(id)"
        }
    }

    /// Whether the focus engine can land on the entry.
    var isFocusable: Bool {
        switch self {
        case .row, .title: true
        case .spacer, .gap, .divider, .label, .footer: false
        }
    }
}

/// Metrics shared by the list panel and the context menu (`g` in the mockup's `listPanel`).
struct LiveTVGlassListMetrics: Equatable {
    var width: CGFloat
    var padding: CGFloat
    var rowHeight: CGFloat
    var labelHeight: CGFloat
    var fontSize: CGFloat
    var cornerRadius: CGFloat
    var maxHeight: CGFloat

    static let gapHeight: CGFloat = 18
    static let dividerHeight: CGFloat = 25
    static let bottomFade: CGFloat = 80

    /// Context menu: width 500, pad 14, row 62, radius 34.
    static let contextMenu = LiveTVGlassListMetrics(
        width: 500, padding: 14, rowHeight: 62, labelHeight: 52,
        fontSize: 28, cornerRadius: 34, maxHeight: 1080
    )

    func height(of item: LiveTVGlassListItem) -> CGFloat {
        switch item {
        case .row, .title: rowHeight
        case let .spacer(height): height
        case .gap: Self.gapHeight
        case .divider: Self.dividerHeight
        case .label, .footer: labelHeight
        }
    }

    func contentHeight(of items: [LiveTVGlassListItem]) -> CGFloat {
        items.reduce(0) { $0 + height(of: $1) }
    }

    /// `min(maxHeight, content + 2·padding)`; overflow scrolls.
    func panelHeight(for items: [LiveTVGlassListItem]) -> CGFloat {
        min(maxHeight, contentHeight(of: items) + 2 * padding)
    }

    /// Scroll offset that keeps `focusedID` inside the visible window and clear of the bottom fade.
    /// Returns 0 when the content fits.
    func scrollOffset(items: [LiveTVGlassListItem], focusedID: String?) -> CGFloat {
        let visible = panelHeight(for: items) - 2 * padding
        let total = contentHeight(of: items)
        guard total > visible, let focusedID else { return 0 }
        var top: CGFloat = 0
        for item in items {
            let h = height(of: item)
            if item.id == focusedID {
                let wanted = top + h + rowHeight * 2 - visible
                return min(max(wanted, 0), total - visible)
            }
            top += h
        }
        return 0
    }
}

// MARK: - Quick menu

/// What a quick-menu entry is. The menu draws only the entries it is given.
enum LiveTVGlassQuickMenuKind: Equatable {
    /// Saved favorite filter row (large).
    case favoriteFilter
    /// "New Favorite Filter": a large row when there are no favorite filters, else a round tool button.
    case newFilter
    case allChannels
    /// "Events" with its count of active events: PPV and sports-pack slots, kept out of All Channels.
    case events
    /// Row that opens a sub-page (Provider Groups, Providers).
    case facet
    /// Round tool button at the bottom (Search, Multiview, Manage Channels).
    case tool
}

struct LiveTVGlassQuickMenuEntry: Identifiable, Equatable {
    let id: String
    var kind: LiveTVGlassQuickMenuKind
    var title: String
    /// Preformatted count (`14.8k`).
    var count: String?
    /// Active value text for a facet row.
    var value: String?
    var isSelected = false
    /// SF Symbol for tools and the new-filter row.
    var icon: String?
}

/// Frames, in sheet-local coordinates, for the quick menu. Everything sits on the one glass sheet: the favorite
/// filters large on top, then All Channels and Events; a hairline; the facet rows; a hairline; the round tools.
struct LiveTVGlassQuickMenuLayout: Equatable {
    static let minWidth: CGFloat = 560
    static let padding: CGFloat = 14
    static let cornerRadius: CGFloat = 40
    static let headingSlot: CGFloat = 80
    static let largeRowHeight: CGFloat = 70
    static let allRowHeight: CGFloat = 60
    static let facetRowHeight: CGFloat = 60
    /// A section break: a 1 pt hairline with 10 pt above and below it.
    static let dividerBlock: CGFloat = 21
    /// The hairline's inset from the sheet's inner edges, where row text starts.
    static let dividerInset: CGFloat = 24
    /// Round tools match the channel panel's round glass buttons.
    static let toolSize: CGFloat = 60
    static let toolGap: CGFloat = 14
    static var toolPitch: CGFloat { toolSize + toolGap }
    /// Extra room above the tools, so the space around them matches the sheet's padding.
    static let toolTop: CGFloat = 4

    let width: CGFloat
    let height: CGFloat
    /// Frame per entry id (rows, facets and round tools).
    let frames: [String: CGRect]
    /// The hairlines between sections (1 pt tall).
    let dividerFrames: [CGRect]
    /// Where the caption beside the round tools goes; nil without tools.
    let captionFrame: CGRect?
    /// Entries in the order the layout drew them.
    let entries: [LiveTVGlassQuickMenuEntry]

    /// `headingWidth` is the heading pill's width; the sheet is `max(560, headingWidth + 28)`.
    init(entries supplied: [LiveTVGlassQuickMenuEntry], headingWidth: CGFloat) {
        let width = max(Self.minWidth, headingWidth + 2 * Self.padding)
        let inner = width - 2 * Self.padding
        let hasFavorites = supplied.contains { $0.kind == .favoriteFilter }
        var frames: [String: CGRect] = [:]
        var dividers: [CGRect] = []
        var order: [LiveTVGlassQuickMenuEntry] = []
        var y = Self.headingSlot

        func row(_ entry: LiveTVGlassQuickMenuEntry, height: CGFloat) {
            frames[entry.id] = CGRect(x: Self.padding, y: y, width: inner, height: height)
            order.append(entry)
            y += height
        }
        func divider() {
            dividers.append(CGRect(
                x: Self.padding + Self.dividerInset, y: y + (Self.dividerBlock - 1) / 2,
                width: inner - 2 * Self.dividerInset, height: 1
            ))
            y += Self.dividerBlock
        }

        for entry in supplied where entry.kind == .favoriteFilter { row(entry, height: Self.largeRowHeight) }
        if !hasFavorites {
            for entry in supplied where entry.kind == .newFilter { row(entry, height: Self.largeRowHeight) }
        }
        for entry in supplied where entry.kind == .allChannels || entry.kind == .events {
            row(entry, height: Self.allRowHeight)
        }

        let facets = supplied.filter { $0.kind == .facet }
        // Search, Multiview, New Favorite Filter, Manage Channels: the caller's order.
        let tools = supplied.filter { $0.kind == .tool || ($0.kind == .newFilter && hasFavorites) }

        if !facets.isEmpty {
            if !order.isEmpty { divider() }
            for entry in facets { row(entry, height: Self.facetRowHeight) }
        }
        var captionFrame: CGRect?
        if !tools.isEmpty {
            if !order.isEmpty { divider() }
            y += Self.toolTop
            for (index, entry) in tools.enumerated() {
                frames[entry.id] = CGRect(
                    x: Self.padding + CGFloat(index) * Self.toolPitch, y: y,
                    width: Self.toolSize, height: Self.toolSize
                )
                order.append(entry)
            }
            let captionX = Self.padding + CGFloat(tools.count) * Self.toolPitch + 2
            captionFrame = CGRect(
                x: captionX, y: y,
                width: max(0, width - Self.padding - Self.dividerInset - captionX), height: Self.toolSize
            )
            y += Self.toolSize
        }

        self.width = width
        self.height = y + Self.padding
        self.frames = frames
        self.dividerFrames = dividers
        self.captionFrame = captionFrame
        self.entries = order
    }

    /// The entry to focus first: the selected favorite filter, else the selected entry, else the first drawn.
    var initialFocusID: String? {
        entries.first { $0.kind == .favoriteFilter && $0.isSelected }?.id
            ?? entries.first(where: \.isSelected)?.id
            ?? entries.first?.id
    }
}

// MARK: - Context menu

/// One action in the long-press context menu. The caller supplies only the actions that exist.
struct LiveTVGlassContextEntry: Identifiable, Equatable {
    let id: String
    var title: String
    /// SF Symbol drawn at the end of the row.
    var icon: String
}

enum LiveTVGlassContextMenuGeometry {
    /// Left edge never goes under the rail column; right edge keeps the screen margin.
    static let minX: CGFloat = 144
    static let rightMargin: CGFloat = 80
    static let bottomMargin: CGFloat = 24
    static let anchorGap: CGFloat = 14

    static func height(entryCount: Int, metrics: LiveTVGlassListMetrics = .contextMenu) -> CGFloat {
        2 * metrics.padding + CGFloat(entryCount) * metrics.rowHeight
    }

    /// Top-left of the menu: below the focused cell when it fits, else above it; x follows the cell, clamped.
    static func origin(
        forCellFrame cell: CGRect,
        canvas: CGSize,
        entryCount: Int = 5,
        metrics: LiveTVGlassListMetrics = .contextMenu
    ) -> CGPoint {
        let menuHeight = height(entryCount: entryCount, metrics: metrics)
        let maxX = canvas.width - rightMargin - metrics.width
        let x = min(max(cell.minX + 12, minX), max(minX, maxX))
        let below = cell.maxY + anchorGap
        let y = below + menuHeight <= canvas.height - bottomMargin
            ? below
            : cell.minY - menuHeight - anchorGap
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Channel panel

struct LiveTVGlassUpcomingProgram: Identifiable, Equatable {
    let id: String
    var title: String
    /// Preformatted start time (`6:30`).
    var timeText: String
    /// Starts a day or more after now: the first such row gets a "Tomorrow" separator.
    var startsTomorrow: Bool
}

enum LiveTVGlassUpcomingRow: Identifiable, Equatable {
    case separator
    case program(LiveTVGlassUpcomingProgram)

    var id: String {
        switch self {
        case .separator: "separator"
        case let .program(program): program.id
        }
    }
}

enum LiveTVGlassChannelPanelLayout {
    static let width: CGFloat = 600
    static let padding: CGFloat = 56
    static let cornerRadius: CGFloat = 48
    static let trailingMargin: CGFloat = 40
    static let topMargin: CGFloat = 40
    static let maxUpcoming = 6
    static let upcomingRowHeight: CGFloat = 54
    static let separatorHeight: CGFloat = 42
    static let labelHeight: CGFloat = 42
    static let sectionSpacing: CGFloat = 36

    static func originX(canvasWidth: CGFloat) -> CGFloat { canvasWidth - trailingMargin - width }
    static func maxHeight(canvasHeight: CGFloat) -> CGFloat { canvasHeight - 2 * topMargin }

    /// Height reserved above the Upcoming section, assuming the tallest content
    /// (two-line title, three-line description): logo 124 + number line, now block, actions row.
    static func reservedHeight(hasProviders: Bool, hasProgram: Bool) -> CGFloat {
        let header: CGFloat = 124 + 16 + 34 + (hasProviders ? 8 + 28 : 0) + 44
        let now: CGFloat = hasProgram ? 116 + 16 + 35 + 24 + 3 * 39 : 35
        let actions: CGFloat = 40 + 60
        return header + now + actions
    }

    /// Space left for upcoming rows: `canvas − 2·padding − reserved − section spacing − label`.
    static func upcomingRoom(canvasHeight: CGFloat, hasProviders: Bool, hasProgram: Bool) -> CGFloat {
        maxHeight(canvasHeight: canvasHeight) - 2 * padding
            - reservedHeight(hasProviders: hasProviders, hasProgram: hasProgram)
            - sectionSpacing - labelHeight
    }

    /// Up to six rows, with a "Tomorrow" separator before the first next-day programme.
    /// Rows that do not fit in `room` are dropped, never scrolled.
    static func upcomingRows(
        _ programs: [LiveTVGlassUpcomingProgram],
        room: CGFloat
    ) -> [LiveTVGlassUpcomingRow] {
        var rows: [LiveTVGlassUpcomingRow] = []
        var used: CGFloat = 0
        var separated = false
        for program in programs.prefix(maxUpcoming) {
            var cost = upcomingRowHeight
            let needsSeparator = program.startsTomorrow && !separated
            if needsSeparator { cost += separatorHeight }
            guard used + cost <= room else { break }
            if needsSeparator {
                rows.append(.separator)
                separated = true
            }
            rows.append(.program(program))
            used += cost
        }
        return rows
    }
}

#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

enum PrototypeLayout {
    static let sidebarAnimation = Animation.easeInOut(duration: 0.28)
    static let gap = PlozzTheme.Spacing.medium
    static let smallGap = PlozzTheme.Spacing.xSmall
    /// The most guide rows the tvOS list shows at once, with or without a picture playing under it (so starting playback never
    /// changes it): the glass behind them then ends under the last one, above the screen's bottom edge.
    static let guideVisibleRows = 9
    #if os(tvOS) || os(iOS)
    /// The row list's lead-in above its first row. Never more than the gap between rows: a list resting on a row edge starts
    /// this far above the row, and the row before it ends one row gap above that row, so a longer lead-in would let a sliver
    /// of the previous row show under the ruler (7.5 pt gaps at 4K against an 8 pt lead-in).
    static var guideLead: CGFloat { min(smallGap, rowGap) }
    #endif
    static let radius = PlozzTheme.Metrics.cornerRadius
    static let sectionGap = PlozzTheme.Spacing.large
    #if os(tvOS)
    /// Liquid Glass guide: programmes sit 12 pt apart.
    static var cellGap: CGFloat { LiveTVGlassLayout.active.cellGap }
    #else
    static let cellGap = PlozzTheme.Spacing.xSmall
    #endif
    // On touch the grid is one even mesh: rows, the logo column and programmes
    // all sit a programme-gap apart. The TV keeps wider row and column gaps.
    #if os(iOS)
    static let rowGap = cellGap
    static let columnGap = cellGap
    #elseif os(tvOS)
    static var rowGap: CGFloat { LiveTVGlassLayout.active.rowGap }
    /// The plate-to-programmes gap is the mockup's `cg`, the same as the gap between programmes.
    static var columnGap: CGFloat { LiveTVGlassLayout.active.cellGap }
    #else
    static let rowGap = PlozzTheme.Spacing.medium
    static let columnGap = cellGap
    #endif
    static let rowInset = PlozzTheme.Spacing.medium
    static let logoRadius = PlozzTheme.Metrics.Radius.content
    /// Compact TV and phone rows use smaller corners; a tablet's a step larger, still small enough that a short programme stays a
    /// card rather than a pill.
    static var rowRadius: CGFloat {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone ? 14 : 18
        #elseif os(tvOS)
        LiveTVGlassLayout.active.cellRadius
        #else
        PlozzTheme.Metrics.Radius.content
        #endif
    }
    static let programInset: CGFloat = 0
    /// The narrowest programme cell the tvOS guide draws; a shorter slot is absorbed by a neighbour.
    static let minimumCellWidth: CGFloat = 64
    static var programRadius: CGFloat { rowRadius - programInset }
    #if os(tvOS)
    /// The guide's soft horizontal edges, shared by the rows and the ruler.
    static let horizontalFade = PrototypeGuideEdgeFade.rampWidth
    #else
    static let horizontalFade = PlozzTheme.Spacing.large
    #endif
    /// The ruler's and the titles' follow-through for a timeline shift: UIKit's standard ease-out at the shift's duration.
    static let timelineShiftAnimation = Animation.timingCurve(0, 0, 0.58, 1, duration: 0.1)
    static let verticalFade = PlozzTheme.Spacing.xLarge
    static let minimumGuideOpacity = 0.05
    static let guideInset = PlozzTheme.Metrics.Radius.inset
    static let stationArtworkInset = guideInset + 8
    static let guideTrailingInset = guideInset
    static var guideRadius: CGFloat { rowRadius + guideInset }
    static let controlRadius = PlozzTheme.Metrics.Radius.control
    static let controlInset = PlozzTheme.Spacing.xSmall
    static let controlGroupRadius = controlRadius + controlInset
    #if os(tvOS)
    static let inset = PlozzTheme.Spacing.xLarge
    static let stationSize: CGFloat = 96
    static let controlHeight: CGFloat = 56
    static var guideFontSize: CGFloat { LiveTVGlassLayout.active.cellFontSize }
    static let sectionFontSize: CGFloat = 22
    static let rowTextVerticalInset: CGFloat = 20
    #else
    static let inset = PlozzTheme.Spacing.medium
    static let stationSize: CGFloat = 80
    static let controlHeight: CGFloat = 44
    static let guideFontSize: CGFloat = 16
    static let sectionFontSize: CGFloat = 14
    #endif
    #if os(tvOS)
    // The Liquid Glass guide: 82 pt rows and a 252 pt channel plate.
    static var rowHeight: CGFloat { LiveTVGlassLayout.active.rowHeight }
    static var stationColumnWidth: CGFloat { LiveTVGlassLayout.active.plateWidth }
    /// The plate's leading inset and logo trailing inset.
    static var plateLeadingInset: CGFloat { LiveTVGlassLayout.active.plateLeadingInset }
    static var plateLogoTrailingInset: CGFloat { LiveTVGlassLayout.active.plateLogoTrailingInset }
    static let cellInset: CGFloat = 24
    static var rulerFontSize: CGFloat { LiveTVGlassLayout.active.rulerFontSize }
    static let rulerLabelInset: CGFloat = 6
    static let guideStationArtworkInset: CGFloat = 4
    static let guideStationHorizontalArtworkInset: CGFloat? = 20
    #else
    static let rowHeight = stationSize + rowInset * 2
    static let stationColumnWidth = stationSize * 1.75 + rowInset * 2
    static let guideStationArtworkInset = stationArtworkInset
    static let guideStationHorizontalArtworkInset: CGFloat? = nil
    /// The UIKit glass plate's leading inset and logo trailing inset (the tvOS layout's, at the touch scale).
    static var plateLeadingInset: CGFloat { LiveTVGlassLayout.active.plateLeadingInset }
    static var plateLogoTrailingInset: CGFloat { LiveTVGlassLayout.active.plateLogoTrailingInset }
    /// Programme text inset inside a cell.
    static let cellInset = rowInset
    /// Sizes the ruler-time width estimate; the touch guide draws its times in the caption style.
    static let rulerFontSize: CGFloat = 12
    /// The tvOS ruler's label inset, for the shared glass heading's geometry.
    static let rulerLabelInset: CGFloat = 6
    #endif
    static var guideShape: UnevenRoundedRectangle {
        #if os(tvOS)
        let bottom: CGFloat = 0
        let trailing: CGFloat = 0
        #else
        // Square along the bottom: the list fades out toward the tab bar
        // (see the guide's scroll fade) rather than being cut by a curve.
        let bottom: CGFloat = 0
        let trailing = guideRadius
        #endif
        return UnevenRoundedRectangle(
            topLeadingRadius: guideRadius, bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom, topTrailingRadius: trailing
        )
    }

    /// Below this the guide is a phone's: a narrow channel column, shorter rows
    /// and one hour of programmes across the screen.
    static let compactWidth: CGFloat = 650

    // The guide's own vertical rhythm on touch is a step tighter than the
    // TV's: section labels and the time ruler read at arm's length, and every
    // point they give back is guide.
    #if os(iOS)
    static let sectionLabelHeight: CGFloat = 22
    static let rulerHeight: CGFloat = 28
    static let sectionLabelGap: CGFloat = 2
    static let toolbarGuideGap: CGFloat = 4
    static let rulerGap: CGFloat = 4
    #else
    static let sectionLabelHeight: CGFloat = 44
    static let sectionLabelGap: CGFloat = rowGap
    static let toolbarGuideGap: CGFloat = sectionGap
    #if os(tvOS)
    // The ruler is 52 pt tall (50 × 0.75 at 4K) and the first row starts `rulerRowGap` (14, 4K 10.5) under it: the
    // list's own lead-in (`guideLead`, 8 pt) plus this 6 pt gap.
    static var rulerHeight: CGFloat { LiveTVGlassLayout.active.rulerHeight }
    static var rulerGap: CGFloat { LiveTVGlassLayout.active.rulerRowGap - guideLead }
    #else
    static let rulerHeight: CGFloat = 44
    static let rulerGap: CGFloat = gap
    #endif
    #endif
    static let compactStationWidth: CGFloat = 88
    /// A phone's row (and a narrow window's): 57 pt at the default text size, scaled with Dynamic Type.
    static let compactRowHeight: CGFloat = 57
    #if os(iOS)
    /// A tablet's logo column and row: a step up from a phone's, well under the TV's, which reads from across a room. The row is
    /// about the TV's row-to-text ratio (3.5 times the 16 pt title), so a tablet shows as many rows for its text as the TV does.
    static let regularStationWidth: CGFloat = 120
    static let regularRowHeight: CGFloat = 56
    /// The narrowest a half hour may be on touch (9 pt a minute): a ten-minute programme still shows its title.
    static let minimumHalfHourWidth: CGFloat = 270
    #endif

    static func isCompact(_ width: CGFloat) -> Bool { width < compactWidth }

    /// A phone keeps its short rows and narrow channel column on its side too:
    /// landscape has no more height than portrait has width, so full-size rows
    /// left room for barely one. The extra width goes to programme time
    /// instead (`viewportSeconds` stays width-based).
    static func usesCompactRows(_ width: CGFloat) -> Bool {
        #if os(iOS)
        isCompact(width) || UIDevice.current.userInterfaceIdiom == .phone
        #else
        isCompact(width)
        #endif
    }

    static func stationWidth(for width: CGFloat) -> CGFloat {
        #if os(iOS)
        usesCompactRows(width) ? compactStationWidth : regularStationWidth
        #else
        usesCompactRows(width) ? compactStationWidth : stationColumnWidth
        #endif
    }

    /// The row height at the default text size; `rowHeight(for:scaledHeight:)` scales it with Dynamic Type.
    static func baseRowHeight(for width: CGFloat) -> CGFloat {
        #if os(iOS)
        usesCompactRows(width) ? compactRowHeight : regularRowHeight
        #else
        usesCompactRows(width) ? compactRowHeight : rowHeight
        #endif
    }

    static func rowHeight(for width: CGFloat, scaledHeight: CGFloat) -> CGFloat {
        scaledHeight * baseRowHeight(for: width) / rowHeight
    }

    #if os(iOS)
    /// The most rows a tablet's guide shows at once: the TV guide's (nine on its glass sheet). The screens are about the same
    /// resolution, so more rows would only crowd the tablet's.
    static let touchMaxVisibleRows = 9

    /// On a tablet, the row height (on a whole display pixel of `scale`, rounded down) at which `touchMaxVisibleRows` whole rows
    /// fill a list offered `room` points (`PrototypeGuideCollectionLayout.wholeRowsHeight`): taller rows than
    /// `regularRowHeight` when the room is tall. Zero on a phone, or before the room is known.
    static func touchRowHeight(filling room: CGFloat, width: CGFloat, scale: CGFloat) -> CGFloat {
        guard !usesCompactRows(width), room.isFinite, room > 0 else { return 0 }
        let lead = min(smallGap, rowGap)
        let height = (room - lead + rowGap) / CGFloat(touchMaxVisibleRows) - rowGap
        guard height > 0 else { return 0 }
        return scale > 0 ? (height * scale).rounded(.down) / scale : height.rounded(.down)
    }
    #endif

    /// `value` on a whole display pixel (the nearest), so a scaled row height keeps every row edge, and the list's end, on a
    /// pixel: a list holding whole rows then shows no sub-pixel sliver of the next. `scale` is the screen's `displayScale`.
    static func pixelAligned(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        scale > 0 && value.isFinite ? (value * scale).rounded() / scale : value
    }

    #if os(tvOS) || os(iOS)
    static func guideSectionLabelHeight(fontSize: CGFloat) -> CGFloat {
        max(sectionLabelHeight, ceil(UIFont.systemFont(ofSize: fontSize, weight: .medium).lineHeight))
    }
    #endif

    static func timelineWidth(for width: CGFloat) -> CGFloat {
        max(1, width - stationWidth(for: width) - columnGap)
    }

    /// How much programme time the visible timeline spans. tvOS: its layout's window. Touch: whole half hours, as many as fit at
    /// `minimumHalfHourWidth` or wider, from one hour to two, so a short programme stays readable on any screen (an hour on
    /// a phone or a portrait iPad, an hour and a half on a landscape iPad).
    static func viewportSeconds(for width: CGFloat) -> TimeInterval {
        #if os(tvOS)
        if isCompact(width) { return 3_600 }
        return LiveTVGlassLayout.active.windowSeconds
        #elseif os(iOS)
        let halfHours = (timelineWidth(for: width) / minimumHalfHourWidth).rounded(.down)
        return TimeInterval(min(4, max(2, halfHours))) * 1_800
        #else
        if isCompact(width) { return 3_600 }
        return 7_200
        #endif
    }

    /// The scrollable guide starts with six hours whatever the viewport, and
    /// grows by the same step as the viewer nears its end.
    static let timelineSpanSeconds: TimeInterval = 21_600
    /// A week, matching how far ahead the guide cache keeps listings.
    static let maximumTimelineSpanSeconds: TimeInterval = 7 * 86_400

    /// Horizontal distance for a stretch of programme time.
    static func timelineX(_ seconds: TimeInterval, for width: CGFloat) -> CGFloat {
        timelineWidth(for: width) * seconds / viewportSeconds(for: width)
    }

    static func timelineContentWidth(
        for width: CGFloat, span: TimeInterval = timelineSpanSeconds
    ) -> CGFloat {
        timelineX(span, for: width)
    }

    static func maximumTimelineOffset(
        for width: CGFloat, span: TimeInterval = timelineSpanSeconds
    ) -> CGFloat {
        max(0, timelineContentWidth(for: width, span: span) - timelineWidth(for: width))
    }

    static func hoursCoveringTimelineOffset(_ offset: CGFloat, for width: CGFloat) -> Int {
        let initialHours = Int(timelineSpanSeconds / 3_600)
        guard width > 0, offset.isFinite else { return initialHours }
        let visibleEnd = Double(max(0, offset) / timelineWidth(for: width)) * viewportSeconds(for: width)
            + viewportSeconds(for: width)
        let cappedEnd = min(maximumTimelineSpanSeconds, visibleEnd)
        guard cappedEnd.isFinite else { return Int(maximumTimelineSpanSeconds / 3_600) }
        return max(initialHours, Int(ceil(cappedEnd / timelineSpanSeconds)) * initialHours)
    }

    static func programHeight(in rowHeight: CGFloat) -> CGFloat {
        max(1, rowHeight - programInset * 2)
    }
}

extension LiveTVGuideSection {
    var title: LocalizedStringResource {
        switch self {
        case .recent: "Recently watched"
        case .favorites: "Favorites"
        case .channels: "Channels"
        case .airing: "Airing"
        }
    }
}

struct PrototypeScrollFade: Equatable {
    let leading: CGFloat
    let trailing: CGFloat

    init(before: CGFloat = 0, after: CGFloat = 0, distance: CGFloat = PrototypeLayout.verticalFade) {
        leading = min(1, max(0, before) / max(1, distance))
        trailing = min(1, max(0, after) / max(1, distance))
    }
}

extension LiveTVPrototypeSource {
    var title: Text {
        switch self {
        case .iptv: Text(verbatim: "IPTV")
        case .jellyfin: Text(verbatim: "Jellyfin")
        case .plex: Text(verbatim: "Plex")
        case .emby: Text(verbatim: "Emby")
        case .plozz: Text("Plozz channels")
        }
    }
}

extension LiveTVPrototypeScenario {
    var title: LocalizedStringResource {
        switch self {
        case .noGuide: "No guide"
        case .mixedGuide: "Partial guide"
        case .fullGuide: "Full guide"
        case .staleGuide: "Stale guide"
        case .failedGuide: "Guide unavailable"
        }
    }
}

extension LiveTVPrototypeSort {
    var title: LocalizedStringResource {
        switch self {
        case .channelNumber: "Channel number"
        case .name: "Name"
        }
    }
}

struct PrototypeStationMark: View {
    let channel: LiveTVPrototypeChannel
    /// Supplies the user's or TMDB's logo in place of the provider's, when the host provides a model.
    @Environment(LiveTVPrototypeModel.self) private var logoModel: LiveTVPrototypeModel?
    var size: CGFloat = PrototypeLayout.stationSize
    var plateSize: CGSize? = nil
    var cornerRadius: CGFloat = PrototypeLayout.logoRadius
    var contentInset: CGFloat? = nil
    var horizontalContentInset: CGFloat? = nil
    var usesControlBackground = false
    /// The guide's channel column draws the provider logo straight on the row.
    var usesBareLogo = false
    /// The 4K word beside the logo's top-right corner.
    var qualityBadge: String?
    /// The IPTV guide row: the identity, theme and glyph come from what the sync writer committed, read from memory only.
    var usesSyncedMarks = false
    @Environment(\.liveTVGuideStationMarks) private var stationMarks

    private var dimensions: CGSize {
        plateSize ?? CGSize(width: size * 1.75, height: size)
    }

    private var artworkInset: CGFloat {
        contentInset ?? (plateSize == nil ? 6 : PrototypeLayout.stationArtworkInset)
    }

    var body: some View {
        let synced = usesSyncedMarks ? stationMarks.read(channel) : .unsynced
        if synced != .unsynced {
            syncedMark(synced)
        } else {
            modelMark
        }
    }

    /// No effective-logo lookup, placeholder screening, sports parsing, loader or disk: a miss draws the channel name.
    @ViewBuilder
    private func syncedMark(_ read: LiveTVGuideStationMarkRead) -> some View {
        switch read {
        case .glyph(let symbol):
            PrototypeSportsGlyph(symbol: symbol, size: dimensions, cornerRadius: cornerRadius, bare: usesBareLogo)
        case .logo(let identity, let regionLabel):
            ChannelLogoArtwork(
                name: channel.name, logoURL: identity.url, size: dimensions,
                cornerRadius: cornerRadius, artworkInset: artworkInset,
                style: usesBareLogo ? .bare(qualityBadge: qualityBadge) : .plate,
                logoNeedsDarkBackground: identity.providerRequestsDarkBackground,
                regionLabel: usesBareLogo && qualityBadge == nil ? regionLabel : nil,
                preparedArtworkCache: stationMarks.cache
            )
        case .name, .unsynced:
            Text(verbatim: channel.name)
                .font(.system(size: max(10, dimensions.height * 0.23), weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
                .frame(width: dimensions.width, height: dimensions.height)
        }
    }

    @ViewBuilder
    private var modelMark: some View {
        switch logoModel?.sportsComposition(for: channel) {
        case .twoCrests?, .oneCrest?:
            // The crests are drawn by the channel panel's matchup card; the plate keeps the league badge.
            artwork
        case .broadcaster(_, let glyph)?:
            artwork.overlay(alignment: .bottomTrailing) {
                if let glyph { PrototypeSportsGlyphChip(symbol: glyph.symbolName, plateHeight: dimensions.height) }
            }
        case .leagueBadge?, .glyph?:
            if let symbol = logoModel?.sportsGlyphSymbol(for: channel) {
                PrototypeSportsGlyph(symbol: symbol, size: dimensions, cornerRadius: cornerRadius, bare: usesBareLogo)
            } else {
                artwork
            }
        case .text?, nil:
            artwork
        }
    }

    private var artwork: some View {
        ChannelLogoArtwork(
            name: channel.name,
            logoURL: logoModel.map { $0.effectiveLogoURL(for: channel) } ?? channel.displayedLogoURL, size: dimensions,
            cornerRadius: cornerRadius, artworkInset: artworkInset,
            horizontalArtworkInset: horizontalContentInset,
            plozzChannelID: channel.source == .plozz ? channel.id : nil,
            plozzChannelMood: channel.plozzChannelMood,
            usesControlBackground: usesControlBackground,
            style: usesBareLogo ? .bare(qualityBadge: qualityBadge) : .plate,
            logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
            placeholderScreeningKey: logoModel?.placeholderScreeningKey(for: channel),
            regionLabel: usesBareLogo && qualityBadge == nil ? logoModel?.regionLabel(for: channel) : nil
        )
    }
}

/// A sport symbol drawn white and fitted, never stretched, for an event channel with no logo.
struct PrototypeSportsGlyph: View {
    let symbol: String
    let size: CGSize
    let cornerRadius: CGFloat
    let bare: Bool

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white)
            .padding(min(size.width, size.height) * 0.18)
            .frame(width: size.width, height: size.height)
            .background {
                if !bare {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.white.opacity(0.12))
                }
            }
            .accessibilityHidden(true)
    }
}

/// The sport glyph in the corner of a broadcaster's logo (composition "broadcaster logo + sport glyph").
struct PrototypeSportsGlyphChip: View {
    let symbol: String
    let plateHeight: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white)
            .padding(plateHeight * 0.06)
            .frame(width: plateHeight * 0.36, height: plateHeight * 0.36)
            .background(Circle().fill(.black.opacity(0.55)))
            .accessibilityHidden(true)
    }
}

struct PrototypeFocusOutline: View {
    let cornerRadius: CGFloat
    var color: Color = .white
    var lineWidth: CGFloat = 3.5

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // A dark inner keyline keeps the white focus edge visible on pale logos.
        shape.strokeBorder(.black.opacity(0.9), lineWidth: lineWidth * 2)
            .overlay { shape.strokeBorder(color, lineWidth: lineWidth) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PrototypeButtonStyle: ButtonStyle {
    var selected = false
    var padded = true
    var surface: PrototypeButtonSurface = .standard
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PrototypeButtonBody(
            configuration: configuration, selected: selected, padded: padded,
            surface: surface, focusChanged: focusChanged
        )
    }
}

struct PrototypeGuideButtonStyle: PrimitiveButtonStyle {
    var selected = false
    var surface: PrototypeButtonSurface = .guide
    var focusChanged: ((Bool) -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            PrototypeNativeGuideButton(
                configuration: configuration, surface: surface, focusChanged: focusChanged
            )
        } else {
            fallback(configuration)
        }
        #else
        fallback(configuration)
        #endif
    }

    private func fallback(_ configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
        }
        .buttonStyle(PrototypeButtonStyle(
            selected: selected, padded: false, surface: surface, focusChanged: focusChanged
        ))
        .focusEffectDisabled()
    }
}

#if os(tvOS)
private struct PrototypeNativeGuideButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let surface: PrototypeButtonSurface
    let focusChanged: ((Bool) -> Void)?
    var body: some View {
        Button(role: configuration.role, action: configuration.trigger) {
            PrototypeNativeGuideLabel(content: configuration.label, surface: surface, focusChanged: focusChanged)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

struct PrototypeNativeGuideLabel<Content: View>: View {
    let content: Content
    let surface: PrototypeButtonSurface
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        content
            .foregroundStyle(focused ? palette.onAccent : palette.primaryText)
            .background {
                if focused {
                    palette.accent
                } else if surface == .program {
                    palette.fillSubtle.opacity(reduceTransparency || contrast == .increased ? 1 : 0.45)
                }
            }
            .transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            }
            // Observe the native label, without introducing another focus binding.
            .onChange(of: focused, initial: true) { _, value in focusChanged?(value) }
    }
}
#endif

struct PrototypeGuideStationStyle: ViewModifier {
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            content.buttonStyle(.plain).focusEffectDisabled()
        } else {
            content.buttonStyle(PrototypeGuideButtonStyle(surface: .station, focusChanged: focusChanged))
        }
        #else
        content.buttonStyle(PrototypeGuideButtonStyle(surface: .station, focusChanged: focusChanged))
        #endif
    }
}

enum PrototypeButtonSurface: Equatable {
    case standard, guide, station, program, control, category
}

private struct PrototypeButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    let padded: Bool
    let surface: PrototypeButtonSurface
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var solidFocus: Bool {
        focused && surface != .station
            && ((surface != .guide && surface != .program) || reduceTransparency || contrast == .increased)
    }

    private var cornerRadius: CGFloat {
        switch surface {
        case .standard: PrototypeLayout.radius
        case .guide, .station: PrototypeLayout.rowRadius
        case .program: PrototypeLayout.programRadius
        case .control, .category: PrototypeLayout.controlRadius
        }
    }

    private var fill: Color {
        if solidFocus { return palette.accent }
        if focused || selected { return palette.fill }
        switch surface {
        case .standard: return palette.cardSurface
        case .guide, .station: return .clear
        case .program:
            return palette.fillSubtle.opacity(reduceTransparency || contrast == .increased ? 1 : 0.45)
        case .control, .category: return .clear
        }
    }

    /// A tapped guide cell wears the focus outline, since touch has no focus
    /// of its own to show which programme the info bar is describing.
    private var showsTouchSelection: Bool {
        #if os(iOS)
        selected && (surface == .program || surface == .guide)
        #else
        false
        #endif
    }

    var body: some View {
        configuration.label
            .foregroundStyle(solidFocus ? palette.onAccent : palette.primaryText)
            .padding(padded ? PrototypeLayout.gap : 0)
            .background {
                if surface == .category {
                    Capsule(style: .continuous).fill(fill)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(fill)
                }
            }
            .overlay {
                if (focused || showsTouchSelection) && !solidFocus {
                    PrototypeFocusOutline(
                        cornerRadius: cornerRadius,
                        color: surface == .station ? .white : palette.primaryText,
                        lineWidth: contrast == .increased ? 4 : 3.5
                    )
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(selected && !focused ? palette.accent.opacity(0.35) : .clear, lineWidth: 1)
                }
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
            // Directional entry gates remove candidates without dimming the rail.
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in
                #if os(iOS)
                // Touch has no focus to lose: a tapped selection stands until
                // another tap replaces it, even as its row scrolls away and back.
                if value { focusChanged?(value) }
                #else
                focusChanged?(value)
                #endif
            }
    }
}

#if os(tvOS)
struct LiveTVGuidePanel: UIViewRepresentable {
    static let radius = PrototypeLayout.rowRadius + PrototypeLayout.sectionGap
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reduceGlass
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.themePalette) private var palette

    func makeUIView(context: Context) -> UIView {
        let panel = UIView()
        panel.accessibilityIdentifier = "live-tv-guide-panel"
        panel.isUserInteractionEnabled = false
        panel.layer.cornerCurve = .continuous
        panel.layer.cornerRadius = Self.radius
        return panel
    }

    func updateUIView(_ panel: UIView, context: Context) {
        let opaque = reduceTransparency || contrast == .increased
        panel.backgroundColor = opaque ? UIColor(palette.cardOpaqueSurface) : UIColor.black.withAlphaComponent(0.18)
        if #available(tvOS 26, *), !opaque, !reduceGlass {
            guard panel.subviews.isEmpty else { return }
            let effect = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
            effect.accessibilityIdentifier = "live-tv-guide-glass"
            effect.cornerConfiguration = .uniformCorners(radius: .fixed(Self.radius))
            effect.frame = panel.bounds
            effect.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            panel.addSubview(effect)
        } else {
            panel.subviews.first?.removeFromSuperview()
        }
    }
}
#endif

struct PrototypeGuideSurface: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    /// The tvOS guide sits flat on the app background; only the accessibility
    /// fallback below gets a surface.
    private static var isFlat: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if reduceTransparency || contrast == .increased {
                Color.clear.plozzSurface(.raised, cornerRadius: 0)
                    .clipShape(PrototypeLayout.guideShape)
            } else if gradientEnabled || Self.isFlat {
                Color.clear
            } else {
                PrototypeLayout.guideShape
                    .fill(LinearGradient(
                        stops: [
                            .init(color: palette.backgroundBase.opacity(PrototypeLayout.minimumGuideOpacity), location: 0),
                            .init(color: palette.backgroundBase.opacity(0.12), location: 0.2),
                            .init(color: palette.backgroundBase.opacity(0.4), location: 0.55),
                            .init(color: palette.backgroundBase.opacity(0.75), location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One glass underlay, not a glass layer per programme or a focus-dependent style.
struct PrototypeControlSurface: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reduceGlass

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrototypeLayout.controlGroupRadius, style: .continuous)
        Group {
            if reduceTransparency {
                Color.clear.plozzSurface(.raised, cornerRadius: PrototypeLayout.controlGroupRadius)
            } else if reduceGlass {
                Color.clear.plozzFrostedBackground(shape).plozzFrostedBorder(shape)
            } else {
                Color.clear.plozzGlassPanel(cornerRadius: PrototypeLayout.controlGroupRadius)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct RenameChannelKey: EnvironmentKey {
    static let defaultValue: ((LiveTVPrototypeChannel) -> Void)? = nil
}

extension EnvironmentValues {
    var renameGuideChannel: ((LiveTVPrototypeChannel) -> Void)? {
        get { self[RenameChannelKey.self] }
        set { self[RenameChannelKey.self] = newValue }
    }
}

private struct ChangeChannelLogoKey: EnvironmentKey {
    static let defaultValue: ((LiveTVPrototypeChannel) -> Void)? = nil
}

extension EnvironmentValues {
    /// Opens the Change Logo sheet for a channel; `nil` where the host offers none.
    var changeChannelLogo: ((LiveTVPrototypeChannel) -> Void)? {
        get { self[ChangeChannelLogoKey.self] }
        set { self[ChangeChannelLogoKey.self] = newValue }
    }
}

enum PrototypeSheet: Identifiable {
    case filters, sources, guideTime, addSource, addPlaylist, serverSetup, multiviewFavorites, organization
    case program(LiveTVPrototypeProgram)
    case diagnostics(PlaybackDiagnosticReport)
    case renameChannel(String)
    case changeLogo(LiveTVPrototypeChannel)
    /// iPhone and iPad: the Smart Guide picker, opened on its list or straight on the editor (a saved one's ID, or nil for new) or
    /// Set Up My Channels.
    case smartGuides
    case smartGuideEditor(String?)
    case myChannelsLineup
    /// iPhone and iPad: the channel info sheet (the tvOS right channel panel).
    case channelInfo(String)
    /// iPhone and iPad: "Turn On Reminders", the session's first Remind Me.
    case reminderSetup(LiveTVPrototypeProgram)

    var id: String {
        switch self {
        case .filters: "filters"
        case .organization: "organization"
        case .sources: "sources"
        case .addSource: "add-source"
        case .addPlaylist: "add-playlist"
        case .serverSetup: "server-setup"
        case .guideTime: "guide-time"
        case .multiviewFavorites: "multiview-favorites"
        case .program(let program): program.id
        case .diagnostics: "diagnostics"
        case .renameChannel(let id): "rename-channel-\(id)"
        case .changeLogo(let channel): "change-logo-\(channel.id)"
        case .smartGuides: "smart-guides"
        case .smartGuideEditor(let id): "smart-guide-editor-\(id ?? "new")"
        case .myChannelsLineup: "my-channels-lineup"
        case .channelInfo(let id): "channel-info-\(id)"
        case .reminderSetup(let program): "reminder-setup-\(program.id)"
        }
    }
}


extension EnvironmentValues {
    /// Opens a channel's info sheet (iPhone and iPad); `nil` where the host offers none.
    @Entry var showGuideChannelDetails: ((LiveTVPrototypeChannel) -> Void)?
    /// A channel menu's Add to Multiview (iPhone and iPad), as on the tvOS menu; `nil` where the host offers none.
    @Entry var addGuideChannelToMultiview: (() -> Void)?
    /// Settings > Live TV > Guide > Guide density, for the glass guide's programme cells.
    @Entry var liveTVGuideDensity: LiveTVGuideDensity = .dense
    /// The time row labels its first half-hour too: true on the search page, where the Smart Guide's name is not drawn there.
    @Entry var liveTVRulerShowsLeadingTime = false
    /// The touch guide's corner on its time row names the Smart Guide in effect (the tvOS heading caption); `nil` keeps the
    /// channel section's name (search).
    @Entry var liveTVGuideHeadingTitle: String?
    /// The touch guide's timeline rows report a drag to the same gate the tvOS list feeds, so listings publish only once the
    /// guide is still.
    @Entry var liveTVGuideMotion: LiveTVGuideMotionGate?
}

extension LiveTVGuideDensity {
    /// Dense titles are slightly smaller, so two lines fit in a cell.
    static let denseFontScale: CGFloat = 0.84

    /// The programme title size for the guide's `base` size.
    func cellFontSize(_ base: CGFloat) -> CGFloat { self == .dense ? (base * Self.denseFontScale).rounded() : base }

    /// How many lines a programme title may take before it is cut with "…".
    var titleLines: Int { self == .dense ? 2 : 1 }
}
#endif

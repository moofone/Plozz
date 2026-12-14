import CoreUI
import SwiftUI

/// The Plozz-like playing design (mockup `st=plozz`, `v=playing`): one sheet of system glass holds the guide's time ruler and its
/// rows, under a hero panel of the same glass. The values live here so tests can pin them. A "px" is one mockup pixel
/// (`LiveTVGlassLayout.pixelScale` points); `ui(n)` is a 1080p hero/panel size (`LiveTVGlassLayout.uiScale`).
enum PrototypePlayingGlass {
    /// The black tint of every panel over the picture: `.glassEffect(.regular.tint(.black.opacity(0.4)))` (mockup `.screen.pz .guideglass`).
    static let panelTintOpacity = 0.4
    /// With nothing playing, the guide sheet's frost (mockup `.guideglass`): white 14% at the top, 7% by 40% of its height and 6%
    /// at the bottom, so the sheet reads as light glass over the plain background.
    static let guideFrost: [(opacity: Double, location: Double)] = [(0.14, 0), (0.07, 0.4), (0.06, 1)]
    /// With nothing playing, the guide sheet's brighter rim (mockup `.guideglass`'s inset 1 px at 24%).
    static let guideRimOpacity = 0.24

    /// How the guide sheet is drawn. Over a picture it is the player's own panel glass (FeaturePlayback `PanelGlassBackground` on
    /// tvOS: untinted `.regular` Liquid Glass and a 12% rim), the same as the cards Down opens from the full-screen picture; with
    /// nothing under it there is nothing to refract, so it is the frost and the brighter rim instead.
    struct GuideSheetStyle: Equatable {
        var systemGlass: Bool
        var frost: Bool
        var rimOpacity: Double
    }

    static func guideSheetStyle(overPicture: Bool) -> GuideSheetStyle {
        overPicture
            ? GuideSheetStyle(systemGlass: true, frost: false, rimOpacity: rimOpacity)
            : GuideSheetStyle(systemGlass: false, frost: true, rimOpacity: guideRimOpacity)
    }
    /// Liquid Glass's lit edge on the guide sheet: a soft white glow just inside the rim, brighter along the top than the bottom,
    /// so the outside edges read lighter than the middle. Drawn on both styles; Reduce Transparency keeps the plain sheet.
    static let edgeSheenTopOpacity = 0.07
    static let edgeSheenBottomOpacity = 0.035
    /// How far in from the rim the glow reaches, in points.
    static let edgeSheenWidth: CGFloat = 18
    /// The panels' 1 pt rim, `PanelGlassBackground`'s `.white.opacity(0.12)` (FeaturePlayback/PlayerControlsSupport.swift).
    static let rimOpacity = 0.12
    /// The even gap round the cells inside the sheet (mockup `sheetPad`, `sheetGapB`), in px.
    static let sheetPadding: CGFloat = 20
    /// The sheet's top edge below the heading's line, as `ui(n)`: the hero block's gap (28) and 12 more (mockup `hb + z(28) + z(12)`).
    static let sheetTopBelowHeroBlock: CGFloat = 40
    /// The ruler starts this far inside the sheet, as `ui(n)` (mockup `gy = sheetTop + z(10)`).
    static let rulerInset: CGFloat = 10
    /// The ruler is this much shorter than the plain guide's, as `ui(n)` (mockup `rulerH - z(14)`).
    static let rulerShortening: CGFloat = 14
    /// The sheet ends this far above the screen's bottom edge, as `ui(n)`, or at the last row that fits (mockup `H - z(28) - sheetGapB`).
    static let bottomMargin: CGFloat = 28
    /// The room between the sheet's top edge and the filter heading on its time row, as `ui(n)`.
    static let headingTopMargin: CGFloat = 14

    /// The cell fills, a touch lighter than `ThemePalette.dark`'s (fill 11%, fillSubtle 6%) so they read as glass; the ink tiers of
    /// Plozz's player chrome (secondary 60%, tertiary 36%), and the focus card.
    static let cellFillOpacity = 0.13
    static let quietCellFillOpacity = 0.07
    /// A resting cell's 1 pt glass edge; the focused white card has none.
    static let cellRimOpacity = 0.08
    static let focusedPlateFillOpacity = 0.2
    /// Focus is a solid white card with black ink; a finished programme's title is black at 45%, the played track black at 10%.
    static let focusedEndedInkOpacity = 0.45
    static let focusedTrackOpacity = 0.1
    /// The aired part of a resting programme on now, over its 13% fill.
    static let restingTrackOpacity = 0.08
    static let rulerInkOpacity = 0.6
    static let quietInkOpacity = 0.36
    static let heroMetaOpacity = 0.6
    static let heroDescriptionOpacity = 0.82

    /// The scrim over the picture, drawn instead of the old edge scrims: shaped like the one `LiveChannelTransport.scrim` draws over
    /// live video (FeaturePlayback/LiveChannelTransport.swift:372), but lighter, since the guide has its own glass: black 40% fading
    /// out by a quarter of the height (at most 220) from the top, black 50% from the bottom up over 55% of the height (at least 420).
    static let scrimTopOpacity = 0.4
    static let scrimBottomOpacity = 0.5
    static func scrimTopHeight(canvasHeight: CGFloat) -> CGFloat { min(canvasHeight * 0.25, 220) }
    static func scrimBottomHeight(canvasHeight: CGFloat) -> CGFloat { max(canvasHeight * 0.55, 420) }

    /// Whether the guide sits on the glass sheet: a picture plays under it (not multiview), transparency is allowed and the SDK has
    /// Liquid Glass (tvOS 26). Reduce Transparency and increased contrast keep the opaque fills and the older scrims; earlier
    /// systems keep their fallback.
    static func usesSDKGlass(
        hasPicture: Bool, isMultiview: Bool, reduceTransparency: Bool, increasedContrast: Bool, sdkHasLiquidGlass: Bool
    ) -> Bool {
        hasPicture && !isMultiview && !reduceTransparency && !increasedContrast && sdkHasLiquidGlass
    }

    static func showsIdleBackdrop(guideVisible: Bool, hasMountedPicture: Bool, retainingPicture: Bool) -> Bool {
        guideVisible && !hasMountedPicture && !retainingPicture
    }

    /// Whether the guide's rows sit on the frosted sheet: with or without a picture under them, unless Multiview, Reduce
    /// Transparency or increased contrast keep the plain look. Over a picture, the sheet is also system glass (`usesSDKGlass`).
    static func showsGuideFrost(isMultiview: Bool, reduceTransparency: Bool, increasedContrast: Bool) -> Bool {
        !isMultiview && !reduceTransparency && !increasedContrast
    }
}

/// Where the sheet and the rows inside it sit, in screen points on a 1920 × 1080 canvas (mockup `appleScreen`, `onePanel`).
struct PrototypeGuideSheetPlan: Equatable {
    /// The sheet's frame on screen.
    let frame: CGRect
    /// The sheet's corner: the cells' plus the gap, so the two curves are concentric.
    let cornerRadius: CGFloat
    /// The ruler's height inside the sheet.
    let rulerHeight: CGFloat
    /// The rows the sheet holds: whole rows only, as many as fit above the bottom margin, or all of them when there are few.
    let fitRows: Int
    /// The height of the scrolling row list (its lead-in, the whole rows and the gaps between them).
    let listHeight: CGFloat
    /// Where the first row starts on screen.
    let rowsTop: CGFloat
    /// The gap round the cells inside the sheet.
    let padding: CGFloat
    let canvasWidth: CGFloat
    /// One row and the gap under it: the pitch the sheet is sized by and the row list lays its rows out at, the one source for both.
    let rowPitch: CGFloat

    /// `glass` is the plain layout (not `withGuideSheet()`), `canvas` the full screen. `rowHeight` is the height the list draws a
    /// row at (larger text scales it), placed on a display pixel of `displayScale`; the glass layout's own when nil.
    init(glass: LiveTVGlassLayout, canvas: CGSize, rowCount: Int, rowHeight: CGFloat? = nil, displayScale: CGFloat = 1) {
        let px = glass.pixelScale
        canvasWidth = canvas.width
        padding = PrototypePlayingGlass.sheetPadding * px
        rulerHeight = glass.rulerHeight - glass.ui(PrototypePlayingGlass.rulerShortening)
        #if os(tvOS)
        // The time row is centred on the Smart Guide heading at its start (placed the same playing or not), and the sheet's
        // top clears the heading's focused capsule by `headingTopMargin`, as on the idle guide's sheet.
        let headingCenter = PrototypeGlassHeading.centerY(glass)
        let guideTop = headingCenter - rulerHeight / 2
        let top = min(
            guideTop - glass.ui(PrototypePlayingGlass.rulerInset),
            headingCenter - glass.ui(PrototypeGlassHeading.height) / 2 - glass.ui(PrototypePlayingGlass.headingTopMargin))
        #else
        let top = glass.heroBlockBottom + glass.heroBottomGap + glass.ui(12)
        let guideTop = top + glass.ui(PrototypePlayingGlass.rulerInset)
        #endif
        rowsTop = guideTop + rulerHeight + glass.rulerRowGap
        let per = (rowHeight.map { PrototypeLayout.pixelAligned($0, scale: displayScale) } ?? glass.rowHeight) + glass.rowGap
        rowPitch = per
        let room = canvas.height - glass.ui(PrototypePlayingGlass.bottomMargin) - padding - rowsTop + glass.rowGap
        fitRows = max(1, min(rowCount, Int((room / per).rounded(.down))))
        let rowsBottom = rowsTop + CGFloat(fitRows) * per - glass.rowGap
        listHeight = min(PrototypeLayout.smallGap, glass.rowGap) + CGFloat(fitRows) * per - glass.rowGap
        cornerRadius = glass.cellRadius + padding
        // From the plates' left edge less the gap, to the programmes' right edge plus it.
        let left = glass.leadingInset - padding
        let right = canvas.width - glass.trailingInset - glass.cellGap + padding
        frame = CGRect(x: left, y: top, width: right - left, height: rowsBottom + padding - top)
    }
}

private struct PrototypeGuideSheetPlanKey: EnvironmentKey {
    static let defaultValue: PrototypeGuideSheetPlan? = nil
}

extension EnvironmentValues {
    /// Set while the guide sits on the glass sheet: the ruler takes its shorter height and the row list stops at the sheet's last row.
    var prototypeGuideSheetPlan: PrototypeGuideSheetPlan? {
        get { self[PrototypeGuideSheetPlanKey.self] }
        set { self[PrototypeGuideSheetPlanKey.self] = newValue }
    }
}

#if os(tvOS)
struct IdleGuideBackdrop: View {
    var body: some View {
        // More range than a mid-grey wash: two lighter bands, and pools that fall to true black between and around them.
        LinearGradient(
            colors: [Color(white: 0.01), Color(white: 0.24), Color(white: 0.02),
                     Color(white: 0.27), Color(white: 0.005)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .overlay {
            EllipticalGradient(colors: [.black.opacity(0.9), .clear], center: UnitPoint(x: 0.7, y: 0.3))
            EllipticalGradient(colors: [.black.opacity(0.95), .black.opacity(0.6), .clear],
                               center: UnitPoint(x: 0.06, y: 0.04), endRadiusFraction: 0.42)
            EllipticalGradient(colors: [.black.opacity(0.92), .clear],
                               center: UnitPoint(x: 0.42, y: 0.82), endRadiusFraction: 0.38)
            EllipticalGradient(colors: [.black.opacity(0.85), .clear],
                               center: UnitPoint(x: 0.97, y: 0.97), endRadiusFraction: 0.3)
            EllipticalGradient(colors: [.cyan.opacity(0.25), .clear],
                               center: UnitPoint(x: 0.99, y: 0.46), endRadiusFraction: 0.14)
            EllipticalGradient(colors: [.pink.opacity(0.18), .clear],
                               center: UnitPoint(x: 0.03, y: 0.62), endRadiusFraction: 0.13)
            // The silver edge and its two glints share a single tilted plane.
            ZStack {
                EllipticalGradient(stops: [
                    .init(color: .clear, location: 0.58),
                    .init(color: .white.opacity(0.13), location: 0.82),
                    .init(color: .white.opacity(0.48), location: 0.91),
                    .init(color: .clear, location: 1)
                ], center: UnitPoint(x: 0.32, y: -0.16), endRadiusFraction: 0.46)
                EllipticalGradient(colors: [.pink.opacity(0.4), .clear],
                                   center: UnitPoint(x: 0.24, y: 0.25), endRadiusFraction: 0.07)
                EllipticalGradient(colors: [.cyan.opacity(0.43), .clear],
                                   center: UnitPoint(x: 0.46, y: 0.24), endRadiusFraction: 0.065)
            }
            .mask(LinearGradient(colors: [.clear, .white, .white, .clear], startPoint: .leading,
                                 endPoint: UnitPoint(x: 0.64, y: 0.5)))
            .rotationEffect(.degrees(-11))
        }
        .clipped()
    }
}

extension View {
    /// The panels' system glass (`.regular` tinted black, FeaturePlayback `PanelGlassBackground`'s 12% rim) drawn behind this view.
    /// Reduce Transparency and earlier systems get the opaque panel fill.
    func prototypePanelGlass<S: InsettableShape>(in shape: S) -> some View {
        background { PrototypePanelGlass(shape: shape) }
    }
}

/// One shape of the panel glass. Not an overlay of the content: the effect has its own identity and never wraps focusable content.
struct PrototypePanelGlass<S: InsettableShape>: View {
    let shape: S
    var tintOpacity = PrototypePlayingGlass.panelTintOpacity
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass

    var body: some View {
        Group {
            if reduceTransparency || reducePanelGlass {
                shape.fill(Color(red: 20 / 255, green: 21 / 255, blue: 26 / 255))
            } else if #available(tvOS 26.0, *) {
                PlayerNativeGlassSurface(shape, glass: .regular.tint(.black.opacity(tintOpacity)))
            } else {
                shape.fill(.ultraThinMaterial).overlay { shape.fill(.black.opacity(tintOpacity)) }
            }
        }
        .overlay { shape.strokeBorder(.white.opacity(PrototypePlayingGlass.rimOpacity), lineWidth: 1) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Where the guide's row list is, for the glass behind it.
struct PrototypeGuideListBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// The frosted sheet behind the guide: from just above the time ruler to the gap under the last row, round the plates and
/// programmes. Over a playing picture it is also system glass. Placed from the plain layout and the list's own bounds, so playback
/// starting moves nothing. One still layer behind the row list: Up/Down never re-renders it.
struct PrototypeGuideBacking: View {
    let frame: CGRect
    let cornerRadius: CGFloat
    let canvasWidth: CGFloat
    /// The sheet uses system glass over live video or the idle reflections.
    var isGlass = true
    /// The origin of the screen's coordinates in this layer's (the layout's `bounds.origin`).
    let origin: CGPoint
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass

    /// `glass` is the plain layout, `canvas` the layout's bounds, `rowsBottom` the last row's bottom edge in the canvas's coordinates
    /// (nil: the glass runs off the bottom of the screen).
    init(glass: LiveTVGlassLayout, canvas: CGSize, origin: CGPoint, rowsBottom: CGFloat?, isGlass: Bool = true) {
        (frame, cornerRadius) = Self.placement(glass: glass, canvas: canvas, rowsBottom: rowsBottom)
        canvasWidth = canvas.width
        self.origin = origin
        self.isGlass = isGlass
    }

    static func placement(glass: LiveTVGlassLayout, canvas: CGSize, rowsBottom: CGFloat?) -> (frame: CGRect, cornerRadius: CGFloat) {
        let padding = PrototypePlayingGlass.sheetPadding * glass.pixelScale
        let radius = glass.cellRadius + padding
        // Above the ruler, and far enough above the filter heading at its start to hold it.
        let headingTop = PrototypeGlassHeading.centerY(glass) - glass.ui(PrototypeGlassHeading.height) / 2
        let top = min(glass.guideTop - glass.ui(PrototypePlayingGlass.rulerInset),
                      headingTop - glass.ui(PrototypePlayingGlass.headingTopMargin))
        // From the plates' leading edge less the gap, to the programmes' trailing edge plus it.
        let left = glass.leadingInset - padding
        let right = canvas.width - glass.trailingInset - glass.cellGap + padding
        let bottom = rowsBottom.map { min(canvas.height, $0 + padding) } ?? canvas.height + radius
        return (CGRect(x: left, y: top, width: right - left, height: max(0, bottom - top)), radius)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let style = PrototypePlayingGlass.guideSheetStyle(overPicture: isGlass)
        ZStack {
            if style.systemGlass {
                if reducePanelGlass {
                    shape.fill(Color(red: 20 / 255, green: 21 / 255, blue: 26 / 255))
                } else if #available(tvOS 26.0, *) {
                    PlayerNativeGlassSurface(shape)
                }
            }
            if style.frost {
                shape.fill(LinearGradient(
                    stops: PrototypePlayingGlass.guideFrost.map { .init(color: .white.opacity($0.opacity), location: $0.location) },
                    startPoint: .top, endPoint: .bottom))
            }
            if !reducePanelGlass {
                // A wide border blurred into the sheet and clipped to it: light gathered at the edges, as Liquid Glass shows.
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(PrototypePlayingGlass.edgeSheenTopOpacity),
                                 .white.opacity(PrototypePlayingGlass.edgeSheenBottomOpacity)],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: PrototypePlayingGlass.edgeSheenWidth)
                    .blur(radius: PrototypePlayingGlass.edgeSheenWidth / 2)
                    .clipShape(shape)
            }
            shape.strokeBorder(.white.opacity(style.rimOpacity), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
            .frame(width: frame.width, height: frame.height)
            .position(
                x: layoutDirection == .rightToLeft ? canvasWidth - (origin.x + frame.midX) : origin.x + frame.midX,
                y: origin.y + frame.midY)
    }
}

/// The fixed scrim over a playing picture (see `PrototypePlayingGlass.scrimTopHeight`).
struct PrototypePlayingScrim: View {
    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [.black.opacity(PrototypePlayingGlass.scrimTopOpacity), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: PrototypePlayingGlass.scrimTopHeight(canvasHeight: geometry.size.height))
                Spacer(minLength: 0)
                LinearGradient(
                    colors: [.clear, .black.opacity(PrototypePlayingGlass.scrimBottomOpacity)], startPoint: .top, endPoint: .bottom)
                    .frame(height: PrototypePlayingGlass.scrimBottomHeight(canvasHeight: geometry.size.height))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif

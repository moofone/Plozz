#if os(tvOS)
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
    /// Touch, Black theme: the resting cell's clear glass is tinted black this much, and its white tone fill scaled by this.
    static let pureBlackCellGlassTintOpacity = 0.35
    static let pureBlackCellFillScale = 0.5
    /// Touch, Black theme: the resting cell's 1 pt edge, half of `cellRimOpacity` (the clear glass lights its own edge).
    static let pureBlackCellRimOpacity = 0.04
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

/// Where the guide's row list is, for the glass behind it.
struct PrototypeGuideListBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

#if os(tvOS)
/// The picture behind the guide when nothing plays: dark pools, two soft lighter bands and faint cyan and pink glows at the edges,
/// for the glass sheet to pick up without competing with the guide. Ported from the mockup's `.pic.idle` (its CSS gradients drawn
/// at the same places and stops, blurred 9 px), with no streak. The grey bands follow the theme's background, so Pure Black draws a
/// darker picture than Dark.
struct IdleGuideBackdrop: View {
    enum Tone: String {
        /// The mockup's own tones: two soft grey bands between black pools.
        case mock
        /// Black behind the hero, one lit band low right.
        case deep
        /// The same range with a faint blue-grey cast.
        case cool
    }

    var tone: Tone = Self.defaultTone
    @Environment(\.themePalette) private var palette

    static var defaultTone: Tone {
        #if DEBUG
        // `defaults write com.thatcube.Plozz LiveTVIdleBackdrop mock|deep|cool` compares them on the simulator.
        if let raw = UserDefaults.standard.string(forKey: "LiveTVIdleBackdrop"), let tone = Tone(rawValue: raw) { return tone }
        #endif
        return .mock
    }

    var body: some View {
        GeometryReader { proxy in
            // The mockup draws on a 1920 px screen; its picture overhangs 30 px each side so the blur has no edge.
            let scale = proxy.size.width / 1920
            let overhang = 30 * scale
            Canvas(opaque: true, rendersAsynchronously: false) { context, size in
                Self.draw(tone: tone, base: baseGrey, in: &context, size: size)
            }
            .frame(width: proxy.size.width + overhang * 2, height: proxy.size.height + overhang * 2)
            .offset(x: -overhang, y: -overhang)
            .blur(radius: 9 * scale, opaque: true)
            .saturation(tone == .cool ? 1 : 0.92)
        }
        .clipped()
        .drawingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The theme's background grey (Dark 0.13, Pure Black 0.025); a light theme still gets the dark picture.
    private var baseGrey: (r: Double, g: Double, b: Double) {
        guard !palette.isLight else { return (0.13, 0.13, 0.14) }
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        UIColor(palette.backgroundBase).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b))
    }

    private static func rgb(_ hex: UInt32, _ alpha: Double = 1) -> Color {
        Color(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
            .opacity(alpha)
    }

    private static func grey(_ base: (r: Double, g: Double, b: Double), _ factor: Double, blue: Double = 0) -> Color {
        Color(red: min(1, base.r * factor), green: min(1, base.g * factor + blue * 0.3), blue: min(1, base.b * factor + blue))
    }

    private static func draw(tone: Tone, base: (r: Double, g: Double, b: Double), in context: inout GraphicsContext, size: CGSize) {
        let w = size.width, h = size.height
        // CSS `linear-gradient(143deg, …)`: the gradient line runs through the centre at 143° from up, long enough to reach the corners.
        let angle = 143.0 * .pi / 180
        let direction = CGVector(dx: sin(angle), dy: -cos(angle))
        let half = (abs(w * direction.dx) + abs(h * direction.dy)) / 2
        let start = CGPoint(x: w / 2 - direction.dx * half, y: h / 2 - direction.dy * half)
        let end = CGPoint(x: w / 2 + direction.dx * half, y: h / 2 + direction.dy * half)
        let bands: Gradient = switch tone {
        case .mock: Gradient(stops: [
            .init(color: rgb(0x030303), location: 0.06), .init(color: grey(base, 1.85), location: 0.27),
            .init(color: rgb(0x050506), location: 0.49), .init(color: grey(base, 2.1), location: 0.73),
            .init(color: rgb(0x010101), location: 0.94)])
        case .deep: Gradient(stops: [
            .init(color: rgb(0x010101), location: 0.10), .init(color: grey(base, 0.85), location: 0.34),
            .init(color: rgb(0x030303), location: 0.52), .init(color: grey(base, 2.2), location: 0.78),
            .init(color: rgb(0x020202), location: 0.96)])
        case .cool: Gradient(stops: [
            .init(color: rgb(0x020306), location: 0.06), .init(color: grey(base, 1.6, blue: 0.04), location: 0.27),
            .init(color: rgb(0x04050a), location: 0.49), .init(color: grey(base, 1.85, blue: 0.045), location: 0.73),
            .init(color: rgb(0x010103), location: 0.94)])
        }
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(bands, startPoint: start, endPoint: end))

        /// CSS `radial-gradient(ellipse rx% ry% at x% y%, …)`, painted over what is already drawn.
        func ellipse(_ rx: Double, _ ry: Double, at x: Double, _ y: Double, _ stops: [Gradient.Stop]) {
            let radiusX = rx * w, radiusY = ry * h
            guard radiusX > 0, radiusY > 0 else { return }
            context.drawLayer { layer in
                layer.translateBy(x: x * w, y: y * h)
                layer.scaleBy(x: 1, y: radiusY / radiusX)
                let k = radiusY / radiusX
                let rect = CGRect(x: -x * w, y: -y * h / k, width: w, height: h / k)
                layer.fill(Path(rect), with: .radialGradient(Gradient(stops: stops), center: .zero, startRadius: 0, endRadius: radiusX))
            }
        }
        let clear = Color.black.opacity(0)
        // Pools that fall to true black: behind the hero (deep: wider), the centre top, low centre, bottom right.
        if tone == .deep {
            ellipse(0.55, 0.50, at: 0.20, 0.20, [.init(color: .black, location: 0), .init(color: clear, location: 0.8)])
        }
        ellipse(0.32, 0.30, at: 0.97, 0.97, [.init(color: .black.opacity(0.85), location: 0), .init(color: clear, location: 1)])
        ellipse(0.40, 0.38, at: 0.42, 0.84, [.init(color: .black.opacity(0.92), location: 0), .init(color: clear, location: 1)])
        ellipse(0.44, 0.44, at: 0.05, 0.03, [.init(color: .black, location: 0), .init(color: .black.opacity(0.63), location: 0.45),
                                             .init(color: clear, location: 1)])
        ellipse(0.43, 0.48, at: 0.68, 0.32, [.init(color: rgb(0x010101), location: 0), .init(color: clear, location: 0.86)])
        // The two glows at the edges: pink low left, cyan right.
        let pink = tone == .cool ? 0x22 : 0x38, cyan = tone == .cool ? 0x50 : 0x4a
        ellipse(0.12, 0.19, at: 0.04, 0.62, [.init(color: rgb(0xff86b6, Double(pink) / 255), location: 0), .init(color: clear, location: 1)])
        let cyanSize = tone == .cool ? (0.16, 0.20) : (0.13, 0.17)
        ellipse(cyanSize.0, cyanSize.1, at: 0.98, 0.47,
                [.init(color: rgb(0x7ce9f6, Double(cyan) / 255), location: 0), .init(color: clear, location: 1)])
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
    /// The 1 pt glass edge; off for a pane that fills the screen.
    var showsRim = true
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
        .overlay { shape.strokeBorder(.white.opacity(showsRim ? PrototypePlayingGlass.rimOpacity : 0), lineWidth: 1) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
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
#endif

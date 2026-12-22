#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct PrototypePreviewLayout {
    let bounds: CGRect
    let contentFrame: CGRect
    let heroHeight: CGFloat
    let videoFrame: CGRect
    let fadeEnd: CGFloat
    let metadataWidth: CGFloat
    let compact: Bool
    /// A phone on its side: wide enough for the TV's side-by-side info bar,
    /// but with so little height that the bar has to be one short strip and
    /// the gaps tighten, or the guide below it shows barely a row.
    let short: Bool
    let hidesSidebar: Bool
    let sidebarLeadingFadeWidth: CGFloat
    /// How far the phone's guide reaches past the content margins on each
    /// side, halving the dead space beside the logos and the trailing fade.
    /// Nothing where the edge is a notch or rounded-corner inset.
    let guideSideBleed: CGFloat
    /// iPad: how far the guide's sheet stands in from the content margins on each side (negative: out past them). The tvOS
    /// sheet's 72 px of 1920 (3.75% of the width) becomes `round(0.0375 * width)` points from the screen's edge, but never
    /// inside a safe-area inset. Zero where the guide isn't inset (phones, a navigation inset, search).
    let guideLeadingInset: CGFloat
    let guideTrailingInset: CGFloat
    /// iPad: extra padding that puts the hero's text and buttons `4 * scale` left of the cells (as tvOS's heading is at the
    /// cells' x - 4 px), which start the sheet's padding in from the sheet. Zero elsewhere.
    let heroLeadingShift: CGFloat
    #if os(tvOS)
    /// Beside the shell rail the guide sits on the mockup's screen edges (144 / 80) and stops there.
    let guideIsScreenAligned: Bool
    #endif
    private let isSearching: Bool
    /// The Liquid Glass tokens this layout was computed with (the screen's display class).
    let glass: LiveTVGlassLayout
    /// The glass hero's tokens: on tvOS `glass` itself; on iOS the 1080p hero sizes scaled to the device (`mobileHeroScale`).
    let heroGlass: LiveTVGlassLayout

    var videoReflectionHeight: CGFloat {
        #if os(iOS)
        // The picture fills the screen behind the glass: nothing below it to reflect into.
        return 0
        #else
        return 0
        #endif
    }

    var videoTopReflectionHeight: CGFloat {
        guard videoReflectionHeight > 0 else { return 0 }
        return min(videoFrame.height, max(0, videoFrame.minY - bounds.minY))
    }

    var videoLeadingReflectionWidth: CGFloat {
        guard videoReflectionHeight > 0 else { return 0 }
        return min(videoFrame.height, max(0, videoFrame.minX - bounds.minX))
    }

    var videoTrailingReflectionWidth: CGFloat {
        guard videoReflectionHeight > 0 else { return 0 }
        return min(videoFrame.height, max(0, bounds.maxX - videoFrame.maxX))
    }

    /// The gap between the info bar, the toolbar and the guide.
    var sectionGap: CGFloat { short || isSearching ? PrototypeLayout.smallGap : PrototypeLayout.sectionGap }

    var heroArtworkSize: CGSize {
        let height = max(0, min(heroHeight - PrototypeLayout.smallGap, compact ? 92 : 220))
        return CGSize(width: (height * 16 / 9).rounded(), height: height.rounded())
    }

    #if os(tvOS)
    /// Where the guide's ruler starts on the 1080p canvas: the hero block's bottom plus its gap (330 + 28; 4K 297 + 25.5).
    var guideScreenTop: CGFloat { glass.guideTop }
    /// Screen x of the guide's channel plates beside the rail (mockup `LX`).
    var guideScreenLeading: CGFloat { glass.leadingInset }
    /// Gap from the guide's trailing edge to the screen edge (mockup `PX`).
    var guideScreenTrailingInset: CGFloat { glass.trailingInset }
    #endif

    var heroAlignment: Alignment {
        #if os(tvOS)
        .topLeading
        #else
        .bottomLeading
        #endif
    }

    var availableSidebarWidth: CGFloat {
        #if os(tvOS)
        guard contentFrame.width >= 960,
              contentFrame.height - heroHeight - PrototypeLayout.sectionGap >= 420 else { return 0 }
        let preferred: CGFloat = contentFrame.width >= 1_400 ? 384 : 320
        return min(preferred, contentFrame.width - PrototypeLayout.sectionGap
            - PrototypeLayout.guideInset * 2 - PrototypeLayout.compactWidth)
        #else
        return Self.categorySidebarWidth(contentFrame.size)
        #endif
    }

    #if os(iOS)
    /// The glass guide has no category pane (as on tvOS): Smart Guides and My Channels take its place.
    private static func hasRoomForCategorySidebar(_ size: CGSize) -> Bool {
        false
    }

    /// The glass hero's 1080p sizes on a touch screen: a phone's (compact width) about 0.62 of a TV's, an iPad's 0.8.
    static func mobileHeroScale(compact: Bool) -> CGFloat { compact ? 0.62 : 0.8 }

    private static func categorySidebarWidth(_ size: CGSize) -> CGFloat {
        guard hasRoomForCategorySidebar(size) else { return 0 }
        return size.width >= 1_400 ? 272 : (size.width >= 960 ? 224 : 200)
    }
    #endif

    var sidebarWidth: CGFloat { hidesSidebar ? 0 : availableSidebarWidth }

    var guideWidth: CGFloat {
        contentFrame.width - (sidebarWidth > 0 ? sidebarWidth + PrototypeLayout.sectionGap : 0)
    }

    var heroWidth: CGFloat {
        #if os(tvOS)
        guideWidth
        #else
        contentFrame.width
        #endif
    }

    var guideBottomExtension: CGFloat {
        #if os(tvOS)
        max(0, bounds.maxY - contentFrame.maxY)
        #else
        0
        #endif
    }

    var guideTrailingExtension: CGFloat {
        #if os(tvOS)
        guideIsScreenAligned ? 0 : max(0, bounds.maxX - contentFrame.maxX)
        #else
        guideSideBleed - guideTrailingInset
        #endif
    }

    var guideLeadingExtension: CGFloat {
        #if os(tvOS)
        0
        #else
        guideSideBleed - guideLeadingInset
        #endif
    }

    /// The share of the screen's width each side of the tvOS guide sheet leaves free (72 / 1920).
    static let tabletSheetMarginFraction: CGFloat = 0.0375

    init(
        size: CGSize, safeAreaInsets: EdgeInsets = EdgeInsets(),
        navigationInset: CGFloat = 0, nativeNavigation: Bool = false,
        topNavigationInsets: EdgeInsets = EdgeInsets(),
        largeText: Bool = false, isSearching: Bool = false,
        hidesSidebar: Bool = false, insetsGuide: Bool = false,
        showsVideoPreview: Bool = false, toolbarControlsBottom: CGFloat? = nil,
        heroShowsDetails: Bool = true,
        glass: LiveTVGlassLayout = .active
    ) {
        self.glass = glass
        #if os(tvOS)
        heroGlass = glass
        self.hidesSidebar = hidesSidebar
        sidebarLeadingFadeWidth = navigationInset > 0 ? PrototypeLayout.inset : 0
        #else
        self.hidesSidebar = isSearching
        sidebarLeadingFadeWidth = 0
        #endif
        bounds = CGRect(
            x: -safeAreaInsets.leading, y: -safeAreaInsets.top,
            width: size.width + safeAreaInsets.leading + safeAreaInsets.trailing,
            height: size.height + safeAreaInsets.top + safeAreaInsets.bottom
        )
        compact = bounds.width < 650
        #if os(tvOS)
        let alignsToScreen = topNavigationInsets.top == 0 && navigationInset > 0
        guideIsScreenAligned = alignsToScreen
        let side: CGFloat = topNavigationInsets.top > 0 ? topNavigationInsets.trailing
            : (alignsToScreen ? glass.trailingInset : 32)
        // The rail and guide share physical-screen coordinates. Title-safe insets
        // can change during mounting and must not move or resize the pinned guide.
        // Beside the rail the guide's leading edge is `guideScreenLeading` on screen,
        // whatever the shell's own content inset is.
        let leading = topNavigationInsets.top > 0 ? topNavigationInsets.leading
            : (alignsToScreen ? glass.leadingInset - navigationInset : 32)
        let top = max(32, topNavigationInsets.top > 0 ? topNavigationInsets.top : safeAreaInsets.top)
            + (nativeNavigation || topNavigationInsets.top > 0 ? 16 : 0)
        let bottom: CGFloat = 20
        guideSideBleed = 0
        guideLeadingInset = 0
        guideTrailingInset = 0
        heroLeadingShift = 0
        #else
        let side = max(16, safeAreaInsets.trailing)
        let leading = max(16, safeAreaInsets.leading)
        // iPad (`insetsGuide`): the sheet stands in from each screen edge like tvOS's, and doesn't bleed. A phone bleeds as before.
        let insetsSheet = insetsGuide && navigationInset == 0
        let margin = (Self.tabletSheetMarginFraction * bounds.width).rounded()
        guideSideBleed = !insetsSheet && side == 16 && leading == 16 && navigationInset == 0 ? 14 : 0
        guideLeadingInset = insetsSheet ? max(margin, safeAreaInsets.leading) - leading : 0
        guideTrailingInset = insetsSheet ? max(margin, safeAreaInsets.trailing) - side : 0
        heroLeadingShift = insetsSheet
            ? max(0, guideLeadingInset + PrototypeMobileGuideSheet.padding - 4 * Self.mobileHeroScale(compact: compact)) : 0
        let top = max(12, safeAreaInsets.top)
        let bottom = max(12, safeAreaInsets.bottom)
        #endif
        contentFrame = CGRect(
            x: bounds.minX + leading + navigationInset, y: bounds.minY + top,
            width: max(1, bounds.width - leading - side - navigationInset),
            height: max(1, bounds.height - top - bottom)
        )
        #if os(tvOS)
        short = false
        self.isSearching = isSearching
        #else
        short = !compact && !largeText && contentFrame.height < 500
        self.isSearching = isSearching
        #endif
        let browsingHeroHeight = short ? 100 : min(
            contentFrame.height * (largeText ? 0.48 : 0.30),
            // Just the info bar: the art and its gap on a TV (no dead band above
            // it), and on a phone the art row plus three lines of text.
            // (184 on a phone is its bar's content exactly: art row, title,
            // timing and two lines of summary, with no dead band above.)
            largeText ? 440 : (compact ? 184 : 236)
        )
        #if os(tvOS)
        let videoLeading = bounds.minX
        let videoWidth = bounds.width
        // Browsing: the guide's top lands on `guideScreenTop`, whatever the safe area did
        // to the content frame, so the hero is whatever height reaches it.
        // The cap only matters on a canvas smaller than any Apple TV, where the guide must keep its room.
        let hero = min(
            max(0, glass.guideTop - PrototypeLayout.sectionGap - (contentFrame.minY - bounds.minY)),
            contentFrame.height * 0.45
        )
        heroHeight = isSearching
            ? min(browsingHeroHeight, largeText ? 230 : (compact ? 140 : 180))
            : hero
        #else
        // The glass hero sits under the navigation bar's controls, its block's height whether or not a picture plays (starting
        // playback must not move the guide). The picture fills the screen behind it and the guide's sheet.
        var scaled = glass
        scaled.uiScale = Self.mobileHeroScale(compact: compact)
        heroGlass = scaled
        let heroTop = (toolbarControlsBottom ?? contentFrame.minY) + 4
        heroHeight = self.isSearching ? 0 : max(0, heroTop - contentFrame.minY)
            + PrototypeGlassHero.mobileBlockHeight(scaled, showsDetails: heroShowsDetails, showsDescription: !short)
        // A 16:9 picture covering the screen, centred: the screen's edges crop it, as a TV's picture fills the TV.
        let coverHeight = max(bounds.height, bounds.width * 9 / 16)
        let coverWidth = coverHeight * 16 / 9
        #endif
        metadataWidth = compact || largeText ? contentFrame.width : contentFrame.width * 0.56
        #if os(iOS)
        let videoHeight = coverHeight
        videoFrame = CGRect(
            x: bounds.midX - coverWidth / 2, y: bounds.midY - coverHeight / 2,
            width: coverWidth, height: coverHeight)
        #else
        let videoHeight = videoWidth * 9 / 16
        let videoTop = bounds.minY
        videoFrame = CGRect(
            x: videoLeading,
            y: videoTop,
            width: videoWidth, height: videoHeight
        )
        #endif
        fadeEnd = min(bounds.height * 0.82, videoHeight * 0.88)
    }
}

/// Interpolate layout proposals so embedded video surfaces resize on every frame,
/// rather than jumping to their final bounds underneath an animated SwiftUI frame.
struct PrototypeVideoPlacement: ViewModifier, Animatable {
    var frame: CGRect
    var focus: VideoCardFocus?

    var animatableData: AnimatablePair<
        AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>, CGFloat
    > {
        get { .init(.init(.init(frame.origin.x, frame.origin.y), .init(frame.width, frame.height)),
                    focus?.horizontalInset ?? 0) }
        set {
            frame = CGRect(x: newValue.first.first.first, y: newValue.first.first.second,
                           width: newValue.first.second.first, height: newValue.first.second.second)
            focus?.horizontalInset = newValue.second
        }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.videoCardFocus, focus)
            .frame(width: max(0, frame.width), height: max(0, frame.height))
            .position(x: frame.midX, y: frame.midY)
    }
}

struct PrototypeVideoClip: Shape {
    var reflectionHeight: CGFloat
    var topReflectionHeight: CGFloat = 0
    var leftReflectionWidth: CGFloat = 0
    var rightReflectionWidth: CGFloat = 0
    var cornerRadius: CGFloat
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat>> {
        get {
            AnimatablePair(AnimatablePair(reflectionHeight, topReflectionHeight),
                           AnimatablePair(AnimatablePair(leftReflectionWidth, rightReflectionWidth), cornerRadius))
        }
        set {
            reflectionHeight = newValue.first.first
            topReflectionHeight = newValue.first.second
            leftReflectionWidth = newValue.second.first.first
            rightReflectionWidth = newValue.second.first.second
            cornerRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        Path(roundedRect: CGRect(x: rect.minX - leftReflectionWidth, y: rect.minY - topReflectionHeight,
                                width: rect.width + leftReflectionWidth + rightReflectionWidth,
                                height: rect.height + reflectionHeight + topReflectionHeight),
             cornerRadius: cornerRadius)
    }
}

struct PrototypeBrowseLayout<Header: View, Sidebar: View, Guide: View>: View {
    let layout: PrototypePreviewLayout
    var extendsGuideToEdges = true
    @ViewBuilder let header: () -> Header
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let guide: () -> Guide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        #if os(tvOS)
        HStack(alignment: .top, spacing: layout.sidebarWidth > 0 ? PrototypeLayout.sectionGap : 0) {
            sidebarSlot
            VStack(spacing: layout.sectionGap) {
                header()
                guideSlot
            }
            .frame(width: layout.guideWidth)
        }
        .animation(reduceMotion ? nil : PrototypeLayout.sidebarAnimation, value: layout.hidesSidebar)
        #else
        HStack(alignment: .top, spacing: layout.sidebarWidth > 0 ? PrototypeLayout.sectionGap : 0) {
            sidebarSlot
            VStack(spacing: PrototypeLayout.smallGap) {
                header()
                    .zIndex(1)
                guideSlot
            }
            .frame(width: layout.guideWidth)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: layout.heroHeight)
        #endif
    }

    @ViewBuilder private var sidebarSlot: some View {
        if layout.availableSidebarWidth > 0 {
            ZStack(alignment: .topLeading) {
                #if os(tvOS)
                // Keep the native scroll view and its viewport intact while the pane is hidden.
                sidebar()
                    .frame(width: layout.availableSidebarWidth)
                    .geometryGroup()
                    .offset(x: layout.hidesSidebar
                        ? layout.availableSidebarWidth * (layoutDirection == .rightToLeft ? 1 : -1) : 0)
                    .opacity(layout.hidesSidebar ? 0 : 1)
                    .allowsHitTesting(!layout.hidesSidebar)
                    .accessibilityHidden(layout.hidesSidebar)
                #else
                if layout.sidebarWidth > 0 {
                    sidebar()
                        .frame(width: layout.availableSidebarWidth)
                }
                #endif
            }
            .frame(width: layout.sidebarWidth, alignment: .leading)
            #if os(tvOS)
            .modifier(PrototypeSidebarViewport(
                sidebarWidth: layout.availableSidebarWidth,
                fadeWidth: layout.sidebarLeadingFadeWidth
            ))
            #else
            .clipped()
            #endif
        }
    }

    private var guideSlot: some View {
        guide()
            .frame(width: layout.guideWidth + leadingExtension + trailingExtension)
            .padding(.leading, -leadingExtension)
            .padding(.trailing, -trailingExtension)
            .padding(.bottom, -layout.guideBottomExtension)
    }

    private var leadingExtension: CGFloat { extendsGuideToEdges ? layout.guideLeadingExtension : 0 }
    private var trailingExtension: CGFloat { extendsGuideToEdges ? layout.guideTrailingExtension : 0 }
}

#if os(tvOS)
struct PrototypeSidebarViewport: ViewModifier {
    let sidebarWidth: CGFloat
    let fadeWidth: CGFloat

    func body(content: Content) -> some View {
        let shadowRoom = PrototypeLayout.inset
        let leadingRoom = fadeWidth > 0 ? fadeWidth : shadowRoom
        content
            .padding(.leading, leadingRoom)
            .padding(.trailing, shadowRoom)
            .padding(.vertical, shadowRoom)
            .clipped()
            .mask(alignment: .leading) {
                // Keep the feather stationary in the extra content inset, clear of the nav icons.
                LeadingEdgeFadeMask(fadeWidth: fadeWidth)
                    .frame(width: sidebarWidth + leadingRoom + shadowRoom)
            }
            .padding(.vertical, -shadowRoom)
            .padding(.trailing, -shadowRoom)
            .padding(.leading, -leadingRoom)
    }
}
#endif

#if os(iOS)
private struct PrototypeScrollTopBoundaryKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var prototypeScrollTopBoundary: CGFloat? {
        get { self[PrototypeScrollTopBoundaryKey.self] }
        set { self[PrototypeScrollTopBoundaryKey.self] = newValue }
    }
}

struct PrototypeScrollUnderlap: ViewModifier {
    @Environment(\.prototypeScrollTopBoundary) private var topBoundary
    @State private var topInset: CGFloat = 0

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                content
                    // Keep the search row in the preview layout while preserving
                    // its resting clearance inside the expanded scroll viewport.
                    .safeAreaBar(edge: .top, spacing: 0) {
                        Color.clear.frame(height: topInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
            } else {
                content
            }
        }
        .padding(.top, -topInset)
        .onGeometryChange(for: CGFloat.self) { geometry in
            if #available(iOS 26.0, *) {
                topBoundary.map { max(0, geometry.frame(in: .global).minY - $0) } ?? 0
            } else {
                0
            }
        } action: {
            topInset = $0
        }
    }
}

#endif

struct PrototypeGuidePlacement<Content: View>: View {
    let frame: CGRect
    let canvasWidth: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        content()
            .frame(width: frame.width, height: frame.height)
            .position(
                x: layoutDirection == .rightToLeft ? canvasWidth - frame.midX : frame.midX,
                y: frame.midY
            )
    }
}

/// The player stays mounted beneath this scrim; watching only removes the guide.
struct PrototypePreviewScrim: View {
    let layout: PrototypePreviewLayout
    let reduceTransparency: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    var body: some View {
        ZStack(alignment: .top) {
            HeroLegibilityScrim(
                tone: palette.backgroundBase, edgePeak: 0.96, wash: 0.08,
                edges: [.leading], bottomFadeTop: 0.3
            )
            if gradientEnabled {
                AppBackground(palette: palette)
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                                .frame(height: layout.fadeEnd)
                            Color.white
                        }
                    }
            } else {
                VStack(spacing: 0) {
                    LinearGradient(
                        stops: (0 ... 24).map { step in
                            let t = Double(step) / 24
                            return .init(color: palette.backgroundBase.opacity(t * t * (3 - 2 * t)), location: t)
                        },
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: layout.fadeEnd)
                    palette.backgroundBase
                }
            }
            if reduceTransparency {
                palette.backgroundBase
                    .frame(width: layout.metadataWidth + 48, height: layout.heroHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, layout.contentFrame.minY - layout.bounds.minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The guide's info bar: the programme's art (the channel's logo when the guide
/// has none) with the channel, title, a progress bar between the start and end
/// times, and "subtitle – description" beside it.
struct PrototypePreviewHero: View {
    let channel: LiveTVPrototypeChannel?
    let program: LiveTVPrototypeProgram?
    let layout: PrototypePreviewLayout
    let watch: () -> Void
    var watchTitle: LocalizedStringResource?
    var isLoading = false
    var activityLabel: LocalizedStringResource?
    var glass: PrototypeGlassHeroInputs?
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            #if os(tvOS)
            if isLoading {
                PrototypePreviewHeroSkeleton(layout: layout)
            } else if let glass {
                PrototypeGlassHero(
                    channel: channel, program: program, layout: layout, inputs: glass,
                    watch: watch, watchTitle: watchTitle)
            } else {
                legacyBody
            }
            #else
            if let glass, !isLoading {
                // The touch hero: the TV's sizes scaled to the device.
                PrototypeGlassHero(
                    channel: channel, program: program, layout: layout, inputs: glass,
                    watch: watch, watchTitle: watchTitle)
                    .environment(\.liveTVGlassLayout, layout.heroGlass)
            } else {
                legacyBody
            }
            #endif
        }
        .frame(width: layout.heroWidth, height: layout.heroHeight, alignment: layout.heroAlignment)
        #if !os(tvOS)
        // The glass hero's shade reaches past its column, so only the classic bar is clipped.
        .clipShape(Rectangle().inset(by: glass == nil ? 0 : -400))
        #endif
        #if DEBUG
        .modifier(PrototypeHeroLayoutObservation(phase: isLoading ? "loading" : "content"))
        #endif
    }

    @ViewBuilder private var legacyBody: some View {
        Group {
            if isLoading {
                PrototypePreviewHeroSkeleton(layout: layout)
            } else if let channel {
                if layout.compact {
                    compactBar(channel)
                } else if layout.short {
                    shortBar(channel)
                } else {
                    // Top-aligned in a box the art's height, so the art and the
                    // first line of text sit in the same place whatever the text
                    // or the image's own proportions turn out to be.
                    VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                        HStack(alignment: .top, spacing: PrototypeLayout.sectionGap) {
                            artwork(channel)
                            details(channel)
                                .frame(maxWidth: .infinity, maxHeight: artSize.height, alignment: .topLeading)
                                .clipped()
                        }
                        .frame(height: artSize.height, alignment: .top)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #if os(iOS)
                        watchButton
                        #endif
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: PrototypeLayout.rowGap) {
                    Text("Find your next channel")
                        .font(.title.weight(.semibold))
                    Text("Browse by channel, genre or what's on.")
                        .font(.subheadline).foregroundStyle(palette.secondaryText)
                }
                .frame(width: layout.metadataWidth, alignment: .leading)
            }
        }
    }

    /// The TV's info bar squeezed into a phone's landscape strip: art, then
    /// the details, then Watch, all on one line so none of it needs a row of
    /// its own.
    private func shortBar(_ channel: LiveTVPrototypeChannel) -> some View {
        HStack(alignment: .center, spacing: PrototypeLayout.gap) {
            artwork(channel)
            details(channel)
                .frame(maxWidth: layout.metadataWidth, maxHeight: artSize.height, alignment: .leading)
                .clipped()
            #if os(iOS)
            watchButton
                .fixedSize()
            #endif
            Spacer(minLength: 0)
        }
        .frame(height: layout.heroHeight, alignment: .center)
    }

    private var artSize: CGSize {
        layout.heroArtworkSize
    }

    private var watchButton: some View {
        Button(action: watch) {
            Label {
                Text(watchTitle ?? "Watch channel")
            } icon: {
                Image(systemName: watchTitle == nil ? "play.fill" : "rectangle.split.2x2")
            }
        }
        #if os(iOS)
        .plozzActionButton(role: .secondary)
        #else
        .font(.subheadline.weight(.semibold))
        .plozzGlassPillButton()
        #endif
        .accessibilityIdentifier("live-tv-info-watch")
    }

    /// The phone's info bar, top to bottom: the art beside its channel and the
    /// Watch button, then the title, the progress bar between its times, and
    /// "subtitle – description". Every line keeps its place whether or not the
    /// guide has it, so tapping from programme to programme never reflows.
    private func compactBar(_ channel: LiveTVPrototypeChannel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: PrototypeLayout.gap) {
                artwork(channel)
                VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                    Text(channel.name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                    watchButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(program?.title ?? channel.name)
                .font(.headline)
                .lineLimit(1)
            Group {
                if let program {
                    timing(program)
                } else {
                    Text(channel.category).lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
            Text(program?.playerInfo.summary ?? " ")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// A fixed 16:9 plate with the art fitted inside it, never cropped or
    /// resized to the image: a poster and a wide still occupy the same box.
    private func artwork(_ channel: LiveTVPrototypeChannel) -> some View {
        let size = artSize
        return ZStack {
            palette.primaryText.opacity(0.06)
            if let url = program?.details?.artworkURL {
                FallbackAsyncImage(references: [.remote(url)]) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    logo(channel, size: size)
                }
            } else {
                logo(channel, size: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: PrototypeLayout.logoRadius, style: .continuous))
        #if DEBUG
        .modifier(PrototypeBrowseLayoutObservation(element: "artwork"))
        #endif
        .accessibilityHidden(true)
    }

    private func logo(_ channel: LiveTVPrototypeChannel, size: CGSize) -> some View {
        PrototypeStationMark(channel: channel, plateSize: size)
    }

    private func details(_ channel: LiveTVPrototypeChannel) -> some View {
        VStack(alignment: .leading, spacing: layout.compact ? 2 : PrototypeLayout.smallGap) {
            Text(program == nil ? channel.category : channel.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                #if os(tvOS)
                .padding(.trailing, 44)
                .overlay(alignment: .trailing) {
                    if let activityLabel {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(Text(activityLabel))
                            .allowsHitTesting(false)
                    }
                }
                #endif
            Text(program?.title ?? channel.name)
                .font((layout.compact ? Font.headline : Font.title3).weight(.semibold))
                .lineLimit(1)
            if let program {
                timing(program)
                if let summary = program.playerInfo.summary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(layout.compact || layout.short ? 2 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Start time, how far through the programme we are, end time.
    private func timing(_ program: LiveTVPrototypeProgram) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: PrototypeLayout.gap) {
                Text(verbatim: program.start.formatted(.dateTime.hour().minute().locale(locale)))
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.secondaryText.opacity(0.35))
                        Capsule().fill(palette.primaryText)
                            .frame(width: geometry.size.width * program.progress(at: context.date))
                    }
                }
                .frame(maxWidth: layout.compact ? .infinity : 220)
                .frame(height: 6)
                Text(verbatim: program.end.formatted(.dateTime.hour().minute().locale(locale)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(palette.secondaryText)
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(program.start.formatted(.dateTime.hour().minute().locale(locale))) – \(program.end.formatted(.dateTime.hour().minute().locale(locale)))"))
        }
    }
}

struct PrototypeSearchSummary: View {
    let channelCount: Int
    let category: String?
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: PrototypeLayout.smallGap) {
            Text("\(channelCount) channels")
            if let category {
                Text("in \(category)", comment: "Search summary: channels in the named category or genre. %@ is a category, not a time duration.")
            }
        }
        .font(.subheadline)
        .foregroundStyle(palette.secondaryText)
        .lineLimit(1)
    }
}
#endif

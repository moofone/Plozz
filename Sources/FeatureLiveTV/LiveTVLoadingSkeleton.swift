#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// The storage-opening stage uses the same geometry as the retained guide.
public struct LiveTVLoadingSkeleton: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    @Environment(\.plozzTopNavigationContentInsets) private var topNavigationInsets
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.liveTVGlassLayout) private var glassLayout

    public init() {}

    /// The tablet's guide stands in from the screen's sides, as the loaded guide's does (`LiveTVPrototypeView`).
    private static var insetsGuide: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    /// The glass screen has no category sidebar on tvOS.
    private static var hidesSidebar: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    public var body: some View {
        GeometryReader { geometry in
            let layout = PrototypePreviewLayout(
                size: geometry.size, safeAreaInsets: geometry.safeAreaInsets,
                navigationInset: navigationInset, topNavigationInsets: topNavigationInsets,
                largeText: typeSize.isAccessibilitySize,
                hidesSidebar: Self.hidesSidebar, insetsGuide: Self.insetsGuide, glass: glassLayout
            )
            ZStack {
                AppBackground(palette: palette)
                PrototypeGuidePlacement(frame: layout.contentFrame, canvasWidth: geometry.size.width) {
                    PrototypeBrowseLayout(layout: layout) {
                        #if os(iOS)
                        PrototypeLoadingToolbar().frame(height: 44)
                        #endif
                        PrototypePreviewHeroSkeleton(layout: layout)
                            .frame(height: layout.heroHeight, alignment: layout.heroAlignment)
                            #if DEBUG
                            .modifier(PrototypeHeroLayoutObservation(phase: "storage"))
                            #endif
                    } sidebar: {
                        PrototypeLoadingSidebar()
                    } guide: {
                        VStack(spacing: PrototypeLayout.toolbarGuideGap) {
                            #if os(tvOS)
                                if layout.sidebarWidth == 0 {
                                    PrototypeLoadingToolbar().frame(
                                        height: PrototypeLayout.controlHeight + 2 * PrototypeLayout.controlInset)
                                }
                            #endif
                            PrototypeGuideSkeleton()
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your channels")
    }
}

struct PrototypePreviewHeroSkeleton: View {
    let layout: PrototypePreviewLayout
    @Environment(\.liveTVGlassLayout) private var glass

    var body: some View {
        Group {
            #if os(tvOS)
            // The glass hero has no artwork: a title, a meta line, a synopsis and the buttons.
            VStack(alignment: .leading, spacing: glass.ui(12)) {
                PrototypeSkeletonText(font: .system(size: glass.ui(52), weight: .bold), fraction: 0.6)
                PrototypeSkeletonText(font: .system(size: glass.ui(25)), fraction: 0.45)
                PrototypeSkeletonText(font: .system(size: glass.ui(25)), fraction: 0.9)
                Color.clear.frame(height: glass.ui(60 + 14))
            }
            .frame(width: glass.ui(PrototypeGlassHero.columnWidth))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, PrototypeGlassHero.columnLeadingInset(layout, glass: glass))
            .padding(.bottom, PrototypeGlassHero.bottomInset(glass))
            #else
            if layout.compact {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: PrototypeLayout.gap) {
                        PrototypeSkeletonArtwork(size: layout.heroArtworkSize)
                        VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                            PrototypeSkeletonText(font: .caption.weight(.medium), fraction: 0.7)
                            PrototypeSkeletonWatchButton()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    PrototypeSkeletonText(font: .headline, fraction: 0.72)
                    PrototypeSkeletonText(font: .caption, fraction: 0.8)
                    PrototypeSkeletonText(font: .caption, fraction: 0.95)
                    PrototypeSkeletonText(font: .caption, fraction: 0.62)
                }
            } else if layout.short {
                HStack(spacing: PrototypeLayout.gap) {
                    PrototypeSkeletonArtwork(size: layout.heroArtworkSize)
                    PrototypeSkeletonHeroDetails()
                        .frame(maxWidth: layout.metadataWidth, maxHeight: layout.heroArtworkSize.height, alignment: .leading)
                    #if os(iOS)
                    PrototypeSkeletonWatchButton().fixedSize()
                    #endif
                    Spacer(minLength: 0)
                }
                .frame(height: layout.heroHeight)
            } else {
                VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                    HStack(alignment: .top, spacing: PrototypeLayout.sectionGap) {
                        PrototypeSkeletonArtwork(size: layout.heroArtworkSize)
                        PrototypeSkeletonHeroDetails()
                            .frame(maxWidth: .infinity, maxHeight: layout.heroArtworkSize.height, alignment: .topLeading)
                    }
                    .frame(height: layout.heroArtworkSize.height)
                    #if os(iOS)
                    PrototypeSkeletonWatchButton()
                    #endif
                }
            }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .modifier(PrototypeSkeletonAnimation())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PrototypeSkeletonArtwork: View {
    let size: CGSize
    @Environment(\.themePalette) private var palette

    var body: some View {
        RoundedRectangle(cornerRadius: PrototypeLayout.logoRadius, style: .continuous)
            .fill(palette.fill)
            .frame(width: size.width, height: size.height)
    }
}

private struct PrototypeSkeletonHeroDetails: View {
    var body: some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
            PrototypeSkeletonText(font: .caption.weight(.medium), fraction: 0.3)
            PrototypeSkeletonText(font: .title3.weight(.semibold), fraction: 0.65)
            PrototypeSkeletonText(font: .caption.monospacedDigit(), fraction: 0.45)
            PrototypeSkeletonText(font: .caption, fraction: 0.88)
            PrototypeSkeletonText(font: .caption, fraction: 0.72)
        }
    }
}

private struct PrototypeSkeletonWatchButton: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        Button {} label: {
            Label("Watch channel", systemImage: "play.fill")
        }
        .font(.subheadline.weight(.semibold))
        .plozzGlassPillButton()
        .hidden()
        .overlay { Capsule().fill(palette.fill) }
        .disabled(true)
        .allowsHitTesting(false)
    }
}

struct PrototypeSkeletonText: View {
    let font: Font
    var fraction: CGFloat = 0.65
    @Environment(\.themePalette) private var palette

    var body: some View {
        Text(verbatim: " ")
            .font(font)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hidden()
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(palette.fill)
                        .frame(width: geometry.size.width * fraction, height: max(4, geometry.size.height * 0.52))
                        .frame(height: geometry.size.height)
                }
            }
    }
}

struct PrototypeLoadingSidebar: View {
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = PrototypeLayout.guideFontSize

    var body: some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.gap) {
            PrototypeSkeletonText(font: .system(size: fontSize), fraction: 0.58)
                .frame(minHeight: PrototypeLayout.controlHeight)
                .padding(.horizontal, PrototypeLayout.gap)
                .padding(PrototypeLayout.controlInset)
                .background { PrototypeControlSurface() }
            PrototypeSkeletonText(font: .system(size: fontSize), fraction: 0.7)
                .padding(PrototypeLayout.gap)
                .frame(minHeight: PrototypeLayout.controlHeight)
            VStack(spacing: PrototypeLayout.smallGap) {
                ForEach(0..<4, id: \.self) { row in
                    PrototypeSkeletonText(font: .system(size: fontSize), fraction: row.isMultiple(of: 2) ? 0.72 : 0.5)
                        .frame(minHeight: PrototypeLayout.controlHeight)
                        .padding(.horizontal, PrototypeLayout.gap)
                }
            }
            .padding(.vertical, PrototypeLayout.smallGap)
            Spacer(minLength: 0)
        }
        .modifier(PrototypeSkeletonAnimation())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PrototypeLoadingToolbar: View {
    var body: some View {
        HStack(spacing: PrototypeLayout.gap) {
            PrototypeSkeletonText(font: .subheadline, fraction: 0.8).frame(width: 110)
            PrototypeSkeletonText(font: .subheadline, fraction: 0.7).frame(width: 140)
            Spacer(minLength: 0)
        }
        .modifier(PrototypeSkeletonAnimation())
    }
}

private struct PrototypeSkeletonAnimation: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.shimmering(active: isEnabled && scenePhase == .active)
    }
}

struct PrototypeGuideSkeleton: View {
    private let now = Date()

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: PrototypeLayout.rulerGap) {
                PrototypeTimeRuler(
                    start: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 1800) * 1800),
                    now: now, width: geometry.size.width, timelineOffset: 0,
                    section: .channels, showsNowMarker: false, isLoading: true
                )
                PrototypeGuideSkeletonRows(width: geometry.size.width)
            }
        }
        .padding([.leading, .top], PrototypeLayout.guideInset)
        .padding(.trailing, PrototypeLayout.guideTrailingInset)
        .background { PrototypeGuideSurface() }
        .clipShape(PrototypeLayout.guideShape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PrototypeGuideSkeletonRows: View {
    let width: CGFloat
    @ScaledMetric(relativeTo: .subheadline) private var scaledHeight = PrototypeLayout.rowHeight
    @Environment(\.themePalette) private var palette
    @Environment(\.displayScale) private var displayScale

    /// The row height the loaded guide draws (`PrototypeBrowse.guideRowHeight`), so the skeleton's rows are the ones that
    /// replace them. On a tablet that is at least the height at which the TV's row count fills `room`, the list's room
    /// (the same space the skeleton is offered); on a phone, and on tvOS, the layout's scaled height.
    static func rowHeight(
        width: CGFloat, scaledHeight: CGFloat, room: CGFloat, scale: CGFloat, isTablet: Bool
    ) -> CGFloat {
        let scaled = PrototypeLayout.rowHeight(for: width, scaledHeight: scaledHeight)
        #if os(iOS)
        guard isTablet else { return scaled }
        // Whole points, as the guide takes its room: a sub-point difference would size the rows differently.
        let height = max(scaled, PrototypeLayout.touchRowHeight(filling: room.rounded(.down), width: width, scale: scale))
        return PrototypeLayout.pixelAligned(height, scale: scale)
        #else
        return scaled
        #endif
    }

    private var isTablet: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    /// The gap above the first row: the list's own lead-in on a tablet (where the rows are measured from it), else the
    /// section label gap.
    private var topInset: CGFloat {
        #if os(iOS)
        isTablet ? PrototypeLayout.guideLead : PrototypeLayout.sectionLabelGap
        #elseif os(tvOS)
        PrototypeLayout.smallGap
        #else
        PrototypeLayout.sectionLabelGap
        #endif
    }

    var body: some View {
        GeometryReader { geometry in
            let height = Self.rowHeight(
                width: width, scaledHeight: scaledHeight, room: geometry.size.height,
                scale: displayScale, isTablet: isTablet)
            let count = max(1, Int(ceil(geometry.size.height / (height + PrototypeLayout.rowGap))))
            let slots = Int(PrototypeLayout.viewportSeconds(for: width) / 1800)
            let slotWidth = PrototypeLayout.timelineWidth(for: width) / CGFloat(slots)
            VStack(spacing: PrototypeLayout.rowGap) {
                ForEach(0..<count, id: \.self) { _ in
                    HStack(spacing: PrototypeLayout.columnGap) {
                        RoundedRectangle(cornerRadius: PrototypeLayout.rowRadius, style: .continuous)
                            .fill(palette.fill)
                            .frame(width: PrototypeLayout.stationWidth(for: width))
                        HStack(spacing: PrototypeLayout.cellGap) {
                            ForEach(0..<slots, id: \.self) { index in
                                VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                                    PrototypeSkeletonText(font: .subheadline, fraction: index == 1 ? 0.6 : 0.8)
                                    PrototypeSkeletonText(font: .caption, fraction: 0.45)
                                }
                                .padding(.horizontal, PrototypeLayout.rowInset)
                                .frame(width: max(1, slotWidth - PrototypeLayout.cellGap))
                                .frame(maxHeight: .infinity, alignment: .leading)
                                .background(palette.fillSubtle, in: RoundedRectangle(
                                    cornerRadius: PrototypeLayout.programRadius, style: .continuous))
                            }
                        }
                    }
                    .frame(height: height)
                }
            }
            .padding(.top, topInset)
            .frame(width: width, alignment: .topLeading)
        }
        .clipped()
        .modifier(PrototypeSkeletonAnimation())
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your channels")
        .accessibilityIdentifier("live-tv-guide-skeleton")
    }

}
#endif

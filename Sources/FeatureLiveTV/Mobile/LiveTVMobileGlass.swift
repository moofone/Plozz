#if os(iOS)
import CoreUI
import SwiftUI

/// The tvOS guide sheet on iPhone and iPad: one sheet of glass behind the time ruler and the rows (or the channel list's cards),
/// drawn the way `PrototypeGuideBacking` draws it on tvOS (`PrototypePlayingGlass`): system glass over a playing picture, the
/// frost and brighter rim over the plain background, the lit edge on both. Its top corners round; it runs off the screen's bottom
/// under the tab bar. Reduce Transparency and increased contrast draw the plain solid sheet.
struct PrototypeMobileGuideSheet: ViewModifier {
    /// A picture plays under the sheet.
    let overPicture: Bool
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.colorSchemeContrast) private var contrast

    /// The sheet's corner: the cells' plus the gap round them, so the two curves are concentric.
    static let cornerRadius = PrototypeLayout.programRadius + padding
    /// How far the sheet reaches past the ruler and rows on each side.
    static let padding: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .padding(.top, Self.padding)
            .background { sheet.padding(.bottom, -200) }
    }

    private var sheet: some View {
        let shape = UnevenRoundedRectangle(
            cornerRadii: .init(topLeading: Self.cornerRadius, topTrailing: Self.cornerRadius), style: .continuous)
        let plain = reduceTransparency || reducePanelGlass || contrast == .increased
        let style = PrototypePlayingGlass.guideSheetStyle(overPicture: overPicture)
        return ZStack {
            if plain {
                shape.fill(Color(red: 20 / 255, green: 21 / 255, blue: 26 / 255))
            } else {
                if style.systemGlass {
                    if #available(iOS 26.0, *) {
                        PlayerNativeGlassSurface(shape)
                    } else {
                        shape.fill(.ultraThinMaterial)
                    }
                }
                if style.frost {
                    shape.fill(LinearGradient(
                        stops: PrototypePlayingGlass.guideFrost.map { .init(color: .white.opacity($0.opacity), location: $0.location) },
                        startPoint: .top, endPoint: .bottom))
                }
                // Light gathered at the edges, as Liquid Glass shows.
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(PrototypePlayingGlass.edgeSheenTopOpacity),
                                 .white.opacity(PrototypePlayingGlass.edgeSheenBottomOpacity)],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: PrototypePlayingGlass.edgeSheenWidth)
                    .blur(radius: PrototypePlayingGlass.edgeSheenWidth / 2)
                    .clipShape(shape)
            }
            shape.strokeBorder(.white.opacity(plain ? PrototypePlayingGlass.rimOpacity : style.rimOpacity), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The scrim over a picture playing full screen behind the touch guide: the tvOS playing scrim's top and bottom fades
/// (`PrototypePlayingGlass.scrimTopOpacity`), with the top reaching down past the navigation bar to the hero's text.
struct PrototypeMobilePlayingScrim: View {
    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(PrototypePlayingGlass.scrimTopOpacity + 0.1), location: 0),
                        .init(color: .black.opacity(PrototypePlayingGlass.scrimTopOpacity * 0.5), location: 0.6),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom)
                    .frame(height: geometry.size.height * 0.35)
                Spacer(minLength: 0)
                LinearGradient(
                    colors: [.clear, .black.opacity(PrototypePlayingGlass.scrimBottomOpacity)], startPoint: .top, endPoint: .bottom)
                    .frame(height: geometry.size.height * 0.55)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif

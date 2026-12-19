#if os(iOS)
import CoreUI
import SwiftUI

/// The tvOS guide sheet on iPhone and iPad: one sheet of glass behind the time ruler and the rows (or the channel list's cards),
/// drawn the way `PrototypeGuideBacking` draws it on tvOS (`PrototypePlayingGlass`): system glass over a playing picture, the
/// frost and brighter rim over the plain background. On a phone its top corners round and it runs off the screen's bottom
/// under the tab bar. `closed` (iPad's guide), it is the tvOS sheet: it ends `padding` under the last whole row and holds the
/// ruler and rows `padding` in from every edge, so all four corners are concentric with the cells'. Reduce Transparency and
/// increased contrast draw the plain solid sheet.
struct PrototypeMobileGuideSheet: ViewModifier {
    /// A picture plays under the sheet.
    let overPicture: Bool
    /// The sheet closes under the rows (read from `PrototypeGuideListBoundsKey`) instead of running off the screen.
    var closed = false
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.colorSchemeContrast) private var contrast

    /// The sheet's corner: the cells' plus the gap round them, so the two curves are concentric.
    static let cornerRadius = PrototypeLayout.programRadius + padding
    /// How far the sheet reaches past the ruler and rows on each side.
    static let padding: CGFloat = 10

    func body(content: Content) -> some View {
        if closed {
            content
                .padding(Self.padding)
                .backgroundPreferenceValue(PrototypeGuideListBoundsKey.self, alignment: .top) { list in
                    GeometryReader { proxy in
                        // Until the list reports its bounds, the sheet fills the guide's room.
                        let bottom = list.map { min(proxy.size.height, proxy[$0].maxY + Self.padding) } ?? proxy.size.height
                        sheet(bottomRadius: Self.cornerRadius)
                            .frame(height: max(0, bottom))
                    }
                }
        } else {
            content
                .padding(.top, Self.padding)
                .background { sheet(bottomRadius: 0).padding(.bottom, -200) }
        }
    }

    /// One concrete shape for both sheets (its bottom corners square when it runs off the screen).
    private func sheet(bottomRadius: CGFloat) -> some View {
        let shape = UnevenRoundedRectangle(
            cornerRadii: .init(topLeading: Self.cornerRadius, bottomLeading: bottomRadius,
                               bottomTrailing: bottomRadius, topTrailing: Self.cornerRadius),
            style: .continuous)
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
                // No blurred edge sheen (tvOS draws one): it shares the guide's render layer, so every guide update re-blurs a
                // screen-sized band. The system glass lights its own edge.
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

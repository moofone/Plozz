#if os(iOS)
import CoreUI
import SwiftUI

/// The guide's layout on iPhone and iPad: the time ruler and the rows (or the channel list's cards) sit flat on the screen,
/// with no glass sheet, frost, rim or rounded panel behind them. Only the inset the sheet used is kept, so the rows, the hero
/// and the preview keep their positions.
struct PrototypeMobileGuideSheet: ViewModifier {
    /// A picture plays under the guide (kept for callers; the flat guide draws the same either way).
    let overPicture: Bool
    /// The guide ends under its last row instead of running off the screen (iPad's guide).
    var closed = false

    /// How far the guide is inset on each side.
    static let padding: CGFloat = 10

    func body(content: Content) -> some View {
        if closed {
            content.padding(Self.padding)
        } else {
            content.padding(.top, Self.padding)
        }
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

#if os(tvOS)
import CoreUI
import FeatureSearchCore
import SwiftUI

/// Black glass capsules that turn white with focus. The label keeps one identity and only
/// the background changes, so focus never leaves the row.
struct SearchPillStyle: ButtonStyle {
    enum Surface {
        case glass
        /// Text until it has focus, as the buttons in the filter row are.
        case bare
    }

    var surface = Surface.glass
    var height: CGFloat = 58
    var fillsWidth = false
    /// The AI's halo, at the leading edge.
    var halo: MediaSearchAskMood?
    /// Set to light up a button that just changed. A new number lights it again.
    var lit: Int?

    private var sidePadding: CGFloat { surface == .bare ? 20 : 24 }

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, style: self)
    }

    private struct Pill: View {
        let configuration: Configuration
        let style: SearchPillStyle
        @Environment(\.isFocused) private var isFocused
        @Environment(\.themePalette) private var palette

        var body: some View {
            configuration.label
                .font(.system(size: 25, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(isFocused ? SearchGlass.focusedInk : palette.primaryText)
                .transaction { $0.animation = nil }
                .padding(.leading, style.halo == nil ? style.sidePadding : 72)
                .padding(.trailing, style.halo == nil ? style.sidePadding : 26)
                .frame(maxWidth: style.fillsWidth ? .infinity : nil, alignment: .leading)
                .frame(height: style.height)
                .background {
                    ZStack {
                        if style.surface == .glass { SearchGlass.Capsule().opacity(isFocused ? 0 : 1) }
                        SwiftUI.Capsule(style: .continuous).fill(SearchGlass.focusedFill).opacity(isFocused ? 1 : 0)
                            .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 16, y: 10)
                    }
                    .transaction { $0.animation = nil }
                }
                .overlay(alignment: .leading) {
                    if let mood = style.halo {
                        // Its square is the button's height, centered on the halo's place.
                        // Still until selected: it stays on screen while the results scroll.
                        PlozzHalo(
                            mood: PlozzHalo.Mood(mood), isInk: isFocused || palette.isLight, isSmall: true,
                            isResting: mood == .ready && !isFocused
                        )
                            .frame(width: style.height, height: style.height)
                            .offset(x: 9.5)
                            .transaction { $0.animation = nil }
                    }
                }
                .background {
                    if let lit = style.lit { SearchLitRing().id(lit) }
                }
                .contentShape(SwiftUI.Capsule(style: .continuous))
                .scaleEffect(configuration.isPressed ? 0.97 : isFocused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

extension PlozzHalo.Mood {
    init(_ mood: MediaSearchAskMood) {
        switch mood {
        case .ready: self = .ready
        case .thinking: self = .think
        case .done: self = .done
        case .cannot: self = .cant
        case .unreachable: self = .off
        }
    }
}

enum SearchGlass {
    static let focusedFill = Color(red: 0xf5 / 255, green: 0xf5 / 255, blue: 0xf7 / 255)
    static let focusedInk = Color(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255)

    fileprivate struct Capsule: View {
        @Environment(\.plozzReduceTransparency) private var reduceTransparency
        @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
        @Environment(\.themePalette) private var palette

        var body: some View {
            let shape = SwiftUI.Capsule(style: .continuous)
            Group {
                if reduceTransparency || reducePanelGlass {
                    shape.fill(palette.cardSurface)
                } else if #available(tvOS 26.0, *) {
                    PlayerNativeGlassSurface(shape, glass: .regular.tint(palette.isLight ? .clear : .black.opacity(0.4)))
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .overlay { shape.strokeBorder(palette.primaryText.opacity(0.12), lineWidth: 1) }
        }
    }

    /// The rim and sheen of the panel that Ask AI opens on.
    struct Sheet: View {
        @Environment(\.plozzReduceTransparency) private var reduceTransparency
        @Environment(\.themePalette) private var palette

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 44, style: .continuous)
            let ink = palette.primaryText
            Group {
                if reduceTransparency {
                    shape.fill(palette.cardSurface)
                } else {
                    shape.fill(LinearGradient(
                        stops: [.init(color: ink.opacity(0.14), location: 0), .init(color: ink.opacity(0.07), location: 0.4),
                                .init(color: ink.opacity(0.06), location: 1)],
                        startPoint: .top, endPoint: .bottom
                    ))
                }
            }
            .overlay { shape.strokeBorder(ink.opacity(0.16), lineWidth: 1) }
        }
    }
}
#endif

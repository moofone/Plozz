#if os(tvOS)
import CoreUI
import SwiftUI

/// The glass look shared by the Live TV panels: system Liquid Glass drawn as a background
/// underlay (wrapping `.glassEffect` around focusable content hangs tvOS focus; see
/// `PlozzGlassCardModifier`), a soft shadow, and an opaque dark fill when transparency is reduced.
struct LiveTVGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    var tint: Color?
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background { surface(shape) }
            .shadow(color: .black.opacity(0.7), radius: 45, x: 0, y: 40)
    }

    @ViewBuilder
    private func surface(_ shape: RoundedRectangle) -> some View {
        if reducePanelGlass {
            shape.fill(Color(red: 20 / 255, green: 21 / 255, blue: 26 / 255))
                .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        } else if #available(tvOS 26.0, *) {
            Color.clear.glassEffect(
                tint.map { Glass.regular.tint($0) } ?? .regular,
                in: shape
            )
        } else {
            shape.fill(.ultraThinMaterial)
        }
    }
}

extension View {
    func liveTVGlassSurface(cornerRadius: CGFloat, tint: Color? = nil) -> some View {
        modifier(LiveTVGlassSurface(cornerRadius: cornerRadius, tint: tint))
    }
}

/// Focus feedback is drawn by the label (it reads `isFocused`); the style only removes the system lift.
struct LiveTVGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

enum LiveTVGlassInk {
    /// Focused tray rows and round buttons.
    static let focusedFill = Color(red: 0xf5 / 255, green: 0xf5 / 255, blue: 0xf7 / 255)
    static let focusedInk = Color(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255)
    static let selectedCheck = Color(red: 0x4a / 255, green: 0xa3 / 255, blue: 0xff / 255)
    static let focusedCheck = Color(red: 0x1a / 255, green: 0x6f / 255, blue: 0xe0 / 255)
    static let secondary = Color.white.opacity(0.55)
}
#endif

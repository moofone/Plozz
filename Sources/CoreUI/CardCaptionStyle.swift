#if canImport(SwiftUI)
import SwiftUI

/// How a poster sets the two lines under it, where a page asks for something other than usual.
public enum PosterCaptionStyle: Equatable, Sendable {
    /// The app's own captions, as on Home and in the Library.
    case standard
    /// Against the poster's leading edge: a smaller white title over a grey line, the same
    /// with or without focus, and the next row close below.
    case leading

    /// 23 pt beside the usual 20 pt line, growing with it for density and text size.
    package static func leadingTitleSize(_ metrics: PlozzMetrics) -> CGFloat {
        (metrics.cardSubtitleFontSize * 1.15).rounded()
    }
}
public enum PlozzCardCaption {
    public static func usesLiftText(isFocused: Bool, reduceTransparency: Bool) -> Bool {
        guard isFocused else { return false }
        if reduceTransparency { return true }
        if #available(iOS 26.0, tvOS 26.0, *) { return false }
        return true
    }

    public static func titleColor(isFocused: Bool, reduceTransparency: Bool) -> Color {
        usesLiftText(isFocused: isFocused, reduceTransparency: reduceTransparency)
            ? .black.opacity(0.9)
            : .primary
    }

    public static func subtitleColor(isFocused: Bool, reduceTransparency: Bool) -> Color {
        usesLiftText(isFocused: isFocused, reduceTransparency: reduceTransparency)
            ? .black.opacity(0.6)
            : .secondary
    }
}
#endif

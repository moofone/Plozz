#if os(tvOS)
import CoreModels
import CoreUI
import SwiftUI

/// A channel's provider tags (`EN`, `HD`, `1080p`, `CA`…) in one line, drawn with the detail pages' badges (`MediaBadgeChip`,
/// styled by `MediaBadge.channelTag`). `.hero` is the detail hero's size (the hero and the channel panel); `.row` is the compact size
/// Plozz uses beside a row's metadata (Channel List cards).
struct LiveTVGlassTagRow: View {
    enum Size {
        case hero, row
        /// The detail pages' factors: 1 in the hero, 0.75 for a metadata row (`MetadataMediaBadgeChip`).
        var factor: CGFloat { self == .hero ? 1 : 0.75 }
    }

    let texts: [String]
    /// The texts that are languages (`IPTVChannelTag.language`): drawn as audio badges.
    var languages: Set<String> = []
    let size: Size
    let glass: LiveTVGlassLayout
    /// On a focused (white) card the badges are drawn in reverse, dark on white.
    var onLight = false

    var body: some View {
        let scale = glass.ui(size.factor)
        HStack(spacing: 12 * scale) {
            ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                MediaBadgeChip(badge: .channelTag(text, isLanguage: languages.contains(text)), adjacentSpacing: 0)
            }
        }
        .environment(\.mediaBadgeScale, scale)
        .environment(\.metadataTextScale, 1)
        .lineLimit(1)
        .fixedSize()
        .modifier(LiveTVGlassTagInversion(isActive: onLight))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: texts.joined(separator: ", ")))
    }
}

private struct LiveTVGlassTagInversion: ViewModifier {
    let isActive: Bool
    func body(content: Content) -> some View {
        if isActive { content.colorInvert() } else { content }
    }
}
#endif

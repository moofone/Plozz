#if canImport(SwiftUI)
import SwiftUI

public extension EnvironmentValues {
    /// Eager scroll layouts can retain placeholders without animating offscreen rows.
    @Entry var plozzShimmerEnabled = true
}

/// A reusable shimmer overlay for placeholder/skeleton content: a soft, slow
/// sheen drifts across the view to gently signal "loading" — deliberately
/// understated (low intensity, wide feathered band, eased timing with an
/// off-screen pause between passes) so it reads as modern and calm rather than a
/// bright sweeping flash.
///
/// Accessibility: respects **Reduce Motion** — when set, the sweep is replaced by
/// a static dim so the placeholder still reads as inactive but nothing animates.
private struct ShimmerModifier: ViewModifier {
    var active: Bool
    /// One full sweep duration (slower = calmer).
    var duration: Double = 2.3
    /// Highlight strength in light mode — the card placeholders are a light gray
    /// on a light background, so a white plusLighter sheen needs more punch to be
    /// visible at all.
    var lightIntensity: Double = 0.45
    /// Highlight strength in dark and Pure Black mode — on near-black the same sheen reads
    /// strongly, so it's kept very low to stay barely-there.
    var darkIntensity: Double = 0.035

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shimmerAnimationsEnabled) private var animationsEnabled
    @Environment(\.plozzShimmerEnabled) private var shimmerEnabled
    /// When the sweep started: each sweep runs from -1 (off the leading edge) to 1, eased in and out, then starts again.
    @State private var start = Date()

    static func phase(at date: Date, since start: Date, duration: Double) -> CGFloat {
        let elapsed = max(0, date.timeIntervalSince(start))
        let progress = elapsed.truncatingRemainder(dividingBy: duration) / duration
        return CGFloat(UnitCurve.easeInOut.value(at: progress)) * 2 - 1
    }

    private var intensity: Double {
        colorScheme == .dark ? darkIntensity : lightIntensity
    }

    func body(content: Content) -> some View {
        guard active && animationsEnabled else { return AnyView(content) }
        if reduceMotion {
            return AnyView(content.opacity(0.65))
        }
        guard shimmerEnabled else { return AnyView(content) }
        return AnyView(
            content
                .overlay {
                    // Driven by the clock, not by a repeating animation: a `repeatForever` animation started as the
                    // placeholder appeared kept a placeholder removed in the same update alive off screen (its removal never
                    // completed), redrawing the band every frame for as long as the page lived.
                    TimelineView(.animation) { timeline in
                        GeometryReader { geo in
                            let width = geo.size.width
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .white.opacity(intensity), location: 0.5),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            // A wide, soft band that travels well past both edges, so
                            // it's off-screen for part of each cycle — that gap is what
                            // gives the calm "breathe in / pause / breathe in" feel
                            // instead of a relentless strobe.
                            .frame(width: max(width, 1) * 0.95)
                            // Keep the gradient raster stable while only its translation animates.
                            .drawingGroup()
                            .offset(x: Self.phase(at: timeline.date, since: start, duration: duration) * max(width, 1) * 2.0)
                            .blendMode(.plusLighter)
                            .allowsHitTesting(false)
                        }
                    }
                    .mask(content)
                }
        )
    }
}

private struct ShimmerAnimationsEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

public extension EnvironmentValues {
    /// Covered pages retain placeholder geometry without offscreen shimmer rendering.
    var shimmerAnimationsEnabled: Bool {
        get { self[ShimmerAnimationsEnabledKey.self] }
        set { self[ShimmerAnimationsEnabledKey.self] = newValue }
    }
}

public extension View {
    /// Overlays an animated shimmer used by skeleton placeholders. Pass
    /// `active: false` to disable (e.g. once real content has loaded).
    func shimmering(active: Bool = true) -> some View {
        modifier(ShimmerModifier(active: active))
    }
}

#endif

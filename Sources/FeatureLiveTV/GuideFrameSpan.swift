#if os(tvOS)
import FeatureLiveTVCore

/// Debug builds: times `body` as a named main-thread span for `GuideFramePacingProbe`'s late-frame report. Release: just runs it.
#if DEBUG
@inline(__always) @MainActor
func frameSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
    try LiveTVFrameSpans.measure(name, body)
}
#else
@inline(__always)
func frameSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T { try body() }
#endif
#endif

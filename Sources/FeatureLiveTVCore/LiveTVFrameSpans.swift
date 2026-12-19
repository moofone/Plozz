#if DEBUG
import QuartzCore

/// Debug-only: main-thread time per named span since the last display frame, so the guide's frame pacing probe can name
/// the work behind a late frame. Records nothing until the probe turns it on.
@MainActor
public enum LiveTVFrameSpans {
    public static var isRecording = false
    public private(set) static var totals: [String: Double] = [:]

    @inline(__always)
    public static func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard isRecording else { return try body() }
        let start = CACurrentMediaTime()
        defer { totals[name, default: 0] += CACurrentMediaTime() - start }
        return try body()
    }

    /// For a span over a whole function: `let span = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("name", span) }`.
    @inline(__always) public static func begin() -> Double { isRecording ? CACurrentMediaTime() : 0 }

    @inline(__always) public static func end(_ name: String, _ start: Double) {
        guard start > 0 else { return }
        totals[name, default: 0] += CACurrentMediaTime() - start
    }

    public static func reset() { totals.removeAll(keepingCapacity: true) }
}

@inline(__always) @MainActor
func frameSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
    try LiveTVFrameSpans.measure(name, body)
}
#else
@inline(__always)
func frameSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T { try body() }
#endif

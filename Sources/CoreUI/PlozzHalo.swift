#if os(tvOS)
import SwiftUI

/// The mark of the viewer's AI service: fine rings that move with what it is doing.
///
/// A port of `halo()` in the design's `plozz-motion.js`. It draws in a square of 332 units,
/// whose margin holds the glow and the widest ring, at 30 frames a second or less and not at
/// all while off screen or inactive. Each new mood pops in, then moves from its own start.
public struct PlozzHalo: View {
    /// In the order of the design's palettes.
    public enum Mood: Int, Sendable { case ready, listen, think, done, cant, off }

    private let mood: Mood
    private let isInk: Bool
    private let isSmall: Bool
    private let isStill: Bool
    private let isResting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var clock = Clock()
    /// The mood that has popped in. An unreachable light stops there.
    @State private var settled: Mood?
    @State private var isShown = true
    @State private var isScrolledAway = false

    /// - Parameters:
    ///   - isInk: the darker palette, for drawing on white.
    ///   - isSmall: three bold rings and no glow, for a button.
    ///   - isStill: one frame, as with Reduce Motion.
    ///   - isResting: stopped where it is, drawing nothing, until it moves on from there.
    public init(
        mood: Mood = .ready, isInk: Bool = false, isSmall: Bool = false, isStill: Bool = false, isResting: Bool = false
    ) {
        self.mood = mood
        self.isInk = isInk
        self.isSmall = isSmall
        self.isStill = isStill
        self.isResting = isResting
    }

    public var body: some View {
        // Unreachable doesn't move, but it still pops in: stopping sooner would freeze it faint.
        let isStill = isStill || reduceMotion || (mood == .off && settled == .off)
        Group {
            if isStill {
                // Whole, whatever the last moving frame was.
                canvas(time: HaloDrawing.stillTime, arrival: 1)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: isResting || scenePhase != .active || !isShown || isScrolledAway)) { _ in
                    let elapsed = clock.elapsed(in: mood, isResting: isResting)
                    canvas(
                        time: mood == .off ? HaloDrawing.stillTime : elapsed,
                        arrival: min(1, elapsed / HaloDrawing.arrivalTime)
                    )
                }
            }
        }
        .task(id: mood) {
            settled = nil
            // A few frames more than the pop, so the last one drawn has fully arrived.
            do { try await Task.sleep(for: .seconds(HaloDrawing.arrivalTime + 0.15)) } catch { return }
            settled = mood
        }
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY <= 0 } action: { isScrolledAway = $0 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func canvas(time: Double, arrival: Double) -> some View {
        let drawing = HaloDrawing(mood: mood, isInk: isInk, isSmall: isSmall, time: time, arrival: arrival)
        return Canvas { context, size in drawing.draw(in: context, size: size) }
    }

    /// Time restarts with each mood. Not observed: only the timeline redraws.
    private final class Clock {
        private var mood: Mood?
        private var start = Date()
        /// Where it stopped.
        private var held: Double?

        /// A mood that begins at rest is shown whole, as a still one is.
        func elapsed(in mood: Mood, isResting: Bool) -> Double {
            let now = Date.now
            if self.mood != mood {
                (self.mood, start) = (mood, now)
                held = isResting ? HaloDrawing.stillTime : nil
            }
            if isResting, held == nil { held = max(0, now.timeIntervalSince(start)) }
            if !isResting, let held {
                start = now.addingTimeInterval(-held)
                self.held = nil
            }
            return held ?? max(0, now.timeIntervalSince(start))
        }
    }
}

/// The halo as a Settings row icon: still, and darker where the row is white.
public struct PlozzHaloIcon: View {
    @Environment(\.settingsRowIsFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        Color.clear
            .frame(width: SettingsRowMetrics.iconColumnWidth, height: SettingsRowMetrics.iconColumnWidth)
            .overlay {
                // Its margin reaches past the column, so the rings match the symbols beside it.
                PlozzHalo(isInk: (colorScheme == .dark) == isFocused, isSmall: true, isStill: true)
                    .frame(width: 46, height: 46)
            }
    }
}

/// One frame.
private struct HaloDrawing {
    static let stillTime = 1.26
    static let arrivalTime = 0.36

    let mood: PlozzHalo.Mood
    let isInk: Bool
    let isSmall: Bool
    let time: Double
    /// 0 as a mood appears, 1 once it has arrived.
    let arrival: Double

    func draw(in context: GraphicsContext, size: CGSize) {
        var c = context
        c.translateBy(x: size.width / 2, y: size.height / 2)
        // It pops in, a little past full size and back.
        let pop = 1 - 0.23 * pow(1 - arrival, 3) + 0.036 * sin(.pi * arrival)
        let zoom = size.width / 332 * pop * (isSmall ? 1.13 : 1)
        c.scaleBy(x: zoom, y: zoom)
        c.opacity = min(1, 0.15 + arrival * 3)
        let palette = (isInk ? Palette.ink : Palette.glowing)[mood.rawValue]
        let hasGlow = !isSmall && !isInk && mood != .off
        if hasGlow {
            light(c, at: CGPoint(x: -38, y: 20), radius: 120, palette.firstGlow, 0.14)
            light(c, at: CGPoint(x: 41, y: -16), radius: 119, palette.lastGlow, 0.14)
        }
        let t = time
        if mood == .cant { c.translateBy(x: 11 * sin(t * 26) * exp(-t * 4), y: 0) }

        if mood == .ready { fill(c, palette) }
        rings(c, palette)
        let dotRadius: Double = isSmall ? 10 : 8
        switch mood {
        case .ready:
            break
        case .listen:
            bars(c, palette.stroke, thickness: dotRadius)
        case .think:
            for i in -1...1 {
                dot(c, x: Double(i) * 25, y: -9 * sin(5 * t - Double(i) * 1.6), radius: dotRadius, palette.stroke)
            }
        case .done:
            var mark = c
            mark.scaleBy(x: 0.65, y: 0.65)
            check(mark, progress: 1 - pow(1 - min(1, t / 0.55), 3), width: isSmall ? 25 : 18, palette.stroke)
        case .cant:
            c.stroke(Self.exclamation, with: .color(palette.stroke), style: Self.round(isSmall ? 18 : 14))
            dot(c, x: 0, y: 30, radius: dotRadius, palette.stroke)
        case .off:
            c.stroke(
                Self.slash, with: .linearGradient(palette.sweep, startPoint: CGPoint(x: -72, y: -60), endPoint: CGPoint(x: 72, y: 60)),
                style: Self.round(isSmall ? 21 : 17)
            )
        }
    }

    private var ringCount: Int { isSmall ? 3 : 26 }

    /// Ready has no symbol: its own colors fill the rings, drifting slowly round.
    private func fill(_ context: GraphicsContext, _ palette: Palette) {
        var body = Path()
        for j in stride(from: 0, to: ringCount, by: isSmall ? 1 : 5) { body.addPath(ring(j)) }
        var inside = context
        inside.clip(to: body)
        let bounds = Path(CGRect(x: -120, y: -120, width: 240, height: 240))
        inside.fill(bounds, with: palette.sweepAcross)
        for (i, pool) in palette.pools.enumerated() {
            let angle = 2.6 + time * 0.5 + Double(i) * .pi / 2
            let center = CGPoint(x: 50 * cos(angle), y: 50 * sin(angle))
            inside.fill(bounds, with: .radialGradient(pool, center: center, startRadius: 0, endRadius: 84))
        }
    }

    private func rings(_ context: GraphicsContext, _ palette: Palette) {
        let count = ringCount
        for j in 0..<count {
            var line = context
            line.opacity *= isSmall ? 0.85 : j == 0 || j == count - 1 ? 0.88 : 0.32
            line.stroke(ring(j), with: palette.sweepAcross, style: Self.round(isSmall ? 9 : j % 5 == 0 ? 1.7 : 1))
        }
    }

    private func ring(_ j: Int) -> Path {
        let steps = isSmall ? 80 : 160, t = time, phase = t * 1.7
        let h = Double(j) / Double(ringCount - 1), a = h * .pi * 1.12
        var path = Path()
        for i in 0...steps {
            let v = Double(i) / Double(steps) * .pi * 2
            var r = 71 + h * 7
            switch mood {
            case .ready: r += 8 * sin(v * 4 + a + t) + 5 * cos(v * 2 + a - t)
            case .listen: r += 10 * sin(v * 6 + a + t * 4) * cos(v * 2 - t * 4) + 7 * sin(v * 3 + a - t * 6)
            case .think: r += 14 * cos(v * 3 + a - t * 4.6) + 4 * sin(v * 4 - a + phase)
            case .done: r += 3 * sin(v * 4 + a - t * 2) + 14 * exp(-t * 3) * sin(t * 10)
            case .cant: r += 2 * cos(v * 2 + a)
            case .off: break
            }
            let point = CGPoint(x: cos(v) * r, y: sin(v) * r)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    /// A soft additive glow.
    private func light(_ context: GraphicsContext, at center: CGPoint, radius: Double, _ glow: Gradient, _ opacity: Double) {
        var light = context
        light.blendMode = .plusLighter
        light.opacity *= opacity
        light.fill(
            Path(CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
            with: .radialGradient(glow, center: center, startRadius: 0, endRadius: radius)
        )
    }

    private func dot(_ context: GraphicsContext, x: Double, y: Double, radius: Double, _ color: Color) {
        context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)), with: .color(color))
    }

    /// Five bars that rise and fall.
    private func bars(_ context: GraphicsContext, _ color: Color, thickness: Double) {
        let t = time
        for i in 0..<5 {
            let off = Double(i) - 2, n = Double(i)
            let level = 0.51 + 0.27 * sin(t * 6.9 - n * 1.25) + 0.14 * sin(t * 12.7 + n * 1.6) + 0.08 * sin(t * 3.6 + n)
            let height = thickness + 72 * (1 - abs(off) * 0.31) * (0.26 + 0.74 * level)
            context.fill(
                Path(roundedRect: CGRect(x: off * 15 - thickness / 2, y: -height / 2, width: thickness, height: height),
                     cornerRadius: thickness / 2, style: .circular),
                with: .color(color)
            )
        }
    }

    private func check(_ context: GraphicsContext, progress: Double, width: Double, _ color: Color) {
        let at = min(1, max(0, (progress - 0.08) / 0.92))
        guard at > 0 else { return }
        var path = Path()
        path.move(to: CGPoint(x: -57, y: 1))
        let down = min(1, at * 3)
        path.addLine(to: CGPoint(x: -57 + 37 * down, y: 1 + 37 * down))
        if at > 1.0 / 3 {
            let up = at * 1.5 - 0.5
            path.addLine(to: CGPoint(x: -20 + 78 * up, y: 38 - 78 * up))
        }
        context.stroke(path, with: .color(color), style: Self.round(width))
        guard !isInk, !isSmall else { return }
        // Two highlights make the stroke a tube.
        var gloss = context
        gloss.translateBy(x: -width * 0.095, y: -width * 0.13)
        gloss.stroke(
            path, with: .linearGradient(Palette.gloss, startPoint: CGPoint(x: -72, y: -60), endPoint: CGPoint(x: 72, y: 60)),
            style: Self.round(width * 0.61)
        )
        gloss.translateBy(x: 0, y: -width * 0.18)
        gloss.stroke(path, with: .color(.white.opacity(Double(0x95) / 255)), style: Self.round(width * 0.11))
    }

    private static func round(_ width: Double) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    private static let exclamation = Path { path in
        path.move(to: CGPoint(x: 0, y: -33))
        path.addLine(to: CGPoint(x: 0, y: 6))
    }

    private static let slash = Path { path in
        let d = 93 * 0.72
        path.move(to: CGPoint(x: -d, y: -d))
        path.addLine(to: CGPoint(x: d, y: d))
    }
}

/// The colors of one mood, built once.
private struct Palette {
    let stroke: Color
    let sweep: Gradient
    let firstGlow: Gradient
    let lastGlow: Gradient
    /// Each color fading out, for the fill.
    let pools: [Gradient]

    var sweepAcross: GraphicsContext.Shading {
        .linearGradient(sweep, startPoint: CGPoint(x: -66, y: 50), endPoint: CGPoint(x: 64, y: -50))
    }

    private init(_ hex: [UInt32], stroke: UInt32) {
        let colors = hex.map { Self.color($0) }
        self.stroke = Self.color(stroke)
        sweep = Gradient(colors: colors)
        (firstGlow, lastGlow) = (Self.glow(colors[0]), Self.glow(colors[3]))
        pools = colors.map { color in
            Gradient(stops: [
                .init(color: color, location: 0), .init(color: color.opacity(0.8), location: 0.3), .init(color: color.opacity(0), location: 1)
            ])
        }
    }

    private static func glow(_ color: Color) -> Gradient {
        Gradient(stops: [
            .init(color: color, location: 0), .init(color: color.opacity(Double(0x85) / 255), location: 0.38),
            .init(color: color.opacity(0), location: 1)
        ])
    }

    private static func color(_ hex: UInt32, opacity: Double = 1) -> Color {
        Color(red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255, opacity: opacity)
    }

    static let gloss = Gradient(colors: [
        color(0xffffff, opacity: Double(0xbd) / 255), color(0xffffff, opacity: Double(0x02) / 255),
        color(0xffffff, opacity: Double(0x91) / 255), color(0xffffff, opacity: Double(0x1a) / 255),
        color(0xffffff, opacity: Double(0xbb) / 255)
    ])

    /// For dark surfaces, by ``PlozzHalo/Mood``. The rings and symbols use four of each five.
    static let glowing = [
        Palette([0xff79bd, 0xb57cff, 0x638aff, 0x53e7df], stroke: 0xffffff),
        Palette([0xa784ff, 0x5c9fff, 0x39dfdc, 0x8fffe5], stroke: 0xffffff),
        Palette([0xff75be, 0xc48aff, 0x8754ff, 0x50baff], stroke: 0xffffff),
        Palette([0x63b2ff, 0x36e2ca, 0x70ffbc, 0xe2ffed], stroke: 0xffffff),
        Palette([0xfb81aa, 0xff9c91, 0xffc68a, 0xffdfaf], stroke: 0xffffff),
        Palette([0x8992a5, 0xa7adc1, 0x777e90, 0xadb6c7], stroke: 0xadb6c7)
    ]

    /// For white, where color takes the place of light.
    static let ink = [
        Palette([0xf552a4, 0x944fff, 0x3a6dfb, 0x12bdb9], stroke: 0x7535da),
        Palette([0x7b3ecd, 0x284eda, 0x007ea5, 0x009580], stroke: 0x284eda),
        Palette([0xd52a8f, 0x9145de, 0x5331cd, 0x005bc5], stroke: 0x9145de),
        Palette([0x1858be, 0x008278, 0x008762, 0x007356], stroke: 0x008278),
        Palette([0xcc245e, 0xd03644, 0xce5900, 0xb04a00], stroke: 0xd03644),
        Palette([0x434858, 0x5b6173, 0x454958, 0x626877], stroke: 0x5b6173)
    ]
}
#endif

#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

/// How a guide cell reads against the clock. Drives the cell's fill and ink.
enum PrototypeGuideTone: Equatable {
    case upcoming, onNow, ended, noData

    init(program: LiveTVPrototypeProgram?, now: Date) {
        guard let program else {
            self = .noData
            return
        }
        if program.end <= now { self = .ended }
        else if program.start <= now { self = .onNow }
        else { self = .upcoming }
    }

    /// White opacity of the resting cell fill: a touch lighter than `ThemePalette.dark`'s fill (11%) and fillSubtle (6%).
    var fillOpacity: Double {
        switch self {
        case .upcoming, .onNow: PrototypePlayingGlass.cellFillOpacity
        case .ended, .noData: PrototypePlayingGlass.quietCellFillOpacity
        }
    }

    /// White opacity of the title at rest; focus turns it black.
    var inkOpacity: Double {
        switch self {
        case .upcoming: 1
        case .onNow: 0.8
        case .ended, .noData: PrototypePlayingGlass.quietInkOpacity
        }
    }
}

/// Pure geometry for a guide cell and its ruler, shared by the views and tests.
enum PrototypeGuideCellMetrics {
    /// A cell narrower than this shows no title.
    #if os(tvOS)
    static let minimumTitleWidth: CGFloat = 110
    #else
    /// Touch: room for a few letters and the ellipsis at the guide's 16 pt type.
    static let minimumTitleWidth: CGFloat = 40
    /// Touch: the title's inset from each side of its cell.
    static let titleInset: CGFloat = 12
    /// The narrowest cell the touch guide draws: room for its title. A shorter programme is absorbed by a neighbour, as on tvOS,
    /// except that one of ten minutes or more never is (a phone's hour leaves those too narrow for a title).
    static func minimumCellWidth(timelineWidth: CGFloat, viewportSeconds: TimeInterval) -> CGFloat {
        let titled = minimumTitleWidth + titleInset * 2 + PrototypeLayout.cellGap
        guard viewportSeconds > 0 else { return titled }
        return max(PrototypeLayout.rowRadius * 2, min(titled, timelineWidth * 600 / viewportSeconds))
    }
    #endif
    static func showsTitle(cellWidth: CGFloat) -> Bool {
        cellWidth >= minimumTitleWidth
    }

    /// Width of the progress track drawn inside a focused cell: `elapsed` points from the cell's leading edge, so its right edge is
    /// where "now" is. The cell does not scale on focus.
    /// The ruler's now triangle, sized from the ruler's type (20 x 12 at the 1080p ruler's 22 pt).
    static func nowMarkerSize(fontSize: CGFloat) -> CGSize {
        CGSize(width: (fontSize * 0.9).rounded(), height: (fontSize * 0.55).rounded())
    }

    static func elapsedFillWidth(elapsed: CGFloat, cellWidth: CGFloat) -> CGFloat {
        guard elapsed > 0, cellWidth > 0 else { return 0 }
        return min(elapsed, cellWidth)
    }

    /// How far to move a cell's title in from its leading edge so it starts at the visible timeline's leading edge
    /// (mockup: a cell is drawn from `max(start, windowStart)`). `offset` is the scrolled timeline offset and
    /// `cellX` the cell's position on the timeline, both leading-relative. The title keeps at least
    /// `minimumTitleWidth` of the cell, so near the cell's end it rides out with the cell rather than vanishing.
    static func titleLead(offset: CGFloat, cellX: CGFloat, cellWidth: CGFloat) -> CGFloat {
        guard offset.isFinite, cellX.isFinite, cellWidth.isFinite else { return 0 }
        return min(max(0, offset - cellX), max(0, cellWidth - minimumTitleWidth))
    }

    /// How far a ruler time moves in from its half-hour so it starts at the visible timeline's leading edge, or nil when
    /// it no longer fits whole before the next time (it is hidden rather than drawn cut). `offset` is the scrolled
    /// timeline offset and `tickX` the half-hour's position, both leading-relative.
    static func rulerLabelLead(offset: CGFloat, tickX: CGFloat, tickWidth: CGFloat, labelWidth: CGFloat) -> CGFloat? {
        guard offset.isFinite, tickX.isFinite else { return 0 }
        let past = offset - tickX
        guard past > 0.5 else { return 0 }
        return past <= tickWidth - labelWidth ? past : nil
    }

    /// The gap the filter heading keeps before the second time label (1080p `ui` units).
    static let rulerLabelGap: CGFloat = 24

    /// Whether this time is the first one showing (its half hour holds the timeline's leading edge). It is left out: the filter
    /// heading sits there, and the window's start is implied by the rows.
    static func isLeadingRulerLabel(offset: CGFloat, tickX: CGFloat, tickWidth: CGFloat) -> Bool {
        guard offset.isFinite, tickX.isFinite, tickWidth > 0 else { return false }
        let edge = max(0, offset) + 0.5
        return tickX <= edge && edge < tickX + tickWidth
    }

    /// Room a ruler time ("12:30 PM", or "Mon 12:00 AM" at midnight scaled to fit) takes, inset included.
    static func rulerLabelWidth(fontSize: CGFloat) -> CGFloat { fontSize * 5.5 }

    /// Whether the programme began before the cell's visible start (the window start clips it), so the cell
    /// is drawn flat on its leading side to show it continues earlier.
    static func continuesBeforeWindow(programStart: Date, slotStart: Date) -> Bool {
        programStart < slotStart
    }

    /// The cell's corners: all rounded, or square on the leading side when the window clips the programme.
    static func cornerRadii(radius: CGFloat, clipsLeading: Bool) -> RectangleCornerRadii {
        RectangleCornerRadii(
            topLeading: clipsLeading ? 0 : radius, bottomLeading: clipsLeading ? 0 : radius,
            bottomTrailing: radius, topTrailing: radius)
    }
}

/// The playing indicator: three bars before the title of the playing channel's now-cell
/// (mockup `.eq`). Sizes are in em of the cell's font.
enum PrototypeGuideEqMetrics {
    static let barWidth: CGFloat = 0.17
    static let barGap: CGFloat = 0.13
    static let height: CGFloat = 0.78
    static let cornerRadius: CGFloat = 0.1
    /// The gap between the bars and the title.
    static let titleGap: CGFloat = 0.45
    static let period: TimeInterval = 1.1
    static let lowScale: CGFloat = 0.4
    /// Start offsets of the three bars, in seconds (the mockup's animation delays).
    static let delays: [TimeInterval] = [0, -0.35, -0.7]
    /// The bars at rest (reduced motion): the mockup's inline scales.
    static let restingScales: [CGFloat] = [0.55, 1, 0.4]

    /// The indicator is drawn on the playing channel's current programme only, focused or not.
    static func isShown(channelIsPlaying: Bool, phase: LiveTVProgramPhase) -> Bool {
        channelIsPlaying && phase == .onNow
    }

    /// One bar's height scale at `time`: 0.4 → 1 → 0.4 each period, eased at both ends.
    static func scale(bar: Int, at time: TimeInterval) -> CGFloat {
        let progress = ((time - delays[bar]) / period).truncatingRemainder(dividingBy: 1)
        let wave = 0.5 - 0.5 * cos(2 * .pi * progress)
        return lowScale + (1 - lowScale) * CGFloat(wave)
    }

    static func width(fontSize: CGFloat) -> CGFloat { fontSize * (barWidth * 3 + barGap * 2) }
}

/// What a programme cell draws for a reminder (remote map: cell capsule and bell). Pure, so the rules are tested without a screen.
enum PrototypeGuideReminderMark: Equatable {
    /// Nothing: plates, on-now and ended programmes and gaps never show it, and an unfocused cell with no reminder shows nothing.
    case none
    /// The focused later programme: "Remind Me" (bell outline), or "Reminder Set" (filled bell) once it has one. Falls back to the
    /// bell alone when the whole title and the label do not both fit.
    case capsule(isSet: Bool)
    /// An unfocused cell that has a reminder: the filled bell alone.
    case bell

    static func resolve(tone: PrototypeGuideTone, isFocused: Bool, isSet: Bool) -> Self {
        guard tone == .upcoming else { return .none }
        if isFocused { return .capsule(isSet: isSet) }
        return isSet ? .bell : .none
    }

    var isSet: Bool {
        switch self {
        case let .capsule(isSet): isSet
        case .bell: true
        case .none: false
        }
    }

    /// What the cell says about the reminder to VoiceOver.
    static func accessibilityValue(tone: PrototypeGuideTone, isSet: Bool) -> LocalizedStringResource? {
        guard tone == .upcoming, isSet else { return nil }
        return "Reminder set"
    }
}

/// While the guide moves its own focus card for Up/Down, the focused cell keeps its resting look underneath, so only one
/// thing on screen looks focused. The guide opens the gate once the card has arrived and the presses have paused.
@MainActor
@Observable
final class PrototypeGuideFocusGate: Equatable {
    var isDeferred = false

    nonisolated static func == (lhs: PrototypeGuideFocusGate, rhs: PrototypeGuideFocusGate) -> Bool { lhs === rhs }
}

extension EnvironmentValues {
    /// The guide list's focus gate, for the cells it hosts.
    @Entry var prototypeGuideFocusGate: PrototypeGuideFocusGate?
    /// Whether a guide cell's content draws its focused look: the button's focus unless the gate defers it. nil outside
    /// guide cells, where content follows `isFocused`.
    @Entry var prototypeGuideFocusLit: Bool?
}

extension EnvironmentValues {
    /// Pauses continuous guide animations (like playing-row EQ bars) while the guide
    /// is covered by fullscreen playback or inactive so SwiftUI doesn't burn 60fps
    /// `ViewGraphDisplayLink` cycles on hidden views.
    @Entry var prototypeGuideAnimationsPaused = false
}

/// Programme cell, drawn as Plozz's player chrome draws over video (mockup `.screen.pz`): a flat white fill (11%, finished or empty 6%) at
/// rest; focus is a solid white card with black ink and a black 10% played track, switched on instantly (no lift, no glow, no scale).
/// The title colour comes from `PrototypeGuideCellTitle`.
struct PrototypeGuideCellStyle: ButtonStyle {
    let tone: PrototypeGuideTone
    let cellWidth: CGFloat
    /// Points from the cell's leading edge to "now" (≤ 0 when not on now).
    let elapsedWidth: CGFloat
    /// The programme began before the window: the leading side is flat.
    var clipsLeading = false
    /// Touch: the tapped cell (the one the hero describes) wears the white card focus wears on tvOS.
    var selected = false
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PrototypeGuideCellBody(
            configuration: configuration, tone: tone, cellWidth: cellWidth,
            elapsedWidth: elapsedWidth, clipsLeading: clipsLeading, selected: selected, focusChanged: focusChanged)
    }
}

private struct PrototypeGuideCellBody: View {
    let configuration: ButtonStyle.Configuration
    let tone: PrototypeGuideTone
    let cellWidth: CGFloat
    let elapsedWidth: CGFloat
    let clipsLeading: Bool
    let selected: Bool
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.prototypeGuideFocusGate) private var gate

    var body: some View {
        // Only the focused cell reads the gate, so closing it re-renders that one cell.
        let lit = selected || (focused && gate?.isDeferred != true)
        let shape = UnevenRoundedRectangle(
            cornerRadii: PrototypeGuideCellMetrics.cornerRadii(
                radius: PrototypeLayout.programRadius, clipsLeading: clipsLeading && Self.flattensContinuedPrograms),
            style: .continuous)
        configuration.label
            .background {
                ZStack {
                    shape.fill(lit ? Color.white : Color.white.opacity(tone.fillOpacity))
                    if tone == .onNow, lit || Self.restingTrackOpacity > 0 {
                        Rectangle()
                            .fill(lit ? Color.black.opacity(PrototypePlayingGlass.focusedTrackOpacity)
                                : Color.white.opacity(Self.restingTrackOpacity))
                            .frame(width: PrototypeGuideCellMetrics.elapsedFillWidth(elapsed: elapsedWidth, cellWidth: cellWidth))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .clipShape(shape)
                    }
                    #if os(iOS)
                    // The touch guide's cells are these SwiftUI cells (tvOS draws its own in `PrototypeGuideGlassRows`): a resting
                    // cell's 1 pt glass edge, as there.
                    if !lit { shape.strokeBorder(.white.opacity(PrototypePlayingGlass.cellRimOpacity), lineWidth: 1) }
                    #endif
                }
            }
            .environment(\.prototypeGuideFocusLit, lit)
            .zIndex(focused ? 1 : 0)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in
                #if os(iOS)
                // Touch has no focus to lose: a tapped selection stands until another tap replaces it (as `PrototypeButtonStyle`).
                if value { focusChanged?(value) }
                #else
                focusChanged?(value)
                #endif
            }
    }

    /// tvOS flattens the leading side of a programme that began before the guide's window, its edge meeting the window's. The
    /// touch guide's window starts a few minutes before now, so that would square off nearly every programme on now: its cards
    /// keep all four corners.
    static var flattensContinuedPrograms: Bool {
        #if os(iOS)
        false
        #else
        true
        #endif
    }

    /// The aired part of a resting programme on now. tvOS draws its resting cells in UIKit and keeps the SwiftUI cell's track for
    /// focus; touch shows the wash too, as the UIKit cell does.
    private static var restingTrackOpacity: Double {
        #if os(iOS)
        PrototypePlayingGlass.restingTrackOpacity
        #else
        0
        #endif
    }
}

/// Channel plate: transparent at rest, a white 20% fill when focused (mockup `.plate.lg.f` under Plozz-like); it never scales.
struct PrototypeGuidePlateStyle: ButtonStyle {
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PrototypeGuidePlateBody(configuration: configuration, focusChanged: focusChanged)
    }
}

private struct PrototypeGuidePlateBody: View {
    let configuration: ButtonStyle.Configuration
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.prototypeGuideFocusGate) private var gate

    var body: some View {
        let lit = focused && gate?.isDeferred != true
        let shape = RoundedRectangle(cornerRadius: PrototypeLayout.rowRadius, style: .continuous)
        configuration.label
            .background {
                if lit { shape.fill(.white.opacity(PrototypePlayingGlass.focusedPlateFillOpacity)) }
            }
            .environment(\.prototypeGuideFocusLit, lit)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in
                #if os(iOS)
                // Touch has no focus to lose: a tapped selection stands until another tap replaces it (as `PrototypeButtonStyle`).
                if value { focusChanged?(value) }
                #else
                focusChanged?(value)
                #endif
            }
    }
}

/// A programme cell's title: 27 pt, medium (semibold when focused), toned by the clock.
struct PrototypeGuideCellTitle: View {
    let program: LiveTVPrototypeProgram
    let now: Date
    let cellWidth: CGFloat
    /// This channel is the one playing: its current programme carries the playing indicator.
    var channelIsPlaying = false
    /// Whether the cell offers a reminder (the glass guide wires Select on a later programme to one), and whether it has one.
    var reminder: Reminder?
    @Environment(\.isFocused) private var isFocused
    @Environment(\.prototypeGuideFocusLit) private var focusLit
    private var focused: Bool { focusLit ?? isFocused }
    @ScaledMetric(relativeTo: .subheadline) private var baseFontSize = PrototypeLayout.guideFontSize
    @Environment(\.liveTVGuideDensity) private var density

    /// Touch reads Settings → Guide density as the tvOS rows do (Dense: a smaller title on up to two lines); tvOS's SwiftUI cell
    /// keeps its one size.
    private var fontSize: CGFloat {
        #if os(iOS)
        density.cellFontSize(baseFontSize)
        #else
        baseFontSize
        #endif
    }
    private var titleLines: Int {
        #if os(iOS)
        density.titleLines
        #else
        1
        #endif
    }

    struct Reminder: Equatable {
        var isSet: Bool
    }

    /// Black on the focused white card (a finished programme's at 45%); otherwise the tone's white.
    static func ink(tone: PrototypeGuideTone, focused: Bool) -> Color {
        guard focused else { return Color.white.opacity(tone.inkOpacity) }
        return Color.black.opacity(tone == .ended ? PrototypePlayingGlass.focusedEndedInkOpacity : 1)
    }

    var body: some View {
        let tone = PrototypeGuideTone(program: program, now: now)
        let mark = reminder.map { PrototypeGuideReminderMark.resolve(tone: tone, isFocused: focused, isSet: $0.isSet) } ?? .none
        Group {
            if PrototypeGuideCellMetrics.showsTitle(cellWidth: cellWidth) {
                let ink = Self.ink(tone: tone, focused: focused)
                if mark == .none {
                    titleRow(ink: ink, truncates: true)
                } else {
                    withReminder(mark, ink: ink)
                }
            } else {
                Color.clear
            }
        }
        #if DEBUG && os(tvOS)
        .observesGuideProgramme(program)
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(program.title))
        .accessibilityValue(accessibilityValue(tone: tone))
    }

    private func accessibilityValue(tone: PrototypeGuideTone) -> Text {
        let times: Text = program.isContinuousLoop
            ? Text(verbatim: LiveTVPrototypeProgram.loopTag)
            : Text("\(program.start, format: .dateTime.hour().minute()) to \(program.end, format: .dateTime.hour().minute())")
        guard let reminder, let words = PrototypeGuideReminderMark.accessibilityValue(tone: tone, isSet: reminder.isSet) else { return times }
        return times + Text(verbatim: ", ") + Text(words)
    }

    /// The playing bars, the title and a 24/7 loop's tag. `truncates` lets the title give up its tail; otherwise it is measured whole
    /// (so `ViewThatFits` can tell whether it fits beside the reminder).
    private func titleRow(ink: Color, truncates: Bool) -> some View {
        HStack(spacing: fontSize * PrototypeGuideEqMetrics.titleGap) {
            if PrototypeGuideEqMetrics.isShown(
                channelIsPlaying: channelIsPlaying, phase: LiveTVProgramPhase(program: program, now: now)) {
                PrototypeGuideEqBars(fontSize: fontSize, ink: ink)
            }
            Text(program.title)
                .font(.system(size: fontSize, weight: focused ? .semibold : .medium))
                .foregroundStyle(ink)
                .lineLimit(truncates ? titleLines : 1)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: !truncates, vertical: false)
            if program.isContinuousLoop {
                Text(verbatim: LiveTVPrototypeProgram.loopTag)
                    .font(.system(size: fontSize * 0.8, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.7))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    /// The title with the reminder at the cell's trailing edge. The label ("Remind Me" / "Reminder Set") is kept only while the whole
    /// title and the label both fit: it is decided by measuring (`ViewThatFits`), never by a fixed width. Otherwise the bell alone
    /// stays, and the title gives up its tail last.
    @ViewBuilder
    private func withReminder(_ mark: PrototypeGuideReminderMark, ink: Color) -> some View {
        if case .capsule = mark {
            ViewThatFits(in: .horizontal) {
                reminderRow(mark, ink: ink, label: true, truncates: false)
                reminderRow(mark, ink: ink, label: false, truncates: false)
                reminderRow(mark, ink: ink, label: false, truncates: true)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                reminderRow(mark, ink: ink, label: false, truncates: false)
                reminderRow(mark, ink: ink, label: false, truncates: true)
            }
        }
    }

    private func reminderRow(_ mark: PrototypeGuideReminderMark, ink: Color, label: Bool, truncates: Bool) -> some View {
        HStack(spacing: fontSize * 0.6) {
            titleRow(ink: ink, truncates: truncates)
            Spacer(minLength: 0)
            PrototypeGuideReminderCapsule(isSet: mark.isSet, showsLabel: label, isFocused: focused, fontSize: fontSize, ink: ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The reminder at a cell's trailing edge: a bell with its label on the focused card (a quiet capsule on the white), the bell alone
/// when the title leaves no room, and just the filled bell on an unfocused cell that has one.
struct PrototypeGuideReminderCapsule: View {
    let isSet: Bool
    let showsLabel: Bool
    let isFocused: Bool
    let fontSize: CGFloat
    let ink: Color

    var body: some View {
        HStack(spacing: fontSize * 0.28) {
            Image(systemName: isSet ? "bell.fill" : "bell")
                .font(.system(size: fontSize * 0.8, weight: .semibold))
            if showsLabel {
                Text(isSet ? "Reminder Set" : "Remind Me")
                    .font(.system(size: fontSize * 0.8, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, fontSize * (showsLabel ? 0.5 : 0.3))
        .padding(.vertical, fontSize * 0.28)
        .background { if isFocused { Capsule().fill(Color.black.opacity(0.08)) } }
        .accessibilityHidden(true)
    }
}

/// The playing bars in a SwiftUI cell: the rows' Core Animation bars (`PrototypeGuideGlassEqBars`), so a playing channel's guide
/// does not re-render SwiftUI every frame as a `TimelineView` would. Static at the resting scales under Reduce Motion and while the
/// guide's animations are paused.
struct PrototypeGuideEqBars: View {
    let fontSize: CGFloat
    /// The cell's title colour.
    let ink: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prototypeGuideAnimationsPaused) private var animationsPaused

    var body: some View {
        Bars(fontSize: fontSize, ink: UIColor(ink), animates: !reduceMotion && !animationsPaused)
            .frame(width: PrototypeGuideEqMetrics.width(fontSize: fontSize), height: fontSize * PrototypeGuideEqMetrics.height)
            .accessibilityHidden(true)
    }

    private struct Bars: UIViewRepresentable {
        let fontSize: CGFloat
        let ink: UIColor
        let animates: Bool

        func makeUIView(context: Context) -> PrototypeGuideGlassEqBars { PrototypeGuideGlassEqBars() }

        func updateUIView(_ view: PrototypeGuideGlassEqBars, context: Context) {
            if view.tintColor != ink { view.tintColor = ink }
            view.configure(fontSize: fontSize, animates: animates)
        }
    }
}

// MARK: - Playing bars

/// Three bars before the playing channel's current title (mockup `.eq`). They move with a Core Animation loop that runs in
/// the render server, so they cost the main thread nothing; static at the mockup's resting scales under Reduce Motion.
final class PrototypeGuideGlassEqBars: UIView {
    private let bars = (0..<3).map { _ in CALayer() }
    private var fontSize: CGFloat = 0
    private var animates = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for bar in bars {
            bar.anchorPoint = CGPoint(x: 0.5, y: 1)
            layer.addSublayer(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = tintColor.cgColor }
        CATransaction.commit()
    }

    func configure(fontSize: CGFloat, animates: Bool) {
        guard fontSize != self.fontSize || animates != self.animates || bars[0].animation(forKey: "eq") == nil && animates else { return }
        self.fontSize = fontSize
        self.animates = animates
        stop()
        for (index, bar) in bars.enumerated() {
            if animates {
                let samples = 24
                let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
                animation.values = (0...samples).map { step in
                    PrototypeGuideEqMetrics.scale(
                        bar: index, at: PrototypeGuideEqMetrics.period * Double(step) / Double(samples))
                }
                animation.duration = PrototypeGuideEqMetrics.period
                animation.repeatCount = .infinity
                animation.calculationMode = .linear
                animation.isRemovedOnCompletion = false
                bar.add(animation, forKey: "eq")
            } else {
                bar.transform = CATransform3DMakeScale(1, PrototypeGuideEqMetrics.restingScales[index], 1)
            }
        }
        setNeedsLayout()
    }

    /// A layer leaving the window can lose its loop (a lazy stack recycling the cell): start it again on the way back.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, animates, bars[0].animation(forKey: "eq") == nil else { return }
        configure(fontSize: fontSize, animates: true)
    }

    func stop() {
        for bar in bars {
            bar.removeAnimation(forKey: "eq")
            bar.transform = CATransform3DIdentity
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = fontSize * PrototypeGuideEqMetrics.barWidth
        let gap = fontSize * PrototypeGuideEqMetrics.barGap
        let height = bounds.height
        for (index, bar) in bars.enumerated() {
            let transform = bar.transform
            bar.transform = CATransform3DIdentity
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            bar.position = CGPoint(x: CGFloat(index) * (width + gap) + width / 2, y: height)
            bar.cornerRadius = fontSize * PrototypeGuideEqMetrics.cornerRadius
            bar.transform = transform
        }
        CATransaction.commit()
    }
}

#if os(tvOS) || os(iOS)
/// The channel's name with the 4K word hung outside the text's top-right corner, as in the mockup: the text is at most `maxWidth`
/// wide and keeps its own size, so the word never covers a glyph. The first subview is the text, the optional second the badge.
struct PrototypeNameWithBadge: Layout {
    let maxWidth: CGFloat
    /// How far the word rises above the text's top edge.
    let badgeRise: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        return text.sizeThatFits(ProposedViewSize(width: min(maxWidth, proposal.width ?? maxWidth), height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        text.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        guard subviews.count > 1 else { return }
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.minY - badgeRise), anchor: .topLeading, proposal: .unspecified)
    }
}

/// The channel plate: the number when numbers are shown, then the logo (or the name when there is none).
struct PrototypeGuidePlateContent: View {
    let channel: LiveTVPrototypeChannel
    let size: CGSize
    @Environment(\.isFocused) private var isFocused
    @Environment(\.prototypeGuideFocusLit) private var focusLit
    private var focused: Bool { focusLit ?? isFocused }
    /// The model the logo is read from, so the plate redraws when a match or a measured guide icon arrives.
    @Environment(LiveTVPrototypeModel.self) private var logoModel: LiveTVPrototypeModel?
    @Environment(\.liveTVGuideStationMarks) private var stationMarks

    private var scale: CGFloat { size.height / 82 }

    var body: some View {
        logoZone
        .padding(.leading, PrototypeLayout.plateLeadingInset * scale)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The name mark's size: the mockup's 19 pt, set a little larger so a missing logo still reads at a distance.
    static let nameFontSize: CGFloat = 21

    /// The channel's name as the mark, per the mockup's `.lfb`: `nameFontSize` semibold, 1.14 line height, centred, two lines,
    /// 88% white. The text gives up the 4K word's room (2.5 badge font sizes); the word hangs at its top-right corner.
    /// A long word shrinks (down to 70%) rather than breaking mid-word; "/" offers a break point.
    private func nameMark(width: CGFloat) -> some View {
        let badge = channel.guideQualityBadgeText()
        let badgeFont = Self.badgeFontSize * scale
        return PrototypeNameWithBadge(maxWidth: Self.nameMaxWidth(zoneWidth: width, hasBadge: badge != nil, badgeRoom: (badgeFont * 2.5).rounded()),
                                      badgeRise: badgeFont * 1.34 * 0.22) {
            Text(Self.breakableName(channel.name))
                .font(.system(size: Self.nameFontSize * scale, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .multilineTextAlignment(.center)
                .lineSpacing(-1 * scale)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if let badge { QualityBadge(text: badge, fontSize: badgeFont) }
        }
    }

    /// Whether the plate draws the channel's name: the channel has no displayable logo (a provider logo never is).
    /// `logoURL` is what the plate would draw (`LiveTVPrototypeModel.effectiveLogoURL(for:)`).
    static func drawsNameAsMark(_ channel: LiveTVPrototypeChannel, logoURL: URL?) -> Bool {
        logoURL == nil && channel.source != .plozz
    }

    /// The 4K badge's type size in the 1080p reference cell: 15, the detail hero's resolution badge at its own size.
    static let badgeFontSize: CGFloat = 15

    /// The widest the name may be: the zone, less a few points either side and the 4K word's room when it is drawn.
    static func nameMaxWidth(zoneWidth: CGFloat, hasBadge: Bool, badgeRoom: CGFloat) -> CGFloat {
        max(1, zoneWidth - 8 - (hasBadge ? badgeRoom : 0))
    }

    /// The name with a zero-width break opportunity after each "/", so "A/B" can wrap there instead of mid-word.
    static func breakableName(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "/\u{200B}")
    }

    /// The guide draws logos this much larger than CoreUI's reference box (164 × 52 in a 252 × 82 cell): the logo's cell is
    /// scaled by it, centred on the row. Most logos are narrower than the box's shape and fill its height, so they grow by all of
    /// it; a very wide one stops at the zone's width.
    static let logoScale: CGFloat = 1.12

    /// The width of the reference cell the logo draws in: the 252 pt cell scaled by `logoScale`, narrowed only when the zone is
    /// narrower than its logo box (channel numbers shown in the narrowed column), so a wide logo never runs into the number.
    static func logoReferenceWidth(zoneWidth: CGFloat, scale: CGFloat) -> CGFloat {
        // CoreUI's `ChannelLogoExtraction.GuideGeometry` reference cell (252 × 82) and logo box (164 × 52).
        let reference = 252 * logoScale * scale
        let box = 164 * logoScale * scale
        return reference * min(1, zoneWidth / box)
    }

    /// The height of the cell the logo draws in, for a row `rowHeight` tall: taller than the row, centred on it.
    static func logoCellHeight(rowHeight: CGFloat) -> CGFloat { rowHeight * logoScale }

    /// The remaining width, less the trailing inset; the logo is centred in it.
    private var logoZone: some View {
        let zoneWidth = max(
            1, size.width - (PrototypeLayout.plateLeadingInset + PrototypeLayout.plateLogoTrailingInset) * scale)
        let synced = stationMarks.read(channel)
        return Group {
            if synced == .name
                || (synced == .unsynced
                    && Self.drawsNameAsMark(channel, logoURL: logoModel?.effectiveLogoURL(for: channel) ?? channel.displayedLogoURL)) {
                nameMark(width: zoneWidth)
            } else {
                // The logo draws itself in a 252 × 82 reference cell; it is
                // centred in the zone, which sits left of that cell's centre.
                PrototypeStationMark(
                    channel: channel,
                    plateSize: CGSize(
                        width: Self.logoReferenceWidth(zoneWidth: zoneWidth, scale: scale),
                        height: Self.logoCellHeight(rowHeight: size.height)),
                    cornerRadius: PrototypeLayout.rowRadius, usesBareLogo: true,
                    qualityBadge: channel.guideQualityBadgeText(), usesSyncedMarks: true)
                    .fixedSize()
            }
        }
        .frame(width: zoneWidth, height: size.height)
        #if DEBUG
        .observesGuidePlate(channel)
        #endif
    }
}
#endif

extension View {
    /// Programme slots clip to the row, except on tvOS where a focused cell grows past it.
    @ViewBuilder
    func programSlotClip() -> some View {
        #if os(tvOS)
        self
        #else
        clipped()
        #endif
    }

    /// The standard guide context menu, unless the presentation owner replaces it.
    @ViewBuilder
    func optionalContextMenu<Menu: View>(
        isAttached: Bool, @ViewBuilder content menu: () -> Menu
    ) -> some View {
        if isAttached { contextMenu { menu() } } else { self }
    }
}

#if os(tvOS)
extension View {
    /// Reports a held Select with the view's screen frame. `consumed` is set so
    /// the release that follows isn't also taken as a tap; it clears on its own
    /// if no release reaches the button.
    @ViewBuilder
    func holdsForPresentation(_ hold: ((CGRect) -> Void)?, consumed: Binding<Bool>) -> some View {
        if let hold {
            modifier(PrototypeGuideHold(hold: hold, consumed: consumed))
        } else {
            self
        }
    }
}

private struct PrototypeGuideHold: ViewModifier {
    /// Held Select, in seconds.
    static let duration = 0.45
    private static let consumedLifetime: Duration = .seconds(1)
    private final class FrameBox { var frame = CGRect.zero }

    let hold: (CGRect) -> Void
    @Binding var consumed: Bool
    @State private var box = FrameBox()

    func body(content: Content) -> some View {
        content
            // Written into a plain box: scrolling must not re-render every cell.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { [box] in box.frame = $0 }
            .simultaneousGesture(LongPressGesture(minimumDuration: Self.duration).onEnded { _ in
                consumed = true
                hold(box.frame)
                Task { @MainActor in
                    try? await Task.sleep(for: Self.consumedLifetime)
                    consumed = false
                }
            })
    }
}
#endif
#endif

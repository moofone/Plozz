#if os(tvOS)
import CoreUI
import SwiftUI
import UIKit

/// The guide's time ruler on tvOS, drawn by UIKit and moved by the timeline itself.
///
/// The guide's rows move on a Core Animation ease-out when Left/Right pages the timeline. The SwiftUI ruler followed by
/// re-rendering on every offset change, so each page move ran a SwiftUI graph update (and animated the offset on the main
/// thread) in the press's frame, on top of the rows' own layout, which dropped a frame. This ruler takes the timeline's
/// moves directly (`PrototypeTimelineScroll.offsetChanged`) and animates them on the rows' curve and duration, in the
/// same transaction, so a press costs SwiftUI nothing. SwiftUI only configures it (times, width, the resting offset the
/// labels are built around), which happens when the browser renders anyway: at rest.
struct PrototypeGuideRuler: View {
    let timeline: PrototypeTimelineScroll
    let start: Date
    let now: Date
    let width: CGFloat
    /// The committed (resting) offset: labels are built a screen before and two after it.
    let tickAnchor: CGFloat
    let span: TimeInterval
    var isLoading = false
    @Environment(\.themePalette) private var palette
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.prototypeGuideSheetPlan) private var sheetPlan
    @Environment(\.layoutDirection) private var direction
    @Environment(\.liveTVRulerShowsLeadingTime) private var showsLeadingTime
    @ScaledMetric(relativeTo: .caption) private var scaledHeight: CGFloat = PrototypeLayout.rulerHeight

    var body: some View {
        PrototypeGuideRulerRepresentable(
            timeline: timeline,
            configuration: .init(
                start: start, now: now, width: width, tickAnchor: tickAnchor, span: span,
                viewportSeconds: PrototypeLayout.viewportSeconds(for: width),
                stationWidth: PrototypeLayout.stationWidth(for: width), columnGap: PrototypeLayout.columnGap,
                fontSize: PrototypeLayout.rulerFontSize, showsDay: !isLoading, showsLeadingLabel: showsLeadingTime,
                isRTL: direction == .rightToLeft, calendar: calendar, locale: locale, timeZone: timeZone,
                dayInk: UIColor(palette.primaryText), dayFill: UIColor(palette.cardOpaqueSurface)))
            .frame(height: sheetPlan?.rulerHeight ?? scaledHeight)
    }
}

private struct PrototypeGuideRulerRepresentable: UIViewRepresentable {
    let timeline: PrototypeTimelineScroll
    let configuration: PrototypeGuideRulerView.Configuration

    func makeUIView(context: Context) -> PrototypeGuideRulerView {
        let view = PrototypeGuideRulerView(offset: timeline.untrackedOffset)
        follow(timeline, with: view)
        return view
    }

    func updateUIView(_ view: PrototypeGuideRulerView, context: Context) {
        follow(timeline, with: view)
        view.configure(configuration)
    }

    static func dismantleUIView(_ view: PrototypeGuideRulerView, coordinator: ()) {
        view.stopFollowing()
    }

    private func follow(_ timeline: PrototypeTimelineScroll, with view: PrototypeGuideRulerView) {
        guard view.timeline !== timeline else { return }
        view.stopFollowing()
        view.timeline = timeline
        timeline.offsetChanged = { [weak view] offset, animated in view?.move(to: offset, animated: animated) }
        view.move(to: timeline.untrackedOffset, animated: false)
    }
}

/// Half-hour time labels over the guide's timeline, a soft leading edge once the guide has paged, and the day of the
/// visible time when it isn't today. Mirrors `PrototypeTimeRuler`'s tvOS look.
final class PrototypeGuideRulerView: UIView {
    struct Configuration: Equatable {
        var start: Date
        var now: Date
        var width: CGFloat
        var tickAnchor: CGFloat
        var span: TimeInterval
        var viewportSeconds: TimeInterval
        var stationWidth: CGFloat
        var columnGap: CGFloat
        var fontSize: CGFloat
        var showsDay: Bool
        /// The label at the timeline's leading edge is drawn; otherwise it is left out where the Smart Guide's name sits.
        var showsLeadingLabel = false
        var isRTL: Bool
        var calendar: Calendar
        var locale: Locale
        var timeZone: TimeZone
        var dayInk: UIColor
        var dayFill: UIColor

        /// What the labels' text depends on.
        fileprivate var textKey: [AnyHashable] { [start, calendar, locale, timeZone, fontSize] }
    }

    /// The rows' timeline move: `GuideCollectionView`'s 100 ms ease-out.
    static let moveDuration: TimeInterval = 0.1

    weak var timeline: PrototypeTimelineScroll?
    private var configuration: Configuration?
    private let area = UIView()
    private let plane = UIView()
    private var labels: [Int: UILabel] = [:]
    private var pool: [UILabel] = []
    private let dayPill = UIView()
    private let dayLabel = UILabel()
    private var shownDay: Date?
    private var offset: CGFloat
    private var animator: UIViewPropertyAnimator?
    private let maskRoot = CALayer()
    private let maskSolid = CALayer()
    private let maskRamp = CAGradientLayer()
    private var fadesLeading: Bool?
    private var laidOutSize: CGSize = .zero
    /// The current time: a small triangle at the ruler's foot, pointing down at the rows. It lives on the plane, so
    /// timeline moves carry it with the labels at no extra cost; only a new minute or layout places it again.
    private let nowMarker = CAShapeLayer()

    init(offset: CGFloat) {
        self.offset = offset
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        area.clipsToBounds = true
        addSubview(area)
        area.addSubview(plane)
        nowMarker.fillColor = UIColor.white.cgColor
        nowMarker.shadowColor = UIColor.black.cgColor
        nowMarker.shadowOpacity = 0.5
        nowMarker.shadowRadius = 1.5
        nowMarker.shadowOffset = CGSize(width: 0, height: 1)
        nowMarker.actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "hidden": NSNull()]
        plane.layer.addSublayer(nowMarker)
        maskSolid.backgroundColor = UIColor.white.cgColor
        maskRamp.startPoint = CGPoint(x: 0, y: 0.5)
        maskRamp.endPoint = CGPoint(x: 1, y: 0.5)
        maskRoot.addSublayer(maskSolid)
        maskRoot.addSublayer(maskRamp)
        area.layer.mask = maskRoot
        dayPill.isHidden = true
        dayLabel.textAlignment = .center
        dayPill.addSubview(dayLabel)
        addSubview(dayPill)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func stopFollowing() {
        timeline?.offsetChanged = nil
        timeline = nil
    }

    // MARK: Geometry

    private var areaWidth: CGFloat {
        guard let configuration else { return 0 }
        return max(0, bounds.width - configuration.stationWidth - configuration.columnGap)
    }

    private var tickWidth: CGFloat {
        guard let configuration, configuration.viewportSeconds > 0 else { return 0 }
        return areaWidth * 1_800 / CGFloat(configuration.viewportSeconds)
    }

    private var contentWidth: CGFloat {
        guard let configuration else { return 0 }
        return tickWidth * CGFloat(configuration.span / 1_800)
    }

    private var maximumOffset: CGFloat { max(0, contentWidth - areaWidth) }

    /// Ticks a screen before the anchor to two after it, and the live offset's own screen.
    private func ticks(around anchorOffset: CGFloat, live: CGFloat) -> Range<Int> {
        guard let configuration, tickWidth > 0 else { return 0..<0 }
        let count = Int(configuration.span / 1_800)
        guard count > 0 else { return 0..<0 }
        let perScreen = Int(ceil(configuration.viewportSeconds / 1_800))
        let anchor = Int(max(0, anchorOffset) / tickWidth)
        let current = Int(max(0, live) / tickWidth)
        let lower = min(count, max(0, min(anchor - perScreen, current)))
        return lower..<min(count, max(lower, anchor + perScreen * 2 + 1, current + perScreen + 1))
    }

    // MARK: Configuration

    func configure(_ next: Configuration) {
        let previous = configuration
        guard next != previous else { return }
        configuration = next
        if previous?.textKey != next.textKey {
            for (tick, label) in labels { label.text = text(for: tick, in: next) }
        }
        if previous?.dayInk != next.dayInk || previous?.dayFill != next.dayFill || previous?.fontSize != next.fontSize {
            dayLabel.textColor = next.dayInk
            dayPill.backgroundColor = next.dayFill
            let caption = UIFont.preferredFont(forTextStyle: .caption1)
            dayLabel.font = .systemFont(ofSize: caption.pointSize, weight: .semibold)
            shownDay = nil
        }
        layoutAll()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize else { return }
        layoutAll()
    }

    /// Places everything at the current offset, unanimated. While a move is running its target is already set, and
    /// only the label set and the areas are brought up to date.
    private func layoutAll() {
        guard let configuration, bounds.width > 0 else { return }
        laidOutSize = bounds.size
        UIView.performWithoutAnimation {
            let w = areaWidth
            let x = configuration.isRTL ? 0 : configuration.stationWidth + configuration.columnGap
            area.frame = CGRect(x: x, y: 0, width: w, height: bounds.height)
            syncLabels(range: ticks(around: configuration.tickAnchor, live: offset), removing: animator == nil)
            if animator == nil { place(at: offset) } else { placeNew(at: offset) }
        }
        placeNowMarker()
        updateFade(animated: false)
        updateDay()
    }

    // MARK: Motion

    /// Follows the timeline: on the rows' curve when `animated` (a page move), else at once (jumps, touch, Reduce Motion).
    func move(to value: CGFloat, animated: Bool) {
        if let running = animator {
            // A new press retargets from where the move has reached, as the rows do.
            animator = nil
            running.stopAnimation(false)
            running.finishAnimation(at: .current)
        }
        let from = presentedOffset
        offset = value
        guard let configuration, bounds.width > 0 else { return }
        UIView.performWithoutAnimation {
            // Labels the move brings in are built at the starting position, so they travel with the rest.
            let added = syncLabels(range: ticks(around: configuration.tickAnchor, live: value), removing: false)
            for tick in added { if let label = labels[tick] { position(label, tick: tick, offset: from) } }
        }
        let moves = animated && window != nil && abs(value - from) > 0.5 && !UIAccessibility.isReduceMotionEnabled
        if moves {
            let next = UIViewPropertyAnimator(duration: Self.moveDuration, curve: .easeOut) { [self] in place(at: value) }
            next.addCompletion { [weak self, weak next] _ in
                guard let self, self.animator === next else { return }
                self.animator = nil
            }
            animator = next
            next.startAnimation()
        } else {
            UIView.performWithoutAnimation { place(at: value) }
        }
        updateFade(animated: moves)
        updateDay()
    }

    /// The offset the plane shows now (mid-move, where the move has reached).
    private var presentedOffset: CGFloat {
        guard configuration != nil else { return offset }
        let x = plane.frame.minX
        return configuration?.isRTL == true ? x - (areaWidth - contentWidth) : -x
    }

    private func place(at value: CGFloat) {
        guard let configuration else { return }
        let w = contentWidth
        let x = configuration.isRTL ? areaWidth - w + value : -value
        plane.frame = CGRect(x: x, y: 0, width: w, height: bounds.height)
        for (tick, label) in labels { position(label, tick: tick, offset: value) }
    }

    /// During a move, positions only labels added since it began (the rest are animating to their targets).
    private func placeNew(at value: CGFloat) {
        for (tick, label) in labels where label.frame.isEmpty { position(label, tick: tick, offset: value) }
    }

    private func position(_ label: UILabel, tick: Int, offset value: CGFloat) {
        guard let configuration else { return }
        let tw = tickWidth
        let lead = PrototypeGuideCellMetrics.rulerLabelLead(
            offset: value, tickX: CGFloat(tick) * tw, tickWidth: tw,
            labelWidth: PrototypeGuideCellMetrics.rulerLabelWidth(fontSize: configuration.fontSize))
        let inset = PrototypeLayout.rulerLabelInset + (lead ?? 0)
        let cellX = configuration.isRTL ? contentWidth - CGFloat(tick + 1) * tw : CGFloat(tick) * tw
        let labelX = configuration.isRTL ? cellX : cellX + inset
        label.frame = CGRect(x: labelX, y: 0, width: max(1, tw - inset), height: bounds.height)
        let isLeading = PrototypeGuideCellMetrics.isLeadingRulerLabel(offset: value, tickX: CGFloat(tick) * tw, tickWidth: tw)
        label.alpha = lead == nil || (isLeading && !configuration.showsLeadingLabel) ? 0 : 1
    }

    // MARK: Now

    private func placeNowMarker() {
        guard let configuration, tickWidth > 0, configuration.span > 0 else { nowMarker.isHidden = true; return }
        let seconds = configuration.now.timeIntervalSince(configuration.start)
        guard seconds >= 0, seconds <= configuration.span else { nowMarker.isHidden = true; return }
        let size = PrototypeGuideCellMetrics.nowMarkerSize(fontSize: configuration.fontSize)
        let along = CGFloat(seconds / 1_800) * tickWidth
        let x = configuration.isRTL ? contentWidth - along : along
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if nowMarker.bounds.size != size {
            let path = UIBezierPath()
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: size.width, y: 0))
            path.addLine(to: CGPoint(x: size.width / 2, y: size.height))
            path.close()
            nowMarker.bounds = CGRect(origin: .zero, size: size)
            nowMarker.path = path.cgPath
            nowMarker.shadowPath = path.cgPath
        }
        nowMarker.position = CGPoint(x: x, y: bounds.height - size.height / 2)
        nowMarker.isHidden = false
        CATransaction.commit()
    }

    // MARK: Labels

    /// Brings the built labels to `range` (keeping the ones outside it unless `removing`). Returns the ticks added.
    @discardableResult
    private func syncLabels(range: Range<Int>, removing: Bool) -> [Int] {
        guard let configuration else { return [] }
        if removing {
            for (tick, label) in labels where !range.contains(tick) {
                labels[tick] = nil
                label.isHidden = true
                pool.append(label)
            }
        }
        var added: [Int] = []
        for tick in range where labels[tick] == nil {
            let label = pool.popLast() ?? makeLabel()
            label.isHidden = false
            label.frame = .zero
            label.font = .monospacedDigitSystemFont(ofSize: configuration.fontSize, weight: .medium)
            label.textAlignment = configuration.isRTL ? .right : .left
            label.text = text(for: tick, in: configuration)
            labels[tick] = label
            added.append(tick)
        }
        return added
    }

    private func makeLabel() -> UILabel {
        let label = UILabel()
        label.textColor = UIColor.white.withAlphaComponent(PrototypePlayingGlass.rulerInkOpacity)
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        label.lineBreakMode = .byTruncatingTail
        plane.addSubview(label)
        return label
    }

    private func text(for tick: Int, in configuration: Configuration) -> String {
        let time = configuration.start.addingTimeInterval(TimeInterval(tick * 1_800))
        // Midnight carries the new day's name.
        var style = configuration.calendar.startOfDay(for: time) == time
            ? Date.FormatStyle.dateTime.weekday(.abbreviated).hour().minute()
            : Date.FormatStyle.dateTime.hour().minute()
        style.locale = configuration.locale
        style.calendar = configuration.calendar
        style.timeZone = configuration.timeZone
        return time.formatted(style)
    }

    // MARK: Edge fade and day

    /// The first time label softens with the rows once the guide has paged (the rows' leading soft edge, same ramp).
    private func updateFade(animated: Bool) {
        let fade = PrototypeGuideEdgeFade(logicalOffset: offset, maximumOffset: maximumOffset).rulerStrengths.leading > 0
        let ramp = min(PrototypeGuideEdgeFade.rampWidth, area.bounds.width / 2)
        let isRTL = configuration?.isRTL == true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskRoot.frame = area.bounds
        maskRamp.frame = CGRect(x: isRTL ? area.bounds.width - ramp : 0, y: 0, width: ramp, height: area.bounds.height)
        maskSolid.frame = CGRect(x: isRTL ? 0 : ramp, y: 0, width: max(0, area.bounds.width - ramp),
                                 height: area.bounds.height)
        CATransaction.commit()
        guard fade != fadesLeading else { return }
        fadesLeading = fade
        let alphas = PrototypeGuideEdgeFade.rampAlphas(strength: fade ? 1 : 0)
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(Self.moveDuration) } else { CATransaction.setDisableActions(true) }
        maskRamp.colors = (isRTL ? alphas.reversed() : alphas).map { UIColor(white: 1, alpha: $0).cgColor }
        CATransaction.commit()
    }

    /// Once browsing leaves today, the visible time's day stays pinned at the start of the ruler.
    private func updateDay() {
        guard let configuration, configuration.showsDay, configuration.viewportSeconds > 0, areaWidth > 0 else {
            dayPill.isHidden = true
            shownDay = nil
            return
        }
        let seconds = TimeInterval(offset / areaWidth) * configuration.viewportSeconds
        let leading = configuration.start.addingTimeInterval(seconds.isFinite ? seconds : 0)
        guard !configuration.calendar.isDate(leading, inSameDayAs: configuration.now) else {
            dayPill.isHidden = true
            shownDay = nil
            return
        }
        let day = configuration.calendar.startOfDay(for: leading)
        if day != shownDay {
            shownDay = day
            var style = Date.FormatStyle.dateTime.weekday(.wide)
            style.locale = configuration.locale
            style.calendar = configuration.calendar
            style.timeZone = configuration.timeZone
            dayLabel.text = leading.formatted(style)
        }
        UIView.performWithoutAnimation {
            let inset = PrototypeLayout.rowInset
            let size = dayLabel.sizeThatFits(CGSize(width: area.frame.width, height: bounds.height))
            let w = min(area.frame.width, ceil(size.width) + inset * 2)
            let x = configuration.isRTL ? area.frame.maxX - w : area.frame.minX
            dayPill.frame = CGRect(x: x, y: 0, width: w, height: bounds.height)
            dayPill.layer.cornerRadius = bounds.height / 2
            dayLabel.frame = dayPill.bounds.insetBy(dx: inset, dy: 0)
            dayPill.isHidden = false
        }
    }
}
#endif

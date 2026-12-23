#if os(tvOS)
#if os(tvOS) || os(iOS)
import CoreUI
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit

@MainActor
final class PrototypeGuideScrollController {
    fileprivate weak var collection: UICollectionView?
    fileprivate var indices: [LiveTVGuideRowID: Int] = [:]
    fileprivate var jump: ((CGFloat, Bool) -> Void)?
    var firstVisibleRow: (() -> LiveTVGuideRowID?)?
    fileprivate var focusRequest: ((LiveTVGuideFocusTarget) -> Void)?

    /// Moves UIKit focus to `target` in the glass rows, scrolling its row into view first. A target that isn't drawn yet
    /// is retried when its row or programme appears.
    func focus(_ target: LiveTVGuideFocusTarget) { focusRequest?(target) }
    /// Programmatic scroll requests made through this controller; opening or restoring a position must make none.
    private(set) var scrollCommandCount = 0
    /// The same count across every list, for a caller that cannot reach this list's controller.
    private(set) static var totalScrollCommandCount = 0

    /// Unanimated and silent (no echo to `timelineDidScroll`). Update the ruler
    /// and supply the span before requesting a jump. The offset is leading-relative. `animated` is the same ~100 ms
    /// system shift the guide's own moves use (none under Reduce Motion).
    func jump(toTimelineOffset offset: CGFloat, animated: Bool = false) { jump?(offset, animated) }

    /// Whether any part of the row is on screen now. It reads layout geometry only and does not lay the list out.
    func isVisible(_ row: LiveTVGuideRowID) -> Bool {
        guard let collection, let index = indices[row],
              let frame = collection.collectionViewLayout.layoutAttributesForItem(
                at: IndexPath(item: index, section: 0))?.frame else { return false }
        return frame.intersects(collection.bounds)
    }

    /// A reused host can be on screen without another SwiftUI onAppear.
    func hasVisibleCell(_ row: LiveTVGuideRowID, layingOut: Bool = false) -> Bool {
        guard let collection, let index = indices[row], let window = collection.window else { return false }
        if layingOut { collection.layoutIfNeeded() }
        let path = IndexPath(item: index, section: 0)
        guard let cell = collection.cellForItem(at: path) else { return false }
        return cell.window === window && cell.frame.intersects(collection.bounds)
    }

    func scrollTo(_ row: LiveTVGuideRowID, anchor: UnitPoint) {
        guard let collection, let index = indices[row] else { return }
        scrollCommandCount += 1
        Self.totalScrollCommandCount += 1
        collection.layoutIfNeeded()
        guard let frame = collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        let proposed = anchor == .top ? frame.minY : frame.midY - collection.bounds.height / 2
        let maxY = max(0, collection.contentSize.height - collection.bounds.height)
        collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: min(maxY, max(0, proposed))), animated: false)
    }
}

/// Where the list is first drawn: the row whose top the viewport started inside, and how far below that row's top it sat.
struct PrototypeGuideListViewport: Equatable {
    let row: LiveTVGuideRowID
    let relativeOffset: CGFloat
}

/// Physical collection coordinates are always LTR; public offsets are logical timeline points.
struct PrototypeGuideHorizontalGeometry: Equatable {
    let width: CGFloat
    let pinnedWidth: CGFloat
    let timelineWidth: CGFloat
    let isRTL: Bool

    var viewport: CGFloat { max(0, width - pinnedWidth) }
    var contentWidth: CGFloat { pinnedWidth + max(viewport, timelineWidth) }
    var maximumOffset: CGFloat { max(0, contentWidth - width) }

    func clamped(_ offset: CGFloat) -> CGFloat {
        min(maximumOffset, max(0, offset.isFinite ? offset : 0))
    }

    func physical(_ logical: CGFloat) -> CGFloat { isRTL ? maximumOffset - clamped(logical) : clamped(logical) }
    func logical(_ physical: CGFloat) -> CGFloat { clamped(isRTL ? maximumOffset - physical : physical) }

    func timelineRange(of frame: CGRect) -> ClosedRange<CGFloat> {
        if isRTL {
            return (contentWidth - pinnedWidth - frame.maxX)...(contentWidth - pinnedWidth - frame.minX)
        }
        return (frame.minX - pinnedWidth)...(frame.maxX - pinnedWidth)
    }

    /// Hide programmes behind the station. The collection itself clips the far edge. Focus sees this clip, so it must
    /// not end at the window: programmes beyond it stay reachable for the focus engine.
    func scrollingClip(at x: CGFloat) -> CGRect {
        let origin = isRTL ? 0 : x + pinnedWidth
        let end = isRTL ? x + width - pinnedWidth : contentWidth
        return CGRect(x: origin, y: 0, width: max(0, end - origin), height: 0)
    }

    func oversizedStep(for range: ClosedRange<CGFloat>, at offset: CGFloat, forward: Bool) -> CGFloat? {
        guard viewport > 0, range.upperBound - range.lowerBound > viewport else { return nil }
        let edge = forward ? range.upperBound - viewport : range.lowerBound
        let target = clamped(forward ? min(offset + viewport, edge) : max(offset - viewport, edge))
        return (forward ? target - offset : offset - target) > 1 ? target : nil
    }

    func reveal(_ range: ClosedRange<CGFloat>, at offset: CGFloat, forward: Bool,
                leavingViewportSizedItem: Bool = false) -> CGFloat {
        let leading = range.lowerBound
        let trailing = range.upperBound - viewport
        let near = forward ? leading : trailing
        let far = forward ? trailing : leading
        if trailing > leading {
            // If the old and new viewports together cover the whole card,
            // enter at the far edge instead of requiring a redundant page.
            let nearIsVisible = forward ? leading >= offset && leading <= offset + viewport
                                        : range.upperBound >= offset && range.upperBound <= offset + viewport
            let farIsReachable = abs(far - offset) <= viewport
            return boundedStep(from: offset, toward: nearIsVisible && farIsReachable ? far : near, forward: forward)
        }
        // Keep visible neighbours on screen for reversal. After moving off a
        // card that filled the viewport, look ahead from the entering edge.
        let intersectsViewport = leading < offset + viewport && range.upperBound > offset
        return boundedStep(from: offset, toward: leavingViewportSizedItem && !intersectsViewport ? near : far,
                           forward: forward)
    }

    func boundedStep(from offset: CGFloat, toward target: CGFloat, forward: Bool) -> CGFloat {
        clamped(forward ? min(offset + viewport, max(offset, target)) : max(offset - viewport, min(offset, target)))
    }
}

/// The layout computes only requested rows, even when the catalog is very large.
@MainActor
final class PrototypeGuideCollectionLayout: UICollectionViewLayout {
    private var rowCount = 0
    private var rowHeight: CGFloat = PrototypeLayout.rowHeight + PrototypeLayout.rowGap
    private var sectionHeight: CGFloat = 0
    /// The gap that ends each row's pitch. The last row has none under it, so the content ends at its bottom edge and the
    /// furthest the list can scroll is a whole number of rows (not a gap past one), however focus scrolls to the end.
    private var trailingGap: CGFloat = PrototypeLayout.rowGap
    /// Where the first row starts: the lead-in above it, which the end gap never exceeds (see `PrototypeLayout.guideLead`).
    private(set) var lead: CGFloat = PrototypeLayout.guideLead
    private var sectionStarts: [Int] = []
    private(set) var timelineWidth: CGFloat = 0
    private(set) var pinnedWidth: CGFloat = 0
    private(set) var isRTL = false

    /// Row index whose cell started an active vertical arrow hold. Keeping its layout attributes present
    /// while the key is held prevents `UICollectionView` from detaching the press's originating cell
    /// from the responder chain (which otherwise causes UIKit to cancel the held arrow press after ~10 rows).
    var pinnedPressIndex: Int? {
        didSet {
            if oldValue != pinnedPressIndex { invalidateLayout() }
        }
    }

    /// The focused row's index while a held Up/Down glides the list past it: its cell stays, so tvOS doesn't move
    /// focus row by row to keep it on screen. Focus lands on the held row once the list stops.
    var pinnedFocusIndex: Int? {
        didSet {
            if oldValue != pinnedFocusIndex { invalidateLayout() }
        }
    }

    var horizontal: PrototypeGuideHorizontalGeometry {
        let width = collectionView?.bounds.width ?? 0
        return PrototypeGuideHorizontalGeometry(
            width: width, pinnedWidth: min(width, pinnedWidth), timelineWidth: timelineWidth, isRTL: isRTL)
    }

    final class RowAttributes: UICollectionViewLayoutAttributes {
        // NSObject equality is nonisolated; UIKit builds and uses these attributes on the main actor.
        nonisolated(unsafe) var physicalOffset: CGFloat = 0
        nonisolated(unsafe) var horizontal = PrototypeGuideHorizontalGeometry(width: 0, pinnedWidth: 0, timelineWidth: 0, isRTL: false)

        override func copy(with zone: NSZone? = nil) -> Any {
            let copied = super.copy(with: zone)
            if let copy = copied as? RowAttributes {
                copy.physicalOffset = physicalOffset
                copy.horizontal = horizontal
            }
            return copied
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? RowAttributes else { return false }
            return physicalOffset == other.physicalOffset && horizontal == other.horizontal && super.isEqual(other)
        }
    }

    override class var layoutAttributesClass: AnyClass { RowAttributes.self }
    override var flipsHorizontallyInOppositeLayoutDirection: Bool { false }

    func update(rowCount: Int, rowHeight: CGFloat, sectionHeight: CGFloat, sectionStarts: [Int],
                timelineWidth: CGFloat = 0, pinnedWidth: CGFloat = 0, isRTL: Bool = false,
                trailingGap: CGFloat = PrototypeLayout.rowGap) {
        guard self.rowCount != rowCount || self.rowHeight != rowHeight || self.trailingGap != trailingGap
                || self.sectionHeight != sectionHeight || self.sectionStarts != sectionStarts
                || self.timelineWidth != timelineWidth || self.pinnedWidth != pinnedWidth || self.isRTL != isRTL else { return }
        self.rowCount = rowCount
        self.rowHeight = rowHeight
        self.trailingGap = trailingGap
        lead = min(PrototypeLayout.smallGap, trailingGap)
        self.sectionHeight = sectionHeight
        self.sectionStarts = sectionStarts
        self.timelineWidth = timelineWidth
        self.pinnedWidth = pinnedWidth
        self.isRTL = isRTL
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: horizontal.contentWidth, height: lead + CGFloat(rowCount) * rowHeight
                + CGFloat(sectionStarts.count) * sectionHeight - (rowCount > 0 ? min(trailingGap, rowHeight) : 0))
    }

    /// Where a settled vertical scroll should rest: on a row edge, with the top row where the first row sits (after the
    /// lead-in), so no row shows cut under the ruler (mockup: scrolling stops on an edge). Of the two edges either side
    /// of `y`, the nearer one that keeps `focus` whole in a `height`-tall list; nil when neither does.
    func verticalStop(for y: CGFloat, height: CGFloat, keeping focus: CGRect) -> CGFloat? {
        let lead = self.lead
        let maxY = max(0, collectionViewContentSize.height - height)
        guard rowCount > 0, height > 0, y.isFinite else { return nil }
        guard let index = rowIndex(atY: min(max(0, y), maxY) + lead) else { return nil }
        let lower = min(maxY, max(0, frame(at: index).minY - lead))
        let upper = index + 1 < rowCount ? min(maxY, frame(at: index + 1).minY - lead) : maxY
        return [lower, upper].sorted { abs($0 - y) < abs($1 - y) }
            .first { focus.minY >= $0 - 0.5 && focus.maxY <= $0 + height + 0.5 }
    }

    /// Where a focus-driven vertical scroll aimed at `y` should land instead: the row edge at or beyond `y` in the
    /// direction of travel. The focus engine aims just far enough to reveal the newly focused row on the side it scrolls
    /// towards, so going on to that side's next edge keeps the row whole while no row rests cut under the ruler. nil
    /// when there are no rows.
    func verticalStop(for y: CGFloat, height: CGFloat, movingDown: Bool) -> CGFloat? {
        // The layout's own lead-in (never more than the row gap): resting `smallGap` above a row showed the row above's bottom
        // pixel under the ruler where the gap is smaller (7.5 at 4K).
        let lead = self.lead
        let maxY = max(0, collectionViewContentSize.height - height)
        guard rowCount > 0, height > 0, y.isFinite else { return nil }
        let clamped = min(max(0, y), maxY)
        guard let index = rowIndex(atY: clamped + lead) else { return nil }
        let lower = min(maxY, max(0, frame(at: index).minY - lead))
        let upper = index + 1 < rowCount ? min(maxY, frame(at: index + 1).minY - lead) : maxY
        if abs(lower - clamped) <= 0.5 { return lower }
        return movingDown ? upper : lower
    }

    /// The row pitch (a row and the gap under it).
    var pitch: CGFloat { rowHeight }

    /// The row edge nearest `y` in a `height`-tall list: where the list rests with no row cut under the ruler. Placing
    /// the list there directly means it never has to settle onto an edge afterwards. nil when there are no rows.
    func nearestRowEdge(to y: CGFloat, height: CGFloat) -> CGFloat? {
        let maxY = max(0, collectionViewContentSize.height - height)
        guard rowCount > 0, height > 0, y.isFinite else { return nil }
        let clamped = min(max(0, y), maxY)
        guard let index = rowIndex(atY: clamped + lead) else { return nil }
        let lower = min(maxY, max(0, frame(at: index).minY - lead))
        let upper = index + 1 < rowCount ? min(maxY, frame(at: index + 1).minY - lead) : maxY
        return abs(lower - clamped) <= abs(upper - clamped) ? lower : upper
    }

    /// A list height that holds whole rows: the lead-in, then as many rows (and the gaps between them) as fit, at most `maxRows`.
    static func wholeRowsHeight(available: CGFloat, pitch: CGFloat, gap: CGFloat, maxRows: Int? = nil) -> CGFloat {
        let lead = min(PrototypeLayout.smallGap, gap)
        guard pitch > 0, available.isFinite, available >= lead + pitch - gap else { return available }
        var rows = ((available - lead + gap) / pitch).rounded(.down)
        if let maxRows, maxRows > 0 { rows = min(rows, CGFloat(maxRows)) }
        return lead + rows * pitch - gap
    }

    /// The row at `y`: the first whose frame (with the gap under it) reaches past `y`. Geometry alone, so neither the
    /// buffer rows nor the pinned rows that `layoutAttributesForElements` adds are counted.
    func rowIndex(atY y: CGFloat) -> Int? {
        guard rowCount > 0, y.isFinite else { return nil }
        var lower = 0
        var upper = rowCount
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if frame(at: middle).maxY <= y { lower = middle + 1 } else { upper = middle }
        }
        guard lower < rowCount, frame(at: lower).minY < y + 1 else { return nil }
        return lower
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, (0..<rowCount).contains(indexPath.item) else { return nil }
        return attributes(at: indexPath, frame: frame(at: indexPath.item))
    }

    /// Rows kept built beyond each edge of the viewport. A press that turns the guide around then finds the row it
    /// reveals ready, instead of building it while focus moves.
    static let bufferRows: CGFloat = 1

    /// While set (only for the length of a focus search), answers only for the viewport and its buffer rows. An Up
    /// press's search reaches to the top of the screen, far above the list, and UIKit built every row under it in the
    /// frame focus moved, then discarded them; a press only ever moves to the adjacent row, which the buffer keeps built.
    var answersOnlyViewport = false
    /// Whether a query was cut short while `answersOnlyViewport` was set.
    var cutQuery = false

    override func layoutAttributesForElements(in requested: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard rowCount > 0, !requested.isEmpty else { return [] }
        var rect = requested.insetBy(dx: 0, dy: -rowHeight * Self.bufferRows)
        if answersOnlyViewport, let bounds = collectionView?.bounds, !bounds.isEmpty {
            let built = bounds.insetBy(dx: 0, dy: -rowHeight * Self.bufferRows)
            let minY = max(rect.minY, built.minY), maxY = min(rect.maxY, built.maxY)
            if minY > rect.minY || maxY < rect.maxY { cutQuery = true }
            rect = CGRect(x: rect.minX, y: minY, width: rect.width, height: max(0, maxY - minY))
        }
        var lower = 0
        var upper = rowCount
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if frame(at: middle).maxY <= rect.minY { lower = middle + 1 }
            else { upper = middle }
        }
        var result: [UICollectionViewLayoutAttributes] = []
        var index = lower
        while index < rowCount {
            let frame = frame(at: index)
            guard frame.minY < rect.maxY else { break }
            if frame.intersects(rect) {
                result.append(attributes(at: IndexPath(item: index, section: 0), frame: frame))
            }
            index += 1
        }
        for pinned in [pinnedPressIndex, pinnedFocusIndex].compactMap({ $0 })
        where (0..<rowCount).contains(pinned) && !result.contains(where: { $0.indexPath.item == pinned }) {
            result.append(attributes(at: IndexPath(item: pinned, section: 0), frame: frame(at: pinned)))
        }
        return result
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width || newBounds.minX != collectionView?.bounds.minX
    }

    private func attributes(at indexPath: IndexPath, frame: CGRect) -> RowAttributes {
        let attributes = RowAttributes(forCellWith: indexPath)
        attributes.frame = frame
        attributes.horizontal = horizontal
        attributes.physicalOffset = horizontal.physical(horizontal.logical(collectionView?.bounds.minX ?? 0))
        return attributes
    }

    private func frame(at index: Int) -> CGRect {
        var lower = 0
        var upper = sectionStarts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if sectionStarts[middle] < index { lower = middle + 1 }
            else { upper = middle }
        }
        let isSectionStart = lower < sectionStarts.count && sectionStarts[lower] == index
        return CGRect(
            x: 0, y: lead + CGFloat(index) * rowHeight + CGFloat(lower) * sectionHeight,
            width: horizontal.contentWidth, height: rowHeight + (isSectionStart ? sectionHeight : 0)
        )
    }
}

struct PrototypeGuideTimelineJump: Equatable {
    let offset: CGFloat
    let sequence: Int
}

/// Spare programme cells every built glass row should hold: its busiest neighbour's count and a margin, so a row reused for a
/// busier channel mid-glide takes cells from its pool. Topped up only while the guide is still, `slice` per run-loop turn.
/// How long a requested focus waits for its control: about a second of layout passes, then it is dropped.
enum PrototypeGuideFocusRetry {
    static let limit = 60
    static func allows(attempt: Int) -> Bool { attempt <= limit }
}

enum PrototypeGuideCellWarmup {
    static let slice: CFTimeInterval = 0.003
    static func cellCount(busiestRow: Int) -> Int { min(32, max(16, busiestRow + 4)) }
}

/// Two focusable content planes in each reusable row, but only one scroll view.
/// Stationary content gets the viewport width; scrolling content gets the full timeline width.
struct PrototypeNativeGuideList<Revision: Equatable, Stationary: View, Scrolling: View>: UIViewControllerRepresentable {
    let rows: [LiveTVGuideRowID]
    var rowHeight: CGFloat = PrototypeLayout.rowHeight + PrototypeLayout.rowGap
    var sectionHeight: CGFloat = PrototypeLayout.guideSectionLabelHeight(fontSize: PrototypeLayout.sectionFontSize)
        + PrototypeLayout.smallGap + PrototypeLayout.sectionLabelGap
    let scrollController: PrototypeGuideScrollController
    let scrolled: (LiveTVGuideRowID?, CGFloat) -> Void
    /// The first visible row and the viewport's offset into it, reported as the list scrolls.
    var viewportChanged: ((LiveTVGuideRowID, CGFloat) -> Void)?
    /// The position the list is laid out at from its first frame. While it is set, replacing the rows keeps the
    /// first visible row where it is, so a fuller lineup does not move what is on screen.
    var initialViewport: PrototypeGuideListViewport?
    let revision: (LiveTVGuideRowID) -> Revision
    var leadingExit: (() -> Void)?
    /// Up from the first row (G4): the menu row's heading. Without it Up is left to the focus engine.
    var topExit: (() -> Void)?
    var focusNow: ((LiveTVGuideRowID) -> Void)?
    /// Where `focusNow` lands on the timeline (now, leading-relative), when native focus may make that move itself:
    /// nil when `focusNow` has more to do than focus the programme on now.
    var nowTimelineX: (() -> CGFloat?)?
    /// Both take the control UIKit focus is on (nil: ask the screen): a Left/Right move reports to the screen only once the
    /// guide is still, so the screen's own record can be a press behind.
    var isAtNowBoundary: ((LiveTVGuideRowID, CGFloat, LiveTVGuideFocusTarget?) -> Bool)?
    var focusChannel: ((LiveTVGuideRowID) -> Void)?
    var focusEarlierSlot: ((LiveTVGuideRowID, CGFloat, CGFloat, LiveTVGuideFocusTarget?) -> Bool)?
    var didBrowseHorizontally: () -> Void = {}
    var focusAdjacentCurrent: ((LiveTVGuideRowID) -> Void)?
    var focusAcceleratedRow: ((LiveTVGuideRowID) -> Void)?
    var hasProgrammePlane: (LiveTVGuideRowID) -> Bool = { _ in true }
    var timelineWidth: CGFloat = 0
    var pinnedWidth: CGFloat = 0
    /// Seeds a newly mounted collection. Use `jump(toTimelineOffset:)` afterwards.
    var initialTimelineOffset: CGFloat = 0
    /// Applied after installing the span and geometry from the same update.
    var timelineJump: PrototypeGuideTimelineJump?
    /// Live leading-relative offset from the shared native scroll view, for the ruler.
    /// The offset the guide's own scrolling reached, and whether it got there by the ~100 ms shift animation (so the
    /// ruler can follow it on the same curve instead of jumping to the destination).
    var timelineDidScroll: (CGFloat, Bool) -> Void = { _, _ in }
    /// The tvOS glass rows in UIKit (`PrototypeGuideGlassRow`). With it set, rows are drawn by it and not by the hosted
    /// SwiftUI content below, so a row entering the list during Up/Down costs no SwiftUI layout.
    var glassRow: ((LiveTVGuideRowID) -> PrototypeGuideGlassRowInput?)?
    /// Everything `glassRow` reads besides observable model data. While it's unchanged a row's input is reused until
    /// the observable data it read changes, so a SwiftUI update of the page doesn't rebuild every visible row.
    var glassInputs: AnyHashable?
    /// Focus reached (true) or left (false) a glass row control. During Up/Down it is reported once the move ends.
    var glassFocusChanged: (LiveTVGuideFocusTarget, Bool) -> Void = { _, _ in }
    /// Asks SwiftUI to move focus into the list from elsewhere on the page.
    var requestListFocus: () -> Void = {}
    /// True when an Up/Down move starts, false once the guide has been still for `PrototypeGuideMotion.settleDelay`.
    var motionChanged: (Bool) -> Void = { _ in }
    @ViewBuilder let stationaryContent: (LiveTVGuideRowID) -> Stationary
    @ViewBuilder let scrollingContent: (LiveTVGuideRowID) -> Scrolling

    struct RowEnvironment: Equatable {
        let palette: ThemePalette
        let reduceTransparency: Bool
        let cardFocusStyle: CardFocusStyle
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let direction: LayoutDirection
        let dynamicType: DynamicTypeSize
        let locale: Locale
        let calendar: Calendar
        let timeZone: TimeZone
        let isEnabled: Bool
        let focusGate: PrototypeGuideFocusGate?

        init(_ environment: EnvironmentValues, focusGate: PrototypeGuideFocusGate? = nil) {
            self.focusGate = focusGate
            palette = environment.themePalette
            reduceTransparency = environment.plozzReduceTransparency
            cardFocusStyle = environment.plozzCardFocusStyle
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            direction = environment.layoutDirection
            dynamicType = environment.dynamicTypeSize
            locale = environment.locale
            calendar = environment.calendar
            timeZone = environment.timeZone
            isEnabled = environment.isEnabled
        }
    }

    @MainActor
    @Observable
    final class RowState<Content: View> {
        let id: LiveTVGuideRowID
        var content: Content
        var environment: RowEnvironment
        /// False once the row is hosted by another cell: this host then draws nothing, so it declares none of the row's focus
        /// targets and a focus request can only resolve to the one cell that shows the row.
        var isLive = true

        init(id: LiveTVGuideRowID, content: Content, environment: RowEnvironment) {
            self.id = id
            self.content = content
            self.environment = environment
        }
    }

    struct HostedRow<Content: View>: View {
        let state: RowState<Content>

        @ViewBuilder var body: some View {
            // Don't copy another hosting controller's private focus/scroll environment.
            if state.isLive { hosted }
        }

        private var hosted: some View {
            state.content.id(state.id)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .environment(\.themePalette, state.environment.palette)
                .environment(\.plozzReduceTransparency, state.environment.reduceTransparency)
                .environment(\.plozzCardFocusStyle, state.environment.cardFocusStyle)
                .environment(\.colorScheme, state.environment.colorScheme)
                .environment(\.layoutDirection, state.environment.direction)
                .environment(\.dynamicTypeSize, state.environment.dynamicType)
                .environment(\.locale, state.environment.locale)
                .environment(\.calendar, state.environment.calendar)
                .environment(\.timeZone, state.environment.timeZone)
                .environment(\.isEnabled, state.environment.isEnabled)
                .environment(\.prototypeGuideFocusGate, state.environment.focusGate)
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.parentView = self
        controller.swiftUIEnvironment = context.environment
        controller.loadViewIfNeeded()
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(self, environment: context.environment)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.cancelVerticalHold()
        controller.endMotionReport()
        controller.collectionView.delegate = nil
        controller.collectionView.dataSource = nil
        if let scroll = controller.parentView?.scrollController, scroll.collection === controller.collectionView {
            scroll.collection = nil
            scroll.jump = nil
            scroll.firstVisibleRow = nil
            scroll.focusRequest = nil
        }
        controller.parentView = nil
        controller.swiftUIEnvironment = nil
        for child in controller.children {
            child.willMove(toParent: nil)
            child.removeFromParent()
        }
    }

    final class Controller: UICollectionViewController, HorizontalNavigationInputOwning, PrototypeGuideGlassRowDelegate {
        var parentView: PrototypeNativeGuideList?
        var swiftUIEnvironment: EnvironmentValues?
        // The category handoff completes on release, after the rail's passive edge check.
        var ownsHorizontalNavigationInput: Bool { parentView?.leadingExit != nil }
        private var hasPendingTopExit = false
        private var rowIDs: [LiveTVGuideRowID] = []
        private var sectionStarts: [Int] = []
        private var indices: [LiveTVGuideRowID: Int] = [:]
        private var scrollReportScheduled = false
        private var rowEdgeSettle: DispatchWorkItem?
        private var settledY: CGFloat = .nan
        private var hasPlacedInitialViewport = false
        private var holdsAnchorOnReplacement = false
        private let guideLayout: PrototypeGuideCollectionLayout
        private var pendingJump: CGFloat?
        private var appliedJump: PrototypeGuideTimelineJump?
        private var lastGeometry: PrototypeGuideHorizontalGeometry?
        private var lastOffset: CGFloat?
        private var horizontalReportScheduled = false
        private var ignoreHorizontalReports = false
        private var lastVerticalReport: (LiveTVGuideRowID?, CGFloat)?
        /// The one cell hosting each row's content. A reload can dequeue a row into a different cell while the cell that hosted
        /// it waits, hidden, in the reuse pool; that cell must stop declaring the row's focus targets.
        private var rowHosts: [LiveTVGuideRowID: Cell] = [:]
        private var verticalHoldRecognizer: GuideVerticalHoldRecognizer?
        private var acceleratedHoldIndex: Int?
        private var acceleratedHoldInLeadingColumn = false
        private var acceleratedHoldMovingDown = true
        private var acceleratedHoldStartedAt: TimeInterval = 0
        private var acceleratedHoldTimer: Timer?

        // MARK: Up/Down motion state
        /// Closed while the focus card moves, so the focused cell draws its resting look under it.
        let focusGate = PrototypeGuideFocusGate()
        /// Glides the list for Up/Down; tvOS's own focus scrolling is redirected to it.
        private let scroller = PrototypeGuideVerticalScroller()
        private let focusCard = PrototypeGuideFocusCard()
        private var cardLink: CADisplayLink?
        /// The card's rectangle in viewport coordinates (the list's bounds origin removed), so scrolling never moves it.
        private var cardRect: CGRect?
        private var cardVelocity: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        private var cardTime: CFTimeInterval = 0
        private weak var cardTarget: AnyObject?
        /// A held button is repeating: the card fades out and no row lights until the list settles.
        private var cardIsHeld = false
        /// When the gate opened: the card stays a few frames longer, until the cell has drawn its focused look.
        private var cardLitAt: CFTimeInterval?
        private var lastVerticalPress: CFTimeInterval = 0
        /// Up/Down is being tapped quickly: the cell's text waits for a longer pause, so it doesn't blink between taps.
        private var tapsAreQuick = false
        /// The row a released hold lands on once the list stops.
        private var pendingHeldRow: Int?
        #if DEBUG
        private let pacingProbe = GuideFramePacingProbe()
        #endif

        init() {
            let layout = PrototypeGuideCollectionLayout()
            guideLayout = layout
            super.init(collectionViewLayout: layout)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private lazy var positionedCollection = GuideCollectionView(frame: .zero, collectionViewLayout: guideLayout)
        /// The non-scrolling parent that carries the soft edges' one static mask.
        private lazy var edgeFadeContainer = GuideEdgeFadeContainer(content: positionedCollection)

        override func loadView() {
            collectionView = positionedCollection
            view = edgeFadeContainer
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            collectionView.dataSource = self
            collectionView.delegate = self
            positionedCollection.attached = { [weak self] in self?.attachScrollController() }
            positionedCollection.detached = { [weak self] in self?.cancelVerticalHold() }
            // A report skipped while the list was unattached or not yet placed is made once it is placed.
            positionedCollection.placed = { [weak self] in self?.reportScroll() }
            positionedCollection.failedFocusMove = { [weak self] context in
                guard let self, !holdOwnsVerticalFocus(context) else { return }
                if !redirectVerticalFocus(in: context) { _ = redirectHorizontalFocus(in: context) }
            }
            #if DEBUG
            positionedCollection.didLayout = { [weak self] in self?.observeViewport() }
            #endif
            view.backgroundColor = .clear
            collectionView.backgroundColor = .clear
            collectionView.showsVerticalScrollIndicator = false
            collectionView.showsHorizontalScrollIndicator = false
            collectionView.bounces = false
            collectionView.semanticContentAttribute = .forceLeftToRight
            collectionView.allowsSelection = false
            // Remembering a cell redirects directional moves to its first descendant.
            collectionView.remembersLastFocusedIndexPath = false
            collectionView.contentInsetAdjustmentBehavior = .never
            collectionView.register(Cell.self, forCellWithReuseIdentifier: "guide-row")
            #if os(iOS)
            // One scroll view pans both ways on touch: a drag follows the axis it starts on, as the tvOS guide moves
            // either down the channels or along the timeline.
            collectionView.isDirectionalLockEnabled = true
            collectionView.alwaysBounceVertical = false
            collectionView.decelerationRate = .normal
            #endif
            scroller.scrollView = collectionView
            focusCard.isHidden = true
            collectionView.addSubview(focusCard)
            collectionView.addGestureRecognizer(GuideHorizontalPressRecognizer(
                actionForPress: { [weak self] type in
                    guard let self else { return nil }
                    let forward = type == (guideLayout.isRTL ? .leftArrow : .rightArrow)
                    if let target = oversizedStep(forward: forward), let item = focusedItem {
                        return .onPress { [weak self, weak item] in
                            guard let self, let item, focusedItem === item else { return }
                            let geometry = guideLayout.horizontal
                            let offset = geometry.logical(collectionView.contentOffset.x)
                            let step = geometry.boundedStep(from: offset, toward: target, forward: forward)
                            if abs(step - offset) > 1 { moveTimeline(to: step, animated: true) }
                        }
                    }
                    guard let item = focusedItem, let index = rowIndex(of: item) else { return nil }
                    let row = rowIDs[index]
                    if isLeadingColumnFocused {
                        if forward, parentView?.focusNow != nil {
                            // With now in view, native focus takes the move in the press's own focus update, as it does
                            // between programmes; `shouldUpdateFocus` checks that it lands on the programme on now.
                            if visibleNowX != nil { return nil }
                            return .onPress { [weak self, weak item] in
                                guard let self, let item, focusedItem === item else { return }
                                parentView?.focusNow?(row)
                            }
                        }
                        if !forward, parentView?.leadingExit != nil {
                            return .onRelease { [weak self, weak item] in
                                guard let self, let item, focusedItem === item else { return }
                                requestLeadingExit()
                            }
                        }
                    }
                    return nil
                }
            ))
            let verticalHold = GuideVerticalHoldRecognizer(
                shouldBeginTracking: { [weak self] movingDown in
                    self?.prepareVerticalHold(movingDown: movingDown) ?? false
                },
                takesPresses: { [weak self] in self?.takesVerticalPresses ?? false },
                takePress: { [weak self] movingDown in self?.moveVertically(down: movingDown) ?? false },
                onHoldActivated: { [weak self] movingDown in
                    self?.activateVerticalHold(movingDown: movingDown)
                },
                onHoldEnded: { [weak self] in
                    self?.endVerticalHold()
                }
            )
            collectionView.addGestureRecognizer(verticalHold)
            verticalHoldRecognizer = verticalHold
            if let parentView, let swiftUIEnvironment { update(parentView, environment: swiftUIEnvironment) }
        }

        /// tvOS reports a focus move's scroll here, with the focus engine's destination. Its own settle decelerates for
        /// most of a second, the last points a pixel at a time, and then the row-edge settle moves the guide again. Instead,
        /// go straight to the row edge that keeps the newly focused row whole, in one standard UIKit scroll animation.
        override func scrollViewWillEndDragging(
            _ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            #if os(iOS)
            // A touch fling rests on a row edge in the direction it travels, so no row is left cut under the times.
            if scrollView.isTracking {
                // Let go without velocity, it eases to the nearer edge as part of the release (not a settle afterwards).
                let target = targetContentOffset.pointee.y
                let stop = velocity.y == 0
                    ? guideLayout.nearestRowEdge(to: target, height: scrollView.bounds.height)
                    : guideLayout.verticalStop(for: target, height: scrollView.bounds.height, movingDown: velocity.y > 0)
                guard let stop else { return }
                settledY = stop
                targetContentOffset.pointee.y = stop
                return
            }
            #endif
            guard !scrollView.isTracking, positionedCollection.pendingPlacement == nil else { return }
            if ownsVerticalMotion {
                // Up/Down: the list glides itself (see `glideToReveal`); UIKit's scroll would fight it.
                targetContentOffset.pointee = scrollView.contentOffset
                if acceleratedHoldIndex == nil, pendingHeldRow == nil, let index = rowIndex(of: focusedItem) {
                    glideToReveal(row: index)
                }
                return
            }
            let target = targetContentOffset.pointee.y
            guard abs(target - scrollView.contentOffset.y) > 0.5 else { return }
            let stop = NativeFocusRegion.frame(of: focusedItem, in: scrollView).flatMap {
                guideLayout.verticalStop(for: target, height: scrollView.bounds.height, keeping: $0)
            } ?? target
            targetContentOffset.pointee = scrollView.contentOffset
            // A row-edge settle scheduled by an earlier scroll would move the list again after this animation.
            rowEdgeSettle?.cancel()
            settledY = stop
            let reduceMotion = swiftUIEnvironment?.accessibilityReduceMotion == true || UIAccessibility.isReduceMotionEnabled
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: stop), animated: !reduceMotion)
        }

        private var focusedItem: (any UIFocusItem)? { UIFocusSystem.focusSystem(for: collectionView)?.focusedItem }

        private func oversizedStep(forward: Bool) -> CGFloat? {
            guard let range = timelineRange(of: focusedItem) else { return nil }
            let horizontal = guideLayout.horizontal
            return horizontal.oversizedStep(for: range, at: horizontal.logical(collectionView.contentOffset.x), forward: forward)
        }

        private func timelineRange(of item: (any UIFocusItem)?) -> ClosedRange<CGFloat>? {
            guard let frame = NativeFocusRegion.frame(of: item, in: collectionView) else { return nil }
            var parent: (any UIFocusEnvironment)? = item
            while let current = parent {
                if let view = current as? UIView {
                    var ancestor: UIView? = view
                    while let currentView = ancestor, currentView !== collectionView {
                        if currentView is GuideTimelineClipView { return guideLayout.horizontal.timelineRange(of: frame) }
                        ancestor = currentView.superview
                    }
                    return nil
                }
                parent = current.parentFocusEnvironment
            }
            return nil
        }

        private var isLeadingColumnFocused: Bool { isInLeadingColumn(focusedItem) }

        private func isInLeadingColumn(_ item: (any UIFocusItem)?) -> Bool {
            guard let frame = NativeFocusRegion.frame(of: item, in: collectionView) else { return false }
            let distance = guideLayout.isRTL
                ? collectionView.bounds.maxX - frame.midX : frame.midX - collectionView.bounds.minX
            return distance >= 0 && distance < PrototypeLayout.stationWidth(for: collectionView.bounds.width)
                && timelineRange(of: item) == nil
        }

        /// Now's timeline point while it is in view, so `focusNow` would not move the timeline.
        private var visibleNowX: CGFloat? {
            guard parentView?.focusNow != nil, let now = parentView?.nowTimelineX?() else { return nil }
            let geometry = guideLayout.horizontal
            let offset = geometry.logical(collectionView.contentOffset.x)
            return now >= offset && now < offset + geometry.viewport ? now : nil
        }

        /// Whether native focus's Right from the plate goes where `focusNow` would: the same row's programme on now,
        /// or, on a row without programmes, its one content cell.
        private func landsOnNow(_ item: (any UIFocusItem)?, row index: Int) -> Bool {
            guard let now = visibleNowX, let item, rowIndex(of: item) == index else { return false }
            guard let range = timelineRange(of: item) else {
                return parentView?.hasProgrammePlane(rowIDs[index]) == false && !isInLeadingColumn(item)
            }
            // A cell ends a gap before its slot does; the next slot starts where this one ends.
            return range.lowerBound <= now + 0.5 && now < range.upperBound + PrototypeLayout.cellGap
        }

        /// The cell native focus is entering from the plate in place of `focusNow`: it lands without a reveal.
        private weak var nativeNowEntry: AnyObject?

        func update(_ parent: PrototypeNativeGuideList, environment: EnvironmentValues) {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.update", frameSpanStart) }
            #endif
            parentView = parent
            swiftUIEnvironment = environment
            let rowsChanged = guideOpenTraced("list.rowsCompare") {
                let sameBuffer = rowIDs.withUnsafeBufferPointer { lhs in
                    parent.rows.withUnsafeBufferPointer { rhs in
                        lhs.count == rhs.count && lhs.baseAddress == rhs.baseAddress
                    }
                }
                return sameBuffer ? false : rowIDs != parent.rows
            }
            // Rows replaced under focus (duplicates were combined, a source finished loading): the focused row stays where it is.
            let heldFocus = rowsChanged ? glassFocused.flatMap { target in
                focusedItem.flatMap { rowIndex(of: $0) }.flatMap { rowIDs.indices.contains($0) && rowIDs[$0] == target.rowID ? target : nil }
            } : nil
            let focusAnchor = heldFocus.flatMap { viewport(of: $0.rowID) }
            let heldAnchor = rowsChanged ? (holdsAnchorOnReplacement ? currentViewport() : focusAnchor) : nil
            if rowsChanged {
                cancelVerticalHold()
                rowIDs = parent.rows
                sectionStarts = guideOpenTraced("list.sectionStarts") {
                    rowIDs.indices.filter { $0 > 0 && rowIDs[$0].section != rowIDs[$0 - 1].section }
                }
                indices = guideOpenTraced("list.indices") {
                    Dictionary(uniqueKeysWithValues: rowIDs.enumerated().map { ($0.element, $0.offset) })
                }
            }
            attachScrollController()
            #if os(iOS)
            // Rows that grow or shrink (a tablet's rows fill the guide's height; rotation; Dynamic Type) keep the top row
            // on its edge, installed in the same layout pass: nothing shifts or settles on screen.
            if !rowsChanged, positionedCollection.pendingPlacement == nil, guideLayout.pitch != parent.rowHeight,
               let top = anchor(atOffset: collectionView.contentOffset.y), let index = indices[top.row] {
                positionedCollection.pendingPlacement = (index, -guideLayout.lead)
                collectionView.setNeedsLayout()
            }
            #endif
            // Glass rows ink their own text where the card passes, so the card sits under them.
            focusCard.layer.zPosition = usesGlassRows ? -1 : 1_000
            guideLayout.update(
                rowCount: rowIDs.count, rowHeight: parent.rowHeight,
                sectionHeight: parent.sectionHeight, sectionStarts: sectionStarts,
                timelineWidth: parent.timelineWidth, pinnedWidth: parent.pinnedWidth,
                isRTL: environment.layoutDirection == .rightToLeft
            )
            if rowsChanged {
                placeViewport(initial: parent.initialViewport, held: heldAnchor)
                if let heldFocus, indices[heldFocus.rowID] != nil {
                    // Reloading takes focus off the row; steer UIKit's own update back to it, then confirm once laid out.
                    redirectTarget = heldFocus
                    pendingFocus = heldFocus
                    pendingRetries = 0
                    schedulePendingFocusRetry()
                }
                guideOpenTraced("list.reloadData") { collectionView.reloadData() }
            } else if usesGlassRows, parent.glassInputs != nil, parent.glassInputs == glassCacheKey {
                // Unchanged inputs: rows update from the observable data they read (`glassRowChanged`).
            } else if !environment.prototypeGuideAnimationsPaused || usesGlassRows {
                for case let cell as Cell in collectionView.visibleCells {
                    guard let path = collectionView.indexPath(for: cell), rowIDs.indices.contains(path.item) else { continue }
                    configure(cell, row: rowIDs[path.item])
                }
            }
            holdsAnchorOnReplacement = parent.initialViewport != nil
            if let request = parent.timelineJump, request != appliedJump {
                appliedJump = request
                pendingJump = request.offset
            }
            reconcileHorizontalGeometry()
            updateEdgeFade()
            reportScroll()
        }

        #if DEBUG
        /// For tests: how many cells host each row's content live (stationary, scrolling), reuse-pool cells included.
        var liveHostCounts: (stationary: [LiveTVGuideRowID: Int], scrolling: [LiveTVGuideRowID: Int]) {
            var stationary: [LiveTVGuideRowID: Int] = [:], scrolling: [LiveTVGuideRowID: Int] = [:]
            for case let cell as Cell in collectionView.subviews {
                if let state = cell.stationaryState, state.isLive { stationary[state.id, default: 0] += 1 }
                if let state = cell.scrollingState, state.isLive, !cell.scrollingClip.isHidden { scrolling[state.id, default: 0] += 1 }
            }
            return (stationary, scrolling)
        }

        /// For tests: every cell in the collection (reuse pool included) with the row it hosts and whether it hosts it live.
        var hostedRows: [(cell: ObjectIdentifier, row: LiveTVGuideRowID, isLive: Bool)] {
            collectionView.subviews.compactMap { view in
                guard let cell = view as? Cell, let state = cell.stationaryState else { return nil }
                return (ObjectIdentifier(cell), state.id, state.isLive)
            }
        }

        /// For tests: how many times a cell gave up a row because another cell took it.
        private(set) var releasedHostCount = 0
        #endif

        private func attachScrollController() {
            guard collectionView.window != nil, let scroll = parentView?.scrollController else { return }
            scroll.collection = collectionView
            scroll.indices = indices
            scroll.jump = { [weak self] offset, animated in self?.jump(to: offset, animated: animated) }
            scroll.firstVisibleRow = { [weak self] in self?.currentViewport()?.row }
            scroll.focusRequest = { [weak self] in self?.requestFocus($0) }
            reportScroll()
        }

        #if DEBUG
        private func observeViewport() {
            guard collectionView.window != nil, !collectionView.isHidden,
                  let observer = swiftUIEnvironment?.liveTVGuideViewportObserver else { return }
            let cells = collectionView.visibleCells.compactMap { cell -> LiveTVGuideViewportObserver.HostedCell? in
                guard let id = (cell as? Cell)?.hostedRowID else { return nil }
                return .init(channelID: id.channelID, cell: cell)
            }
            observer.didLayout(collectionView, rowIDs.count, cells)
        }
        #endif

        private func currentViewport() -> PrototypeGuideListViewport? {
            if let placement = positionedCollection.pendingPlacement, rowIDs.indices.contains(placement.index) {
                return .init(row: rowIDs[placement.index], relativeOffset: placement.relativeOffset)
            }
            return anchor(atOffset: collectionView.contentOffset.y)
        }

        private func viewport(of row: LiveTVGuideRowID) -> PrototypeGuideListViewport? {
            guard let index = indices[row],
                  let frame = guideLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return nil }
            return .init(row: row, relativeOffset: collectionView.contentOffset.y - frame.minY)
        }

        /// The row at the top edge of the viewport and the distance below that row's top, from layout geometry alone.
        private func anchor(atOffset offset: CGFloat) -> PrototypeGuideListViewport? {
            guard !rowIDs.isEmpty else { return nil }
            // Rows sit below a lead-in (the first at `guideLead`), and a list resting on a row edge starts that far above
            // the row, inside the gap under the row before it: that row is off screen, so probe past the lead-in.
            guard let index = guideLayout.rowIndex(atY: max(0, offset) + guideLayout.lead),
                  rowIDs.indices.contains(index),
                  let first = guideLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) else { return nil }
            return .init(row: rowIDs[index], relativeOffset: offset - first.frame.minY)
        }

        /// Resolve the anchor against this projection, but install its geometry in the native layout pass.
        private func placeViewport(
            initial: PrototypeGuideListViewport?, held: PrototypeGuideListViewport?
        ) {
            let target: PrototypeGuideListViewport?
            if !hasPlacedInitialViewport, !rowIDs.isEmpty {
                hasPlacedInitialViewport = true
                target = initial
            } else {
                target = held
            }
            positionedCollection.pendingPlacement = target.flatMap { target in
                indices[target.row].map { ($0, target.relativeOffset) }
            }
        }

        override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rowIDs.count }

        override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.cellForItem", frameSpanStart) }
            #endif
            guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "guide-row", for: indexPath) as? Cell else {
                preconditionFailure("Expected native guide row cell")
            }
            configure(cell, row: rowIDs[indexPath.item])
            return cell
        }

        override func collectionView(
            _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
        ) {
            guard let cell = cell as? Cell else { return }
            if let pending = pendingFocus, rowIDs.indices.contains(indexPath.item), rowIDs[indexPath.item] == pending.rowID {
                schedulePendingFocusRetry()
            }
            for host in cell.hosts where host.parent == nil {
                addChild(host)
                host.didMove(toParent: self)
            }
        }

        override func collectionView(
            _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
        ) {
            guard let cell = cell as? Cell else { return }
            for host in cell.hosts where host.parent === self {
                host.willMove(toParent: nil)
                host.removeFromParent()
            }
        }

        /// The focused programme's frame in the collection's content coordinates (nil for the channel column and
        /// anything outside the guide): the one cell that must never sit under a soft edge.
        private var focusedContentFrame: CGRect?
        /// The card's rect at the last edge-fade update, while it moves.
        private var lastExemptCard: CGRect?

        private func refreshFocusedFrame() {
            focusedContentFrame = isLeadingColumnFocused ? nil : NativeFocusRegion.frame(of: focusedItem, in: collectionView)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if pendingFocus != nil { schedulePendingFocusRetry() }
            reconcileHorizontalGeometry()
            refreshFocusedFrame()
            updateEdgeFade()
        }

        /// Two comparisons per scroll callback; the mask is touched only when "more left/right" flips (or the
        /// geometry changes). No per-frame writes, layout or SwiftUI invalidation.
        private func updateEdgeFade(animated: Bool = false) {
            let geometry = guideLayout.horizontal
            // The focused cell's frame in content coordinates is fixed while it stays focused, so each scroll callback only
            // shifts it by the offset (no lookup); `refreshFocusedFrame` re-measures it when focus or layout changes.
            let offset = collectionView.contentOffset
            // While the card carries the focused look between rows, it is what must stay solid: where it is and where it
            // was a frame ago, so the mask never trails the card by the frame's step.
            let card = cardRect.flatMap { focusCard.isHidden || focusCard.isPlate ? nil : $0 }
            let focused = card.map { card in lastExemptCard.map { $0.union(card) } ?? card }
                ?? focusedContentFrame?.offsetBy(dx: -offset.x, dy: -offset.y)
            lastExemptCard = card
            let fade = PrototypeGuideEdgeFade(
                logicalOffset: geometry.logical(collectionView.contentOffset.x), maximumOffset: geometry.maximumOffset)
            edgeFadeContainer.apply(fade, pinnedWidth: geometry.pinnedWidth,
                                    trailingInset: geometry.maximumOffset > 0 ? PrototypeLayout.cellGap : 0,
                                    isRTL: geometry.isRTL, focused: focused,
                                    animated: animated && !UIAccessibility.isReduceMotionEnabled
                                        && swiftUIEnvironment?.accessibilityReduceMotion != true)
        }

        private func reconcileHorizontalGeometry() {
            let geometry = guideLayout.horizontal
            guard let parentView, geometry.viewport > 0, geometry != lastGeometry || pendingJump != nil else { return }
            let logical = pendingJump ?? lastGeometry?.logical(collectionView.contentOffset.x) ?? parentView.initialTimelineOffset
            lastGeometry = geometry
            if pendingJump != nil || lastOffset == nil || abs(geometry.physical(logical) - collectionView.contentOffset.x) > 0.5 {
                jump(to: logical, mayLayout: false)
            }
        }

        /// `mayLayout` is false while the list is being updated: the jump then waits for the native layout pass
        /// (`viewDidLayoutSubviews`) instead of forcing cells to render early.
        private func jump(to offset: CGFloat, mayLayout: Bool = true, animated: Bool = false) {
            guard guideLayout.horizontal.viewport > 0 else { pendingJump = offset; return }
            // The same destination is already on its way as a shift (the guide's state echoes it back).
            if !animated, let moving = (collectionView as? GuideCollectionView)?.animatingTimelineX,
               abs(moving - guideLayout.horizontal.physical(offset)) < 0.5 {
                pendingJump = nil
                return
            }
            if collectionView.contentSize.width != guideLayout.horizontal.contentWidth {
                guard mayLayout else { pendingJump = offset; return }
                collectionView.layoutIfNeeded()
            }
            pendingJump = nil
            moveTimeline(to: offset, animated: animated, report: false)
        }

        private func moveTimeline(to offset: CGFloat, animated: Bool, report: Bool = true) {
            let horizontal = guideLayout.horizontal
            if !report { lastOffset = horizontal.clamped(offset) }
            ignoreHorizontalReports = !report
            defer { ignoreHorizontalReports = false }
            let moves = animated && swiftUIEnvironment?.accessibilityReduceMotion != true && !UIAccessibility.isReduceMotionEnabled
            let target = horizontal.physical(offset)
            if moves, report, abs(target - collectionView.contentOffset.x) > 1 {
                // The ruler and title lead are told the destination now, before the move's own layout pass, so that
                // pass renders them once. Reporting from the next run-loop turn made SwiftUI render every hosted row
                // a second time, back to back with the move, as one long main-thread block.
                let destination = horizontal.clamped(offset)
                if destination != lastOffset {
                    lastOffset = destination
                    parentView?.timelineDidScroll(destination, true)
                }
            }
            (collectionView as? GuideCollectionView)?.moveTimeline(toX: target, animated: moves)
        }

        override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            // A touch pan takes over from a glide.
            let pan = scrollView.panGestureRecognizer.state
            if pan == .began || pan == .changed {
                scroller.stop()
                endFocusCard()
            }
            #if os(iOS)
            noteTouchMotion()
            #endif
        }

        #if os(iOS)
        private var lastMotionOffset: CGPoint?

        /// Touch: any movement of the list (a drag, its fling, a scroll the guide asks for) is guide motion, as Up/Down
        /// is on tvOS. Page-wide work (listings publishing, the scrolled-row report) waits until the list has been still
        /// for `PrototypeGuideMotion.settleDelay` (`scheduleSettled`).
        private func noteTouchMotion() {
            let offset = collectionView.contentOffset
            guard collectionView.window != nil, positionedCollection.pendingPlacement == nil,
                  lastMotionOffset != offset else { return }
            let moved = lastMotionOffset != nil
            lastMotionOffset = offset
            guard moved || collectionView.isTracking else { return }
            if !reportsMotion {
                reportsMotion = true
                parentView?.motionChanged(true)
            }
            scheduleSettled()
        }
        #endif

        override func scrollViewDidScroll(_ scrollView: UIScrollView) {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.didScroll", frameSpanStart) }
            #endif
            #if DEBUG
            pacingProbe.noteMotion()
            #endif
            #if os(iOS)
            noteTouchMotion()
            #endif
            placeFocusCard()
            updateEdgeFade(animated: true)
            reportScroll()
            if !scroller.isGliding, scrollView.contentOffset.y != settledY { scheduleRowEdgeSettle() }
            guard !ignoreHorizontalReports, pendingJump == nil, !horizontalReportScheduled,
                  guideLayout.horizontal.logical(scrollView.contentOffset.x) != lastOffset else { return }
            horizontalReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                horizontalReportScheduled = false
                let offset = guideLayout.horizontal.logical(collectionView.contentOffset.x)
                guard offset != lastOffset else { return }
                lastOffset = offset
                frameSpan("list.timelineReport") { self.parentView?.timelineDidScroll(offset, false) }
            }
        }

        private func rowIndex(of item: (any UIFocusItem)?) -> Int? {
            var environment: (any UIFocusEnvironment)? = item
            while let current = environment {
                if let view = current as? UIView {
                    var ancestor: UIView? = view
                    while let currentView = ancestor, currentView !== collectionView {
                        if let cell = currentView as? Cell { return collectionView.indexPath(for: cell)?.item }
                        ancestor = currentView.superview
                    }
                    return nil
                }
                environment = current.parentFocusEnvironment
            }
            return nil
        }

        private var hasPendingVerticalMove = false

        /// Native focus may find no candidate under a very wide programme. In that case it
        /// reports a failed movement instead of calling `shouldUpdateFocus`.
        private func redirectVerticalFocus(in context: UIFocusUpdateContext) -> Bool {
#if os(tvOS)
            guard context.focusHeading == .down || context.focusHeading == .up else { return false }
            #if DEBUG
            GuideNavigationProfileHook.verticalRoute?("proposal heading=\(context.focusHeading.rawValue) handler=\(parentView?.focusAdjacentCurrent != nil) row=\(rowIndex(of: context.previouslyFocusedItem).map(String.init) ?? "nil")")
            #endif
            // Up from the first row is the heading, whatever the x position: native focus would pick the menu-row button above.
            if context.focusHeading == .up, parentView?.topExit != nil,
               let epoch = DetailTransitionNavigation.navigationInputEpoch(in: collectionView),
               let previous = context.previouslyFocusedItem, previous === focusedItem,
               rowIndex(of: previous) == 0 {
                guard !hasPendingTopExit else { return true }
                hasPendingTopExit = true
                DispatchQueue.main.async { [weak self, weak previous] in
                    guard let self else { return }
                    hasPendingTopExit = false
                    guard let previous, focusedItem === previous, rowIndex(of: previous) == 0,
                          DetailTransitionNavigation.navigationInputEpoch(in: collectionView) == epoch else { return }
                    parentView?.topExit?()
                }
                return true
            }
            // On the channel column, Up/Down stays there: native focus moves to the plate above or below. Only a
            // programme goes on to the adjacent row's current programme.
            guard !isLeadingColumnFocused else { return false }
            guard parentView?.focusAdjacentCurrent != nil,
                  let epoch = DetailTransitionNavigation.navigationInputEpoch(in: collectionView),
                  let previous = context.previouslyFocusedItem, previous === focusedItem,
                  let index = rowIndex(of: previous) else { return false }
            let step = context.focusHeading == .down ? 1 : -1
            let adjacent = index + step
            guard rowIDs.indices.contains(adjacent) else { return false }
            // When UIKit's native focus engine already targeted the adjacent row's current programme
            // (or sole content cell on a no-programme row), let native focus move directly without
            // vetoing and re-dispatching through SwiftUI `@FocusState`.
            if landsOnNow(context.nextFocusedItem, row: adjacent) { return false }
            guard !hasPendingVerticalMove else { return true }
            hasPendingVerticalMove = true
            let row = rowIDs[adjacent]
            DispatchQueue.main.async { [weak self, weak previous] in
                guard let self else { return }
                hasPendingVerticalMove = false
                // Both a veto and its failure notification may reach here. A later focus
                // scope or lineup change must not apply an old request to a recycled row.
                guard let previous, focusedItem === previous,
                      DetailTransitionNavigation.navigationInputEpoch(in: collectionView) == epoch,
                      let index = rowIndex(of: previous), indices[row] == index + step else { return }
                #if DEBUG
                GuideNavigationProfileHook.verticalRoute?("dispatch row=\(row.channelID)")
                #endif
                parentView?.focusAdjacentCurrent?(row)
            }
            return true
#else
            return false
#endif
        }

        private var hasPendingHorizontalMove = false

        private func redirectHorizontalFocus(in context: UIFocusUpdateContext) -> Bool {
#if os(tvOS)
            let leading: UIFocusHeading = guideLayout.isRTL ? .right : .left
            let trailing: UIFocusHeading = guideLayout.isRTL ? .left : .right
            guard context.focusHeading == leading || context.focusHeading == trailing,
                  let epoch = DetailTransitionNavigation.navigationInputEpoch(in: collectionView),
                  let previous = context.previouslyFocusedItem, previous === focusedItem,
                  let index = rowIndex(of: previous) else { return false }
            let forward = context.focusHeading == trailing
            let plate = isLeadingColumnFocused
            nativeNowEntry = nil
            if oversizedStep(forward: forward) != nil { return true }
            if plate, forward, landsOnNow(context.nextFocusedItem, row: index) {
                nativeNowEntry = context.nextFocusedItem
                return false
            }
            let geometry = guideLayout.horizontal
            let offset = geometry.logical(collectionView.contentOffset.x)
            let atNow = !plate && !forward && parentView?.isAtNowBoundary?(rowIDs[index], offset, glassFocused) == true
            if plate {
                guard forward ? parentView?.focusNow != nil : parentView?.leadingExit != nil else { return false }
            } else {
                // Native focus owns ordinary neighbours on the same timeline. The pinned
                // plate becomes eligible only after the current-time boundary is reached.
                guard !forward, parentView?.focusEarlierSlot != nil,
                      atNow || rowIndex(of: context.nextFocusedItem) != index || timelineRange(of: context.nextFocusedItem) == nil
                else { return false }
            }
            guard !hasPendingHorizontalMove else { return true }
            hasPendingHorizontalMove = true
            let row = rowIDs[index]
            DispatchQueue.main.async { [weak self, weak previous] in
                guard let self else { return }
                hasPendingHorizontalMove = false
                guard let previous, focusedItem === previous,
                      DetailTransitionNavigation.navigationInputEpoch(in: collectionView) == epoch,
                      let index = rowIndex(of: previous), rowIDs[index] == row else { return }
                if plate {
                    if forward { parentView?.focusNow?(row) }
                    else { requestLeadingExit() }
                } else {
                    guard parentView?.focusEarlierSlot != nil else { return }
                    let geometry = guideLayout.horizontal
                    let offset = geometry.logical(collectionView.contentOffset.x)
                    if parentView?.isAtNowBoundary?(row, offset, glassFocused) == true {
                        parentView?.focusChannel?(row)
                        return
                    }
                    if parentView?.focusEarlierSlot?(row, offset, geometry.viewport, glassFocused) == true { return }
                    // The previous cell may be clipped. Pan first, without spending
                    // this press on an exit from the guide.
                    if offset > 1 {
                        moveTimeline(to: max(0, offset - geometry.viewport), animated: true)
                    } else {
                        parentView?.focusNow?(row)
                    }
                }
            }
            return true
#else
            return false
#endif
        }

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            if holdOwnsVerticalFocus(context) { return false }
            if redirectVerticalFocus(in: context) || redirectHorizontalFocus(in: context) { return false }
            return super.shouldUpdateFocus(in: context)
        }

        /// A held Up/Down moves the list itself and lands focus once it stops: the focus engine's own repeats (and
        /// their failure notifications) must not walk focus row by row, or out of the list, meanwhile.
        private func holdOwnsVerticalFocus(_ context: UIFocusUpdateContext) -> Bool {
            (acceleratedHoldIndex != nil || pendingHeldRow != nil)
                && (context.focusHeading == .up || context.focusHeading == .down)
        }

        private func requestLeadingExit() {
            parentView?.leadingExit?()
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            refreshFocusedFrame()
            updateEdgeFade()
            #if DEBUG
            pacingProbe.noteMotion()
            #endif
            if cardRect != nil {
                let horizontal = context.focusHeading == .left || context.focusHeading == .right
                if horizontal || NativeFocusRegion.frame(of: context.nextFocusedItem, in: collectionView) == nil {
                    endFocusCard()
                } else if let next = context.nextFocusedItem {
                    cardTarget = next
                    focusCard.style(isPlate: isInLeadingColumn(next))
                    // A hold moves the list itself; focus catches up once it stops.
                    if acceleratedHoldIndex == nil, pendingHeldRow == nil, let index = rowIndex(of: next) {
                        glideToReveal(row: index)
                    }
                }
            }
            let entersNow = nativeNowEntry != nil && nativeNowEntry === context.nextFocusedItem
            nativeNowEntry = nil
            // Like `focusNow`'s move: the timeline stays, and the guide is not being browsed.
            guard !entersNow else { return }
            guard context.focusHeading == .left || context.focusHeading == .right,
                  NativeFocusRegion.frame(of: context.previouslyFocusedItem, in: collectionView) != nil else { return }
            guard let range = timelineRange(of: context.nextFocusedItem) else { return }
            let horizontal = guideLayout.horizontal
            let offset = horizontal.logical(collectionView.contentOffset.x)
            let forward = context.focusHeading == (horizontal.isRTL ? .left : .right)
            let previousWidth = timelineRange(of: context.previouslyFocusedItem).map { $0.upperBound - $0.lowerBound }
            let leavingViewportSizedItem = previousWidth.map {
                $0 <= horizontal.viewport && $0 + PrototypeLayout.cellGap >= horizontal.viewport
            } ?? false
            let target = horizontal.reveal(range, at: offset, forward: forward,
                                           leavingViewportSizedItem: leavingViewportSizedItem)
            if abs(target - offset) > 1 { moveTimeline(to: target, animated: true) }
            parentView?.didBrowseHorizontally()
            noteHorizontalMove()
        }

        private func configure(_ cell: Cell, row: LiveTVGuideRowID) {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.configure", frameSpanStart) }
            #endif
            guard let parentView, let swiftUIEnvironment else { return }
            if let make = parentView.glassRow {
                claim(row, for: cell)
                cell.owner = self
                let glass = cell.installGlass()
                glass.delegate = self
                glass.isLive = true
                cell.glassRowID = row
                guard let input = trackedGlassInput(row, make) else { return }
                #if DEBUG
                let appears = glass.model?.row != input.model.row
                let observer = swiftUIEnvironment.liveTVGuideOpenObserver
                glass.programmeAppeared = observer.map { observer in { observer.programmeAppeared($0) } }
                #endif
                var actions = input.actions
                // iPhone and iPad: the host's Add to Multiview / Channel Details reach the UIKit menus through the environment.
                if let details = swiftUIEnvironment.showGuideChannelDetails {
                    let channel = input.model.channel
                    actions.channelDetails = { details(channel) }
                }
                actions.addToMultiview = swiftUIEnvironment.addGuideChannelToMultiview
                frameSpan("row.apply") { glass.apply(input.model, actions: actions) }
                #if DEBUG
                if appears, let observer {
                    let channel = input.model.channel
                    observer.plateAppeared(channel, swiftUIEnvironment.liveTVGuideStationMarks.read(channel))
                }
                #endif
                cell.scrollingClip.isHidden = input.model.programs.isEmpty
                cell.setNeedsLayout()
                return
            }
            claim(row, for: cell)
            let revision = parentView.revision(row)
            let environment = RowEnvironment(swiftUIEnvironment, focusGate: focusGate)
            if cell.stationaryState?.id != row || cell.revision != revision {
                cell.revision = revision
                cell.stationaryHost = bind(cell.stationaryHost, to: &cell.stationaryState, in: cell.contentView,
                    row: row, content: parentView.stationaryContent(row), environment: environment)
                // A row without programmes has no second plane to host; opening the guide builds only what is drawn.
                let hasProgrammePlane = parentView.hasProgrammePlane(row)
                if hasProgrammePlane {
                    cell.scrollingHost = bind(cell.scrollingHost, to: &cell.scrollingState, in: cell.scrollingClip,
                        row: row, content: parentView.scrollingContent(row), environment: environment)
                }
                cell.scrollingClip.isHidden = !hasProgrammePlane
                // The full-width stationary host would mask programme targets during focus search.
                cell.contentView.bringSubviewToFront(cell.scrollingClip)
                cell.needsHostRender = true
                cell.setNeedsLayout()
            } else if cell.stationaryState?.environment != environment {
                cell.stationaryState?.environment = environment
                cell.scrollingState?.environment = environment
                cell.needsHostRender = true
                cell.setNeedsLayout()
            }
        }

        /// Makes `cell` the row's only host: another cell still hosting the row (from before a reload or a scroll) is released
        /// now, before anything can ask for focus on the row.
        private func claim(_ row: LiveTVGuideRowID, for cell: Cell) {
            if let previous = cell.hostedRowID, previous != row, rowHosts[previous] === cell {
                rowHosts[previous] = nil
            }
            if let other = rowHosts[row], other !== cell, other.hostedRowID == row {
                #if DEBUG
                releasedHostCount += 1
                #endif
                other.glass?.isLive = false
                other.glassRowID = nil
                other.stationaryState?.isLive = false
                other.scrollingState?.isLive = false
                // Rebind if this cell is given the row again.
                other.revision = nil
                other.needsHostRender = true
                for host in other.hosts {
                    host.view.setNeedsLayout()
                    host.view.layoutIfNeeded()
                }
            }
            rowHosts[row] = cell
        }

        private func bind<Content: View>(
            _ host: UIHostingController<HostedRow<Content>>?, to state: inout RowState<Content>?,
            in container: UIView, row: LiveTVGuideRowID, content: Content, environment: RowEnvironment
        ) -> UIHostingController<HostedRow<Content>> {
            if let host, let state, state.id == row {
                state.content = content
                state.environment = environment
                state.isLive = true
                return host
            }
            let next = RowState(id: row, content: content, environment: environment)
            state = next
            let root = HostedRow(state: next)
            if let host {
                host.rootView = root
                return host
            }
            let host = UIHostingController(rootView: root)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.isOpaque = false
            container.addSubview(host.view)
            return host
        }

        /// Once vertical scrolling has been still for a moment with focus in the guide, ease onto a row edge so no row
        /// rests cut under the ruler. This runs after the fact and never alters a scroll request (focus scrolling, focus
        /// restoration and the guide's own jumps all land exactly where they asked), so it cannot steer focus.
        private func scheduleRowEdgeSettle() {
            rowEdgeSettle?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.settleOnRowEdge() }
            rowEdgeSettle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }

        private func settleOnRowEdge() {
            let y = collectionView.contentOffset.y
            settledY = y
            guard collectionView.window != nil, positionedCollection.pendingPlacement == nil,
                  !collectionView.isTracking, !collectionView.isDecelerating, !scroller.isGliding,
                  let focus = NativeFocusRegion.frame(of: focusedItem, in: collectionView),
                  let stop = guideLayout.verticalStop(for: y, height: collectionView.bounds.height, keeping: focus),
                  abs(stop - y) > 0.5 else { return }
            settledY = stop
            let reduceMotion = swiftUIEnvironment?.accessibilityReduceMotion == true || UIAccessibility.isReduceMotionEnabled
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: stop), animated: !reduceMotion)
        }

        // MARK: Glass rows

        private var usesGlassRows: Bool { parentView?.glassRow != nil }
        private var scrollReportDeferred = false
        private var settledWork: DispatchWorkItem?
        private var reportsMotion = false

        func endMotionReport() {
            cancelSettled()
            guard reportsMotion else { return }
            reportsMotion = false
            parentView?.motionChanged(false)
        }

        /// A Left/Right move: held page-wide work (listings publishing) waits for the guide's quiet period after it,
        /// as after Up/Down, so it never lands between quick presses. Its focus still reports at once.
        private func noteHorizontalMove() {
            guard !reportsMotion else { return }
            parentView?.motionChanged(true)
            parentView?.motionChanged(false)
        }

        /// Reporting focus or the scrolled row re-renders the page (hero, sidebar, listings). A move reports only once
        /// the guide has been still for `PrototypeGuideMotion.settleDelay`, so quick presses never pay for it mid-burst.
        private func cancelSettled() {
            settledWork?.cancel()
            settledWork = nil
        }

        private func scheduleSettled() {
            cancelSettled()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                settledWork = nil
                // The card's end schedules again; a glide or a press without the card is waited out here.
                guard cardRect == nil else { return }
                guard !scroller.isGliding, verticalHoldRecognizer?.isTrackingPress != true else {
                    scheduleSettled()
                    return
                }
                if usesGlassRows { deliverGlassFocus() }
                if scrollReportDeferred { reportScroll() }
                if reportsMotion {
                    reportsMotion = false
                    parentView?.motionChanged(false)
                }
                if usesGlassRows { schedulePoolWarmup() }
            }
            settledWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + PrototypeGuideMotion.settleDelay, execute: work)
        }
        private var glassCache: [LiveTVGuideRowID: PrototypeGuideGlassRowInput] = [:]

        // MARK: Spare programme cells

        private var poolWarmupScheduled = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if usesGlassRows { schedulePoolWarmup() }
            #if DEBUG && os(iOS)
            GuideTravelProbe.startInAppIfRequested()
            #endif
        }

        private func schedulePoolWarmup() {
            guard !poolWarmupScheduled else { return }
            poolWarmupScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                poolWarmupScheduled = false
                warmRowPools()
            }
        }

        private func warmRowPools() {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.warmPools", frameSpanStart) }
            #endif
            guard collectionView.window != nil, !scroller.isGliding, !reportsMotion, cardRect == nil,
                  verticalHoldRecognizer?.isTrackingPress != true else { return }
            let rows = collectionView.visibleCells.compactMap { ($0 as? Cell)?.glass }
            let target = PrototypeGuideCellWarmup.cellCount(busiestRow: rows.map(\.shownCellCount).max() ?? 0)
            let deadline = CACurrentMediaTime() + PrototypeGuideCellWarmup.slice
            for row in rows where !row.prewarm(to: target, until: deadline) {
                schedulePoolWarmup()
                return
            }
        }
        private var glassCacheKey: AnyHashable?
        /// The glass control UIKit focus is on now, and the one last reported to SwiftUI.
        private var glassFocused: LiveTVGuideFocusTarget?
        private var glassDelivered: LiveTVGuideFocusTarget?
        private var glassLossScheduled = false
        /// A requested focus (restoration, Now, a row move) waiting for its control to be drawn.
        private var pendingFocus: LiveTVGuideFocusTarget?
        private var pendingRetryScheduled = false
        /// Retries of the same pending request. A request that can never land (its control is never drawn, or focus is already
        /// there unreported) is dropped after `PrototypeGuideFocusRetry.limit`, so it cannot pull focus back every frame.
        private var pendingRetries = 0
        /// Where a programmatic focus update should land. An update only takes effect when requested from an environment
        /// that holds focus, so it goes through this controller, which then prefers the target. From elsewhere on the page,
        /// SwiftUI brings focus into the list first and the list steers it to the target.
        private var redirectTarget: LiveTVGuideFocusTarget?
        private weak var redirectView: UIView?
        private var staleGlassRows: Set<LiveTVGuideRowID> = []
        private var glassRefreshScheduled = false

        var glassRowDefersFocusLook: Bool { focusGate.isDeferred }

        func glassRow(_ row: PrototypeGuideGlassRow, focusChanged target: LiveTVGuideFocusTarget, isFocused: Bool) {
            var requested = false
            if isFocused {
                glassFocused = target
                requested = pendingFocus == target
                if let redirect = redirectTarget, redirect != target, pendingFocus == redirect {
                    // Focus came in from elsewhere and missed: steer it once more.
                    DispatchQueue.main.async { [weak self] in
                        guard let self, pendingFocus == redirect else { return }
                        requestFocus(redirect)
                    }
                } else if redirectTarget == nil, pendingFocus != nil, !requested {
                    // The viewer moved on: an older request no longer applies.
                    pendingFocus = nil
                }
                redirectTarget = nil
                if requested { pendingFocus = nil }
            } else if glassFocused == target {
                glassFocused = nil
            }
            // Up/Down reports once the move ends (`endFocusCard`): re-rendering the screen mid-glide drops frames.
            guard cardRect == nil || requested else { return }
            if requested, cardRect != nil || scroller.isGliding {
                // A hold landing (or a jump) while the guide still moves: report once it is still.
                scheduleSettled()
                return
            }
            if !requested, isFocused, glassDelivered != nil {
                // A Left/Right move inside the guide: reported once the guide is still, as Up/Down is. The report re-renders
                // the browser and the hero, which cost a frame on every press when it came at once.
                scheduleSettled()
                return
            }
            if requested { cancelSettled() }
            else if settledWork != nil { return }
            if glassFocused != nil {
                deliverGlassFocus()
            } else if !glassLossScheduled {
                // Losing focus is reported after the focus update, so a move to another control is one change.
                glassLossScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    glassLossScheduled = false
                    if cardRect == nil { deliverGlassFocus() }
                }
            }
        }

        #if os(iOS)
        func glassRow(_ row: PrototypeGuideGlassRow, touched target: LiveTVGuideFocusTarget) {
            pendingFocus = nil
            redirectTarget = nil
            cancelSettled()
            glassFocused = target
            deliverGlassFocus()
        }
        #endif

        private func deliverGlassFocus() {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.deliverFocus", frameSpanStart) }
            #endif
            guard let parentView, glassFocused != glassDelivered else { return }
            // Reporting re-renders the page: never while the guide moves. `endFocusCard` schedules the report.
            if cardRect != nil || scroller.isGliding {
                scheduleSettled()
                return
            }
            let previous = glassDelivered
            glassDelivered = glassFocused
            if let glassFocused {
                parentView.glassFocusChanged(glassFocused, true)
            } else if let previous {
                parentView.glassFocusChanged(previous, false)
            }
        }

        private func setFocusDeferred(_ deferred: Bool) {
            guard focusGate.isDeferred != deferred else { return }
            focusGate.isDeferred = deferred
            // Concrete class casts: a cast to the protocol is a conformance lookup, which took ~3 ms on a press.
            switch focusedItem {
            case let cell as PrototypeGuideGlassCell: cell.refreshFocusLook()
            case let plate as PrototypeGuideGlassPlate: plate.refreshFocusLook()
            default: break
            }
        }

        /// The glass row's model, read under observation: when data it read changes (listings, logos, reminders), the row
        /// is rebuilt once, without waiting for a SwiftUI update of the guide.
        private func trackedGlassInput(
            _ row: LiveTVGuideRowID, _ make: (LiveTVGuideRowID) -> PrototypeGuideGlassRowInput?
        ) -> PrototypeGuideGlassRowInput? {
            let key = parentView?.glassInputs
            if key == nil || key != glassCacheKey {
                glassCache.removeAll(keepingCapacity: true)
                glassCacheKey = key
            }
            if key != nil, let cached = glassCache[row] { return cached }
            let input = withObservationTracking { frameSpan("list.rowInput") { make(row) } } onChange: { [weak self] in
                // Called as the data is about to change; rebuild once it has.
                DispatchQueue.main.async { self?.glassRowChanged(row) }
            }
            if key != nil, let input {
                if glassCache.count >= 256 {
                    let visible = Set(collectionView.visibleCells.compactMap { ($0 as? Cell)?.glassRowID })
                    glassCache = glassCache.filter { visible.contains($0.key) }
                }
                glassCache[row] = input
            }
            return input
        }

        private func glassRowChanged(_ row: LiveTVGuideRowID) {
            glassCache[row] = nil
            staleGlassRows.insert(row)
            guard !glassRefreshScheduled else { return }
            glassRefreshScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                glassRefreshScheduled = false
                #if DEBUG
                let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.rowsChanged", frameSpanStart) }
                #endif
                let rows = staleGlassRows
                staleGlassRows.removeAll()
                for case let cell as Cell in collectionView.visibleCells {
                    guard let id = cell.glassRowID, rows.contains(id) else { continue }
                    configure(cell, row: id)
                }
            }
        }

        /// Draws the card's ink on the glass rows it covers (nothing for the plate's card, which is a quiet fill).
        private func inkGlassRows() {
            guard usesGlassRows else { return }
            let offset = collectionView.contentOffset
            let rect = cardRect.flatMap { focusCard.isHidden || focusCard.isPlate ? nil : $0.offsetBy(dx: offset.x, dy: offset.y) }
            let alpha = focusCard.alpha
            for case let cell as Cell in collectionView.visibleCells {
                guard let glass = cell.glass else { continue }
                let covered = rect.map { cell.frame.intersects($0) } ?? false
                if covered || glass.hasInk { glass.applyInk(card: covered ? rect : nil, in: collectionView, alpha: alpha) }
            }
        }

        func requestFocus(_ target: LiveTVGuideFocusTarget) {
            pendingRetries = 0
            requestFocus(target, scrolls: true)
        }

        private func requestFocus(_ target: LiveTVGuideFocusTarget, scrolls: Bool) {
            guard usesGlassRows, let index = indices[target.rowID] else { return }
            pendingFocus = target
            let path = IndexPath(item: index, section: 0)
            if scrolls, collectionView.cellForItem(at: path) == nil {
                collectionView.layoutIfNeeded()
                if collectionView.cellForItem(at: path) == nil {
                    parentView?.scrollController.scrollTo(target.rowID, anchor: .center)
                    collectionView.layoutIfNeeded()
                }
            }
            guard let cell = collectionView.cellForItem(at: path) as? Cell, cell.glassRowID == target.rowID,
                  let view = cell.glass?.focusView(for: target) else { return }
            view.superview?.layoutIfNeeded()
            moveFocus(to: view, target: target)
            // UIKit's own answer wins: the control may hold focus without having reported it as this target.
            if glassFocused != target, UIFocusSystem.focusSystem(for: collectionView)?.focusedItem === view {
                glassFocused = target
            }
            if glassFocused == target {
                // Already there, so no focus change reports it: confirm it now.
                pendingFocus = nil
                redirectTarget = nil
                deliverGlassFocus()
            }
        }

        private func schedulePendingFocusRetry() {
            guard !pendingRetryScheduled else { return }
            pendingRetryScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pendingRetryScheduled = false
                guard let pendingFocus else { return }
                pendingRetries += 1
                guard PrototypeGuideFocusRetry.allows(attempt: pendingRetries) else {
                    self.pendingFocus = nil
                    pendingRetries = 0
                    return
                }
                requestFocus(pendingFocus, scrolls: false)
            }
        }

        private func moveFocus(to view: UIView, target: LiveTVGuideFocusTarget) {
            guard let system = UIFocusSystem.focusSystem(for: collectionView) else { return }
            redirectTarget = target
            redirectView = view
            defer { redirectView = nil }
            if (system.focusedItem as? UIView)?.isDescendant(of: collectionView) == true {
                system.requestFocusUpdate(to: self)
                system.updateFocusIfNeeded()
            } else {
                parentView?.requestListFocus()
            }
            if system.focusedItem === view { redirectTarget = nil }
        }

        fileprivate func preferredView(in cell: Cell? = nil) -> UIView? {
            let view = redirectView ?? redirectTarget.flatMap { target in
                indices[target.rowID].flatMap { index in
                    (collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? Cell)?.glass?.focusView(for: target)
                }
            }
            guard let view else { return nil }
            if let cell, !view.isDescendant(of: cell) { return nil }
            return view
        }

        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            if let view = preferredView() { return [view] }
            return super.preferredFocusEnvironments
        }

        override func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
            guard let row = redirectTarget?.rowID, let index = indices[row] else { return nil }
            return IndexPath(item: index, section: 0)
        }

        // MARK: Up/Down motion

        /// Whether Up/Down moves glide with the focus card (not under Reduce Motion or VoiceOver, where tvOS's own
        /// focus scrolling and the cells' own focus look stay as they are).
        private var glides: Bool {
            swiftUIEnvironment?.accessibilityReduceMotion != true && !UIAccessibility.isReduceMotionEnabled
                && !UIAccessibility.isVoiceOverRunning
        }

        /// An Up/Down move is under way: the list glides itself, and tvOS's focus scrolling is redirected.
        private var ownsVerticalMotion: Bool { cardRect != nil }

        /// Where the list rests for focus on row `index`: where it is (or is gliding to) while the row has
        /// `PrototypeGuideMotion.edgeRows` whole rows beyond it, otherwise the nearest row edge that shows them.
        private func revealOffset(row index: Int) -> CGFloat? {
            let height = collectionView.bounds.height
            guard rowIDs.indices.contains(index), height > 0 else { return nil }
            let margin = PrototypeGuideMotion.edgeRows
            let last = rowIDs.count - 1
            let path = { (item: Int) in IndexPath(item: min(last, max(0, item)), section: 0) }
            guard let above = guideLayout.layoutAttributesForItem(at: path(index - margin))?.frame,
                  let below = guideLayout.layoutAttributesForItem(at: path(index + margin))?.frame else { return nil }
            var y = scroller.isGliding ? scroller.destination : collectionView.contentOffset.y
            // A row's frame ends with the gap under it.
            let bottom = below.maxY - PrototypeLayout.rowGap - height
            if y < bottom - 0.5 { y = guideLayout.verticalStop(for: bottom, height: height, movingDown: true) ?? bottom }
            let top = above.minY - guideLayout.lead
            if y > top + 0.5 { y = guideLayout.verticalStop(for: top, height: height, movingDown: false) ?? top }
            let maxY = max(0, guideLayout.collectionViewContentSize.height - height)
            return min(maxY, max(0, y))
        }

        private func glideToReveal(row index: Int) {
            guard let y = revealOffset(row: index) else { return }
            guard scroller.isGliding || abs(collectionView.contentOffset.y - y) >= 0.5 else { return }
            rowEdgeSettle?.cancel()
            settledY = y
            scroller.glide(to: y)
        }

        /// The focused look the card stands in for, in the list's content coordinates: a programme is clipped to the
        /// visible timeline, as its cell is.
        private func cardFrame(for item: (any UIFocusItem)?) -> CGRect? {
            guard let frame = NativeFocusRegion.frame(of: item, in: collectionView) else { return nil }
            guard timelineRange(of: item) != nil else { return frame }
            let geometry = guideLayout.horizontal
            let bounds = collectionView.bounds
            let lower = geometry.isRTL ? bounds.minX : bounds.minX + geometry.pinnedWidth
            let upper = geometry.isRTL ? bounds.maxX - geometry.pinnedWidth : bounds.maxX
            let minX = max(frame.minX, lower), maxX = min(frame.maxX, upper)
            return maxX > minX ? CGRect(x: minX, y: frame.minY, width: maxX - minX, height: frame.height) : frame
        }

        /// An Up/Down press: the card takes over the focused look from `item` and follows focus to the next row.
        private func beginFocusCard(from item: any UIFocusItem) {
            cancelSettled()
            if !reportsMotion {
                reportsMotion = true
                parentView?.motionChanged(true)
            }
            cardLitAt = nil
            if cardRect == nil {
                guard let frame = cardFrame(for: item) else { return }
                let offset = collectionView.contentOffset
                cardRect = frame.offsetBy(dx: -offset.x, dy: -offset.y)
                cardVelocity = (0, 0, 0, 0)
                cardTime = CACurrentMediaTime()
                cardTarget = item
                cardIsHeld = false
                focusCard.style(isPlate: isInLeadingColumn(item))
                focusCard.alpha = 1
                // Shown before it is placed: the ink and the edge fade's exemption skip a hidden card, which left the
                // press's first frame a blank white card.
                focusCard.isHidden = false
                placeFocusCard()
                positionedCollection.locksVerticalOffset = true
            }
            setFocusDeferred(true)
            if cardLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(focusCardStep(_:)))
                link.add(to: .main, forMode: .common)
                cardLink = link
            }
        }

        /// The card moves only here, once a frame, toward where the focused control comes to rest on screen.
        @objc private func focusCardStep(_ link: CADisplayLink) {
            guard let shown = cardRect else { return endFocusCard() }
            #if DEBUG
            pacingProbe.noteMotion()
            #endif
            let now = CACurrentMediaTime()
            if let row = pendingHeldRow, !scroller.isGliding {
                // A released hold lands focus once the list has stopped, so the row is there to take it.
                pendingHeldRow = nil
                lastVerticalPress = now
                if rowIDs.indices.contains(row) { focusHeldRow(rowIDs[row]) }
                guideLayout.pinnedFocusIndex = nil
            }
            let offset = collectionView.contentOffset
            let destination = scroller.isGliding ? scroller.destination : offset.y
            let target = cardTarget as? any UIFocusItem
            let resting = cardFrame(for: target)?.offsetBy(dx: -offset.x, dy: -destination) ?? shown
            let time = link.targetTimestamp
            let dt = CGFloat(min(max(0, time - cardTime), 0.05))
            cardTime = time
            var v = cardVelocity
            let x = PrototypeGuideMotion.springStep(shown.minX, resting.minX, &v.0, dt)
            let y = PrototypeGuideMotion.springStep(shown.minY, resting.minY, &v.1, dt)
            let w = PrototypeGuideMotion.springStep(shown.width, resting.width, &v.2, dt)
            let h = PrototypeGuideMotion.springStep(shown.height, resting.height, &v.3, dt)
            let arrived = abs(x - resting.minX) < 0.5 && abs(y - resting.minY) < 0.5
                && abs(w - resting.width) < 0.5 && abs(h - resting.height) < 0.5
                && max(abs(v.0), abs(v.1), abs(v.2), abs(v.3)) < 20
            cardVelocity = arrived ? (0, 0, 0, 0) : v
            cardRect = arrived ? resting : CGRect(x: x, y: y, width: w, height: h)
            // A held button shows no focus: the card fades out until the list settles.
            let alpha: CGFloat = cardIsHeld ? 0 : 1
            if focusCard.alpha != alpha {
                let next = focusCard.alpha + (alpha - focusCard.alpha) * (1 - exp(-45 * dt))
                focusCard.alpha = abs(next - alpha) < 0.02 ? alpha : next
            }
            placeFocusCard()
            if let lit = cardLitAt {
                // The gate is open: the cell draws its focused look within a frame or two, then the card goes.
                if now - lit >= PrototypeGuideMotion.cardHandoff { endFocusCard() }
                return
            }
            let pause = cardIsHeld ? PrototypeGuideMotion.heldLightUpPause
                : tapsAreQuick ? PrototypeGuideMotion.quickTapLightUpPause : PrototypeGuideMotion.lightUpPause
            if arrived, !scroller.isGliding, pendingHeldRow == nil, acceleratedHoldIndex == nil,
               verticalHoldRecognizer?.isTrackingPress != true, target != nil, focusedItem === target,
               now - lastVerticalPress >= pause {
                setFocusDeferred(false)
                cardLitAt = now
            }
        }

        private func focusHeldRow(_ row: LiveTVGuideRowID) {
            if acceleratedHoldInLeadingColumn {
                parentView?.focusChannel?(row)
            } else if let focusRow = parentView?.focusAdjacentCurrent ?? parentView?.focusAcceleratedRow {
                focusRow(row)
            } else {
                parentView?.focusChannel?(row)
            }
        }

        /// Keeps the card at its place on screen as the list scrolls beneath it.
        private func placeFocusCard() {
            guard let rect = cardRect else { return }
            let offset = collectionView.contentOffset
            focusCard.place(rect.offsetBy(dx: offset.x, dy: offset.y))
            inkGlassRows()
            updateEdgeFade()
        }

        /// The move is over or went elsewhere: the focused control draws its own look again.
        private func endFocusCard() {
            cardLink?.invalidate()
            cardLink = nil
            pendingHeldRow = nil
            cardLitAt = nil
            cardIsHeld = false
            cardTarget = nil
            if guideLayout.pinnedFocusIndex != nil { guideLayout.pinnedFocusIndex = nil }
            positionedCollection.locksVerticalOffset = false
            if cardRect != nil {
                cardRect = nil
                focusCard.isHidden = true
                focusCard.alpha = 1
            }
            setFocusDeferred(false)
            inkGlassRows()
            refreshFocusedFrame()
            updateEdgeFade()
            if usesGlassRows || scrollReportDeferred || reportsMotion { scheduleSettled() }
        }

        func cancelVerticalHold() {
            acceleratedHoldTimer?.invalidate()
            acceleratedHoldTimer = nil
            acceleratedHoldIndex = nil
            verticalHoldRecognizer?.cancelActiveHold()
            if guideLayout.pinnedPressIndex != nil {
                guideLayout.pinnedPressIndex = nil
            }
        }

        /// Whether Up/Down presses may be taken from the focus engine now (`moveVertically`). The window's own
        /// focus movement waits on the press recognizer only then.
        var takesVerticalPresses: Bool {
            guard usesGlassRows, glides, let item = focusedItem, rowIndex(of: item) != nil else { return false }
            return isInLeadingColumn(item) || parentView?.focusAdjacentCurrent != nil
        }

        /// Up/Down on a guide row, taken from the focus engine: focus lands on the adjacent row's control at once,
        /// the channel plate from a plate and otherwise the programme airing now (straight Up/Down's entry). tvOS's
        /// directional search snapshots every focus region under its search area, deep into each row, on every press,
        /// and the guide then redirected most of its landings to the airing programme anyway. Returns false to leave
        /// the press to tvOS: at either end, while the timeline is browsed, or with the row not built.
        func moveVertically(down: Bool) -> Bool {
            guard takesVerticalPresses, let item = focusedItem, let index = rowIndex(of: item) else { return false }
            // A released hold's landing is pending, and `prepareVerticalHold` moved it on: the press is taken.
            if pendingHeldRow != nil { return true }
            let next = index + (down ? 1 : -1)
            guard rowIDs.indices.contains(next) else { return false }
            // Focus waits on a row scrolled out of the built rows (the focus search answers only the viewport, so Up
            // found nothing above it): glide the list to the adjacent row and land there once it stops.
            if collectionView.cellForItem(at: IndexPath(item: next, section: 0)) == nil, cardRect != nil {
                pendingHeldRow = next
                glideToReveal(row: next)
                return true
            }
            guard let cell = collectionView.cellForItem(at: IndexPath(item: next, section: 0)) as? Cell,
                  cell.glassRowID == rowIDs[next], let glass = cell.glass,
                  let target = isInLeadingColumn(item) ? glass.plateTarget : glass.entryTarget,
                  let view = glass.focusView(for: target), view.canBecomeFocused else { return false }
            moveFocus(to: view, target: target)
            return UIFocusSystem.focusSystem(for: collectionView)?.focusedItem === view
        }

        private func prepareVerticalHold(movingDown: Bool) -> Bool {
            guard !rowIDs.isEmpty, let item = focusedItem, let index = rowIndex(of: item) else { return false }
            if let pending = pendingHeldRow,
               let next = PrototypeGuideVerticalScrollAccelerator.pendingLanding(
                   pending, rowCount: rowIDs.count, movingDown: movingDown
               ) {
                // A released hold still lands once the list stops. This press goes on from that row, not from the row
                // focus waits on: the glide may have scrolled it out of the built rows, and the press then found nothing
                // above it and left focus stranded off screen.
                pendingHeldRow = next
                guideLayout.pinnedPressIndex = index
                acceleratedHoldMovingDown = movingDown
                acceleratedHoldInLeadingColumn = isLeadingColumnFocused
                tapsAreQuick = true
                lastVerticalPress = CACurrentMediaTime()
                glideToReveal(row: next)
                return true
            }
            // Up at row 0 belongs to `topExit` (focus heading); Down at the last row has nowhere to go.
            if !movingDown, index == 0 { return false }
            if movingDown, index >= rowIDs.count - 1 { return false }
            // Pin the originating cell in the layout while the arrow key is held so UICollectionView
            // does not detach it from the responder chain and cancel the active UIPress.
            guideLayout.pinnedPressIndex = index
            acceleratedHoldMovingDown = movingDown
            acceleratedHoldInLeadingColumn = isLeadingColumnFocused
            let now = CACurrentMediaTime()
            tapsAreQuick = cardRect != nil && now - lastVerticalPress < PrototypeGuideMotion.quickTapGap
            lastVerticalPress = now
            pendingHeldRow = nil
            if glides { beginFocusCard(from: item) }
            return true
        }

        private func activateVerticalHold(movingDown: Bool) {
            guard !rowIDs.isEmpty else { cancelVerticalHold(); return }
            // A hold that starts while a landing is pending goes on from that row.
            let current = pendingHeldRow ?? rowIndex(of: focusedItem) ?? guideLayout.pinnedPressIndex ?? 0
            pendingHeldRow = nil
            if !movingDown, current == 0 { cancelVerticalHold(); return }
            if movingDown, current >= rowIDs.count - 1 { cancelVerticalHold(); return }
            acceleratedHoldMovingDown = movingDown
            acceleratedHoldInLeadingColumn = isLeadingColumnFocused
            acceleratedHoldIndex = current
            acceleratedHoldStartedAt = ProcessInfo.processInfo.systemUptime - PrototypeGuideVerticalScrollAccelerator.holdDelay
            if cardRect != nil {
                cardIsHeld = true
                guideLayout.pinnedFocusIndex = current
            }
            stepVerticalHold()
        }

        private func stepVerticalHold() {
            acceleratedHoldTimer?.invalidate()
            acceleratedHoldTimer = nil
            guard let current = acceleratedHoldIndex, !rowIDs.isEmpty else {
                endVerticalHold()
                return
            }
            let held = max(0, ProcessInfo.processInfo.systemUptime - acceleratedHoldStartedAt)
            let step = PrototypeGuideVerticalScrollAccelerator.step(heldDuration: held, rowCount: rowIDs.count)
            guard let targetIndex = PrototypeGuideVerticalScrollAccelerator.nextIndex(
                from: current, rowCount: rowIDs.count, step: step.rows, movingDown: acceleratedHoldMovingDown
            ) else {
                endVerticalHold()
                return
            }
            acceleratedHoldIndex = targetIndex
            lastVerticalPress = CACurrentMediaTime()
            if cardRect != nil {
                // The list glides toward the held row; focus follows once the list stops (see `focusCardStep`).
                glideToReveal(row: targetIndex)
            } else {
                scrollAndFocusAcceleratedRow(at: targetIndex, movingDown: acceleratedHoldMovingDown)
            }
            // Common modes: a default-mode timer stops while the list reports scrolling, which froze a hold mid-way.
            let timer = Timer(timeInterval: step.interval, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.stepVerticalHold() }
            }
            RunLoop.main.add(timer, forMode: .common)
            acceleratedHoldTimer = timer
        }

        private func scrollAndFocusAcceleratedRow(at index: Int, movingDown: Bool) {
            guard rowIDs.indices.contains(index),
                  let rowFrame = guideLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
            let height = collectionView.bounds.height
            let currentY = collectionView.contentOffset.y
            let maxY = max(0, collectionView.contentSize.height - height)
            var targetY = currentY
            if movingDown, rowFrame.maxY > currentY + height {
                let desired = min(maxY, max(0, rowFrame.maxY - height))
                targetY = guideLayout.verticalStop(for: desired, height: height, keeping: rowFrame) ?? desired
            } else if !movingDown, rowFrame.minY < currentY {
                let desired = min(maxY, max(0, rowFrame.minY - guideLayout.lead))
                targetY = guideLayout.verticalStop(for: desired, height: height, keeping: rowFrame) ?? desired
            }
            if abs(targetY - currentY) > 0.5 {
                rowEdgeSettle?.cancel()
                settledY = targetY
                collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: targetY), animated: false)
                collectionView.layoutIfNeeded()
            }
            let row = rowIDs[index]
            if acceleratedHoldInLeadingColumn {
                parentView?.focusChannel?(row)
            } else if let focusRow = parentView?.focusAdjacentCurrent ?? parentView?.focusAcceleratedRow {
                focusRow(row)
            } else {
                parentView?.focusChannel?(row)
            }
        }

        private func endVerticalHold() {
            acceleratedHoldTimer?.invalidate()
            acceleratedHoldTimer = nil
            let finalIndex = acceleratedHoldIndex
            acceleratedHoldIndex = nil
            if guideLayout.pinnedPressIndex != nil {
                guideLayout.pinnedPressIndex = nil
            }
            if let finalIndex, rowIDs.indices.contains(finalIndex), cardRect != nil {
                lastVerticalPress = CACurrentMediaTime()
                pendingHeldRow = finalIndex
            } else if let finalIndex, rowIDs.indices.contains(finalIndex) {
                let row = rowIDs[finalIndex]
                if acceleratedHoldInLeadingColumn {
                    parentView?.focusChannel?(row)
                } else if let focusRow = parentView?.focusAdjacentCurrent ?? parentView?.focusAcceleratedRow {
                    focusRow(row)
                }
            }
            scheduleRowEdgeSettle()
        }

        /// Touch: the list is moving (see `noteTouchMotion`); the report is made once it is still.
        private var defersScrollReport: Bool {
            #if os(iOS)
            reportsMotion
            #else
            false
            #endif
        }

        private func reportScroll() {
            guard !scrollReportScheduled else { return }
            scrollReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scrollReportScheduled = false
                if self.cardRect != nil || self.scroller.isGliding || self.defersScrollReport {
                    // Mid-move: reporting re-renders the page and re-pages listings around the new row. Report where the
                    // move ends instead (`endFocusCard`).
                    self.scrollReportDeferred = true
                    return
                }
                self.scrollReportDeferred = false
                guard let parentView = self.parentView,
                      parentView.scrollController.collection === self.collectionView, self.collectionView.window != nil,
                      self.positionedCollection.pendingPlacement == nil else { return }
                // The top row from layout geometry, not `indexPathsForVisibleItems`: the collection keeps the focused cell
                // alive after it scrolls away, which pinned the reported row (and the guide listings loaded around it) to
                // where focus had been.
                let row = self.anchor(atOffset: self.collectionView.contentOffset.y)?.row
                let y = self.collectionView.contentOffset.y + self.collectionView.adjustedContentInset.top
                if self.lastVerticalReport?.0 != row || self.lastVerticalReport?.1 != y {
                    self.lastVerticalReport = (row, y)
                    parentView.scrolled(row, y)
                }
                if let anchor = self.anchor(atOffset: self.collectionView.contentOffset.y) {
                    parentView.viewportChanged?(anchor.row, anchor.relativeOffset)
                }
            }
        }
    }

    final class Cell: UICollectionViewCell {
        /// The UIKit glass row, when the list draws its rows with it (`glassRow`).
        private(set) var glass: PrototypeGuideGlassRow?
        var glassRowID: LiveTVGuideRowID?
        weak var owner: Controller?
        var hostedRowID: LiveTVGuideRowID? { glassRowID ?? stationaryState?.id }

        func installGlass() -> PrototypeGuideGlassRow {
            if let glass { return glass }
            let row = PrototypeGuideGlassRow()
            contentView.insertSubview(row.stationary, belowSubview: scrollingClip)
            scrollingClip.addSubview(row.programmes)
            glass = row
            return row
        }

        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            if let view = owner?.preferredView(in: self) { return [view] }
            return super.preferredFocusEnvironments
        }

        var stationaryHost: UIHostingController<HostedRow<Stationary>>?
        var scrollingHost: UIHostingController<HostedRow<Scrolling>>?
        var stationaryState: RowState<Stationary>?
        var scrollingState: RowState<Scrolling>?
        var revision: Revision?
        var hosts: [UIViewController] { [stationaryHost as UIViewController?, scrollingHost as UIViewController?].compactMap { $0 } }
        let scrollingClip: UIView = GuideTimelineClipView()
        private var attributes: PrototypeGuideCollectionLayout.RowAttributes?
        /// The hosts' content changed (a row was bound, or its environment changed) and must render in the next layout pass.
        /// A timeline shift only moves the hosts and the clip, which never changes what a host draws.
        var needsHostRender = true
        #if DEBUG
        /// For tests: how many layout passes rendered this cell's hosts synchronously.
        private(set) var hostRenderCount = 0
        #endif
        private var hostedSizes: [CGSize] = []

        override var canBecomeFocused: Bool { false }

        override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
            super.apply(layoutAttributes)
            attributes = layoutAttributes as? PrototypeGuideCollectionLayout.RowAttributes
            setNeedsLayout()
        }

        override func layoutSubviews() {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("cell.layout", frameSpanStart) }
            #endif
            super.layoutSubviews()
            guard let attributes else { return }
            let geometry = attributes.horizontal
            let x = attributes.physicalOffset
            let height = bounds.height
            stationaryHost?.view.frame = CGRect(x: x, y: 0, width: geometry.width, height: height)
            let clip = geometry.scrollingClip(at: x)
            scrollingClip.frame = CGRect(x: clip.minX, y: 0, width: clip.width, height: height)
            // Equal shifts of frame and bounds keep the programme host fixed in content coordinates.
            scrollingClip.bounds.origin.x = clip.minX
            if let glass {
                let stationary = CGRect(x: x, y: 0, width: geometry.width, height: height)
                let programmes = CGRect(x: geometry.isRTL ? 0 : geometry.pinnedWidth, y: 0,
                                        width: geometry.contentWidth - geometry.pinnedWidth, height: height)
                let resized = glass.stationary.bounds.size != stationary.size || glass.programmes.bounds.size != programmes.size
                glass.stationary.frame = stationary
                glass.programmes.frame = programmes
                if resized { glass.layoutPlanes() }
                glass.setOffset(geometry.logical(x))
                return
            }
            scrollingHost?.view.frame = CGRect(x: geometry.isRTL ? 0 : geometry.pinnedWidth, y: 0,
                width: geometry.contentWidth - geometry.pinnedWidth, height: height)
            // Render both planes in this pass, so a row's station and programmes appear in the same frame. Only when
            // the content or a host's size changed: a shift moves the (unchanged) hosts, and rendering every visible
            // row synchronously inside the shift's animation block was a 100-160 ms main-thread stall.
            let sizes = [stationaryHost?.view.bounds.size ?? .zero, scrollingHost?.view.bounds.size ?? .zero]
            guard needsHostRender || sizes != hostedSizes else { return }
            needsHostRender = false
            hostedSizes = sizes
            #if DEBUG
            hostRenderCount += 1
            #endif
            stationaryHost?.view.layoutIfNeeded()
            scrollingHost?.view.layoutIfNeeded()
        }

        override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
            layoutAttributes
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            contentView.backgroundColor = .clear
            preservesSuperviewLayoutMargins = false
            insetsLayoutMarginsFromSafeArea = false
            layoutMargins = .zero
            contentView.preservesSuperviewLayoutMargins = false
            contentView.layoutMargins = .zero
            scrollingClip.clipsToBounds = true
            contentView.addSubview(scrollingClip)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
}

/// Native focus is free to move and vertically reveal its selection, but the
/// guide, not UIKit's full-card reveal heuristic, chooses horizontal targets.
#if DEBUG && os(iOS)
/// The touch guide-travel probe's finger: moves the timeline one display frame at a time, through the same offset and
/// `scrollViewDidScroll` path as a horizontal drag.
/// Not constrained to `UIScrollView`: casting to that superclass-constrained existential crashed the optimized
/// presentation host (an over-release when the probe's pan began).
protocol GuideTimelineDragging: AnyObject {
    var timelineDragRange: ClosedRange<CGFloat> { get }
    var timelineDragX: CGFloat { get }
    func dragTimeline(toX x: CGFloat)
}
#endif

private final class GuideCollectionView: UICollectionView {
    /// The focus engine's search: see `PrototypeGuideCollectionLayout.answersOnlyViewport`.
    override func focusItems(in rect: CGRect) -> [any UIFocusItem] {
        guard let layout = collectionViewLayout as? PrototypeGuideCollectionLayout else { return super.focusItems(in: rect) }
        layout.answersOnlyViewport = true
        layout.cutQuery = false
        let items = super.focusItems(in: rect)
        layout.answersOnlyViewport = false
        // UIKit keeps the attributes it validated for the searched rect; let the next layout pass ask again for the
        // rows the search was not given, so a glide into them builds them.
        if layout.cutQuery { layout.invalidateLayout() }
        return items
    }

    /// While the guide glides itself for Up/Down, only its own writes (and a touch drag) move the list vertically:
    /// tvOS's focus scrolling would otherwise pull it toward the focused row and fight the glide.
    var locksVerticalOffset = false
    private var ownedVerticalWrites = 0

    func owningVerticalOffset(_ body: () -> Void) {
        ownedVerticalWrites += 1
        defer { ownedVerticalWrites -= 1 }
        body()
    }

    private func admitted(_ offset: CGPoint) -> CGPoint {
        guard locksVerticalOffset, ownedVerticalWrites == 0, !isTracking else { return offset }
        let current = super.contentOffset.y
        // Let UIKit pull an offset back inside shrunken content.
        let maximum = max(0, contentSize.height - bounds.height)
        guard current >= 0, current <= maximum else { return offset }
        return CGPoint(x: offset.x, y: current)
    }

    /// The owner's visible-motion target for a timeline shift (about 100 ms).
    static let timelineDuration: TimeInterval = 0.1
    private var timelineAnimator: UIViewPropertyAnimator?
    private var timelineTarget: CGFloat?
    /// Where the shift in flight is going, nil when the timeline is at rest.
    var animatingTimelineX: CGFloat? { timelineAnimator == nil ? nil : timelineTarget }
    var pendingPlacement: (index: Int, relativeOffset: CGFloat)?
    var attached: (() -> Void)?
    var detached: (() -> Void)?
    /// Called after layout installs a pending placement, so the placed position is reported even when the offset did not move.
    var placed: (() -> Void)?
    var failedFocusMove: ((UIFocusUpdateContext) -> Void)?
    #if DEBUG
    var didLayout: (() -> Void)?
    #endif

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let center = NotificationCenter.default
        let notification = UIFocusSystem.movementDidFailNotification
        center.removeObserver(self, name: notification, object: nil)
        guard window != nil else { stopTimelineMove(at: .end); detached?(); return }
        center.addObserver(self, selector: #selector(focusMovementFailed(_:)), name: notification, object: nil)
        attached?()
    }

    @objc private func focusMovementFailed(_ notification: Notification) {
        guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                as? UIFocusUpdateContext else { return }
        failedFocusMove?(context)
    }

    override func layoutSubviews() {
        #if DEBUG
        let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("collection.layout", frameSpanStart) }
        #endif
        let placing = pendingPlacement != nil && !bounds.isEmpty
        defer { if placing { placed?() } }
        if let placement = pendingPlacement, !bounds.isEmpty {
            pendingPlacement = nil
            // SwiftUI resizes the represented view before layout. UIScrollView clamps against
            // its old (initially zero) content size during that resize. Install the new extent
            // and origin together, before UICollectionView asks for visible cells.
            let layout = collectionViewLayout
            if let frame = layout.layoutAttributesForItem(at: IndexPath(item: placement.index, section: 0))?.frame {
                let size = layout.collectionViewContentSize
                contentSize = size
                var top = min(max(0, frame.minY + placement.relativeOffset), max(0, size.height - bounds.height))
                #if os(iOS)
                // Touch: a restored or re-anchored list goes straight to a row edge, never cut and never settling after.
                if let guide = layout as? PrototypeGuideCollectionLayout,
                   let edge = guide.nearestRowEdge(to: top, height: bounds.height) { top = edge }
                #endif
                if contentOffset.y != top { contentOffset.y = top }
            }
        }
        super.layoutSubviews()
        #if DEBUG
        didLayout?()
        #endif
    }

    /// UIKit re-centres the vertical offset when the frame's height changes (the list is resized to whole sheet rows
    /// after its first layout), which would move the first visible row. Resizing keeps the offset, clamped to the content.
    override var frame: CGRect {
        get { super.frame }
        set {
            let offset = super.contentOffset.y
            let resized = !bounds.isEmpty && newValue.size != super.frame.size
            super.frame = newValue
            guard resized else { return }
            let restored = min(offset, max(0, contentSize.height - bounds.height))
            if super.contentOffset.y != restored { contentOffset.y = restored }
        }
    }

    /// True while the guide itself moves the timeline. UIScrollView's `setContentOffset(_:animated:)` assigns
    /// `contentOffset` internally, which reaches the override below; without this the guide's own horizontal
    /// moves were discarded with UIKit's, and focus walked off the right edge with the view standing still.
    private var isMovingTimeline = false

    /// Whether a horizontal offset is the guide's own: its timeline moves and, on touch, the viewer's drag and its fling.
    private var admitsHorizontal: Bool {
        #if os(iOS)
        isMovingTimeline || isTracking || isDecelerating
        #else
        isMovingTimeline
        #endif
    }

    override var contentOffset: CGPoint {
        get { super.contentOffset }
        set {
            let current = super.contentOffset
            let proposed = admitted(CGPoint(x: admitsHorizontal ? newValue.x : current.x, y: newValue.y))
            if proposed != current { super.contentOffset = proposed }
        }
    }

    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
        let proposed = admitted(CGPoint(x: admitsHorizontal ? contentOffset.x : super.contentOffset.x, y: contentOffset.y))
        if proposed != super.contentOffset { super.setContentOffset(proposed, animated: animated) }
    }

    /// The timeline shift is one system animation: the final offset is set once inside a `UIViewPropertyAnimator`
    /// block, so Core Animation renders the move on the render server (bounds, and the plates and clip that the layout
    /// pass inside the same block repositions in step), with no per-frame work in the app. Standard ease-out reads as
    /// fast and intentional: it starts at full speed and settles softly, in the owner's ~100 ms.
    func moveTimeline(toX x: CGFloat, animated: Bool) {
        let current = super.contentOffset.x
        guard animated, window != nil, abs(x - current) > 1 else {
            stopTimelineMove(at: .end)
            setTimelineX(x)
            return
        }
        // A new press retargets from where the move has reached: freeze at the presented position, then animate on.
        stopTimelineMove(at: .current)
        let animator = UIViewPropertyAnimator(duration: Self.timelineDuration, curve: .easeOut) { [self] in
            setTimelineX(x)
            layoutIfNeeded()
        }
        animator.isInterruptible = true
        animator.addCompletion { [weak self, weak animator] _ in
            if self?.timelineAnimator === animator { self?.timelineAnimator = nil }
        }
        timelineAnimator = animator
        timelineTarget = x
        animator.startAnimation()
    }

    #if DEBUG && os(iOS)
    var timelineDragRange: ClosedRange<CGFloat> {
        min(0, contentSize.width - bounds.width)...max(0, contentSize.width - bounds.width)
    }

    var timelineDragX: CGFloat { contentOffset.x }

    func dragTimeline(toX x: CGFloat) {
        stopTimelineMove()
        setTimelineX(x)
    }
    #endif

    private func setTimelineX(_ x: CGFloat) {
        guard super.contentOffset.x != x else { return }
        isMovingTimeline = true
        defer { isMovingTimeline = false }
        super.setContentOffset(CGPoint(x: x, y: super.contentOffset.y), animated: false)
    }

    private func stopTimelineMove(at position: UIViewAnimatingPosition = .end) {
        guard let animator = timelineAnimator else { return }
        timelineAnimator = nil
        animator.stopAnimation(false)
        animator.finishAnimation(at: position)
    }
}

#if DEBUG && os(iOS)
extension GuideCollectionView: GuideTimelineDragging {}
#endif

private final class GuideTimelineClipView: UIView {}

private final class GuideHorizontalPressRecognizer: UIGestureRecognizer {
    enum Action {
        case onPress(() -> Void)
        case onRelease(() -> Void)
    }

    private let actionForPress: (UIPress.PressType) -> Action?
    private var consumedPress: UIPress?
    private var releaseAction: (() -> Void)?

    init(actionForPress: @escaping (UIPress.PressType) -> Action?) {
        self.actionForPress = actionForPress
        super.init(target: nil, action: nil)
        allowedPressTypes = [NSNumber(value: UIPress.PressType.leftArrow.rawValue), NSNumber(value: UIPress.PressType.rightArrow.rawValue)]
        allowedTouchTypes = []
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { consumedPress != nil }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Ancestor navigation can begin before descendant press delivery.
        guard let view, let ancestor = otherGestureRecognizer.view,
              view !== ancestor, view.isDescendant(of: ancestor) else { return false }
        return otherGestureRecognizer.allowedPressTypes.contains {
            $0.intValue == UIPress.PressType.leftArrow.rawValue || $0.intValue == UIPress.PressType.rightArrow.rawValue
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
#if os(tvOS)
        guard let press = presses.first(where: { $0.type == .leftArrow || $0.type == .rightArrow }),
              DetailTransitionNavigation.navigationInputEpoch(in: view) != nil else {
            state = .failed
            return
        }
        guard let action = actionForPress(press.type) else { state = .failed; return }
        consumedPress = press
        switch action {
        case .onPress(let page):
            state = .began
            page()
        case .onRelease(let release):
            releaseAction = release
            state = .began
        }
#else
        state = .failed
#endif
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let consumedPress, presses.contains(where: { $0 === consumedPress }) else { return }
        let action = releaseAction
        state = .ended
        action?()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .cancelled }

    override func reset() {
        consumedPress = nil
        releaseAction = nil
        super.reset()
    }
}

/// Pure acceleration schedule and row-index stepping for continuous Up/Down arrow holds
/// in large Live TV guides.
struct PrototypeGuideVerticalScrollAccelerator {
    struct Step: Equatable {
        let rows: Int
        let interval: TimeInterval
    }

    static let holdDelay: TimeInterval = 0.35

    static func step(heldDuration: TimeInterval, rowCount: Int) -> Step {
        if heldDuration >= 4.0, rowCount > 1_500 {
            return Step(rows: 40, interval: 0.050)
        }
        if heldDuration >= 2.8, rowCount > 400 {
            return Step(rows: 15, interval: 0.050)
        }
        if heldDuration >= 1.8, rowCount > 120 {
            return Step(rows: 5, interval: 0.055)
        }
        if heldDuration >= 1.0, rowCount > 40 {
            return Step(rows: 2, interval: 0.065)
        }
        return Step(rows: 1, interval: 0.085)
    }

    static func nextIndex(from current: Int, rowCount: Int, step: Int, movingDown: Bool) -> Int? {
        guard rowCount > 0, step > 0 else { return nil }
        let clampedCurrent = min(rowCount - 1, max(0, current))
        let target = movingDown
            ? min(rowCount - 1, clampedCurrent + step)
            : max(0, clampedCurrent - step)
        return target == clampedCurrent ? nil : target
    }

    /// Where a press taken while a released hold's landing is pending sends that landing: one row on, held at either end
    /// (the press is still taken, so it never moves focus from the row focus waits on). Nil without a valid landing.
    static func pendingLanding(_ pending: Int, rowCount: Int, movingDown: Bool) -> Int? {
        guard (0..<rowCount).contains(pending) else { return nil }
        return min(rowCount - 1, max(0, pending + (movingDown ? 1 : -1)))
    }
}

/// Keeps continuous Up/Down arrow holds alive past cell recycling and hands long holds to
/// `PrototypeGuideVerticalScrollAccelerator`, while leaving short single taps 100% native.
private final class GuideVerticalHoldRecognizer: UIGestureRecognizer {
    private let shouldBeginTracking: (Bool) -> Bool
    private let takesPresses: () -> Bool
    private let takePress: (Bool) -> Bool
    /// The press moved focus itself (`takePress`): the focus engine never sees it.
    private var tookPress = false
    private let onHoldActivated: (Bool) -> Void
    private let onHoldEnded: () -> Void
    private var trackedPress: UIPress?
    private var movingDown = true
    private var armTimer: Timer?
    private var isHoldActive = false

    init(
        shouldBeginTracking: @escaping (Bool) -> Bool,
        takesPresses: @escaping () -> Bool,
        takePress: @escaping (Bool) -> Bool,
        onHoldActivated: @escaping (Bool) -> Void,
        onHoldEnded: @escaping () -> Void
    ) {
        self.shouldBeginTracking = shouldBeginTracking
        self.takesPresses = takesPresses
        self.takePress = takePress
        self.onHoldActivated = onHoldActivated
        self.onHoldEnded = onHoldEnded
        super.init(target: nil, action: nil)
        allowedPressTypes = [
            NSNumber(value: UIPress.PressType.upArrow.rawValue),
            NSNumber(value: UIPress.PressType.downArrow.rawValue)
        ]
        allowedTouchTypes = []
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    /// Up or Down is down, held or not yet released.
    var isTrackingPress: Bool { trackedPress != nil }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { isHoldActive || tookPress }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // The window's focus movement waits for this recognizer's decision, but only while presses may be taken: a
        // press left to tvOS is failed at once in `pressesBegan`, and otherwise nothing waits.
        guard takesPresses(), let view, let ancestor = otherGestureRecognizer.view,
              view !== ancestor, view.isDescendant(of: ancestor) else { return false }
        return otherGestureRecognizer.allowedPressTypes.contains {
            $0.intValue == UIPress.PressType.upArrow.rawValue || $0.intValue == UIPress.PressType.downArrow.rawValue
        }
    }

    func cancelActiveHold() {
        armTimer?.invalidate()
        armTimer = nil
        trackedPress = nil
        let wasActive = isHoldActive || tookPress
        isHoldActive = false
        tookPress = false
        if wasActive, state == .began || state == .changed {
            state = .cancelled
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard trackedPress == nil,
              let press = presses.first(where: { $0.type == .upArrow || $0.type == .downArrow }) else {
            return
        }
        let down = press.type == .downArrow
        let mayTake = takesPresses()
        guard shouldBeginTracking(down) else {
            state = .failed
            return
        }
        if takePress(down) {
            tookPress = true
            state = .began
        } else if mayTake {
            // The window's focus movement is waiting on this recognizer: fail now so tvOS moves focus at once.
            state = .failed
            onHoldEnded()
            return
        }
        trackedPress = press
        movingDown = down
        armTimer?.invalidate()
        // Common modes, so a hold that starts while the list glides still arms on time.
        let timer = Timer(timeInterval: PrototypeGuideVerticalScrollAccelerator.holdDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.armTimerFired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        armTimer = timer
    }

    private func armTimerFired() {
        armTimer = nil
        guard trackedPress != nil, !isHoldActive else { return }
        isHoldActive = true
        state = tookPress ? .changed : .began
        onHoldActivated(movingDown)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let trackedPress, presses.contains(where: { $0 === trackedPress }) else { return }
        finishHold(cancelled: false)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let trackedPress, presses.contains(where: { $0 === trackedPress }) else { return }
        finishHold(cancelled: true)
    }

    private func finishHold(cancelled: Bool) {
        armTimer?.invalidate()
        armTimer = nil
        trackedPress = nil
        let wasActive = isHoldActive || tookPress
        isHoldActive = false
        tookPress = false
        onHoldEnded()
        if wasActive {
            state = cancelled ? .cancelled : .ended
        } else {
            state = .failed
        }
    }

    override func reset() {
        armTimer?.invalidate()
        armTimer = nil
        trackedPress = nil
        isHoldActive = false
        tookPress = false
        super.reset()
    }
}
/// Timing and the spring for the guide's own Up/Down motion.
enum PrototypeGuideMotion {
    /// Whole rows kept in view beyond the focused one as Up/Down nears an edge.
    static let edgeRows = 1
    /// How long the guide must be still before a move is reported to the page (`scheduleSettled`).
    static let settleDelay: CFTimeInterval = 0.2
    /// How long taps must pause, with the card arrived and the list still, before the focused cell draws its own look
    /// (its text) again. The solid card covers the cell while it switches, so nothing flashes; the pause only keeps
    /// the text from blinking between quick taps.
    static let lightUpPause: CFTimeInterval = 0.25
    /// The pause while taps come quickly (less than `quickTapGap` apart): longer than the gap between them.
    static let quickTapLightUpPause: CFTimeInterval = 0.5
    static let quickTapGap: CFTimeInterval = 0.7
    /// The same once a held button is let go: the list is already settling.
    static let heldLightUpPause: CFTimeInterval = 0.15
    /// How long the card stays once the cell's own focused look is switched back on, so nothing blinks in between.
    static let cardHandoff: CFTimeInterval = 0.05
    /// The card's spring: settles a row step in about 0.16 s.
    static let cardFrequency: CGFloat = 2 * .pi / 0.16

    /// Advances a critically damped spring toward `target` by `dt` (exact solution, so a late frame lands where an
    /// on-time one would have).
    static func springStep(_ position: CGFloat, _ target: CGFloat, _ velocity: inout CGFloat, _ dt: CGFloat) -> CGFloat {
        let omega = cardFrequency
        let offset = position - target
        let decay = exp(-omega * dt)
        let slope = velocity + omega * offset
        velocity = (velocity - omega * slope * dt) * decay
        return target + (offset + slope * dt) * decay
    }
}

/// Glides the guide to a vertical offset on a critically damped spring.
///
/// The spring is pulled by a goal that walks to the destination at a steady rate, timed by how quickly the presses
/// come. Repeated presses then move the list at an even speed, instead of a surge and a slowdown for every row.
@MainActor
final class PrototypeGuideVerticalScroller: NSObject {
    weak var scrollView: UIScrollView?
    private var link: CADisplayLink?
    /// Where the glide comes to rest.
    private(set) var destination: CGFloat = 0
    /// Where the spring pulls now, on its way to `destination`.
    private var goal: CGFloat = 0
    private var goalSpeed: CGFloat = 0
    private var lastGlide: CFTimeInterval = 0
    /// The unrounded position: the scroll view keeps whole pixels, which would otherwise stall the spring short of its
    /// target.
    private var position: CGFloat = 0
    private var velocity: CGFloat = 0
    private var time: CFTimeInterval = 0
    private let stiffness: CGFloat = 2 * .pi / 0.18

    var isGliding: Bool { link != nil }

    /// How long the goal takes to reach a new destination: the time since the previous move while presses keep coming,
    /// otherwise a short default.
    static func goalDuration(sincePreviousMove interval: TimeInterval?) -> TimeInterval {
        guard let interval, interval < 0.3 else { return 0.12 }
        return min(max(interval, 0.05), 0.2)
    }

    func glide(to y: CGFloat, now: CFTimeInterval = CACurrentMediaTime()) {
        // Several callers settle the same move; only a new destination is a new move.
        if link != nil, y == destination { return }
        let duration = Self.goalDuration(sincePreviousMove: link == nil ? nil : now - lastGlide)
        lastGlide = now
        if link == nil {
            velocity = 0
            position = scrollView?.contentOffset.y ?? y
            goal = position
            time = now
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        destination = y
        goalSpeed = abs(destination - goal) / CGFloat(duration)
    }

    func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        velocity = 0
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView else { return stop() }
        // Position the frame for when it reaches the screen.
        let now = link.targetTimestamp
        let dt = CGFloat(min(max(0, now - time), 1.0 / 20))
        time = now
        let remaining = destination - goal
        let walk = goalSpeed * dt
        goal = abs(remaining) <= walk ? destination : goal + (remaining < 0 ? -walk : walk)
        let omega = stiffness
        if abs(scrollView.contentOffset.y - position) > 1 { position = scrollView.contentOffset.y }
        let delta = position - goal
        let decay = exp(-omega * dt)
        let nextDelta = (delta + (velocity + omega * delta) * dt) * decay
        velocity = (velocity - omega * (velocity + omega * delta) * dt) * decay
        let done = goal == destination && abs(nextDelta) < 0.25 && abs(velocity) < 10
        position = done ? goal : goal + nextDelta
        let offset = CGPoint(x: scrollView.contentOffset.x, y: position)
        if let guide = scrollView as? GuideCollectionView {
            guide.owningVerticalOffset { guide.contentOffset = offset }
        } else {
            scrollView.contentOffset = offset
        }
        if done { stop() }
    }
}

/// The focus look the guide draws itself while Up/Down is under way: the focused cell's white card (a plate's soft
/// fill), without its text, sliding from row to row. The cell's own look comes back once it lands.
final class PrototypeGuideFocusCard: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.zPosition = 1_000
        layer.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private(set) var isPlate = false

    func style(isPlate: Bool) {
        self.isPlate = isPlate
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = isPlate ? UIColor.white.withAlphaComponent(PrototypePlayingGlass.focusedPlateFillOpacity) : .white
        layer.cornerRadius = isPlate ? PrototypeLayout.rowRadius : PrototypeLayout.programRadius
        CATransaction.commit()
    }

    func place(_ rect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = rect
        CATransaction.commit()
    }
}
#endif
#endif

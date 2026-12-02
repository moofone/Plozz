#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit

@MainActor
final class PrototypeGuideScrollController {
    fileprivate weak var collection: UICollectionView?
    fileprivate var indices: [LiveTVGuideRowID: Int] = [:]
    fileprivate var jump: ((CGFloat) -> Void)?

    /// Unanimated and silent (no echo to `timelineDidScroll`). Update the ruler
    /// and supply the span before requesting a jump. The offset is leading-relative.
    func jump(toTimelineOffset offset: CGFloat) { jump?(offset) }

    func scrollTo(_ row: LiveTVGuideRowID, anchor: UnitPoint) {
        guard let collection, let index = indices[row] else { return }
        collection.layoutIfNeeded()
        guard let frame = collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        let proposed = anchor == .top ? frame.minY : frame.midY - collection.bounds.height / 2
        let maxY = max(0, collection.contentSize.height - collection.bounds.height)
        collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: min(maxY, max(0, proposed))), animated: false)
    }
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

    /// Hide programmes behind the station. The collection itself clips the far edge.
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
    private var sectionStarts: [Int] = []
    private(set) var timelineWidth: CGFloat = 0
    private(set) var pinnedWidth: CGFloat = 0
    private(set) var isRTL = false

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
                timelineWidth: CGFloat = 0, pinnedWidth: CGFloat = 0, isRTL: Bool = false) {
        guard self.rowCount != rowCount || self.rowHeight != rowHeight
                || self.sectionHeight != sectionHeight || self.sectionStarts != sectionStarts
                || self.timelineWidth != timelineWidth || self.pinnedWidth != pinnedWidth || self.isRTL != isRTL else { return }
        self.rowCount = rowCount
        self.rowHeight = rowHeight
        self.sectionHeight = sectionHeight
        self.sectionStarts = sectionStarts
        self.timelineWidth = timelineWidth
        self.pinnedWidth = pinnedWidth
        self.isRTL = isRTL
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: horizontal.contentWidth, height: PrototypeLayout.smallGap + CGFloat(rowCount) * rowHeight
                + CGFloat(sectionStarts.count) * sectionHeight)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, (0..<rowCount).contains(indexPath.item) else { return nil }
        return attributes(at: indexPath, frame: frame(at: indexPath.item))
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard rowCount > 0, !rect.isEmpty else { return [] }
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
            x: 0, y: PrototypeLayout.smallGap + CGFloat(index) * rowHeight + CGFloat(lower) * sectionHeight,
            width: horizontal.contentWidth, height: rowHeight + (isSectionStart ? sectionHeight : 0)
        )
    }
}

struct PrototypeGuideTimelineJump: Equatable {
    let offset: CGFloat
    let sequence: Int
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
    let revision: (LiveTVGuideRowID) -> Revision
    var leadingExit: (() -> Void)?
    var didBrowseHorizontally: () -> Void = {}
    var focusAdjacentCurrent: ((LiveTVGuideRowID) -> Void)?
    var hasProgrammePlane: (LiveTVGuideRowID) -> Bool = { _ in true }
    var timelineWidth: CGFloat = 0
    var pinnedWidth: CGFloat = 0
    /// Seeds a newly mounted collection. Use `jump(toTimelineOffset:)` afterwards.
    var initialTimelineOffset: CGFloat = 0
    /// Applied after installing the span and geometry from the same update.
    var timelineJump: PrototypeGuideTimelineJump?
    /// Live leading-relative offset from the shared native scroll view, for the ruler.
    var timelineDidScroll: (CGFloat) -> Void = { _ in }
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

        init(_ environment: EnvironmentValues) {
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

        init(id: LiveTVGuideRowID, content: Content, environment: RowEnvironment) {
            self.id = id
            self.content = content
            self.environment = environment
        }
    }

    struct HostedRow<Content: View>: View {
        let state: RowState<Content>

        var body: some View {
            // Don't copy another hosting controller's private focus/scroll environment.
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
        controller.collectionView.delegate = nil
        controller.collectionView.dataSource = nil
        controller.parentView?.scrollController.collection = nil
        controller.parentView?.scrollController.jump = nil
        controller.parentView = nil
        controller.swiftUIEnvironment = nil
        for child in controller.children {
            child.willMove(toParent: nil)
            child.removeFromParent()
        }
    }

    final class Controller: UICollectionViewController, HorizontalNavigationInputOwning {
        var parentView: PrototypeNativeGuideList?
        var swiftUIEnvironment: EnvironmentValues?
        // The category handoff completes on release, after the rail's passive edge check.
        var ownsHorizontalNavigationInput: Bool { parentView?.leadingExit != nil }
        private var rowIDs: [LiveTVGuideRowID] = []
        private var sectionStarts: [Int] = []
        private var scrollReportScheduled = false
        private var isRequestingLeadingExit = false
        private let guideLayout: PrototypeGuideCollectionLayout
        private var pendingJump: CGFloat?
        private var appliedJump: PrototypeGuideTimelineJump?
        private var lastGeometry: PrototypeGuideHorizontalGeometry?
        private var lastOffset: CGFloat?
        private var horizontalReportScheduled = false
        private var ignoreHorizontalReports = false
        private var lastVerticalReport: (LiveTVGuideRowID?, CGFloat)?

        init() {
            let layout = PrototypeGuideCollectionLayout()
            guideLayout = layout
            super.init(collectionViewLayout: layout)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            let collection = GuideCollectionView(frame: .zero, collectionViewLayout: guideLayout)
            collectionView = collection
            view = collection
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            collectionView.delegate = self
            collectionView.dataSource = self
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
            collectionView.addGestureRecognizer(GuideHorizontalPressRecognizer(
                actionForPress: { [weak self] type in
                    guard let self else { return nil }
                    let forward = type == (guideLayout.isRTL ? .leftArrow : .rightArrow)
                    if let target = oversizedStep(forward: forward), let item = focusedItem {
                        return { [weak self, weak item] in
                            guard let self, let item, focusedItem === item else { return }
                            let geometry = guideLayout.horizontal
                            let offset = geometry.logical(collectionView.contentOffset.x)
                            let step = geometry.boundedStep(from: offset, toward: target, forward: forward)
                            if abs(step - offset) > 1 { moveTimeline(to: step, animated: true) }
                        }
                    }
                    guard !forward, isLeadingColumnFocused, parentView?.leadingExit != nil else { return nil }
                    return { [weak self] in self?.requestLeadingExit() }
                }
            ))
            if let parentView, let swiftUIEnvironment { update(parentView, environment: swiftUIEnvironment) }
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

        private var isLeadingColumnFocused: Bool {
            guard let frame = NativeFocusRegion.frame(of: focusedItem, in: collectionView) else { return false }
            let distance = guideLayout.isRTL
                ? collectionView.bounds.maxX - frame.midX : frame.midX - collectionView.bounds.minX
            return distance >= 0 && distance < PrototypeLayout.stationWidth(for: collectionView.bounds.width)
                && timelineRange(of: focusedItem) == nil
        }

        func update(_ parent: PrototypeNativeGuideList, environment: EnvironmentValues) {
            parentView = parent
            if parent.leadingExit == nil { isRequestingLeadingExit = false }
            swiftUIEnvironment = environment
            parent.scrollController.collection = collectionView
            parent.scrollController.jump = { [weak self] offset in self?.jump(to: offset) }
            let rowsChanged = rowIDs != parent.rows
            if rowsChanged {
                rowIDs = parent.rows
                sectionStarts = rowIDs.indices.filter { $0 > 0 && rowIDs[$0].section != rowIDs[$0 - 1].section }
                parent.scrollController.indices = Dictionary(uniqueKeysWithValues: rowIDs.enumerated().map { ($0.element, $0.offset) })
            }
            guideLayout.update(rowCount: rowIDs.count, rowHeight: parent.rowHeight, sectionHeight: parent.sectionHeight,
                               sectionStarts: sectionStarts, timelineWidth: parent.timelineWidth,
                               pinnedWidth: parent.pinnedWidth, isRTL: environment.layoutDirection == .rightToLeft)
            if rowsChanged {
                collectionView.reloadData()
            } else {
                for case let cell as Cell in collectionView.visibleCells {
                    guard let path = collectionView.indexPath(for: cell), rowIDs.indices.contains(path.item) else { continue }
                    configure(cell, row: rowIDs[path.item])
                }
            }
            if let request = parent.timelineJump, request != appliedJump {
                appliedJump = request
                pendingJump = request.offset
            }
            reconcileHorizontalGeometry()
            reportScroll()
        }

        override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rowIDs.count }

        override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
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

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            reconcileHorizontalGeometry()
        }

        private func reconcileHorizontalGeometry() {
            let geometry = guideLayout.horizontal
            guard let parentView, geometry.viewport > 0, geometry != lastGeometry || pendingJump != nil else { return }
            let logical = pendingJump ?? lastGeometry?.logical(collectionView.contentOffset.x) ?? parentView.initialTimelineOffset
            lastGeometry = geometry
            if pendingJump != nil || lastOffset == nil || abs(geometry.physical(logical) - collectionView.contentOffset.x) > 0.5 {
                jump(to: logical)
            }
        }

        private func jump(to offset: CGFloat) {
            guard guideLayout.horizontal.viewport > 0 else { pendingJump = offset; return }
            pendingJump = nil
            if collectionView.contentSize.width != guideLayout.horizontal.contentWidth { collectionView.layoutIfNeeded() }
            moveTimeline(to: offset, animated: false, report: false)
        }

        private func moveTimeline(to offset: CGFloat, animated: Bool, report: Bool = true) {
            let horizontal = guideLayout.horizontal
            if !report { lastOffset = horizontal.clamped(offset) }
            ignoreHorizontalReports = !report
            defer { ignoreHorizontalReports = false }
            (collectionView as? GuideCollectionView)?.moveTimeline(toX: horizontal.physical(offset),
                animated: animated && swiftUIEnvironment?.accessibilityReduceMotion != true && !UIAccessibility.isReduceMotionEnabled)
        }

        override func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            (scrollView as? GuideCollectionView)?.finishTimelineMove()
        }

        override func scrollViewDidScroll(_ scrollView: UIScrollView) {
            reportScroll()
            guard !ignoreHorizontalReports, pendingJump == nil, !horizontalReportScheduled,
                  guideLayout.horizontal.logical(scrollView.contentOffset.x) != lastOffset else { return }
            horizontalReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                horizontalReportScheduled = false
                let offset = guideLayout.horizontal.logical(collectionView.contentOffset.x)
                guard offset != lastOffset else { return }
                lastOffset = offset
                parentView?.timelineDidScroll(offset)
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

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            if context.focusHeading == .down || context.focusHeading == .up,
               parentView?.focusAdjacentCurrent != nil,
               DetailTransitionNavigation.navigationInputEpoch(in: collectionView) != nil,
               let previous = context.previouslyFocusedItem, let index = rowIndex(of: previous) {
                let adjacent = index + (context.focusHeading == .down ? 1 : -1)
                if rowIDs.indices.contains(adjacent) {
                    let row = rowIDs[adjacent]
                    DispatchQueue.main.async { [weak self, weak previous] in
                        guard let self, let previous, focusedItem === previous, rowIDs.contains(row) else { return }
                        parentView?.focusAdjacentCurrent?(row)
                    }
                    return false
                }
            }

            let leading: UIFocusHeading = guideLayout.isRTL ? .right : .left
            let horizontal = context.focusHeading == .left || context.focusHeading == .right
            if horizontal, DetailTransitionNavigation.navigationInputEpoch(in: collectionView) != nil,
               oversizedStep(forward: context.focusHeading != leading) != nil { return false }
            if context.focusHeading == leading, isLeadingColumnFocused,
               !NativeFocusRegion.contains(context.nextFocusedItem, in: collectionView), parentView?.leadingExit != nil {
                DispatchQueue.main.async { [weak self] in self?.requestLeadingExit() }
                return false
            }
            return super.shouldUpdateFocus(in: context)
        }

        private func requestLeadingExit() {
            guard !isRequestingLeadingExit, let action = parentView?.leadingExit else { return }
            isRequestingLeadingExit = true
            action()
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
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
        }

        private func configure(_ cell: Cell, row: LiveTVGuideRowID) {
            guard let parentView, let swiftUIEnvironment else { return }
            let revision = parentView.revision(row)
            let environment = RowEnvironment(swiftUIEnvironment)
            if cell.stationaryState?.id != row || cell.revision != revision {
                cell.revision = revision
                cell.stationaryHost = bind(cell.stationaryHost, to: &cell.stationaryState, in: cell.contentView,
                    row: row, content: parentView.stationaryContent(row), environment: environment)
                cell.scrollingHost = bind(cell.scrollingHost, to: &cell.scrollingState, in: cell.scrollingClip,
                    row: row, content: parentView.scrollingContent(row), environment: environment)
                cell.scrollingClip.isHidden = !parentView.hasProgrammePlane(row)
                // The full-width stationary host would mask programme targets during focus search.
                cell.contentView.bringSubviewToFront(cell.scrollingClip)
                cell.setNeedsLayout()
            } else if cell.stationaryState?.environment != environment {
                cell.stationaryState?.environment = environment
                cell.scrollingState?.environment = environment
            }
        }

        private func bind<Content: View>(
            _ host: UIHostingController<HostedRow<Content>>?, to state: inout RowState<Content>?,
            in container: UIView, row: LiveTVGuideRowID, content: Content, environment: RowEnvironment
        ) -> UIHostingController<HostedRow<Content>> {
            if let host, let state, state.id == row {
                state.content = content
                state.environment = environment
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

        private func reportScroll() {
            guard !scrollReportScheduled else { return }
            scrollReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scrollReportScheduled = false
                guard let parentView = self.parentView else { return }
                let first = self.collectionView.indexPathsForVisibleItems.map(\.item).min()
                let row = first.flatMap { self.rowIDs.indices.contains($0) ? self.rowIDs[$0] : nil }
                let y = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
                guard lastVerticalReport?.0 != row || lastVerticalReport?.1 != y else { return }
                lastVerticalReport = (row, y)
                parentView.scrolled(row, y)
            }
        }
    }

    final class Cell: UICollectionViewCell {
        var stationaryHost: UIHostingController<HostedRow<Stationary>>?
        var scrollingHost: UIHostingController<HostedRow<Scrolling>>?
        var stationaryState: RowState<Stationary>?
        var scrollingState: RowState<Scrolling>?
        var revision: Revision?
        var hosts: [UIViewController] { [stationaryHost as UIViewController?, scrollingHost as UIViewController?].compactMap { $0 } }
        let scrollingClip: UIView = GuideTimelineClipView()
        private var attributes: PrototypeGuideCollectionLayout.RowAttributes?

        override var canBecomeFocused: Bool { false }

        override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
            super.apply(layoutAttributes)
            attributes = layoutAttributes as? PrototypeGuideCollectionLayout.RowAttributes
            setNeedsLayout()
        }

        override func layoutSubviews() {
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
            scrollingHost?.view.frame = CGRect(x: geometry.isRTL ? 0 : geometry.pinnedWidth, y: 0,
                width: geometry.contentWidth - geometry.pinnedWidth, height: height)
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
private final class GuideCollectionView: UICollectionView {
    private var timelineTargetX: CGFloat?

    override var contentOffset: CGPoint {
        get { super.contentOffset }
        set {
            let current = super.contentOffset
            var x = current.x
            // The native animated scroll writes intermediate positions through
            // this setter. Let it move only toward our explicit target.
            if let target = timelineTargetX, newValue.y == current.y {
                if target >= current.x { x = min(target, max(current.x, newValue.x)) }
                else { x = max(target, min(current.x, newValue.x)) }
            }
            let proposed = CGPoint(x: x, y: newValue.y)
            if proposed != current { super.contentOffset = proposed }
        }
    }

    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
        let proposed = CGPoint(x: super.contentOffset.x, y: contentOffset.y)
        if proposed != super.contentOffset { super.setContentOffset(proposed, animated: animated) }
    }

    func moveTimeline(toX x: CGFloat, animated: Bool) {
        timelineTargetX = x
        super.setContentOffset(CGPoint(x: x, y: super.contentOffset.y), animated: animated)
    }

    func finishTimelineMove() {
        guard let x = timelineTargetX else { return }
        if super.contentOffset.x != x {
            super.setContentOffset(CGPoint(x: x, y: super.contentOffset.y), animated: false)
        }
        timelineTargetX = nil
    }
}

private final class GuideTimelineClipView: UIView {}

private final class GuideHorizontalPressRecognizer: UIGestureRecognizer {
    private let actionForPress: (UIPress.PressType) -> (() -> Void)?
    private var consumedPress: UIPress?
    private var releaseAction: (() -> Void)?

    init(actionForPress: @escaping (UIPress.PressType) -> (() -> Void)?) {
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
        guard let press = presses.first(where: { $0.type == .leftArrow || $0.type == .rightArrow }),
              DetailTransitionNavigation.navigationInputEpoch(in: view) != nil else {
            state = .failed
            return
        }
        guard let action = actionForPress(press.type) else { state = .failed; return }
        consumedPress = press
        releaseAction = action
        state = .began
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
#endif

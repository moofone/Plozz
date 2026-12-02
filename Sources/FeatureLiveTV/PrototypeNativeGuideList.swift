#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit

@MainActor
final class PrototypeGuideScrollController {
    fileprivate weak var collection: UICollectionView?
    fileprivate weak var focusScroller: PrototypeGuideFocusScroller?
    fileprivate var indices: [LiveTVGuideRowID: Int] = [:]

    func scrollTo(_ row: LiveTVGuideRowID, anchor: UnitPoint) {
        guard let collection, let index = indices[row] else { return }
        focusScroller?.stop()
        collection.layoutIfNeeded()
        collection.scrollToItem(
            at: IndexPath(item: index, section: 0),
            at: anchor == .top ? .top : .centeredVertically, animated: false)
    }
}

/// One vertical guide move: a fixed-length cubic ease-out from where the guide
/// is showing to where focus needs it. It starts at the move's full speed and
/// reaches rest exactly at its end, instead of the focus engine's exponential
/// settle, whose last points creep in a pixel at a time as a second movement.
struct PrototypeGuideScrollMotion: Equatable {
    static let duration: CFTimeInterval = 0.3
    /// The most one presented frame may advance the curve, in frames. A frame
    /// delayed by main-thread work then continues the motion instead of
    /// jumping over its fastest part.
    static let maximumFrameAdvance: Double = 1.5

    let start: CGFloat
    let target: CGFloat
    var duration: CFTimeInterval = Self.duration
    /// Animation time presented so far.
    private(set) var elapsed: CFTimeInterval = 0

    init(start: CGFloat, target: CGFloat, duration: CFTimeInterval = Self.duration) {
        self.start = start
        self.target = target
        self.duration = duration
    }

    var progress: CGFloat {
        guard duration > 0 else { return 1 }
        return CGFloat(min(1, max(0, elapsed / duration)))
    }

    var offset: CGFloat {
        let remaining = 1 - progress
        return target - (target - start) * remaining * remaining * remaining
    }

    var isFinished: Bool { progress >= 1 }

    /// Advances to the next presented frame. `interval` is the time since the
    /// previous presented frame and `frameDuration` the display's refresh period.
    mutating func advance(by interval: CFTimeInterval, frameDuration: CFTimeInterval) {
        let frame = max(frameDuration, 1.0 / 240)
        elapsed += min(max(interval, 0), frame * Self.maximumFrameAdvance)
    }
}

/// Drives guide focus scrolling from a display link at the screen's full
/// refresh rate. Each frame sets the offset for the moment it is presented, so
/// the guide moves once per refresh with no main-thread animation of its own.
@MainActor
final class PrototypeGuideFocusScroller: NSObject {
    private weak var scrollView: UIScrollView?
    private var link: CADisplayLink?
    private var pendingTarget: CGFloat?
    private var lastPresentation: CFTimeInterval?
    private(set) var motion: PrototypeGuideScrollMotion?
    /// Called once a move ends, at its destination or wherever it was stopped.
    var ended: (() -> Void)?

    init(scrollView: UIScrollView) {
        self.scrollView = scrollView
    }

    var isAnimating: Bool { link != nil }

    /// Moves toward `target`, continuing from the offset currently on screen
    /// when a previous move is still under way.
    func scroll(to target: CGFloat) {
        guard let scrollView else { return }
        let target = clamped(target, in: scrollView)
        guard !UIAccessibility.isReduceMotionEnabled,
              abs(target - scrollView.contentOffset.y) >= pixel(in: scrollView) else {
            stop()
            scrollView.contentOffset.y = target
            return
        }
        // The curve starts with the next refresh, from wherever this one left it.
        motion = nil
        pendingTarget = target
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        let maximum = Float(scrollView.window?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: maximum, maximum: maximum, preferred: maximum)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Ends any move where it is; `ended` reports it.
    func stop() {
        motion = nil
        pendingTarget = nil
        lastPresentation = nil
        guard let link else { return }
        link.invalidate()
        self.link = nil
        ended?()
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView else { return stop() }
        let frameDuration = link.targetTimestamp - link.timestamp
        let interval = lastPresentation.map { link.targetTimestamp - $0 } ?? frameDuration
        lastPresentation = link.targetTimestamp
        if let pendingTarget {
            motion = PrototypeGuideScrollMotion(start: scrollView.contentOffset.y, target: pendingTarget)
            self.pendingTarget = nil
        }
        guard var motion else { return stop() }
        motion.advance(by: interval, frameDuration: frameDuration)
        self.motion = motion
        if motion.isFinished {
            scrollView.contentOffset.y = motion.target
            stop()
        } else {
            let pixel = pixel(in: scrollView)
            scrollView.contentOffset.y = (motion.offset / pixel).rounded() * pixel
        }
    }

    private func pixel(in scrollView: UIScrollView) -> CGFloat {
        1 / max(1, scrollView.traitCollection.displayScale)
    }

    private func clamped(_ target: CGFloat, in scrollView: UIScrollView) -> CGFloat {
        let inset = scrollView.adjustedContentInset
        let maximum = max(-inset.top, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        return min(max(target, -inset.top), maximum)
    }
}

/// Guide rows have explicit heights. Compute only the requested frames instead
/// of asking a self-sizing compositional layout to prepare the entire catalog.
@MainActor
final class PrototypeGuideCollectionLayout: UICollectionViewLayout {
    private var rowCount = 0
    private var rowHeight: CGFloat = PrototypeLayout.rowHeight + PrototypeLayout.rowGap
    private var sectionHeight: CGFloat = 0
    private var sectionStarts: [Int] = []

    func update(rowCount: Int, rowHeight: CGFloat, sectionHeight: CGFloat, sectionStarts: [Int]) {
        guard self.rowCount != rowCount || self.rowHeight != rowHeight
                || self.sectionHeight != sectionHeight || self.sectionStarts != sectionStarts else { return }
        self.rowCount = rowCount
        self.rowHeight = rowHeight
        self.sectionHeight = sectionHeight
        self.sectionStarts = sectionStarts
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize {
        CGSize(
            width: collectionView?.bounds.width ?? 0,
            height: PrototypeLayout.smallGap + CGFloat(rowCount) * rowHeight
                + CGFloat(sectionStarts.count) * sectionHeight
        )
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, (0..<rowCount).contains(indexPath.item) else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = frame(at: indexPath.item)
        return attributes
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
                let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
                attributes.frame = frame
                result.append(attributes)
            }
            index += 1
        }
        return result
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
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
            width: collectionView?.bounds.width ?? 0,
            height: rowHeight + (isSectionStart ? sectionHeight : 0)
        )
    }
}

/// UIKit recycles real visible rows instead of creating SwiftUI's catalog-wide
/// virtual focus fillers. The guide's existing row content still owns its controls.
struct PrototypeNativeGuideList<Revision: Equatable, Content: View>: UIViewControllerRepresentable {
    let rows: [LiveTVGuideRowID]
    var rowHeight: CGFloat = PrototypeLayout.rowHeight + PrototypeLayout.rowGap
    var sectionHeight: CGFloat = PrototypeLayout.guideSectionLabelHeight(fontSize: PrototypeLayout.sectionFontSize)
        + PrototypeLayout.smallGap + PrototypeLayout.sectionLabelGap
    let scrollController: PrototypeGuideScrollController
    let scrolled: (LiveTVGuideRowID?, CGFloat) -> Void
    let revision: (LiveTVGuideRowID) -> Revision
    var horizontalNavigation: () -> Void = {}
    var leadingExit: (() -> Void)?
    @ViewBuilder let content: (LiveTVGuideRowID) -> Content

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
    final class RowState {
        let id: LiveTVGuideRowID
        var content: Content
        var environment: RowEnvironment
        @ObservationIgnored var revision: Revision

        init(id: LiveTVGuideRowID, content: Content, environment: RowEnvironment, revision: Revision) {
            self.id = id
            self.content = content
            self.environment = environment
            self.revision = revision
        }
    }

    struct HostedRow: View {
        let state: RowState

        var body: some View {
            // Preserve presentation values without copying another hosting
            // controller's private focus/scroll environment into this row.
            state.content.id(state.id)
                // Explicit timeline widths must not recenter while UIKit animates the host's bounds.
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
        controller.stopFocusScrolling()
        controller.parentView?.scrollController.collection = nil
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
        private var reportedRow: LiveTVGuideRowID?
        private var isRequestingLeadingExit = false
        private let guideLayout: PrototypeGuideCollectionLayout
        private(set) lazy var focusScroller: PrototypeGuideFocusScroller = {
            let scroller = PrototypeGuideFocusScroller(scrollView: collectionView)
            scroller.ended = { [weak self] in self?.reportScroll() }
            return scroller
        }()

        init() {
            let layout = PrototypeGuideCollectionLayout()
            guideLayout = layout
            super.init(collectionViewLayout: layout)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            collectionView.backgroundColor = .clear
            collectionView.showsVerticalScrollIndicator = false
            collectionView.allowsSelection = false
            // Remembering a cell redirects directional moves to its first
            // descendant, instead of preserving the guide's content column.
            collectionView.remembersLastFocusedIndexPath = false
            collectionView.contentInsetAdjustmentBehavior = .never
            collectionView.register(Cell.self, forCellWithReuseIdentifier: "guide-row")
            collectionView.addGestureRecognizer(GuideHorizontalPressRecognizer(
                onHorizontal: { [weak self] in self?.parentView?.horizontalNavigation() },
                leadingExit: { [weak self] type in
                    guard let self, let parentView, isLeadingColumnFocused,
                          type == (swiftUIEnvironment?.layoutDirection == .rightToLeft ? .rightArrow : .leftArrow)
                    else { return nil }
                    return parentView.leadingExit
                }
            ))
            if let parentView, let swiftUIEnvironment { update(parentView, environment: swiftUIEnvironment) }
        }

        func stopFocusScrolling() { focusScroller.stop() }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            focusScroller.stop()
        }

        private var isLeadingColumnFocused: Bool {
            guard let frame = NativeFocusRegion.frame(
                of: UIFocusSystem.focusSystem(for: collectionView)?.focusedItem, in: collectionView)
            else { return false }
            // Rapid remote presses can arrive before SwiftUI's FocusState catches up.
            let distance = swiftUIEnvironment?.layoutDirection == .rightToLeft
                ? collectionView.bounds.maxX - frame.midX : frame.midX - collectionView.bounds.minX
            return distance >= 0 && distance < PrototypeLayout.stationWidth(for: collectionView.bounds.width)
        }

        func update(_ parent: PrototypeNativeGuideList, environment: EnvironmentValues) {
            parentView = parent
            if parent.leadingExit == nil { isRequestingLeadingExit = false }
            swiftUIEnvironment = environment
            parent.scrollController.collection = collectionView
            parent.scrollController.focusScroller = focusScroller
            if rowIDs != parent.rows {
                rowIDs = parent.rows
                reportedRow = nil
                sectionStarts = rowIDs.indices.filter {
                    $0 > 0 && rowIDs[$0].section != rowIDs[$0 - 1].section
                }
                parent.scrollController.indices = Dictionary(uniqueKeysWithValues: rowIDs.enumerated().map { ($0.element, $0.offset) })
                collectionView.reloadData()
            } else {
                for case let cell as Cell in collectionView.visibleCells {
                    guard let path = collectionView.indexPath(for: cell), rowIDs.indices.contains(path.item) else { continue }
                    configure(cell, row: rowIDs[path.item])
                }
            }
            guideLayout.update(
                rowCount: rowIDs.count, rowHeight: parent.rowHeight,
                sectionHeight: parent.sectionHeight, sectionStarts: sectionStarts
            )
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
            guard let host = (cell as? Cell)?.host, host.parent == nil else { return }
            addChild(host)
            host.didMove(toParent: self)
        }

        override func collectionView(
            _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
        ) {
            guard let host = (cell as? Cell)?.host, host.parent === self else { return }
            host.willMove(toParent: nil)
            host.removeFromParent()
        }

        override func scrollViewDidScroll(_ scrollView: UIScrollView) { reportScroll() }

        override func scrollViewWillEndDragging(
            _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            // tvOS reports focus-driven scrolling here. Keep the focus engine's
            // destination, but replace its long settle with one display-synced move.
            guard !scrollView.isTracking else { return }
            let target = targetContentOffset.pointee.y
            targetContentOffset.pointee = scrollView.contentOffset
            focusScroller.scroll(to: target)
        }

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            let leading: UIFocusHeading = swiftUIEnvironment?.layoutDirection == .rightToLeft ? .right : .left
            if context.focusHeading == leading,
               NativeFocusRegion.contains(context.previouslyFocusedItem, in: collectionView),
               !NativeFocusRegion.contains(context.nextFocusedItem, in: collectionView),
               parentView?.leadingExit != nil {
                if !isRequestingLeadingExit {
                    isRequestingLeadingExit = true
                    DispatchQueue.main.async { [weak self] in self?.parentView?.leadingExit?() }
                }
                return false
            }
            return super.shouldUpdateFocus(in: context)
        }

        override func collectionView(
            _ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
            with coordinator: UIFocusAnimationCoordinator
        ) {
            guard context.focusHeading == .left || context.focusHeading == .right,
                  let previous = context.previouslyFocusedIndexPath,
                  previous == context.nextFocusedIndexPath else { return }
            parentView?.horizontalNavigation()
        }

        private func configure(_ cell: Cell, row: LiveTVGuideRowID) {
            guard let parentView, let swiftUIEnvironment else { return }
            let revision = parentView.revision(row)
            let environment = RowEnvironment(swiftUIEnvironment)
            if let state = cell.rowState, state.id == row {
                if state.revision != revision {
                    state.revision = revision
                    state.content = parentView.content(row)
                }
                state.environment = environment
            } else {
                let state = RowState(
                    id: row, content: parentView.content(row), environment: environment, revision: revision)
                if let host = cell.host {
                    host.rootView = HostedRow(state: state)
                } else {
                    let host = UIHostingController(rootView: HostedRow(state: state))
                    // Overscan insets change as a cell scrolls across screen
                    // edges; they must not resize or shift guide controls.
                    host.safeAreaRegions = []
                    host.sizingOptions = [.intrinsicContentSize]
                    host.view.backgroundColor = .clear
                    host.view.translatesAutoresizingMaskIntoConstraints = false
                    cell.contentView.addSubview(host.view)
                    NSLayoutConstraint.activate([
                        host.view.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor),
                        host.view.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor),
                        host.view.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                        host.view.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor)
                    ])
                    cell.host = host
                }
                cell.rowState = state
            }
        }

        private func reportScroll() {
            guard !scrollReportScheduled else { return }
            scrollReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scrollReportScheduled = false
                guard let parentView = self.parentView else { return }
                // The leading row drives guide loading and the ruler's section;
                // settle it once a focus move lands rather than mid-motion.
                if !self.focusScroller.isAnimating || self.reportedRow == nil {
                    let first = self.collectionView.indexPathsForVisibleItems.map(\.item).min()
                    self.reportedRow = first.flatMap { self.rowIDs.indices.contains($0) ? self.rowIDs[$0] : nil }
                }
                parentView.scrolled(
                    self.reportedRow, self.collectionView.contentOffset.y + self.collectionView.adjustedContentInset.top)
            }
        }
    }

    final class Cell: UICollectionViewCell {
        var host: UIHostingController<HostedRow>?
        var rowState: RowState?
        override var canBecomeFocused: Bool { false }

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
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
}

private final class GuideHorizontalPressRecognizer: UIGestureRecognizer {
    private let onHorizontal: () -> Void
    private let leadingExit: (UIPress.PressType) -> (() -> Void)?
    private var consumedPress: UIPress?
    private var exitAction: (() -> Void)?

    init(
        onHorizontal: @escaping () -> Void,
        leadingExit: @escaping (UIPress.PressType) -> (() -> Void)?
    ) {
        self.onHorizontal = onHorizontal
        self.leadingExit = leadingExit
        super.init(target: nil, action: nil)
        allowedPressTypes = [
            NSNumber(value: UIPress.PressType.leftArrow.rawValue),
            NSNumber(value: UIPress.PressType.rightArrow.rawValue)
        ]
        allowedTouchTypes = []
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { consumedPress != nil }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Ancestor navigation can begin before descendant press delivery.
        // It must wait for our boundary decision, not just canPrevent.
        guard let view, let ancestor = otherGestureRecognizer.view,
              view !== ancestor, view.isDescendant(of: ancestor) else { return false }
        return otherGestureRecognizer.allowedPressTypes.contains {
            $0.intValue == UIPress.PressType.leftArrow.rawValue
                || $0.intValue == UIPress.PressType.rightArrow.rawValue
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let press = presses.first(where: { $0.type == .leftArrow || $0.type == .rightArrow }),
              DetailTransitionNavigation.navigationInputEpoch(in: view) != nil else {
            state = .failed
            return
        }
        onHorizontal()
        guard let action = leadingExit(press.type) else {
            state = .failed
            return
        }
        // Own this press through release so the native tab sidebar cannot also open.
        consumedPress = press
        exitAction = action
        state = .began
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let consumedPress, presses.contains(where: { $0 === consumedPress }) else { return }
        let action = exitAction
        state = .ended
        action?()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        state = .cancelled
    }

    override func reset() {
        consumedPress = nil
        exitAction = nil
        super.reset()
    }
}
#endif

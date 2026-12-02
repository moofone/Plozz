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
    /// Programmatic scroll requests made through this controller; opening or restoring a position must make none.
    private(set) var scrollCommandCount = 0
    /// The same count across every list, for a caller that cannot reach this list's controller.
    private(set) static var totalScrollCommandCount = 0

    /// Whether any part of the row is on screen now. It reads layout geometry only and does not lay the list out.
    func isVisible(_ row: LiveTVGuideRowID) -> Bool {
        guard let collection, let index = indices[row],
              let frame = collection.collectionViewLayout.layoutAttributesForItem(
                at: IndexPath(item: index, section: 0))?.frame else { return false }
        return frame.intersects(collection.bounds)
    }

    func scrollTo(_ row: LiveTVGuideRowID, anchor: UnitPoint) {
        guard let collection, let index = indices[row] else { return }
        scrollCommandCount += 1
        Self.totalScrollCommandCount += 1
        collection.layoutIfNeeded()
        collection.scrollToItem(
            at: IndexPath(item: index, section: 0),
            at: anchor == .top ? .top : .centeredVertically, animated: false)
    }
}

/// Where the list is first drawn: the row whose top the viewport started inside, and how far below that row's top it sat.
struct PrototypeGuideListViewport: Equatable {
    let row: LiveTVGuideRowID
    let relativeOffset: CGFloat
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
    /// The first visible row and the viewport's offset into it, reported as the list scrolls.
    var viewportChanged: ((LiveTVGuideRowID, CGFloat) -> Void)?
    /// The position the list is laid out at from its first frame. While it is set, replacing the rows keeps the
    /// first visible row where it is, so a fuller lineup does not move what is on screen.
    var initialViewport: PrototypeGuideListViewport?
    let revision: (LiveTVGuideRowID) -> Revision
    var horizontalNavigation: () -> Void = {}
    var leadingExit: (() -> Void)?
    @ViewBuilder let content: (LiveTVGuideRowID) -> Content

    struct RowEnvironment: Equatable {
        let palette: ThemePalette
        let reduceTransparency: Bool
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let direction: LayoutDirection
        let dynamicType: DynamicTypeSize
        let locale: Locale
        let calendar: Calendar
        let timeZone: TimeZone
        let isEnabled: Bool
        let glassRows: Bool

        init(_ environment: EnvironmentValues) {
            palette = environment.themePalette
            reduceTransparency = environment.plozzReduceTransparency
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            direction = environment.layoutDirection
            dynamicType = environment.dynamicTypeSize
            locale = environment.locale
            calendar = environment.calendar
            timeZone = environment.timeZone
            isEnabled = environment.isEnabled
            glassRows = environment.prototypeGuideGlassRows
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
                .environment(\.colorScheme, state.environment.colorScheme)
                .environment(\.layoutDirection, state.environment.direction)
                .environment(\.dynamicTypeSize, state.environment.dynamicType)
                .environment(\.locale, state.environment.locale)
                .environment(\.calendar, state.environment.calendar)
                .environment(\.timeZone, state.environment.timeZone)
                .environment(\.isEnabled, state.environment.isEnabled)
                .environment(\.prototypeGuideGlassRows, state.environment.glassRows)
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
        if let scroll = controller.parentView?.scrollController, scroll.collection === controller.collectionView {
            scroll.collection = nil
        }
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
        private var indices: [LiveTVGuideRowID: Int] = [:]
        private var scrollReportScheduled = false
        private var isRequestingLeadingExit = false
        private var hasPlacedInitialViewport = false
        private var holdsAnchorOnReplacement = false
        private let guideLayout: PrototypeGuideCollectionLayout

        init() {
            let layout = PrototypeGuideCollectionLayout()
            guideLayout = layout
            super.init(collectionViewLayout: layout)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private lazy var positionedCollection = PositionedCollectionView(frame: .zero, collectionViewLayout: guideLayout)

        override func loadView() {
            collectionView = positionedCollection
            view = positionedCollection
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            collectionView.dataSource = self
            collectionView.delegate = self
            positionedCollection.attached = { [weak self] in self?.attachScrollController() }
            #if DEBUG
            positionedCollection.didLayout = { [weak self] in self?.observeViewport() }
            #endif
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
            let rowsChanged = guideOpenTraced("list.rowsCompare", { rowIDs != parent.rows })
            let heldAnchor = rowsChanged && holdsAnchorOnReplacement ? currentViewport() : nil
            if rowsChanged {
                rowIDs = parent.rows
                sectionStarts = guideOpenTraced("list.sectionStarts") {
                    rowIDs.indices.filter { $0 > 0 && rowIDs[$0].section != rowIDs[$0 - 1].section }
                }
                indices = guideOpenTraced("list.indices") {
                    Dictionary(uniqueKeysWithValues: rowIDs.enumerated().map { ($0.element, $0.offset) })
                }
            }
            attachScrollController()
            guideLayout.update(
                rowCount: rowIDs.count, rowHeight: parent.rowHeight,
                sectionHeight: parent.sectionHeight, sectionStarts: sectionStarts
            )
            if rowsChanged {
                placeViewport(initial: parent.initialViewport, held: heldAnchor)
                guideOpenTraced("list.reloadData") { collectionView.reloadData() }
            } else {
                for case let cell as Cell in collectionView.visibleCells {
                    guard let path = collectionView.indexPath(for: cell), rowIDs.indices.contains(path.item) else { continue }
                    configure(cell, row: rowIDs[path.item])
                }
            }
            holdsAnchorOnReplacement = parent.initialViewport != nil
            reportScroll()
        }

        private func attachScrollController() {
            guard collectionView.window != nil, let scroll = parentView?.scrollController else { return }
            scroll.collection = collectionView
            scroll.indices = indices
        }

        #if DEBUG
        private func observeViewport() {
            guard collectionView.window != nil, !collectionView.isHidden,
                  let observer = swiftUIEnvironment?.liveTVGuideViewportObserver else { return }
            let cells = collectionView.visibleCells.compactMap { cell -> LiveTVGuideViewportObserver.HostedCell? in
                guard let id = (cell as? Cell)?.rowState?.id else { return nil }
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

        /// The row at the top edge of the viewport and the distance below that row's top, from layout geometry alone.
        private func anchor(atOffset offset: CGFloat) -> PrototypeGuideListViewport? {
            guard !rowIDs.isEmpty else { return nil }
            let probe = CGRect(x: 0, y: max(offset, PrototypeLayout.smallGap), width: 1, height: 1)
            guard let first = guideLayout.layoutAttributesForElements(in: probe)?.first,
                  rowIDs.indices.contains(first.indexPath.item) else { return nil }
            return .init(row: rowIDs[first.indexPath.item], relativeOffset: offset - first.frame.minY)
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
                guard let parentView = self.parentView,
                      parentView.scrollController.collection === self.collectionView, self.collectionView.window != nil,
                      self.positionedCollection.pendingPlacement == nil else { return }
                let first = self.collectionView.indexPathsForVisibleItems.map(\.item).min()
                let row = first.flatMap { self.rowIDs.indices.contains($0) ? self.rowIDs[$0] : nil }
                parentView.scrolled(row, self.collectionView.contentOffset.y + self.collectionView.adjustedContentInset.top)
                if let anchor = self.anchor(atOffset: self.collectionView.contentOffset.y) {
                    parentView.viewportChanged?(anchor.row, anchor.relativeOffset)
                }
            }
        }
    }

    private final class PositionedCollectionView: UICollectionView {
        var pendingPlacement: (index: Int, relativeOffset: CGFloat)?
        var attached: (() -> Void)?
        #if DEBUG
        var didLayout: (() -> Void)?
        #endif

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { attached?() }
        }

        override func layoutSubviews() {
            if let placement = pendingPlacement, !bounds.isEmpty {
                pendingPlacement = nil
                // SwiftUI resizes the represented view before layout. UIScrollView clamps against
                // its old (initially zero) content size during that resize. Install the new extent
                // and origin together, before UICollectionView asks for visible cells.
                let layout = collectionViewLayout
                if let frame = layout.layoutAttributesForItem(at: IndexPath(item: placement.index, section: 0))?.frame {
                    let size = layout.collectionViewContentSize
                    contentSize = size
                    let top = min(max(0, frame.minY + placement.relativeOffset), max(0, size.height - bounds.height))
                    if contentOffset.y != top { contentOffset.y = top }
                }
            }
            super.layoutSubviews()
            #if DEBUG
            didLayout?()
            #endif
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

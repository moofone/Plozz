#if os(tvOS)
import SwiftUI
import UIKit

/// Moves focus from the search keyboard into part of the page. SwiftUI's focus state can't
/// take it from there, since the keyboard and the posters both belong to UIKit.
@MainActor
final class SearchFocusHandoff {
    fileprivate(set) weak var region: UIView?
    /// Views that can't take focus while it moves, so it can't settle on them.
    var aside: () -> [UIView] = { [] }
    /// Scrolls back to row 0 (keeping the keyboard collapsed) and re-enables the pinned filter row.
    var prepareCollapsedFilterFocus: (() -> Void)?
    /// Restores the collapsed search header and scrolls back to the top search input.
    var revealSearchHeader: (() -> Void)?

    func mark(_ region: UIView) { self.region = region }

    /// The scroll view the marked region lies in.
    var scrollView: UIScrollView? {
        var view = region?.superview
        while let current = view, !(current is UIScrollView) { view = current.superview }
        return view as? UIScrollView
    }

    /// Back to the top, which brings the keyboard down again.
    func scrollToTop() {
        guard let scrollView else { return }
        let top = CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top)
        scrollView.setContentOffset(top, animated: false)
    }

    /// The marked region's bottom edge on screen.
    var bottom: CGFloat? {
        guard let region, region.window != nil else { return nil }
        return region.convert(region.bounds, to: nil).maxY
    }

    /// Whether focus is in the marked region afterwards.
    func moveFocus() -> Bool {
        steppingAside { moveFocusIntoRegion() }
    }

    private func steppingAside(_ move: () -> Bool) -> Bool {
        let views = aside().filter(\.isUserInteractionEnabled)
        for view in views { view.isUserInteractionEnabled = false }
        defer { for view in views { view.isUserInteractionEnabled = true } }
        return move()
    }

    private func moveFocusIntoRegion() -> Bool {
        guard let region, let window = region.window, !region.bounds.isEmpty,
              let system = UIFocusSystem.focusSystem(for: window) else { return false }
        // Out of the keyboard, then past anything between it and the region.
        for _ in 0..<3 {
            guard let focused = system.focusedItem as? UIView else { return false }
            let center = region.convert(CGPoint(x: focused.bounds.midX, y: focused.bounds.midY), from: focused)
            if region.bounds.contains(center) { return true }
            var outside = focused
            while let parent = outside.superview, !region.isDescendant(of: parent) { outside = parent }
            // A menu that is still closing meets the page only at the window.
            guard let shared = outside.superview, !(shared is UIWindow), outside.isUserInteractionEnabled else { return false }
            // tvOS takes requests only from views around the focused one, and those prefer to
            // keep it where it is. They look elsewhere while it can't hold focus.
            outside.isUserInteractionEnabled = false
            system.requestFocusUpdate(to: shared)
            system.updateFocusIfNeeded()
            outside.isUserInteractionEnabled = true
        }
        return false
    }

    /// Hands focus back to the search keyboard. A disabled button keeps the focus it has, so
    /// the page around the marked region gives it up instead. False if it stayed.
    func returnFocusToKeyboard() -> Bool {
        steppingAside { returnFocusFromRegion() }
    }

    private func returnFocusFromRegion() -> Bool {
        guard let region, let window = region.window,
              let system = UIFocusSystem.focusSystem(for: window), let focused = system.focusedItem else { return false }
        var page: UIView = region
        while let shared = page.superview, !(shared is UIWindow) {
            if page.isUserInteractionEnabled {
                page.isUserInteractionEnabled = false
                system.requestFocusUpdate(to: shared)
                system.updateFocusIfNeeded()
                page.isUserInteractionEnabled = true
                if let now = system.focusedItem, now !== focused { return true }
            }
            page = shared
        }
        return false
    }
}

/// Marks the region, as its background.
struct SearchFocusRegion: UIViewRepresentable {
    let handoff: SearchFocusHandoff

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        handoff.region = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { handoff.region = view }
}

/// Gives the SwiftUI result grid (used for custom focus styles like Highlight and Outline) the
/// same keyboard-collapse behavior as ``SearchResultsGrid`` when moving down into the movies.
struct SearchSwiftUIScrollCollapseBridge: UIViewControllerRepresentable {
    let filters: SearchFocusHandoff
    let results: SearchFocusHandoff
    let isBrowsingResults: Bool
    let isHeaderFocused: Bool

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(
            filters: filters,
            results: results,
            isBrowsingResults: isBrowsingResults,
            isHeaderFocused: isHeaderFocused
        )
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.unbind()
    }

    final class Controller: UIViewController {
        private weak var boundScrollView: UIScrollView?
        private var scrollOwners: [UIViewController] = []
        private var fadedSearchHeaders: [UIView] = []
        private var wasBrowsingResults = false
        private var wasHeaderFocused = false
        private var keepsCollapsedOnHeader = false

        func update(
            filters: SearchFocusHandoff,
            results: SearchFocusHandoff,
            isBrowsingResults: Bool,
            isHeaderFocused: Bool
        ) {
            let scrollView = results.scrollView ?? filters.scrollView
            if let scrollView {
                bind(scrollView)
            }
            filters.prepareCollapsedFilterFocus = { [weak self] in
                self?.keepsCollapsedOnHeader = true
                self?.collapseKeyboard()
            }
            filters.revealSearchHeader = { [weak self] in
                self?.keepsCollapsedOnHeader = false
                self?.revealKeyboard()
            }
            if isBrowsingResults, !wasBrowsingResults {
                keepsCollapsedOnHeader = true
                collapseKeyboard()
            } else if !isBrowsingResults, !isHeaderFocused, (wasBrowsingResults || wasHeaderFocused) {
                keepsCollapsedOnHeader = false
                revealKeyboard()
            } else if isHeaderFocused, !wasHeaderFocused, !keepsCollapsedOnHeader {
                revealKeyboard()
            }
            wasBrowsingResults = isBrowsingResults
            wasHeaderFocused = isHeaderFocused
        }

        private func bind(_ scrollView: UIScrollView) {
            if boundScrollView !== scrollView {
                unbind()
                boundScrollView = scrollView
            }
            var owner: UIViewController? = self
            while let current = owner, !(current is UINavigationController), !(current is UITabBarController),
                  !(current is UISearchContainerViewController) {
                if current.contentScrollView(for: .top) !== scrollView {
                    current.setContentScrollView(scrollView, for: .top)
                }
                if !scrollOwners.contains(current) { scrollOwners.append(current) }
                owner = current.parent
            }
        }

        private func collapseKeyboard() {
            guard let scrollView = boundScrollView, scrollView.window != nil else { return }
            let targetY = max(-scrollView.adjustedContentInset.top, 0)
            let room = max(0, ceil(scrollView.bounds.height + targetY - scrollView.contentSize.height))
            if scrollView.contentInset.bottom < room {
                scrollView.contentInset.bottom = room
            }
            setSearchHeaderHidden(true)
            guard abs(scrollView.contentOffset.y - targetY) > 1 else { return }
            let animated = !UIAccessibility.isReduceMotionEnabled
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: animated)
        }

        private func revealKeyboard() {
            setSearchHeaderHidden(false)
            guard let scrollView = boundScrollView, scrollView.window != nil else { return }
            let targetY = -scrollView.adjustedContentInset.top
            guard abs(scrollView.contentOffset.y - targetY) > 1 else { return }
            let animated = !UIAccessibility.isReduceMotionEnabled
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: animated)
        }

        private func setSearchHeaderHidden(_ hidden: Bool) {
            let headers = SearchHeaderChrome.headerViews(for: view)
            if !headers.isEmpty { fadedSearchHeaders = headers }
            SearchHeaderChrome.setHidden(hidden, on: fadedSearchHeaders)
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            unbind()
        }

        func unbind() {
            SearchHeaderChrome.setHidden(false, on: fadedSearchHeaders)
            fadedSearchHeaders.removeAll()
            if let scrollView = boundScrollView {
                for owner in scrollOwners where owner.contentScrollView(for: .top) === scrollView {
                    owner.setContentScrollView(nil, for: .top)
                }
            }
            scrollOwners.removeAll()
            boundScrollView = nil
        }
    }
}

/// Locates UIKit's search bar + keyboard + divider header branch inside a `.searchable` screen
/// without touching the results view hierarchy or using private UIKit APIs.
@MainActor
enum SearchHeaderChrome {
    /// Faintest layer opacity that UIKit's focus engine still considers reachable on tvOS.
    private static let focusableHiddenOpacity: Float = 0.012

    static func headerViews(for resultsView: UIView) -> [UIView] {
        guard let window = resultsView.window,
              let bar = findSearchBar(in: window) else { return [] }
        // Walk up from `bar` until we find the lowest common ancestor of `bar` and `resultsView`.
        // Every child of that ancestor not containing `resultsView` is part of UIKit's search
        // header (search bar, keyboard, and divider).
        var candidate: UIView = bar
        while let parent = candidate.superview, parent !== window {
            if resultsView.isDescendant(of: parent) {
                return parent.subviews.filter { $0 !== resultsView && !resultsView.isDescendant(of: $0) }
            }
            candidate = parent
        }
        return [bar]
    }

    /// Visually hides the search bar + keyboard + divider off-screen while keeping them reachable
    /// when pressing Up from the filter row.
    static func setHidden(_ hidden: Bool, on headers: [UIView]) {
        let opacity: Float = hidden ? focusableHiddenOpacity : 1
        let transform = hidden ? CATransform3DMakeTranslation(0, -20_000, 0) : CATransform3DIdentity
        for header in headers {
            if header.alpha != 1 { header.alpha = 1 }
            if abs(header.layer.opacity - opacity) > 0.001 {
                header.layer.opacity = opacity
            }
            if CATransform3DIsIdentity(header.layer.sublayerTransform) == hidden {
                header.layer.sublayerTransform = transform
            }
        }
    }

    private static func findSearchBar(in root: UIView) -> UISearchBar? {
        if let bar = root as? UISearchBar { return bar }
        for subview in root.subviews {
            if let found = findSearchBar(in: subview) { return found }
        }
        return nil
    }
}
#endif

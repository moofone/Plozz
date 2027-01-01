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
#endif

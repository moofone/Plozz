#if os(tvOS)
import SwiftUI
import CoreUI

/// Where the page is, as a plain breadcrumb. Reaching it opens the menu.
struct PinnedSidebarPageButton: View {
    let parent: LocalizedStringResource
    let title: LocalizedStringResource
    let isNavigationExpanded: Bool
    let isFocusEnabled: Bool
    let onOpenNavigation: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var hasFocus: Bool

    var body: some View {
        Button(action: onOpenNavigation) {
            HStack(spacing: 14) {
                Text(parent)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(title)
                    .foregroundStyle(.primary)
            }
            .font(NavigationRailMetrics.labelFont)
        }
        .focused($hasFocus)
        .disabled(isNavigationExpanded || !isFocusEnabled)
        .buttonStyle(BreadcrumbButtonStyle())
        .focusEffectDisabled()
        .anchorPreference(key: NavigationGlassAnchors.self, value: .bounds) { [.button: $0] }
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(Self.openNavigationHint))
        .accessibilityIdentifier("pinned-sidebar-page-button")
        // Preserve header geometry, and therefore the native search field, while
        // the expanded menu overlays the page.
        .opacity(isNavigationExpanded ? 0 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isNavigationExpanded)
        .accessibilityHidden(isNavigationExpanded)
        .onChange(of: hasFocus) { _, focused in
            guard Self.shouldOpenOnFocus(
                hasFocus: focused,
                isFocusEnabled: isFocusEnabled,
                isNavigationExpanded: isNavigationExpanded
            ) else { return }
            onOpenNavigation()
        }
    }

    nonisolated static func shouldOpenOnFocus(
        hasFocus: Bool,
        isFocusEnabled: Bool,
        isNavigationExpanded: Bool
    ) -> Bool {
        hasFocus && isFocusEnabled && !isNavigationExpanded
    }

    private static let openNavigationHint = LocalizedStringResource(
        "navigationRail.openHint",
        defaultValue: "Open navigation",
        comment: "Accessibility hint for the page button that opens the pinned sidebar."
    )
}

/// Focus immediately opens the menu, so the breadcrumb has no focused look of its own.
/// Its frame is where the menu's glass grows from.
private struct BreadcrumbButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.vertical, 12)
            .contentShape(Rectangle())
    }
}
#endif

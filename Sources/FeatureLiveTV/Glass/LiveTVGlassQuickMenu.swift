#if os(tvOS)
import CoreUI
import SwiftUI

/// The tray quick menu that grows from the heading pill: favorite-filter rows, All Channels,
/// and a dark tray with facet rows and round tool buttons. The top 80 pt holds the heading pill the host passes in. Only the entries supplied are drawn.
struct LiveTVGlassQuickMenu: View {
    let entries: [LiveTVGlassQuickMenuEntry]
    let headingWidth: CGFloat
    /// The heading pill, drawn in the top slot above the tray's content so the menu and its pill are one unit.
    var heading: AnyView?
    /// Shown beside the tools at rest (for example "Updated today at 6:42 AM"); the focused tool's title replaces it.
    var caption: String?
    let onSelect: (String) -> Void
    /// Menu button / Back: the host closes the menu and refocuses the heading.
    let onClose: () -> Void

    @FocusState private var focusedID: String?

    var body: some View {
        let layout = LiveTVGlassQuickMenuLayout(entries: entries, headingWidth: headingWidth)
        ZStack(alignment: .topLeading) {
            if let tray = layout.trayFrame {
                RoundedRectangle(cornerRadius: LiveTVGlassQuickMenuLayout.trayRadius, style: .continuous)
                    .fill(.black.opacity(0.28))
                    .frame(width: tray.width, height: tray.height)
                    .offset(x: tray.minX, y: tray.minY)
            }
            if let heading {
                heading
                    .frame(height: LiveTVGlassQuickMenuLayout.headingSlot - 20, alignment: .leading)
                    .offset(x: LiveTVGlassQuickMenuLayout.padding + 2, y: 10)
            }
            if let captionFrame = layout.captionFrame {
                captionText(focusedTool: layout.entries.first { $0.id == focusedID && $0.kind == .tool })
                    .frame(width: captionFrame.width, height: captionFrame.height, alignment: .leading)
                    .offset(x: captionFrame.minX, y: captionFrame.minY)
            }
            ForEach(layout.entries) { entry in
                if let frame = layout.frames[entry.id] {
                    Button { onSelect(entry.id) } label: {
                        LiveTVGlassQuickMenuLabel(entry: entry, isRound: frame.width == frame.height)
                    }
                    .buttonStyle(LiveTVGlassButtonStyle())
                    .focusEffectDisabled()
                    .focused($focusedID, equals: entry.id)
                    .accessibilityLabel(entry.title)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                }
            }
        }
        .frame(width: layout.width, height: layout.height, alignment: .topLeading)
        .liveTVGlassSurface(cornerRadius: LiveTVGlassQuickMenuLayout.cornerRadius, tint: .white.opacity(0.1))
        .focusSection()
        .onExitCommand(perform: onClose)
        .onAppear { focusedID = layout.initialFocusID }
    }

    @ViewBuilder
    private func captionText(focusedTool: LiveTVGlassQuickMenuEntry?) -> some View {
        if let focusedTool {
            Text(focusedTool.title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
        } else if let caption {
            Text(caption)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
        }
    }
}

private struct LiveTVGlassQuickMenuLabel: View {
    let entry: LiveTVGlassQuickMenuEntry
    let isRound: Bool
    @Environment(\.isFocused) private var isFocused

    private var ink: Color { isFocused ? LiveTVGlassInk.focusedInk : .white }
    private var tail: Color { isFocused ? Color.black.opacity(0.5) : LiveTVGlassInk.secondary }

    var body: some View {
        Group {
            if isRound { roundBody } else { rowBody }
        }
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }

    private var roundBody: some View {
        Image(systemName: entry.icon ?? "circle")
            .font(.system(size: 27, weight: .medium))
            .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : .white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Circle().fill(isFocused ? LiveTVGlassInk.focusedFill : .white.opacity(0.13)))
            .scaleEffect(isFocused ? 1.1 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.9 : 0), radius: 20, x: 0, y: 20)
    }

    private var rowBody: some View {
        let (size, weight, opacity) = typography
        return HStack(spacing: 14) {
            // "Edit Favourite Filters": the pencil leads, the chevron trails.
            if entry.kind == .facet, let icon = entry.icon {
                Image(systemName: icon).font(.system(size: 25)).foregroundStyle(ink.opacity(0.9)).frame(width: 34)
            }
            Text(entry.title)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(isFocused ? ink : ink.opacity(opacity))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let count = entry.count {
                Text(count).font(.system(size: 24)).foregroundStyle(tail)
            } else if let value = entry.value {
                Text(value).font(.system(size: 23)).foregroundStyle(tail).lineLimit(1)
            }
            accessory.frame(width: 28)
        }
        .padding(.horizontal, entry.kind == .facet ? 14 : 24)
        .frame(maxHeight: .infinity)
        .background(Capsule().fill(isFocused ? LiveTVGlassInk.focusedFill : .clear))
        .shadow(color: .black.opacity(isFocused ? 0.85 : 0), radius: 17, x: 0, y: 16)
    }

    private var typography: (CGFloat, Font.Weight, Double) {
        switch entry.kind {
        case .favoriteFilter, .newFilter: (31, .semibold, 1)
        case .allChannels, .events: (27, .medium, 0.8)
        case .facet, .tool: (25, .medium, 0.64)
        }
    }

    @ViewBuilder
    private var accessory: some View {
        if entry.isSelected {
            Image(systemName: "checkmark")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(isFocused ? LiveTVGlassInk.focusedCheck : LiveTVGlassInk.selectedCheck)
        } else if entry.kind == .facet {
            Image(systemName: "chevron.right").font(.system(size: 21, weight: .semibold)).foregroundStyle(tail)
        } else if let icon = entry.icon {
            Image(systemName: icon).font(.system(size: 24)).foregroundStyle(tail)
        }
    }
}

#Preview("Quick menu") {
    LiveTVGlassQuickMenu(
        entries: [
            .init(id: "fav-canada", kind: .favoriteFilter, title: "Canada", count: "1.2k", isSelected: true),
            .init(id: "fav-sports", kind: .favoriteFilter, title: "Sports · 4K", count: "148"),
            .init(id: "all", kind: .allChannels, title: "All Channels", count: "14.8k"),
            .init(id: "groups", kind: .facet, title: "Provider Groups"),
            .init(id: "providers", kind: .facet, title: "Providers", value: "All"),
            .init(id: "search", kind: .tool, title: "Search", icon: "magnifyingglass"),
            .init(id: "multiview", kind: .tool, title: "Multiview", icon: "square.grid.2x2"),
            .init(id: "new", kind: .newFilter, title: "New Favorite Filter", icon: "plus"),
            .init(id: "manage", kind: .tool, title: "Manage Channels", icon: "slider.horizontal.3")
        ],
        headingWidth: 320,
        caption: "Updated today at 6:42 AM",
        onSelect: { _ in },
        onClose: {}
    )
    .padding(80)
    .background(Color.black)
}
#endif

#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// The channel list's 1080p sizes; the layout tokens scale them (`LiveTVGlassLayout.ui`).
enum LiveTVGlassChannelListMetrics {
    static let columns = 3
    static let cardHeight: CGFloat = 104
    /// The logo's box at the card's leading edge (the guide plate's logo, a little larger).
    static let logoSize = CGSize(width: 150, height: 76)
    static let nameFontSize: CGFloat = 25
    static let subtitleFontSize: CGFloat = 19
    static let numberFontSize: CGFloat = 18
    static let badgeFontSize: CGFloat = 15
    /// Room inside the scroll view's clip for a focused card's lift.
    static let liftRoom = CGSize(width: 18, height: 6)
}

#if os(tvOS)
/// The channel list (`LiveTVGuideDisplay.channelList`): the lineup the guide would show, as a grid of glass cards on the guide's
/// own sheet, for lineups without guide data or people who don't want it. Laid out as the guide is: the Smart Guide's caption in
/// the band where the guide's times are, then three columns of cards between the plates' leading edge and the programmes' trailing
/// edge, as many whole rows as fit (the sheet ends under the last one when there are fewer).
///
/// Select watches the channel; holding it opens the channel's menu. Up from the first row and Left from the first column go to the
/// menu row, as from the guide's plates;
/// Down from the menu row comes back to the card focus left (`plateRequest`). Focus drives the hero selection, so ★, ⓘ and
/// Play/Pause act on the focused channel.
struct LiveTVGlassChannelList: View {
    let channels: [LiveTVPrototypeChannel]
    let model: LiveTVPrototypeModel
    let layout: PrototypePreviewLayout
    let selection: LiveTVGuideHeroSelection
    @Binding var hasFocus: Bool
    var plateRequest: Binding<PrototypeGuidePlateRequest?>?
    /// Up from the first row, Left from the first column: the menu row. Nil keeps focus where it is.
    var exit: (() -> Void)?
    /// Browsing: the band above the cards where the Smart Guide's caption sits. Search has no caption.
    var hasCaptionBand = true
    let watch: (LiveTVPrototypeChannel) -> Void
    /// Held Select on a card: the channel's menu, at the card's screen frame (as a guide cell's hold).
    var hold: ((LiveTVPrototypeChannel, CGRect) -> Void)?
    @Environment(\.liveTVGlassLayout) private var glass
    @FocusState private var focused: String?
    @State private var remembered: String?
    /// The card focus is being kept on while the lineup changes under it (`followLineup`).
    @State private var following: String?
    @State private var followTask: Task<Void, Never>?
    /// A hold's release is not also a Select (`holdsForPresentation`).
    @State private var holdConsumedSelect = false

    private typealias Metrics = LiveTVGlassChannelListMetrics

    var body: some View {
        let gap = glass.cellGap
        let cardHeight = glass.ui(Metrics.cardHeight)
        let lift = CGSize(width: glass.ui(Metrics.liftRoom.width), height: glass.ui(Metrics.liftRoom.height))
        // Screen x: from the plates' leading edge to the programmes' trailing edge, the sheet's inside.
        let left = glass.leadingInset
        let right = layout.bounds.width - glass.trailingInset - gap
        let slotLeading = layout.contentFrame.minX - layout.bounds.minX
        let rowsNeeded = (channels.count + Metrics.columns - 1) / Metrics.columns
        VStack(spacing: 0) {
            // The band the guide's times take: the Smart Guide's caption sits here (drawn by the hero).
            Color.clear.frame(height: hasCaptionBand ? max(0, glass.rulerHeight + glass.rulerRowGap - lift.height) : 0)
            GeometryReader { geometry in
                let fit = max(1, Int((geometry.size.height - 2 * lift.height + gap) / (cardHeight + gap)))
                let rows = min(fit, max(1, rowsNeeded))
                let height = CGFloat(rows) * cardHeight + CGFloat(rows - 1) * gap + 2 * lift.height
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: Metrics.columns),
                            spacing: gap
                        ) {
                            ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                                card(channel, index: index)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, lift.width)
                        .padding(.vertical, lift.height)
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned)
                    .onChange(of: model.guideChannelsRevision) { _, _ in followLineup { proxy.scrollTo($0) } }
                    .onChange(of: plateRequest?.wrappedValue) { _, request in
                        guard request != nil else { return }
                        plateRequest?.wrappedValue = nil
                        let entry = LiveTVChannelListFocus.entry(
                            remembered: remembered, selected: selection.untracked.channelID, channelIDs: channels.map(\.id))
                        if remembered == nil, let entry {
                            // The first entry can be a channel far down the list, whose card isn't built yet.
                            keepFocus(on: entry) { proxy.scrollTo($0) }
                        } else {
                            focused = entry
                        }
                    }
                }
                .frame(width: right - left + 2 * lift.width, height: height)
                // A tvOS scroll view draws past its bounds (for focus effects): the next row would show under the sheet.
                .clipped()
                // Where the cards end, for the glass behind them (`PrototypeGuideBacking`), as the guide's rows publish it.
                .overlay {
                    // The cards' own bounds, inside the lift room: the sheet's padding is then the same below as at the sides.
                    Color.clear
                        .anchorPreference(key: PrototypeGuideListBoundsKey.self, value: .bounds) { $0 }
                        .padding(.vertical, lift.height)
                        .allowsHitTesting(false)
                }
                .padding(.leading, left - slotLeading - lift.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .focusSection()
        .onDisappear { followTask?.cancel() }
        .onChange(of: focused) { _, id in
            // Where UIKit puts focus while the lineup changes is not the viewer's choice.
            if let following, id != following { return }
            settleFocus(id)
        }
    }

    private func settleFocus(_ id: String?) {
        if hasFocus != (id != nil) { hasFocus = id != nil }
        guard let id else { return }
        remembered = id
        selection.setChannel(id)
        selection.setRow(LiveTVGuideRowID(channelID: id))
        selection.setProgram(nil)
    }

    /// The lineup changed under a focused card (duplicates were combined, a source finished loading). The card may have moved,
    /// or been combined into another one: keep focus on that channel instead of letting it fall to the first card or the menu row.
    private func followLineup(scrollTo: @escaping (String) -> Void) {
        guard hasFocus, let remembered else { return }
        let target = model.listedChannelID(for: remembered)
        guard channels.contains(where: { $0.id == target }) else { return }
        keepFocus(on: target, scrollTo: scrollTo)
    }

    private func keepFocus(on target: String, scrollTo: @escaping (String) -> Void) {
        followTask?.cancel()
        following = target
        followTask = Task { @MainActor in
            for _ in 0..<10 {
                scrollTo(target)
                focused = target
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                if focused == target { break }
            }
            following = nil
            settleFocus(focused)
        }
    }

    private func card(_ channel: LiveTVPrototypeChannel, index: Int) -> some View {
        Button {
            if holdConsumedSelect {
                holdConsumedSelect = false
                return
            }
            watch(channel)
        } label: {
            LiveTVGlassChannelCard(
                channel: channel,
                content: LiveTVChannelCardContent(channel: channel, measured: channel.measuredResolution(), now: model.now),
                hasMark: model.effectiveLogoURL(for: channel) != nil || model.sportsGlyphSymbol(for: channel) != nil
            )
            .environment(model)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .holdsForPresentation(hold.map { hold in { frame in hold(channel, frame) } }, consumed: $holdConsumedSelect)
        .focused($focused, equals: channel.id)
        .onMoveCommand { direction in
            if LiveTVChannelListFocus.leavesGrid(direction: direction, index: index, columns: Metrics.columns) { exit?() }
        }
        .accessibilityIdentifier("live-tv-channel-card-\(channel.id)")
    }
}

/// Where the channel list's focus goes, kept apart from the view so it can be tested.
enum LiveTVChannelListFocus {
    /// Down from the menu row: the card focus left, else the hero's channel, else the first card.
    static func entry(remembered: String?, selected: String?, channelIDs: [String]) -> String? {
        if let remembered, channelIDs.contains(remembered) { return remembered }
        if let selected, channelIDs.contains(selected) { return selected }
        return channelIDs.first
    }

    /// Up from the first row and Left from the first column leave the grid for the menu row.
    static func leavesGrid(direction: MoveCommandDirection, index: Int, columns: Int) -> Bool {
        switch direction {
        case .up: index < columns
        case .left: index % columns == 0
        default: false
        }
    }
}

#endif

/// One channel: its logo (or its sport's symbol), its name (an event's title and "service · start"), its number, and its quality
/// and country. A channel with no logo gives the name the logo's room rather than drawing its name twice.
struct LiveTVGlassChannelCard: View {
    let channel: LiveTVPrototypeChannel
    let content: LiveTVChannelCardContent
    let hasMark: Bool
    /// Touch: the tapped card (the channel the hero describes) wears the white card focus wears on tvOS.
    var selected = false
    /// Touch: the card's height and title lines follow the text size.
    var height: CGFloat?
    @Environment(\.isFocused) private var focused
    @Environment(\.liveTVGlassLayout) private var glass

    private var isFocused: Bool { focused || selected }

    private typealias Metrics = LiveTVGlassChannelListMetrics

    private var ink: Color { isFocused ? LiveTVGlassInk.focusedInk : .white }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: glass.cellRadius, style: .continuous)
        let logo = CGSize(width: glass.ui(Metrics.logoSize.width), height: glass.ui(Metrics.logoSize.height))
        HStack(spacing: glass.ui(14)) {
            if hasMark {
                // The card turns white on focus: a dark plate keeps a white logo seen.
                PrototypeStationMark(channel: channel, plateSize: logo, cornerRadius: 0, usesBareLogo: true)
                    .frame(width: logo.width, height: logo.height)
                    .background {
                        if isFocused {
                            RoundedRectangle(cornerRadius: glass.ui(10), style: .continuous)
                                .fill(LiveTVGlassInk.focusedInk.opacity(0.85))
                        }
                    }
            }
            VStack(alignment: .leading, spacing: glass.ui(4)) {
                // An event's title takes a second line rather than cutting a word off (as the channel panel's does).
                Text(verbatim: content.title)
                    .font(.system(size: glass.ui(Metrics.nameFontSize), weight: .semibold))
                    .lineLimit(content.subtitle == nil ? 1 : 2)
                if let subtitle = content.subtitle {
                    Text(verbatim: subtitle)
                        .font(.system(size: glass.ui(Metrics.subtitleFontSize)))
                        .foregroundStyle(ink.opacity(isFocused ? 0.7 : 0.6))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: glass.ui(8)) {
                Text(verbatim: String(content.number))
                    .font(.system(size: glass.ui(Metrics.numberFontSize)).monospacedDigit())
                    .foregroundStyle(ink.opacity(isFocused ? 0.6 : 0.45))
                if !content.badges.isEmpty {
                    LiveTVGlassTagRow(texts: content.badges, size: .row, glass: glass, onLight: isFocused)
                }
            }
        }
        .foregroundStyle(ink)
        .padding(.leading, hasMark ? glass.ui(10) : glass.ui(22))
        .padding(.trailing, glass.ui(22))
        .frame(maxWidth: .infinity)
        .frame(height: height ?? glass.ui(Metrics.cardHeight))
        // As the guide's cells: focus is a solid white card with black ink, switched on at once (no lift, glow or scale).
        .background { shape.fill(isFocused ? LiveTVGlassInk.focusedFill : .white.opacity(0.09)) }
        .accessibilityElement(children: .combine)
    }
}
#endif

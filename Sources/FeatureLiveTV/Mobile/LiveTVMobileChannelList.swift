#if os(iOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// Show channels as: Channel List on iPhone and iPad (the tvOS channel list, also what a lineup with no guide at all shows): the tvOS
/// layout, the Smart Guide's caption in the band where the guide's times are, then the grid of glass cards
/// (`LiveTVGlassChannelCard`) with each channel's logo, number, name (or its event, or its 24/7 show) and badges, from the channel
/// list alone. The tvOS card at the touch hero's scale; three columns as on tvOS where the width allows (an iPad on its side),
/// fewer on narrower screens. A tap previews the channel as a guide row does and lights its card as focus does on tvOS; the
/// context menu is the tvOS hold menu (`LiveTVGlassContextEntry.entries`).
struct LiveTVMobileChannelList: View {
    let model: LiveTVPrototypeModel
    let offersMultiview: Bool
    let select: (String) -> Void
    /// A context-menu entry (`watch`, `multiview`, `favorite`, `details`, `logo`) for a channel.
    let perform: (_ entryID: String, _ channelID: String) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.liveTVGuideHeadingTitle) private var headingTitle
    @ScaledMetric(relativeTo: .caption) private var headingFontSize = PrototypeLayout.sectionFontSize
    /// The tvOS card's height (104 of 1080) at the touch hero's scale, with the text size.
    @ScaledMetric(relativeTo: .body) private var scaledCardHeight: CGFloat = 1

    /// The cards' sizes: the tvOS 1080p card scaled as the touch hero is, on the touch guide's own corners and gaps.
    private var glass: LiveTVGlassLayout {
        var glass = LiveTVGlassLayout.hd1080
        glass.uiScale = PrototypePreviewLayout.mobileHeroScale(compact: sizeClass != .regular)
        glass.cellRadius = PrototypeLayout.rowRadius
        glass.cellGap = PrototypeLayout.cellGap
        return glass
    }

    private var cardHeight: CGFloat { (glass.ui(LiveTVGlassChannelListMetrics.cardHeight) * scaledCardHeight).rounded() }

    /// As many of the tvOS three columns as leave each card about its TV width at the touch scale.
    private func columns(_ width: CGFloat, glass: LiveTVGlassLayout) -> Int {
        let card = glass.ui(1_800 / CGFloat(LiveTVGlassChannelListMetrics.columns)) * 0.7
        return max(1, min(LiveTVGlassChannelListMetrics.columns, Int((width + glass.cellGap) / (card + glass.cellGap))))
    }

    var body: some View {
        let now = model.now
        let glass = glass
        GeometryReader { geometry in
            let count = columns(geometry.size.width - 2 * PrototypeMobileGuideSheet.padding, glass: glass)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: PrototypeLayout.rulerGap) {
                    if let headingTitle {
                        // The tvOS caption over the cards: quiet; the hero's Smart Guide button carries the action.
                        Text(verbatim: headingTitle)
                            .font(.system(size: headingFontSize, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .padding(.horizontal, PrototypeLayout.rowInset)
                            .frame(height: PrototypeLayout.rulerHeight, alignment: .leading)
                            .accessibilityHidden(true)
                    }
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: glass.cellGap), count: count),
                        spacing: glass.cellGap
                    ) {
                        ForEach(model.visibleChannels) { channel in
                            card(channel, now: now)
                        }
                    }
                }
                .padding(.horizontal, PrototypeMobileGuideSheet.padding)
                .padding(.bottom, PrototypeMobileGuideSheet.padding)
            }
            .scrollIndicators(.hidden)
        }
        .environment(\.liveTVGlassLayout, glass)
        .accessibilityIdentifier("live-tv-channel-list")
    }

    private func card(_ channel: LiveTVPrototypeChannel, now: Date) -> some View {
        Button { select(channel.id) } label: {
            LiveTVGlassChannelCard(
                channel: channel,
                content: LiveTVChannelCardContent(channel: channel, measured: channel.measuredResolution(), now: now),
                hasMark: model.effectiveLogoURL(for: channel) != nil || model.sportsGlyphSymbol(for: channel) != nil,
                selected: channel.id == model.playingChannelID,
                height: cardHeight
            )
            .environment(model)
            .overlay(alignment: .topTrailing) {
                if model.favoriteIDs.contains(channel.id) {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                        .padding(6)
                        .accessibilityLabel(Text("Favorite"))
                }
            }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: glass.cellRadius, style: .continuous))
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        // The playing card is told apart only by its white fill; VoiceOver hears it as the selected card.
        .accessibilityAddTraits(channel.id == model.playingChannelID ? .isSelected : [])
        .contextMenu {
            ForEach(LiveTVGlassContextEntry.entries(
                offersWatch: channel.eventSlot?.isIdle != true, isPlayingChannel: channel.id == model.playingChannelID,
                offersMultiview: offersMultiview, isFavorite: model.favoriteIDs.contains(channel.id),
                canChangeLogo: model.canChangeLogo(of: channel))
            ) { entry in
                Button { perform(entry.id, channel.id) } label: {
                    Label {
                        Text(entry.titleResource)
                    } icon: {
                        Image(systemName: entry.icon)
                    }
                }
            }
        }
        .accessibilityIdentifier("live-tv-channel-list-\(channel.id)")
    }
}
#endif

#if os(iOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// Show channels as: Channel List on iPhone and iPad (the tvOS channel list, also what a lineup with no guide at all shows): the tvOS
/// grid of glass cards (`LiveTVGlassChannelCard`) with each channel's logo, number, name (or its event, or its 24/7 show) and badges,
/// from the channel list alone. One column on a phone held upright, more as the width allows. A tap previews the channel as a guide
/// row does and lights its card as focus does on tvOS; the context menu is the tvOS hold menu (`LiveTVGlassContextEntry.entries`).
struct LiveTVMobileChannelList: View {
    let model: LiveTVPrototypeModel
    let offersMultiview: Bool
    let select: (String) -> Void
    /// A context-menu entry (`watch`, `multiview`, `favorite`, `details`, `logo`) for a channel.
    let perform: (_ entryID: String, _ channelID: String) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ScaledMetric(relativeTo: .body) private var cardHeight: CGFloat = 64

    /// The cards' sizes: the tvOS 1080p card scaled as the touch hero is, on the touch guide's own corners and gaps.
    private var glass: LiveTVGlassLayout {
        var glass = LiveTVGlassLayout.hd1080
        glass.uiScale = PrototypePreviewLayout.mobileHeroScale(compact: sizeClass != .regular)
        glass.cellRadius = PrototypeLayout.rowRadius
        glass.cellGap = PrototypeLayout.cellGap
        return glass
    }

    var body: some View {
        let now = model.now
        let glass = glass
        ScrollView(.vertical) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: sizeClass == .regular ? 300 : 320), spacing: glass.cellGap)],
                spacing: glass.cellGap
            ) {
                ForEach(model.visibleChannels) { channel in
                    card(channel, now: now)
                }
            }
            .padding(.horizontal, PrototypeMobileGuideSheet.padding)
            .padding(.bottom, PrototypeMobileGuideSheet.padding)
        }
        .scrollIndicators(.hidden)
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

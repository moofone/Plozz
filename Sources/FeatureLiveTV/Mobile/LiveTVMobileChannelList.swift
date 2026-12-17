#if os(iOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

/// Show channels as: Channel List on iPhone and iPad (the tvOS channel list, also what a lineup with no guide at all shows): one row per
/// channel with its logo, number, name (or its event, or its 24/7 show) and badges, from the channel list alone. A tap previews the
/// channel as a guide row does; the context menu is the tvOS hold menu (`LiveTVGlassContextEntry.entries`).
struct LiveTVMobileChannelList: View {
    let model: LiveTVPrototypeModel
    let offersMultiview: Bool
    let select: (String) -> Void
    /// A context-menu entry (`watch`, `multiview`, `favorite`, `details`, `logo`) for a channel.
    let perform: (_ entryID: String, _ channelID: String) -> Void

    var body: some View {
        let now = model.now
        List(model.visibleChannels) { channel in
            Button { select(channel.id) } label: {
                LiveTVMobileChannelRow(
                    channel: channel, content: LiveTVChannelCardContent(channel: channel, measured: channel.measuredResolution(), now: now),
                    logoURL: channel.eventSlot == nil ? model.effectiveLogoURL(for: channel) : nil,
                    placeholderScreeningKey: model.placeholderScreeningKey(for: channel),
                    isFavorite: model.favoriteIDs.contains(channel.id), isPlaying: channel.id == model.playingChannelID)
            }
            .tint(.primary)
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
            .swipeActions(edge: .trailing) {
                let isFavorite = model.favoriteIDs.contains(channel.id)
                Button { perform("favorite", channel.id) } label: {
                    Label(isFavorite ? LocalizedStringKey("Remove from Favorites") : "Add to Favorites",
                          systemImage: isFavorite ? "star.slash" : "star")
                }
                .tint(.yellow)
                Button { perform("details", channel.id) } label: {
                    Label("Channel Details", systemImage: "info.circle")
                }
                .tint(.blue)
            }
            .accessibilityIdentifier("live-tv-channel-list-\(channel.id)")
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("live-tv-channel-list")
    }
}

private struct LiveTVMobileChannelRow: View {
    let channel: LiveTVPrototypeChannel
    let content: LiveTVChannelCardContent
    let logoURL: URL?
    let placeholderScreeningKey: String?
    let isFavorite: Bool
    let isPlaying: Bool
    @ScaledMetric(relativeTo: .body) private var logoWidth: CGFloat = 72
    @ScaledMetric(relativeTo: .body) private var logoHeight: CGFloat = 40

    var body: some View {
        HStack(spacing: 12) {
            ChannelLogoArtwork(
                name: channel.name, logoURL: logoURL, size: CGSize(width: logoWidth, height: logoHeight), cornerRadius: 8,
                artworkInset: 4, logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
                placeholderScreeningKey: placeholderScreeningKey)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if channel.eventSlot == nil {
                        Text(verbatim: String(content.number))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: content.title)
                        .font(.body.weight(isPlaying ? .semibold : .regular))
                        .lineLimit(1)
                }
                if let subtitle = content.subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !content.badges.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(content.badges, id: \.self) { badge in
                            Text(verbatim: badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }
            // The separator starts at the name column, not at a placeholder logo's own text (which varies with its width).
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 8)
            if isPlaying {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(.tint)
                    .accessibilityLabel(Text("Playing"))
            }
            if isFavorite {
                Image(systemName: "star.fill")
                    .foregroundStyle(.yellow)
                    .accessibilityLabel(Text("Favorite"))
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}
#endif

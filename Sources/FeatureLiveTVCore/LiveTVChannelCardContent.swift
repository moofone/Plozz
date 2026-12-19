import CoreModels
import Foundation

/// What a channel-list card says about a channel (`LiveTVGuideDisplay.channelList`), from the channel list alone: no guide is read.
/// An event slot names its event, its service and start; a 24/7 channel names its show; any other channel only names itself.
public struct LiveTVChannelCardContent: Equatable, Sendable {
    /// The event, the 24/7 show, or the channel's name.
    public let title: String
    /// An event's service and start ("NHL 01 · 7:00 PM"); nil for every other channel.
    public let subtitle: String?
    /// "24/7", the quality (measured once played, else as the name claims it) and the country, in that order.
    public let badges: [String]
    public let number: Int

    public init(
        channel: LiveTVPrototypeChannel, measured: LiveChannelResolutionLabel?, now: Date,
        calendar: Calendar = .current, locale: Locale = .current
    ) {
        number = channel.number
        if let slot = channel.eventSlot, let event = slot.title {
            title = event
            let start = slot.start.map { start in
                calendar.isDate(start, inSameDayAs: now)
                    ? start.formatted(Date.FormatStyle(
                        date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
                    : start.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                        .month(.abbreviated).day().hour().minute())
            }
            let parts = [LiveTVEventSlotClassifier.service(in: channel.name), start].compactMap { $0 }
            subtitle = parts.isEmpty ? nil : parts.joined(separator: " · ")
        } else {
            title = channel.loopTitle ?? channel.name
            subtitle = nil
        }
        let quality = IPTVChannelTag.displayTexts(for: channel.tags.filter(\.isResolutionClaim), measured: measured)
        let country = channel.tags.first { $0.country != nil }.map(\.badgeText)
        badges = (channel.loopTitle == nil ? [] : ["24/7"]) + quality + (country.map { [$0] } ?? [])
    }
}

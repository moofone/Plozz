import CoreModels
import Foundation

/// A row with no stream content of its own, which is never shown anywhere (My Channels, collections, Smart Guides, counts,
/// search, the guide, Events): a section header (`## DISNEY+ ORIGINAL ##`, `#### CANADA ####`), a discontinued-channel notice
/// (`Channel No Longer Available`), an idle event slot (`NO EVENT STREAMING`, a slot that names no event) and an event whose
/// time has passed. The one rule is the existing section-marker, discontinued-name, and event-slot logic
/// (`LiveTVChannelKind.isSectionMarker`, `LiveTVDiscontinuedChannel.isDiscontinuedChannelName`, `LiveTVEventSlotClassifier`);
/// the lineup cut applies it first so a placeholder is never processed further, and the catalog build applies it again for rows
/// that bypass the cut.
enum LiveTVPlaceholder {
    /// `isEventGroup` lets a caller that sees many rows fold each group once.
    static func isPlaceholder(
        name: String, groups: [String], eventGroups: [String], now: Date = Date(), timeZone: TimeZone = .current,
        isEventGroup: (String) -> Bool = LiveTVEventSlotClassifier.isEventGroup
    ) -> Bool {
        if LiveTVChannelKind.isSectionMarker(name: name, groups: groups) { return true }
        if LiveTVDiscontinuedChannel.isDiscontinuedChannelName(name) { return true }
        guard LiveTVEventSlotClassifier.isCandidate(name: name, groups: eventGroups, groupIsEvent: isEventGroup),
              let slot = LiveTVEventSlotClassifier.classify(name: name, groups: eventGroups, timeZone: timeZone) else { return false }
        return isPlaceholder(slot, inEventGroup: eventGroups.contains(where: isEventGroup), now: now)
    }

    /// A stamp gives no end. In a group that is not named for events the row may be an all-day meet, so it stays a day.
    private static let ungroupedDuration: TimeInterval = 24 * 3_600

    /// An idle slot, or an event that started more than a slot's duration ago.
    static func isPlaceholder(_ slot: LiveTVEventSlot, inEventGroup: Bool, now: Date) -> Bool {
        if slot.isIdle { return true }
        if let end = slot.end { return end <= now }
        guard let start = slot.start else { return false }
        return start.addingTimeInterval(inEventGroup ? LiveTVEventSlot.defaultDuration : ungroupedDuration) <= now
    }
}

import Foundation

/// Identifies the iptv-org station a Live TV row carries, from the bundled iptv-org snapshot.
///
/// Contract shared by guide matching and logo resolution: one answer per row, or nil when the
/// row cannot be tied to a station with confidence. Never a guess from a fuzzy name.
public final class IPTVOrgStationDirectory: @unchecked Sendable {
    public static let shared = IPTVOrgStationDirectory()

    public init() {}

    /// The station `channel` carries, or nil. Placeholder: trusts only an iptv-org-shaped `guideID`
    /// until the bundled snapshot lookup replaces it.
    public func stationID(for channel: LiveTVPrototypeChannel) -> IPTVOrgStationID? {
        IPTVOrgStationID(channel.guideID)
    }
}

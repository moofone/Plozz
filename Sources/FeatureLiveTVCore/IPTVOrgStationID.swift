import Foundation

/// An iptv-org station reference from a playlist `tvg-id`, such as
/// `NBCNewsNOW.us@SD`: a database channel ID plus an optional feed ID.
/// See https://github.com/iptv-org/database for the identifier format.
public struct IPTVOrgStationID: Hashable, Sendable {
    /// Database channel ID, for example `NBCNewsNOW.us`.
    public let channelID: String
    /// Feed ID after `@`, for example `SD` or `East`, when supplied.
    public let feedID: String?

    /// ISO country code from the channel ID, for example `us`.
    public var country: String {
        String(channelID.suffix(2))
    }

    /// The full station reference in its playlist form.
    public var rawValue: String { feedID.map { "\(channelID)@\($0)" } ?? channelID }

    /// Returns nil for anything that is not an iptv-org channel reference,
    /// including other guide schemes like `ESPN2.HD.us2` or `plex.tv.ION.plex`.
    public init?(_ value: String?) {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= 256 else { return nil }
        let parts = value.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let channel = String(parts[0])
        let feed = parts.count == 2 ? String(parts[1]) : nil
        // iptv-org channel IDs are `<Name>.<country>`: a Latin alphanumeric name
        // (plus `&`, `+`, `!`) and a two-letter lowercase ISO country code.
        guard channel.range(of: #"^[A-Za-z0-9&+!]+\.[a-z]{2}$"#, options: .regularExpression) != nil
        else { return nil }
        if let feed, feed.range(of: #"^[A-Za-z0-9]+$"#, options: .regularExpression) == nil { return nil }
        channelID = channel
        feedID = feed
    }
}

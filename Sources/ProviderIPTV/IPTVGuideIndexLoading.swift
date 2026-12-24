import CoreModels
import CoreNetworking
import Foundation

public protocol IPTVGuideIndexLoading: Sendable {
    /// `trustsGuideIDs`: `url` is the account's own guide, so a channel's guide ID alone
    /// decides which listings it gets.
    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme]
    /// A pinned, immutable lineup can be mapped synchronously on a projection miss.
    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme]
    /// Listings from the saved index alone, never the network. `nil` when the saved guide
    /// cannot answer: nothing saved for this lineup and window, past its reuse limit, or
    /// waiting on a requested revalidation. An empty `channels` asks only whether the
    /// saved guide can answer and reads no listings.
    /// `catalog` reads the whole lineup; it is called only once a saved index could answer
    /// and `catalogRevision` has not been seen before. `catalogRevision` identifies a
    /// committed lineup, not the guide's freshness; without one every lookup validates the
    /// full lineup.
    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]?
    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]?
    /// Programmes in the saved index alone whose words match `query`, as listings of `channels`: name matches first,
    /// then programmes matched only in other metadata. `nil` when the saved guide cannot answer.
    func searchProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], query: String, from: Date, to: Date, limit: Int,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]?
    /// Brings an already saved guide up to date when the profile's update interval has
    /// passed. Returns when it next falls due; nil when updates are off or nothing is saved.
    func updateSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> Date?
    /// `updateSaved` for either trigger. `.manual` validates a saved guide even when it is not due or automatic
    /// updates are off; it never downloads a guide that was not saved. Nil when the index cannot do that.
    func refreshSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse,
        trigger: SavedGuideRefreshTrigger
    ) async throws -> SavedGuideRefreshReport?
    /// The saved guide's stations and the programmes starting in the window, for the debug snapshot only
    /// (`LiveTVGuideSnapshot`). Nil when nothing is saved.
    func snapshotRecords(url: URL, from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]?
    /// Guide icons from the saved index alone, never the network, keyed by row ID (`ServerLiveTVChannel.id`).
    func cachedGuideIcons(
        url: URL, channels: [ServerLiveTVChannel], trustsGuideIDs: Bool
    ) async throws -> [String: URL]
    /// Row IDs whose matched station in the saved index carries only discontinued-channel notices.
    func cachedDiscontinuedChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String>
    /// The profile's automatic update interval; nil when automatic updates are off.
    var updateInterval: TimeInterval? { get }
    func invalidate() async
    func cancel() async
}

public extension IPTVGuideIndexLoading {
    var updateInterval: TimeInterval? { nil }

    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme] {
        try await programmes(url: url, channels: channels, from: from, to: to,
                             trustsGuideIDs: trustsGuideIDs, catalog: pinnedCatalog, download: download)
    }

    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? {
        try await cachedProgrammes(url: url, channels: channels, from: from, to: to,
                                   trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision,
                                   catalog: pinnedCatalog)
    }

    func refreshSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse,
        trigger: SavedGuideRefreshTrigger
    ) async throws -> SavedGuideRefreshReport? {
        guard trigger == .scheduled else { return nil }
        return SavedGuideRefreshReport(
            nextDue: try await updateSaved(url: url, catalog: catalog, download: download), transferredGuides: 0
        )
    }

    func snapshotRecords(url: URL, from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? { nil }

    func cachedGuideIcons(
        url: URL, channels: [ServerLiveTVChannel], trustsGuideIDs: Bool
    ) async throws -> [String: URL] { [:] }

    func cachedDiscontinuedChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String> { [] }

    func searchProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], query: String, from: Date, to: Date, limit: Int,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? { nil }

    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? { nil }

    func updateSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> Date? { nil }
}

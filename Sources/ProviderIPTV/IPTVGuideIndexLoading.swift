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
    /// Listings already saved for `url`, read without any network request. Nil when the
    /// saved guide cannot answer for this lineup and window or is due to be checked again.
    /// `catalog` is read only when `catalogRevision` has not been seen before.
    func storedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String, catalog: @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]?
    /// Brings an already saved guide up to date when the profile's update interval has
    /// passed. Returns when it next falls due; nil when updates are off or nothing is saved.
    func updateSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> Date?
    /// The profile's automatic update interval; nil when automatic updates are off.
    var updateInterval: TimeInterval? { get }
    func invalidate() async
    func cancel() async
}

public extension IPTVGuideIndexLoading {
    var updateInterval: TimeInterval? { nil }

    func storedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String, catalog: @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? { nil }

    func updateSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> Date? { nil }
}

import Foundation

/// Already validated listings for this request, not a declaration of complete or empty coverage.
public typealias ServerLiveTVGuidePreview = @Sendable ([ServerLiveTVProgramme]) async throws -> Void

/// Optional capability of an authenticated media provider. Discovery never
/// opens a tuner; playback is a separate, explicitly owned operation.
public protocol ServerLiveTVProviding: Sendable {
    /// Whole-lineup warmup would issue one network request per channel.
    var usesPerChannelLiveTVGuide: Bool { get }
    /// Read an already committed lineup without authentication, refresh, guide requests, or tuning.
    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot?
    func liveTVAvailability() async throws -> ServerLiveTVAvailability
    /// Return the lineup when checking availability already required fetching it.
    func discoverLiveTV(forceRefresh: Bool) async throws -> ServerLiveTVDiscovery
    /// Explicit source refreshes must not reuse an adapter's still-fresh channel catalog.
    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability
    /// Complete already-started startup guide discovery after publishing saved channels.
    /// Returns nil when no capability update is needed; must not start another catalog download.
    func completeLiveTVGuideDiscovery() async throws -> Bool?
    func liveTVChannels() async throws -> [ServerLiveTVChannel]
    /// A window of at most 48 hours and 2,000 provider-local channel IDs.
    /// Prefer visible channels: some servers expose only per-channel/day EPG
    /// requests, rather than an efficient whole-lineup endpoint.
    func liveTVGuide(
        channelIDs: [String],
        from: Date,
        to: Date
    ) async throws -> [ServerLiveTVProgramme]
    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme]
    /// Reads already-saved local guide listings for `channelIDs` in `[from, to)` without
    /// network requests or background refresh locks. Returns `nil` when no saved index exists.
    func cachedLiveTVGuide(
        channelIDs: [String],
        from: Date,
        to: Date
    ) async throws -> [ServerLiveTVProgramme]?
    /// Provider-local channel IDs whose saved guide schedule consists solely of explicit
    /// discontinued-channel notices across every saved guide source (never touches the network).
    func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String>
    /// Searches already-saved local guide listings for `query` in `[from, to)`: programmes whose title or subtitle
    /// matches first, then those matching only in other metadata, at most `limit`. `channelIDs` narrows the
    /// provider-local channels; nil searches the whole saved lineup. Never makes a network request or opens a stream.
    /// Providers without a saved guide return no results and keep searching loaded listings in the app.
    func searchSavedLiveTVGuide(
        query: String, channelIDs: [String]?, from: Date, to: Date, limit: Int
    ) async throws -> [ServerLiveTVProgramme]
    /// Require revalidation on the next guide request, retaining usable saved listings.
    func invalidateLiveTVGuideCache() async
    /// Bring a guide that is already saved up to date when the profile's automatic update
    /// interval has passed, without per-channel requests. An account's saved lineup is
    /// brought up to date on the same interval. Returns when either next falls due; nil
    /// when there is nothing to keep up to date.
    func updateSavedLiveTVGuide() async throws -> Date?
    /// The same operation for either trigger. `.scheduled` is `updateSavedLiveTVGuide()`. `.manual` skips only the
    /// due gate of guides that are already saved. Nil when the provider cannot refresh on demand.
    func refreshSavedLiveTVGuide(trigger: SavedGuideRefreshTrigger) async throws -> SavedGuideRefreshReport?
    /// The saved guide's stations and the programmes starting in the window, for the debug snapshot only
    /// (`LiveTVGuideSnapshot`). Nil when the provider keeps no saved guide.
    func liveTVGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]?
    /// The same for the user-added extra guides, all in one list. Nil when the provider has none or none is saved.
    func liveTVExtraGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]?
    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease
    func openLiveTVReplay(id: String, start: Date, end: Date) async throws -> any LiveTVStreamLease
    /// Optional non-blocking warmup called when Live TV preloads or becomes active so providers
    /// can probe backup portals, pre-authenticate, and warm their pooled playback HTTP connection
    /// before the first tune. Must never open a media stream or consume a provider stream slot.
    func warmLiveTVConnection() async
    /// DEBUG probe (`-PlozzLiveTVEPGProbe N`): what the panel's own per-channel EPG holds for one channel. Never throws, never
    /// reports URLs, credentials or stream ids. The caller paces the calls.
    func liveTVEPGProbe(channelID: String, limit: Int) async -> LiveTVEPGProbeResult
    /// Whether this provider supports scanning its channels for reachability and actual video resolution.
    var supportsLiveTVChannelScanning: Bool { get }
    /// Maximum concurrent channel scan probes permitted for this provider (1 for IPTV accounts).
    var maxConcurrentLiveTVChannelProbes: Int { get }
    /// Probes one provider-local channel ID directly against its origin without exposing URLs or credentials.
    func probeLiveTVChannel(id: String) async throws -> ServerLiveTVChannelProbeResult
}

/// Sanitized result of probing one provider-owned Live TV channel. Never carries URLs, tokens, or credentials.
public struct ServerLiveTVChannelProbeResult: Equatable, Sendable {
    public let status: LiveTVChannelHealthStatus
    public let reason: LiveTVChannelHealthReason
    /// Actual video pixel width parsed from the stream bitstream (e.g. 3840, 1920, 1280), or `nil` if not observed.
    public let measuredWidth: Int?
    /// Actual video pixel height parsed from the stream bitstream (e.g. 2160, 1080, 720), or `nil` if not observed.
    public let measuredHeight: Int?
    /// Measured stream bitrate in kbps (from MPEG-TS PCR or HLS `BANDWIDTH`), or `nil` if not observed.
    public let measuredBitrateKbps: Int?

    public init(
        status: LiveTVChannelHealthStatus,
        reason: LiveTVChannelHealthReason,
        measuredWidth: Int? = nil,
        measuredHeight: Int? = nil,
        measuredBitrateKbps: Int? = nil
    ) {
        self.status = status
        self.reason = reason
        self.measuredWidth = measuredWidth
        self.measuredHeight = measuredHeight
        self.measuredBitrateKbps = measuredBitrateKbps
    }
}

public struct LiveTVEPGProbeResult: Sendable, Equatable {
    public enum Outcome: String, Sendable { case answered, failed, unsupported }
    public let channelID: String
    public let outcome: Outcome
    public let listingCount: Int
    /// The `epg_id` the panel returned with its listings, if any.
    public let epgID: String?
    /// The HTTP status class (2 for 2xx) of the answer; nil when no response arrived.
    public let statusClass: Int?
    public let elapsedMilliseconds: Int
    public init(
        channelID: String, outcome: Outcome = .answered, listingCount: Int = 0, epgID: String? = nil,
        statusClass: Int? = nil, elapsedMilliseconds: Int = 0
    ) {
        self.channelID = channelID
        self.outcome = outcome
        self.listingCount = listingCount
        self.epgID = epgID
        self.statusClass = statusClass
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

public extension ServerLiveTVProviding {
    func discoverLiveTV(forceRefresh: Bool) async throws -> ServerLiveTVDiscovery {
        let availability = try await forceRefresh ? refreshLiveTVAvailability() : liveTVAvailability()
        return ServerLiveTVDiscovery(availability)
    }

    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        try await liveTVGuide(channelIDs: channelIDs, from: from, to: to)
    }

    var usesPerChannelLiveTVGuide: Bool { false }
    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? { nil }
    func cachedLiveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme]? { nil }
    func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String> { [] }
    func searchSavedLiveTVGuide(
        query: String, channelIDs: [String]?, from: Date, to: Date, limit: Int
    ) async throws -> [ServerLiveTVProgramme] { [] }
    func completeLiveTVGuideDiscovery() async throws -> Bool? { nil }
    func invalidateLiveTVGuideCache() async {}
    func updateSavedLiveTVGuide() async throws -> Date? { nil }
    func refreshSavedLiveTVGuide(trigger: SavedGuideRefreshTrigger) async throws -> SavedGuideRefreshReport? {
        switch trigger {
        case .scheduled: SavedGuideRefreshReport(nextDue: try await updateSavedLiveTVGuide(), transferredGuides: 0)
        case .manual: nil
        }
    }
    func liveTVGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? { nil }
    func liveTVEPGProbe(channelID: String, limit: Int) async -> LiveTVEPGProbeResult {
        LiveTVEPGProbeResult(channelID: channelID, outcome: .unsupported)
    }
    func liveTVExtraGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? { nil }

    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability {
        try await liveTVAvailability()
    }

    func warmLiveTVConnection() async {}

    func openLiveTVReplay(id: String, start: Date, end: Date) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedPlaybackMode
    }

    var supportsLiveTVChannelScanning: Bool { false }
    var maxConcurrentLiveTVChannelProbes: Int { 1 }
    func probeLiveTVChannel(id: String) async throws -> ServerLiveTVChannelProbeResult {
        ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
    }
}

/// Identifies one refresh across channel/window batches without sharing failures
/// with another refresh, account, or authorization. Providers own any scoped state.
public final class ServerLiveTVGuideRefreshScope: Sendable {
    @TaskLocal public static var current: ServerLiveTVGuideRefreshScope?

    public init() {}
}

/// Progress for the current stage, never an estimate of the entire guide job.
public struct ServerLiveTVGuideProgress: Equatable, Sendable {
    public enum Stage: Sendable {
        case downloading, readingGuide, preparingListings, saving, matching
    }

    public typealias Handler = @Sendable (ServerLiveTVGuideProgress) -> Void
    @TaskLocal public static var report: Handler?

    public let stage: Stage
    public let completed: Int
    public let total: Int?

    public init(stage: Stage, completed: Int = 0, total: Int? = nil) {
        self.stage = stage
        self.completed = max(0, completed)
        self.total = total.flatMap { $0 > 0 && $0 >= completed ? $0 : nil }
    }

    public var fractionCompleted: Double? {
        total.map { Double(completed) / Double($0) }
    }
}

/// Usable listings from an incomplete request. Consumers must retain the failure
/// and must not interpret omitted channels as successfully empty coverage.
public struct ServerLiveTVPartialGuideError: Error, Sendable {
    public let programmes: [ServerLiveTVProgramme]
    public let failure: any Error

    public init(programmes: [ServerLiveTVProgramme], failure: any Error) {
        self.programmes = programmes
        self.failure = failure
    }
}

public struct ServerLiveTVCatalogSnapshot: Sendable {
    public let channels: [ServerLiveTVChannel]
    public let supportsGuide: Bool

    public init(channels: [ServerLiveTVChannel], supportsGuide: Bool) {
        self.channels = channels
        self.supportsGuide = supportsGuide
    }
}

public struct ServerLiveTVDiscovery: Sendable {
    public let availability: ServerLiveTVAvailability
    /// Nil means the provider checked availability without reading the lineup.
    public let channels: [ServerLiveTVChannel]?

    public init(_ availability: ServerLiveTVAvailability, channels: [ServerLiveTVChannel]? = nil) {
        self.availability = availability
        self.channels = channels
    }

    public func lineup(from provider: any ServerLiveTVProviding) async throws -> [ServerLiveTVChannel] {
        if let channels { return channels }
        return try await provider.liveTVChannels()
    }
}

public struct ServerLiveTVAvailability: Equatable, Sendable {
    public enum Status: String, Sendable {
        case available
        case notConfigured
        case noChannels
        case permissionDenied
        case subscriptionRequired
        case serviceUnavailable
        case unsupportedAPI
        case unsupportedPlaybackMode
    }

    public let status: Status
    public let channelCount: Int
    /// Whether this source configuration exposes a guide lookup, not whether its EPG has listings.
    public let supportsGuide: Bool

    public var hasChannels: Bool { channelCount > 0 }
    public var supportsPlayback: Bool { status == .available && hasChannels }

    public init(status: Status, channelCount: Int = 0, supportsGuide: Bool = true) {
        self.status = status
        self.channelCount = max(0, channelCount)
        self.supportsGuide = supportsGuide
    }
}

/// Provider-local identity. The feature layer additionally namespaces this by
/// source/account, since two accounts may return identical channel identifiers.
public struct ServerLiveTVChannel: Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let number: String?
    /// Credential-free artwork only; never a tuner or playback URL.
    public let imageURL: URL?
    public let isRadio: Bool
    public let groups: [String]
    public let currentProgramme: ServerLiveTVProgramme?
    public let replayAvailability: LiveTVReplayAvailability?
    /// The provider's own guide identity (`epg_channel_id` / `tvg-id`), name and country, when it sends them.
    public let guideID: String?
    public let guideName: String?
    public let guideCountry: String?
    public let guideLanguage: String?
    /// Credential-free channel icon declared by the matched guide, when the provider supplies one.
    public let guideLogoURL: URL?

    public init(
        id: String,
        name: String,
        number: String? = nil,
        imageURL: URL? = nil,
        isRadio: Bool = false,
        groups: [String] = [],
        currentProgramme: ServerLiveTVProgramme? = nil,
        replayAvailability: LiveTVReplayAvailability? = nil,
        guideID: String? = nil,
        guideName: String? = nil,
        guideCountry: String? = nil,
        guideLanguage: String? = nil,
        guideLogoURL: URL? = nil
    ) {
        self.guideID = guideID
        self.guideName = guideName
        self.guideCountry = guideCountry
        self.guideLanguage = guideLanguage
        self.guideLogoURL = guideLogoURL
        self.id = id
        self.name = name
        self.number = number
        self.imageURL = imageURL
        self.isRadio = isRadio
        self.groups = groups
        self.currentProgramme = currentProgramme
        self.replayAvailability = replayAvailability
    }
}

public struct ServerLiveTVProgramme: Hashable, Identifiable, Sendable {
    /// Identifies one airing, not just a title which may air on several channels.
    public let id: String
    public let channelID: String
    public let title: String
    public let subtitle: String?
    public let overview: String?
    public let startDate: Date
    public let endDate: Date
    public let imageURL: URL?
    public let categories: [String]

    public init(
        id: String,
        channelID: String,
        title: String,
        subtitle: String? = nil,
        overview: String? = nil,
        startDate: Date,
        endDate: Date,
        imageURL: URL? = nil,
        categories: [String] = []
    ) {
        self.id = id
        self.channelID = channelID
        self.title = title
        self.subtitle = subtitle
        self.overview = overview
        self.startDate = startDate
        self.endDate = endDate
        self.imageURL = imageURL
        self.categories = categories
    }
}

public struct LiveTVPlaybackUpdate: Equatable, Sendable {
    public enum State: String, Sendable {
        case started
        case playing
        case paused
    }

    public let state: State
    public let positionSeconds: TimeInterval

    public init(state: State, positionSeconds: TimeInterval = 0) {
        self.state = state
        self.positionSeconds = positionSeconds.isFinite
            ? max(0, min(positionSeconds, 31_536_000))
            : 0
    }
}

/// Runtime-only ownership of one live playback. Callers close abandoned or
/// replaced leases, including successful opens that arrive after cancellation.
/// Providers also roll back failures before returning a lease. `close` waits for
/// idempotent best-effort cleanup and is safe in an already-cancelled task.
/// Several leases may coexist for one account/device. Closing one must release
/// only its own server-issued handles, never all playback on that device.
public protocol LiveTVStreamLease: Sendable {
    var playbackSource: PlaybackSource { get }
    func report(_ update: LiveTVPlaybackUpdate) async
    func close() async
    /// Optional hook called once a lease is committed as active (after any replaced
    /// lease has finished draining), allowing a local proxy to begin its single upstream
    /// connection in parallel with player mount.
    func preconnectIfSupported() async
}

public extension LiveTVStreamLease {
    func preconnectIfSupported() async {}
}

public enum ServerLiveTVError: Error, Equatable, Sendable {
    case permissionDenied
    case subscriptionRequired
    case guideRequired
    case unsupportedAPI
    case unsupportedPlaybackMode
    case tunerUnavailable
    case noCompatibleStream
    case invalidChannel
    case invalidGuideWindow
}

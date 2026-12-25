import CoreModels
import CoreNetworking
import Foundation
import Synchronization

public final class IPTVProvider: MediaProvider, CapabilityReporting, MediaSortFieldProviding,
    ServerLiveTVProviding, ProviderHTTPResourceResolving, PlayedStateWriting,
    ResumeStateWriting, ContinueWatchingRemovable, ProviderTeardown, VideoPlaybackSessionReleasing, Sendable {
    public let kind: ProviderKind = .iptv
    public var usesLocalWatchStateOnly: Bool { true }
    public let session: UserSession
    public var trackerWatchHistory: TrackerWatchHistory? { context.trackerWatchHistory }
    public let usesPerChannelLiveTVGuide: Bool
    private let context: ProviderResolutionContext
    private let client: IPTVClient
    private let watch: LocalMediaWatchStore
    private let playback: IPTVPlaybackSessions
    private let guideLoader: IPTVGuideLoader?
    private let guideIndex: (any IPTVGuideIndexLoading)?
    /// Read on every presentation, so a change in Settings applies to the next page the app loads.
    private let artworkSources: @Sendable () -> ArtworkSourceSettings
    /// Finds TMDB ids for movies and series the panel lists without one; nil leaves them unmatched.
    private let titleMatcher: (any CatalogTitleMatching)?
    /// Reads a VOD item's stream quality on demand (see ``probeStreamQuality(for:)``); nil disables it.
    private let streamDetailsProber: (any AuthenticatedHTTPStreamDetailsProbing)?
    /// Lineup changes committed but not yet returned in a report (a later step threw), and the last lineup reported.
    private let lineupReceipt = Mutex(LineupReceipt())

    private struct LineupReceipt {
        var reported: (revision: String, channels: [String: String])?
        var pending = SavedGuideCommittedInputs()
    }

    public init(
        context: ProviderResolutionContext, durableStore: DurableLocalStateStore? = nil,
        cacheDirectory: URL? = nil, configuration: URLSessionConfiguration? = nil,
        guideLoader: IPTVGuideLoader? = nil, guideIndex: (any IPTVGuideIndexLoading)? = nil,
        artworkSources: @escaping @Sendable () -> ArtworkSourceSettings = { ArtworkSourceSettingsStore().load() },
        titleMatcher: (any CatalogTitleMatching)? = nil,
        streamDetailsProber: (@Sendable (any AuthenticatedHTTPResourceResolving) -> any AuthenticatedHTTPStreamDetailsProbing)? = nil
    ) throws {
        guard context.session.server.provider == .iptv, let local = context.localMediaContext,
              local.accountID == context.accountID else { throw ProviderResolutionError.localMediaContextRequired(.iptv) }
        let credential = try IPTVCredential.decode(context.session.accessToken)
        usesPerChannelLiveTVGuide = credential.mode == .xtream && credential.explicitGuideURLs.isEmpty
        self.context = context
        self.guideLoader = guideLoader
        self.guideIndex = guideIndex
        self.artworkSources = artworkSources
        self.titleMatcher = titleMatcher
        session = context.session
        client = try IPTVClient(
            credential: credential, directory: cacheDirectory, configuration: configuration,
            liveFormatPreference: credential.mode == .xtream
                ? .init(accountID: local.accountID, profileID: local.profileID) : nil
        )
        watch = LocalMediaWatchStore(localMediaContext: local, durableStore: durableStore)
        let sessions = IPTVPlaybackSessions(client: client, configuration: configuration)
        playback = sessions
        self.streamDetailsProber = streamDetailsProber.map { $0(IPTVSessionResolver(sessions: sessions)) }
        LiveTVSourceDiagnostics.shared.record(
            .providerCreated,
            identities: [.account: context.accountID, .catalog: credential.identity.uuidString],
            flags: [.xtream: credential.mode == .xtream, .localFile: credential.mode == .file]
        )
    }

    /// Waits for a running TMDB title-matching pass (tests).
    func waitForTitleMatching() async { await client.waitForTitleMatching() }
    var clientForTesting: IPTVClient { client }

    public var capabilities: ProviderCapability { [.video] }
    public var catalogIdentityRequiresEnrichment: Bool { true }

    public func catalogListingFingerprint() async -> String? {
        try? await client.listingFingerprint()
    }

    public func resetCatalogIdentityDetails() async {
        do { try await client.forgetFetchedDetails() }
        catch { PlozzLog.networking.error("IPTV details markers could not be cleared") }
    }

    public var hasActiveLiveStream: Bool { get async { await playback.hasLiveSession } }

    public static func signIn(
        credential: IPTVCredential, name: String, deviceID: String,
        cacheDirectory: URL? = nil, configuration: URLSessionConfiguration? = nil,
        progress: @escaping @Sendable (IPTVImportProgress) -> Void = { _ in }
    ) async throws -> UserSession {
        let detected = try IPTVXtreamDetection.candidate(for: credential)
        if let detected, IPTVXtreamDetection.isAPIEndpoint(credential.address) {
            PlozzLog.auth.info("IPTV setup recognized an Xtream API address")
            return try await signIn(
                credential: detected, name: name, deviceID: deviceID,
                cacheDirectory: cacheDirectory, configuration: configuration, progress: progress
            )
        }
        IPTVSetupDiagnostics.current?.advance(to: .catalogOpen)
        let client = try IPTVClient(
            credential: credential, directory: cacheDirectory, configuration: configuration, progress: progress
        )
        // A playlist import validates the response itself. Probing it first
        // makes slow providers generate the same large playlist twice.
        do {
            if credential.mode != .playlist { try await client.authenticate() }
            for library in credential.mode == .xtream ? ["live", "movies", "series"] : ["live"] {
                try await client.ensureCatalog(library, force: credential.mode == .playlist)
            }
        } catch {
            guard let detected, IPTVXtreamDetection.permitsFallback(after: error) else { throw error }
            await client.cancel()
            try Task.checkCancellation()
            PlozzLog.auth.info("IPTV address is not a playlist; trying Xtream with the supplied login")
            progress(IPTVImportProgress(stage: .connecting))
            return try await signIn(
                credential: detected, name: name, deviceID: deviceID,
                cacheDirectory: cacheDirectory, configuration: configuration, progress: progress
            )
        }
        try Task.checkCancellation()
        IPTVSetupDiagnostics.current?.advance(to: .sessionCreation)
        return try makeSession(credential: credential, name: name, deviceID: deviceID)
    }

    public static func importFile(
        _ url: URL, credential: IPTVCredential, name: String, deviceID: String,
        cacheDirectory: URL? = nil, progress: @escaping @Sendable (IPTVImportProgress) -> Void = { _ in }
    ) async throws -> UserSession {
        IPTVSetupDiagnostics.current?.advance(to: .catalogOpen)
        let client = try IPTVClient(credential: credential, directory: cacheDirectory, progress: progress)
        try await client.importFile(url)
        IPTVSetupDiagnostics.current?.advance(to: .sessionCreation)
        return try makeSession(credential: credential, name: name, deviceID: deviceID)
    }

    private static func makeSession(credential: IPTVCredential, name: String, deviceID: String) throws -> UserSession {
        guard var origin = URLComponents(url: credential.address, resolvingAgainstBaseURL: false) else {
            throw IPTVError.invalidAddress
        }
        origin.path = ""
        origin.query = nil
        origin.user = nil
        origin.password = nil
        guard let baseURL = origin.url else { throw IPTVError.invalidAddress }
        let serverID = credential.mode == .xtream
            ? "iptv:" + IPTVMapping.digest(baseURL.absoluteString + credential.address.path)
            : credential.identity.uuidString
        let server = MediaServer(
            id: serverID, name: name.isEmpty ? (baseURL.host ?? "IPTV") : name,
            baseURL: baseURL, provider: .iptv
        )
        return UserSession(
            server: server, userID: credential.mode == .xtream ? credential.username : credential.identity.uuidString,
            userName: credential.mode == .xtream ? credential.username : "IPTV",
            deviceID: deviceID, accessToken: try credential.encoded()
        )
    }

    public func libraries() async throws -> [MediaLibrary] {
        let candidates = [
            MediaLibrary(id: "movies", title: "Movies", kind: .movie, synthesizedName: .movies),
            MediaLibrary(id: "series", title: "TV Shows", kind: .series, synthesizedName: .tvShows)
        ]
        var result: [MediaLibrary] = []
        for library in candidates where try await client.hasItems(in: library.id, kind: library.kind) {
            result.append(library)
        }
        return result
    }

    public func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        let result = try await client.page(library: containerID, kind: kind, page: page)
        if let titleMatcher, kind == .movie || kind == .series { await client.startTitleMatching(titleMatcher) }
        return MediaPage(items: await applyingWatch(result.items), startIndex: result.startIndex, totalCount: result.totalCount)
    }

    public func item(id: String) async throws -> MediaItem {
        let item = try await client.record(id, details: true).item
        return await applyingWatch([item])[0]
    }

    public func children(of itemID: String) async throws -> [MediaItem] {
        await applyingWatch(try await client.children(itemID))
    }

    public func latest(limit: Int) async throws -> [MediaItem] {
        try await latest(limit: limit, inLibraries: nil)
    }

    public func latest(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        var result: [MediaItem] = []
        for library in try await libraries() where libraryIDs?.contains(library.id) != false {
            var start = 0
            while start < limit {
                let page = try await items(in: library.id, kind: library.kind,
                    page: PageRequest(startIndex: start, limit: min(200, limit - start),
                                      sort: SortDescriptor(field: .dateAdded, direction: .descending)))
                result += page.items
                if !page.hasMore { break }
                guard !page.items.isEmpty else { throw IPTVError.malformed }
                start += page.items.count
            }
        }
        result.sort { ($0.librarySortValues?.dateAdded ?? .distantPast) > ($1.librarySortValues?.dateAdded ?? .distantPast) }
        return Array(result.prefix(limit))
    }

    public func continueWatching(limit: Int) async throws -> [MediaItem] {
        try await continueWatching(limit: limit, inLibraries: nil)
    }

    public func continueWatching(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        var result: [MediaItem] = []
        for entry in await watch.resumable(limit: Int.max) where !entry.record.isDismissedFromContinueWatching {
            do {
                let record = try await client.record(entry.itemID)
                guard libraryIDs == nil || record.item.libraryID.map({ libraryIDs!.contains($0) }) == true else { continue }
                result += await applyingWatch([record.item])
                if result.count == limit { break }
            } catch AppError.notFound {
                PlozzLog.playback.info("IPTV resume title is no longer in the provider catalogue")
            }
        }
        return result
    }

    public func search(query: String, limit: Int) async throws -> [MediaItem] {
        try await search(query: query, limit: limit, excludingLibraries: [])
    }

    public func search(query: String, limit: Int, excludingLibraries disabled: [String]) async throws -> [MediaItem] {
        let items = try await client.search(query, libraries: ["movies", "series"].filter { !disabled.contains($0) }, limit: limit)
        return await applyingWatch(items)
    }

    public func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        let record = try await client.record(itemID, details: true)
        guard record.item.kind == .movie || record.item.kind == .episode || record.item.kind == .video else {
            throw AppError.notFound
        }
        let locator = try await open(itemID, record: record)
        let item = await applyingWatch([record.item])[0]
        return PlaybackRequest(
            item: item, playbackSource: .authenticatedHTTP(locator),
            playSessionID: locator.playSessionID, startPosition: item.resumePosition ?? 0,
            sourceProvider: .iptv, serverName: session.server.name
        )
    }

    public func resolveHTTPResource(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        guard locator.provider == .iptv, locator.accountID == context.accountID,
              locator.credentialRevision == context.credentialRevision else { throw AppError.unauthorized }
        return try await playback.resolve(locator)
    }

    public func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        guard progress.positionSeconds.isFinite else { throw AppError.invalidResponse }
        if let id = progress.playSessionID {
            let wasStarted = try await playback.recordEvent(event, sessionID: id, itemID: progress.itemID)
            if event == .stop, !wasStarted { await playback.close(id); return }
        }
        if event == .progress || event == .pause || event == .stop {
            await watch.setResume(progress.positionSeconds, itemID: progress.itemID,
                                  capturedAt: Date(), duration: progress.durationSeconds)
        }
        if event == .stop, let session = progress.playSessionID { await playback.close(session) }
    }

    public func releaseVideoPlaybackSession(itemID: String, sessionID: String) async throws {
        _ = try await playback.recordEvent(.stop, sessionID: sessionID, itemID: itemID)
        await playback.close(sessionID)
    }

    public func setPlayed(_ played: Bool, itemID: String) async throws {
        try await setPlayed(played, itemID: itemID, capturedAt: Date())
    }

    public func setPlayed(_ played: Bool, itemID: String, capturedAt: Date) async throws {
        let record = try await client.record(itemID)
        try await WatchMutationDeliveryAuthorization.check()
        if record.item.kind == .series || record.item.kind == .season {
            for child in try await children(of: itemID) {
                try await setPlayed(played, itemID: child.id, capturedAt: capturedAt)
            }
        } else { await watch.setPlayed(played, itemID: itemID, capturedAt: capturedAt) }
    }

    public func setResumePosition(_ seconds: TimeInterval, itemID: String, capturedAt: Date) async throws {
        guard seconds.isFinite else { throw AppError.invalidResponse }
        await watch.setResume(seconds, itemID: itemID, capturedAt: capturedAt)
    }

    public func removeFromContinueWatching(itemID: String) async throws {
        await watch.dismissFromContinueWatching(itemID: itemID)
    }

    public func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }

    public func supportedSortFields(in containerID: String, kind: MediaItemKind) -> [SortField] {
        [.name, .dateAdded, .year]
    }

    public func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        let count = try await client.liveChannelCount()
        let supportsGuide = try await client.hasGuideSource()
        return ServerLiveTVAvailability(
            status: count > 0 ? .available : .noChannels, channelCount: count, supportsGuide: supportsGuide
        )
    }

    public func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? {
        guard let saved = try await client.cachedLiveTVCatalog() else { return nil }
        return ServerLiveTVCatalogSnapshot(
            channels: try await applyingExtraGuideIcons(to: saved.channels), supportsGuide: saved.supportsGuide
        )
    }

    public func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability {
        await invalidateLiveTVGuideCache()
        try await client.ensureCatalog("live", force: true)
        return try await liveTVAvailability()
    }

    public func invalidateLiveTVGuideCache() async {
        await guideIndex?.invalidate()
        await client.invalidateGuideCache()
    }

    public func updateSavedLiveTVGuide() async throws -> Date? {
        try await refreshSavedLiveTVGuide(trigger: .scheduled)?.nextDue
    }

    /// One algorithm for both triggers. The saved lineup is refreshed only when its interval is due; `.manual`
    /// bypasses just the due gate of saved guides (and works with automatic updates off, when the lineup is skipped).
    public func refreshSavedLiveTVGuide(trigger: SavedGuideRefreshTrigger) async throws -> SavedGuideRefreshReport? {
        guard let guideIndex else { return nil }
        var next: Date?
        var transferred = 0
        var committed = SavedGuideCommittedInputs()
        // The lineup first, so the guide is matched against current channels.
        if let interval = guideIndex.updateInterval {
            if lineupReceipt.withLock({ $0.reported == nil }) {
                let baseline = try await client.committedLineupFingerprints()
                lineupReceipt.withLock { $0.reported = $0.reported ?? baseline }
            }
            next = try await client.refreshSavedLiveLineup(olderThan: interval)
            try Task.checkCancellation()
            try await recordLineupChanges()
        }
        for url in try await client.savedGuideURLs() {
            try Task.checkCancellation()
            guard let report = try await guideIndex.refreshSaved(
                url: url,
                catalog: { [client] in
                    guard let channels = try await client.savedGuideChannels() else { throw AppError.notFound }
                    return channels
                },
                download: { [client] previous in try await client.guideResponse(from: url, previous: previous) },
                trigger: trigger
            ) else { return nil }
            transferred += report.transferredGuides
            committed = committed.merged(with: report.committedInputs)
            if let due = report.nextDue { next = min(next ?? due, due) }
        }
        // The extras follow the same cadence; one failing never stops the provider's guide or another extra.
        let credential = client.credential
        for url in credential.extraGuideURLs {
            try Task.checkCancellation()
            do {
                guard let report = try await guideIndex.refreshSaved(
                    url: url,
                    catalog: { [client] in
                        guard let channels = try await client.savedGuideChannels() else { throw AppError.notFound }
                        return channels
                    },
                    download: { [client] previous in
                        try await client.guideResponse(from: url, previous: previous, isExtra: true)
                    },
                    trigger: trigger
                ) else { return nil }
                transferred += report.transferredGuides
                committed = committed.merged(with: report.committedInputs)
                if let due = report.nextDue { next = min(next ?? due, due) }
                if report.nextDue != nil || report.transferredGuides > 0 {
                    IPTVExtraGuideStatusStore.shared.recordLoaded(url, source: credential.identity, channels: nil)
                }
            } catch {
                try Task.checkCancellation()
                IPTVExtraGuideStatusStore.shared.recordFailure(url, source: credential.identity)
                PlozzLog.networking.info("IPTV_GUIDE event=extraGuideUpdateFailed")
            }
        }
        try Task.checkCancellation()
        let lineup = lineupReceipt.withLock { receipt in
            defer { receipt.pending = SavedGuideCommittedInputs() }
            return receipt.pending
        }
        return SavedGuideRefreshReport(
            nextDue: next, transferredGuides: transferred, committedInputs: lineup.merged(with: committed)
        )
    }

    /// Compares the committed lineup with the last one reported. An unchanged revision costs no scan, and an identical
    /// re-download (new revision, same rows) produces no changed channel.
    private func recordLineupChanges() async throws {
        let revision = try await client.guideCatalogRevision()
        if let revision, lineupReceipt.withLock({ $0.reported?.revision == revision }) { return }
        guard let current = try await client.committedLineupFingerprints() else { return }
        lineupReceipt.withLock { receipt in
            guard let reported = receipt.reported else { receipt.reported = current; return }
            guard reported.revision != current.revision else { return }
            let changed = Set(reported.channels.keys).union(current.channels.keys)
                .filter { reported.channels[$0] != current.channels[$0] }
            receipt.reported = current
            guard !changed.isEmpty else { return }
            receipt.pending = receipt.pending.merged(with: SavedGuideCommittedInputs(
                lineupRevision: current.revision, changedLineupChannelIDs: changed.sorted()
            ))
        }
    }

    public func liveTVExtraGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? {
        guard let guideIndex else { return nil }
        let urls = client.credential.extraGuideURLs
        var records: [LiveTVGuideSnapshot.GuideRecord] = []
        for url in urls {
            try Task.checkCancellation()
            if let saved = try await guideIndex.snapshotRecords(url: url, from: from, to: to) { records += saved }
        }
        return urls.isEmpty ? nil : records
    }

    public func liveTVGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? {
        guard let guideIndex, let url = try await client.savedGuideURLs().first else { return nil }
        return try await guideIndex.snapshotRecords(url: url, from: from, to: to)
    }

    public func liveTVEPGProbe(channelID: String, limit: Int) async -> LiveTVEPGProbeResult {
        await client.shortEPGProbe(channelID: channelID, limit: limit)
    }

    public func completeLiveTVGuideDiscovery() async throws -> Bool? {
        try await client.completeGuideDiscovery()
    }

    public func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        let channels = try await client.liveChannels()
        try Task.checkCancellation()
        return try await applyingExtraGuideIcons(to: channels)
    }

    private func applyingExtraGuideIcons(to channels: [ServerLiveTVChannel]) async throws -> [ServerLiveTVChannel] {
        let extraURLs = client.credential.extraGuideURLs
        guard let guideIndex, !extraURLs.isEmpty, !channels.isEmpty else { return channels }
        var icons: [String: URL] = [:]
        for url in extraURLs {
            // Resolve conflicts against the whole lineup even when a higher-priority guide has supplied some icons.
            if icons.count == channels.count { break }
            try Task.checkCancellation()
            do {
                // Matched as this guide's listings are (`extraGuideProgrammes`), so a row's icon is the station whose listings it shows.
                let found = try await guideIndex.cachedGuideIcons(
                    url: url, channels: channels, trustsGuideIDs: true
                )
                try Task.checkCancellation()
                for (id, icon) in found where icons[id] == nil {
                    icons[id] = icon
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                PlozzLog.networking.info("IPTV_GUIDE event=extraGuideIconsUnavailable")
            }
        }
        try Task.checkCancellation()
        guard !icons.isEmpty else { return channels }
        return channels.map { channel in
            guard channel.guideLogoURL == nil, let icon = icons[channel.id] else { return channel }
            return ServerLiveTVChannel(
                id: channel.id,
                name: channel.name,
                number: channel.number,
                imageURL: channel.imageURL,
                isRadio: channel.isRadio,
                groups: channel.groups,
                currentProgramme: channel.currentProgramme,
                replayAvailability: channel.replayAvailability,
                guideID: channel.guideID,
                guideName: channel.guideName,
                guideCountry: channel.guideCountry,
                guideLanguage: channel.guideLanguage,
                guideLogoURL: icon
            )
        }
    }

    public func cachedLiveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme]? {
        guard from < to, to.timeIntervalSince(from) <= 172_800, channelIDs.count <= 2_000 else {
            throw ServerLiveTVError.invalidGuideWindow
        }
        guard guideIndex != nil, !channelIDs.isEmpty,
              let inputs = try await client.savedGuideInputs() else { return nil }
        guard let result = try await cachedLiveTVGuide(channelIDs: channelIDs, from: from, to: to, inputs: inputs) else { return nil }
        try Task.checkCancellation()
        guard try await client.isCurrentGuideLineup(inputs.lineup) else { return nil }
        return result
    }

    public func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String> {
        guard let guideIndex, let inputs = try await client.savedGuideInputs() else { return [] }
        let lineup = inputs.lineup
        guard !lineup.ordered.isEmpty else { return [] }
        let trustsProviderGuideIDs = client.credential.mode == .xtream && client.credential.explicitGuideURLs.isEmpty
        let sources: [(url: URL, trustsGuideIDs: Bool)] =
            client.credential.extraGuideURLs.map { ($0, true) }
            + inputs.providerURLs.map { ($0, trustsProviderGuideIDs) }
        guard !sources.isEmpty else { return [] }
        var candidates = Set<String>()
        var perSourceDiscontinued: [URL: Set<String>] = [:]
        for source in sources {
            try Task.checkCancellation()
            if let found = try? await guideIndex.cachedDiscontinuedChannelIDs(
                url: source.url, channels: lineup.ordered, trustsGuideIDs: source.trustsGuideIDs
            ) {
                perSourceDiscontinued[source.url] = found
                candidates.formUnion(found)
            }
        }
        guard !candidates.isEmpty else { return [] }
        // With a single saved guide, every candidate is already verified across that guide's full active window.
        // With multiple saved guides, confirm no other guide supplies a real programme for any candidate.
        var surviving = Set<String>()
        if sources.count > 1 {
            let window = DateInterval(start: now.addingTimeInterval(-3_600), duration: 48 * 3_600)
            for source in sources {
                let markedHere = perSourceDiscontinued[source.url] ?? []
                let toCheck = candidates.subtracting(surviving).subtracting(markedHere)
                    .compactMap { lineup.byID[$0] }
                guard !toCheck.isEmpty else { continue }
                for offset in stride(from: 0, to: toCheck.count, by: 2_000) {
                    try Task.checkCancellation()
                    let batch = Array(toCheck[offset..<min(toCheck.count, offset + 2_000)])
                    if let programmes = try? await guideIndex.cachedProgrammes(
                        url: source.url, channels: batch, from: window.start, to: window.end,
                        trustsGuideIDs: source.trustsGuideIDs, catalogRevision: lineup.revision,
                        pinnedCatalog: { lineup.ordered }
                    ) {
                        for programme in programmes where !LiveTVDiscontinuedChannel.isDiscontinuedProgramme(
                            title: programme.title, description: programme.overview
                        ) {
                            surviving.insert(programme.channelID)
                        }
                    }
                }
            }
        }
        try Task.checkCancellation()
        guard try await client.isCurrentGuideLineup(lineup) else { return [] }
        return candidates.subtracting(surviving)
    }

    /// Reads listings for one saved snapshot. The public read and search each validate it once before returning; search
    /// does not rejoin the catalogue actor for every verification page while a cold catalogue refresh is running.
    private func cachedLiveTVGuide(
        channelIDs: [String], from: Date, to: Date, inputs: IPTVClient.SavedGuideInputs
    ) async throws -> [ServerLiveTVProgramme]? {
        guard let guideIndex else { return nil }
        let lineup = inputs.lineup
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted }
        let channels = requestedIDs.compactMap { lineup.byID[$0] }
        guard !channels.isEmpty else { return nil }
        // The same rule as `retrieveGuide`, from saved indexes only, so a later network read changes nothing it already shows:
        // extra guides first, matched as `loadXMLTVGuide` matches them (`trustsGuideIDs`), then the provider's guide filling
        // the rows and hours they leave empty (`channelsWithGaps`, `filling`).
        var result: [ServerLiveTVProgramme] = []
        var covered = Set<String>()
        var hitAnyIndex = false

        for url in client.credential.extraGuideURLs {
            let remaining = channels.filter { !covered.contains($0.id) }
            if remaining.isEmpty { break }
            try Task.checkCancellation()
            if let rows = try? await guideIndex.cachedProgrammes(
                url: url, channels: remaining, from: from, to: to,
                trustsGuideIDs: true, catalogRevision: lineup.revision,
                pinnedCatalog: { lineup.ordered }
            ) {
                hitAnyIndex = true
                result += rows
                covered.formUnion(rows.map(\.channelID))
            }
        }
        let providerURLs = inputs.providerURLs
        let trustsProviderGuideIDs = client.credential.mode == .xtream && client.credential.explicitGuideURLs.isEmpty
        let gapIDs = Set(Self.channelsWithGaps(requestedIDs, in: result, from: from, to: to))
        var fill: [ServerLiveTVProgramme] = []
        var filled = Set<String>()
        for url in providerURLs {
            let remaining = channels.filter { gapIDs.contains($0.id) && !filled.contains($0.id) }
            if remaining.isEmpty { break }
            try Task.checkCancellation()
            if let rows = try? await guideIndex.cachedProgrammes(
                url: url, channels: remaining, from: from, to: to,
                trustsGuideIDs: trustsProviderGuideIDs, catalogRevision: lineup.revision,
                pinnedCatalog: { lineup.ordered }
            ) {
                hitAnyIndex = true
                fill += rows
                filled.formUnion(rows.map(\.channelID))
            }
        }
        result = Self.filling(result, with: fill)
        try Task.checkCancellation()
        return hitAnyIndex ? result : nil
    }

    /// Searches the saved account and extra guides only: no network request, no refresh lock, no stream.
    /// The same airing found through two guides for one channel is returned once.
    public func searchSavedLiveTVGuide(
        query: String, channelIDs: [String]?, from: Date, to: Date, limit: Int
    ) async throws -> [ServerLiveTVProgramme] {
        guard from < to, to.timeIntervalSince(from) <= 32 * 86_400, limit > 0 else { return [] }
        guard let guideIndex, let inputs = try await client.savedGuideInputs() else { return [] }
        let lineup = inputs.lineup
        let channels: [IPTVGuideChannel]
        if let channelIDs {
            var seen = Set<String>()
            channels = channelIDs.filter { seen.insert($0).inserted }.compactMap { lineup.byID[$0] }
        } else {
            channels = lineup.ordered
        }
        guard !channels.isEmpty else { return [] }
        let providerURLs = inputs.providerURLs
        let trustsProviderGuideIDs = client.credential.mode == .xtream && client.credential.explicitGuideURLs.isEmpty
        // Extra guides are matched as the guide itself matches them (`loadXMLTVGuide`, `cachedLiveTVGuide`).
        let guides = client.credential.extraGuideURLs.map { ($0, true) } + providerURLs.map { ($0, trustsProviderGuideIDs) }
        var result: [ServerLiveTVProgramme] = []
        var fromProvider: [ServerLiveTVProgramme] = []
        var seen = Set<String>()
        let extraCount = client.credential.extraGuideURLs.count
        for (index, (url, trustsGuideIDs)) in guides.enumerated() {
            try Task.checkCancellation()
            guard let rows = try? await guideIndex.searchProgrammes(
                url: url, channels: channels, query: query, from: from, to: to, limit: limit,
                trustsGuideIDs: trustsGuideIDs, catalogRevision: lineup.revision, pinnedCatalog: { lineup.ordered }
            ) else { continue }
            for row in rows {
                let key = [row.channelID, String(row.startDate.timeIntervalSince1970), row.title].joined(separator: "\u{1F}")
                guard seen.insert(key).inserted else { continue }
                if index < extraCount { result.append(row) } else { fromProvider.append(row) }
            }
        }
        // The guide shows the provider's listings only where the extra guides list nothing (`filling`): a provider match in
        // hours an extra guide covers is not what the guide shows there, so it would list a channel with nothing marked.
        // What the guide shows for a channel is one station's listings, the extra guides first (`cachedLiveTVGuide`); a
        // match from another station, or from hours an extra guide covers, would list the channel with nothing marked.
        result = try await matchesShown(result + fromProvider, from: from, to: to, inputs: inputs)
        try Task.checkCancellation()
        guard try await client.isCurrentGuideLineup(lineup) else { return [] }
        return result
    }

    /// The guide's own airing for each of `matches` (same channel, start and title, as `cachedLiveTVGuide` shows it), in
    /// order; matches the guide does not show are left out. Unchanged when no saved guide answers.
    private func matchesShown(
        _ matches: [ServerLiveTVProgramme], from: Date, to: Date, inputs: IPTVClient.SavedGuideInputs
    ) async throws -> [ServerLiveTVProgramme] {
        guard let earliest = matches.map(\.startDate).min(), let latest = matches.map(\.endDate).max() else { return matches }
        var order: [String] = []
        var listed = Set<String>()
        for match in matches where listed.insert(match.channelID).inserted { order.append(match.channelID) }
        var shown: [String: [ServerLiveTVProgramme]] = [:]
        var answered = false
        var start = max(from, earliest)
        let end = min(to, latest)
        while start < end {
            let stop = min(end, start.addingTimeInterval(172_800))
            for offset in stride(from: 0, to: order.count, by: 2_000) {
                try Task.checkCancellation()
                guard let rows = try await cachedLiveTVGuide(
                    channelIDs: Array(order[offset..<min(order.count, offset + 2_000)]), from: start, to: stop, inputs: inputs
                ) else { continue }
                answered = true
                for row in rows { shown[row.channelID, default: []].append(row) }
            }
            start = stop
        }
        guard answered else { return matches }
        var seen = Set<String>()
        return matches.compactMap { match in
            guard let airing = shown[match.channelID]?.first(where: {
                $0.startDate == match.startDate && $0.title == match.title
            }), seen.insert(airing.id).inserted else { return nil }
            return airing
        }
    }

    public func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        try await liveTVGuide(channelIDs: channelIDs, from: from, to: to, onPreview: nil)
    }

    public func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        guard from < to, to.timeIntervalSince(from) <= 172_800, channelIDs.count <= 2_000 else {
            throw ServerLiveTVError.invalidGuideWindow
        }
        let performance = PerformanceDiagnostics.shared.begin(
            .guideFetch, provider: .iptv, metrics: .init(items: channelIDs.count)
        )
        let metrics = performance == nil ? nil : IPTVPerformanceMetrics()
        let diagnostics = IPTVGuideDiagnostics(credential: client.credential, channels: channelIDs.count)
        do {
            let programmes = try await IPTVHTTP.$performanceMetrics.withValue(metrics) {
                try await retrieveGuide(
                    channelIDs: channelIDs, from: from, to: to, diagnostics: diagnostics, onPreview: onPreview
                )
            }
            try Task.checkCancellation()
            diagnostics.finish(rows: programmes.count)
            let counts = metrics?.snapshot
            performance?.finish(
                .succeeded,
                metrics: .init(bytes: counts?.bytes, rows: programmes.count, requests: counts?.requests)
            )
            return programmes
        } catch {
            let partial = error as? ServerLiveTVPartialGuideError
            diagnostics.finish(rows: partial?.programmes.count, error: partial?.failure ?? error)
            let counts = metrics?.snapshot
            performance?.finish(
                IPTVPerformanceMetrics.outcome(for: error),
                metrics: .init(bytes: counts?.bytes, rows: partial?.programmes.count, requests: counts?.requests)
            )
            if let refusal = error as? IPTVError, refusal == .authentication || refusal == .expired {
                // A fresh saved index must not immediately resurrect listings after denial.
                await client.discardGuideAnswers()
                await guideIndex?.invalidate()
                throw refusal == .authentication ? ServerLiveTVError.permissionDenied : .subscriptionRequired
            }
            throw error
        }
    }

    /// User-added extra guides take priority (in configured order); the provider's own guide fills any remaining rows they have no listings for,
    /// and the hours an extra guide leaves empty on a row it does list (an extra guide often starts hours after now).
    private func retrieveGuide(
        channelIDs: [String], from: Date, to: Date, diagnostics: IPTVGuideDiagnostics, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        let credential = client.credential
        guard !credential.extraGuideURLs.isEmpty, !channelIDs.isEmpty else {
            return try await retrieveProviderGuide(
                channelIDs: channelIDs, from: from, to: to, diagnostics: diagnostics, onPreview: onPreview
            )
        }
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted }
        var programmes = try await extraGuideProgrammes(
            channelIDs: requestedIDs, credential: credential, from: from, to: to, diagnostics: diagnostics
        )
        let gapIDs = Self.channelsWithGaps(requestedIDs, in: programmes, from: from, to: to)
        guard !gapIDs.isEmpty else { return programmes }
        var providerFailure: (any Error)?
        do {
            // A preview follows the same rule as the final answer: extra guides first, the provider's around them.
            let extra = programmes
            let preview: ServerLiveTVGuidePreview? = onPreview.map { publish in
                { rows in try await publish(Self.filling(extra, with: rows)) }
            }
            let provider = try await retrieveProviderGuide(
                channelIDs: gapIDs, from: from, to: to, diagnostics: diagnostics, onPreview: preview
            )
            programmes = Self.filling(programmes, with: provider)
        } catch let partial as ServerLiveTVPartialGuideError {
            programmes = Self.filling(programmes, with: partial.programmes)
            providerFailure = partial.failure
        } catch {
            try Task.checkCancellation()
            guard Self.canIsolateGuideFailure(error) else { throw error }
            providerFailure = error
        }
        if let providerFailure {
            guard !programmes.isEmpty else { throw providerFailure }
            throw ServerLiveTVPartialGuideError(programmes: programmes, failure: providerFailure)
        }
        return programmes
    }

    /// The rows whose listings leave part of `from..<to` empty (a row with none at all among them). Listings within a minute of each
    /// other count as continuous.
    static func channelsWithGaps(
        _ channelIDs: [String], in programmes: [ServerLiveTVProgramme], from: Date, to: Date
    ) -> [String] {
        let slack: TimeInterval = 60
        let byChannel = Dictionary(grouping: programmes, by: \.channelID)
        return channelIDs.filter { id in
            guard let listed = byChannel[id] else { return true }
            var reached = from
            for programme in listed.sorted(by: { $0.startDate < $1.startDate }) {
                if programme.startDate > reached.addingTimeInterval(slack) { return true }
                reached = max(reached, programme.endDate)
                if reached >= to { return false }
            }
            return reached.addingTimeInterval(slack) < to
        }
    }

    /// `preferred` plus every `fill` listing that overlaps none of `preferred`'s on its row: the extra guide's listings stay and the
    /// provider's fill the hours around them.
    static func filling(
        _ preferred: [ServerLiveTVProgramme], with fill: [ServerLiveTVProgramme]
    ) -> [ServerLiveTVProgramme] {
        let byChannel = Dictionary(grouping: preferred, by: \.channelID)
        let added = fill.filter { candidate in
            guard let listed = byChannel[candidate.channelID] else { return true }
            return !listed.contains { $0.startDate < candidate.endDate && candidate.startDate < $0.endDate }
        }
        return preferred + added
    }

    /// Listings from the extra guides for rows without any, matched by the same name-and-country rules as the provider's own guide
    /// (`trustsGuideIDs`). A guide that cannot be read is recorded and skipped.
    private func extraGuideProgrammes(
        channelIDs: [String], credential: IPTVCredential, from: Date, to: Date, diagnostics: IPTVGuideDiagnostics
    ) async throws -> [ServerLiveTVProgramme] {
        guard !channelIDs.isEmpty else { return [] }
        let catalog = guideIndex == nil ? nil : try await client.guideLineup()
        var channels: [IPTVGuideChannel] = []
        if let catalog {
            channels = channelIDs.compactMap { catalog.byID[$0] }
        } else {
            for id in channelIDs {
                let record = try await client.record(id)
                channels.append(IPTVGuideChannel(
                    id: id, name: record.item.title, guideID: record.guideID,
                    guideName: record.guideName, country: record.guideCountry, groups: record.item.tags
                ))
            }
        }
        var result: [ServerLiveTVProgramme] = []
        var covered = Set<String>()
        for url in credential.extraGuideURLs {
            let remaining = channels.filter { !covered.contains($0.id) }
            if remaining.isEmpty { break }
            try Task.checkCancellation()
            do {
                let programmes = try await loadXMLTVGuide(
                    url: url, channels: remaining, from: from, to: to, loader: guideLoader,
                    catalog: catalog, diagnostics: diagnostics, isExtra: true
                )
                let filled = Set(programmes.map(\.channelID))
                result += programmes
                covered.formUnion(filled)
                IPTVExtraGuideStatusStore.shared.recordLoaded(url, source: credential.identity, channels: filled.count)
            } catch {
                try Task.checkCancellation()
                IPTVExtraGuideStatusStore.shared.recordFailure(url, source: credential.identity)
                PlozzLog.networking.info("IPTV_GUIDE event=extraGuideFailed")
            }
        }
        diagnostics.extraGuide(channels: covered.count)
        return result
    }

    private func retrieveProviderGuide(
        channelIDs: [String], from: Date, to: Date, diagnostics: IPTVGuideDiagnostics, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        let credential = client.credential
        guard credential.mode == .xtream, credential.explicitGuideURLs.isEmpty else {
            return try await xmlTVGuide(channelIDs: channelIDs, from: from, to: to, diagnostics: diagnostics)
        }
        try await client.ensureCatalog("live")
        guard let lineup = try await client.savedGuideLineup() else { return [] }
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted }
        // A row with no guide id of its own may still be read by name and country, so every requested row is
        // offered to the saved guide; rows it cannot cover fall through to the batch and native listings.
        let guided = requestedIDs.compactMap { lineup.byID[$0] }
        let saved = try await indexedGuide(channels: guided, lineup: lineup, from: from, to: to, diagnostics: diagnostics)
        var batch = saved ?? []
        if saved == nil, !(try await client.isBatchGuideUnavailable()) {
            do {
                batch = try await xmlTVGuide(channelIDs: guided.map(\.id), from: from, to: to, diagnostics: diagnostics)
            } catch {
                try Task.checkCancellation()
                guard try await client.isBatchGuideUnavailable() else { throw error }
            }
        }
        var byChannel = Dictionary(grouping: batch, by: \.channelID)
        let covered = Set(byChannel.compactMap { id, rows in
            Self.listings(rows, cover: from, to: to) ? id : nil
        })
        if saved != nil { diagnostics.indexed(channels: covered.count) }
        func result() -> [ServerLiveTVProgramme] {
            requestedIDs.flatMap { byChannel[$0] ?? [] }
        }
        // Native listings use stream IDs, even when the channel has no XMLTV guide ID.
        var preview = onPreview
        for id in requestedIDs where !covered.contains(id) {
            try Task.checkCancellation()
            if await client.hasEmptyGuideAnswer(id) { continue }
            // Show the verified batch before the one-by-one requests, which can take minutes on a slow panel.
            if let publish = preview, !batch.isEmpty {
                guard try await client.guideLineupStillMatches(lineup) else { throw CancellationError() }
                try await publish(batch)
                try Task.checkCancellation()
                preview = nil
            }
            let request = IPTVGuideDiagnostics.Request()
            do {
                let rows = try await IPTVGuideDiagnostics.$request.withValue(request) {
                    try await client.guide(
                        channelID: id, from: from, to: to, fillingSavedGuide: saved?.isEmpty == false
                    )
                }
                diagnostics.record(request, endpoint: .xtream, rows: rows.count)
                if !rows.isEmpty { byChannel[id] = rows }
            } catch {
                diagnostics.record(request, endpoint: .xtream, error: error)
                try Task.checkCancellation()
                switch error {
                case IPTVError.malformed:
                    continue
                case AppError.notFound, IPTVError.unsupported:
                    return result()
                default:
                    break
                }
                let partial = result()
                guard !partial.isEmpty, Self.canIsolateGuideFailure(error) else { throw error }
                throw ServerLiveTVPartialGuideError(programmes: partial, failure: error)
            }
        }
        return result()
    }

    private static func listings(_ programmes: [ServerLiveTVProgramme], cover from: Date, to: Date) -> Bool {
        var answered = from
        for programme in programmes.sorted(by: { $0.startDate < $1.startDate }) {
            guard programme.startDate <= answered else { return false }
            answered = max(answered, programme.endDate)
            if answered >= to { return true }
        }
        return answered >= to
    }

    private func indexedGuide(
        channels: [IPTVGuideChannel], lineup: IPTVClient.SavedGuideLineup,
        from: Date, to: Date, diagnostics: IPTVGuideDiagnostics
    ) async throws -> [ServerLiveTVProgramme]? {
        guard let guideIndex, let url = try await client.xtreamGuideURL() else { return nil }
        do {
            guard let rows = try await guideIndex.cachedProgrammes(
                url: url, channels: channels, from: from, to: to, trustsGuideIDs: true,
                catalogRevision: lineup.revision, pinnedCatalog: { lineup.ordered }
            ) else { return nil }
            try Task.checkCancellation()
            guard try await client.isCurrentGuideLineup(lineup) else { return nil }
            let request = IPTVGuideDiagnostics.Request()
            request.reusedIndex()
            diagnostics.record(request, endpoint: .xmltv, rows: rows.count)
            return rows
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            PlozzLog.networking.info("IPTV_GUIDE event=indexUnavailable")
            return nil
        }
    }

    private func xmlTVGuide(
        channelIDs: [String], from: Date, to: Date, diagnostics: IPTVGuideDiagnostics
    ) async throws -> [ServerLiveTVProgramme] {
        guard !channelIDs.isEmpty || usesPerChannelLiveTVGuide else { return [] }
        let urls = try await client.guideURLs()
        guard !urls.isEmpty else { return [] }
        let indexedCatalog = guideIndex == nil ? nil : try await client.guideLineup()
        var channels: [IPTVGuideChannel] = []
        if let indexedCatalog {
            channels = try channelIDs.map {
                guard let channel = indexedCatalog.byID[$0] else { throw AppError.notFound }
                return channel
            }
        } else {
            for id in channelIDs {
                let record = try await client.record(id)
                channels.append(IPTVGuideChannel(
                    id: id, name: record.item.title, guideID: record.guideID,
                    guideName: record.guideName, country: record.guideCountry, groups: record.item.tags
                ))
            }
        }
        var result: [ServerLiveTVProgramme] = []
        var covered = Set<String>()
        var successfulURLs = Set<URL>()
        let credential = client.credential
        let canRecoverMissingGuide = credential.mode == .xtream && !credential.explicitGuideURLs.isEmpty
        var missingGuide = false
        var firstFailure: (any Error)?
        for url in urls {
            let remaining = channels.filter { !covered.contains($0.id) }
            if remaining.isEmpty && !channels.isEmpty { break }
            do {
                let programmes = try await loadXMLTVGuide(
                    url: url, channels: remaining, from: from, to: to, loader: guideLoader,
                    catalog: indexedCatalog, diagnostics: diagnostics
                )
                result += programmes
                covered.formUnion(programmes.map(\.channelID))
                successfulURLs.insert(url)
            } catch AppError.notFound where canRecoverMissingGuide {
                missingGuide = true
            } catch {
                try Task.checkCancellation()
                guard Self.canIsolateGuideFailure(error) else { throw error }
                if firstFailure == nil { firstFailure = error }
            }
        }
        let remaining = channels.filter { !covered.contains($0.id) }
        if missingGuide, !remaining.isEmpty {
            try Task.checkCancellation()
            let fallback = try await client.xtreamGuideURL()
            if let fallback, !successfulURLs.contains(fallback) {
                if urls.contains(fallback) {
                    if firstFailure == nil { firstFailure = AppError.notFound }
                } else {
                    // Use one whole-guide endpoint, never a per-channel recovery fan-out.
                    diagnostics.fallback(.unavailable, channels: remaining.count)
                    do {
                        result += try await loadXMLTVGuide(
                            url: fallback, channels: remaining, from: from, to: to,
                            loader: guideLoader, catalog: indexedCatalog, diagnostics: diagnostics
                        )
                    } catch {
                        try Task.checkCancellation()
                        guard Self.canIsolateGuideFailure(error) else { throw error }
                        if firstFailure == nil { firstFailure = error }
                    }
                }
            } else if fallback == nil, firstFailure == nil {
                firstFailure = AppError.notFound
            }
        }
        // Neither a complete nor a partial XMLTV answer may publish rows from a superseded lineup.
        if !usesPerChannelLiveTVGuide, !result.isEmpty, let indexedCatalog,
           !(try await client.guideLineupStillMatches(indexedCatalog)) {
            throw CancellationError()
        }
        if let firstFailure {
            guard !result.isEmpty else { throw firstFailure }
            throw ServerLiveTVPartialGuideError(programmes: result, failure: firstFailure)
        }
        return result
    }

    private static func canIsolateGuideFailure(_ error: any Error) -> Bool {
        switch error {
        case AppError.notFound, AppError.rateLimited, AppError.serverUnreachable,
             IPTVError.malformed, IPTVError.unsupported:
            return true
        case IPTVError.httpStatus(let status):
            return status == 408 || (500...599).contains(status)
        case let error as LiveTVSourceImportError:
            return [.invalidGuide, .guideTooLarge, .redirectBlocked, .downloadFailed,
                    .invalidResponse, .temporarilyUnavailable, .tooManyRequests].contains(error)
        default:
            let error = error as NSError
            return error.domain == NSURLErrorDomain && [
                NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                NSURLErrorDNSLookupFailed, NSURLErrorNetworkConnectionLost,
                NSURLErrorNotConnectedToInternet, NSURLErrorSecureConnectionFailed,
                NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid
            ].contains(error.code)
        }
    }

    private func loadXMLTVGuide(
        url: URL, channels: [IPTVGuideChannel], from: Date, to: Date,
        loader: IPTVGuideLoader?, catalog: IPTVClient.SavedGuideLineup?, diagnostics: IPTVGuideDiagnostics,
        isExtra: Bool = false
    ) async throws -> [ServerLiveTVProgramme] {
        try Task.checkCancellation()
        let request = IPTVGuideDiagnostics.Request()
        do {
            let programmes = try await IPTVGuideDiagnostics.$request.withValue(request) {
                if let guideIndex, let catalog {
                    return try await guideIndex.programmes(
                        url: url, channels: channels, from: from, to: to,
                        trustsGuideIDs: isExtra || usesPerChannelLiveTVGuide, catalogRevision: catalog.revision,
                        pinnedCatalog: { catalog.ordered },
                        download: { [client] previous in
                            let response = try await client.guideResponse(from: url, previous: previous, isExtra: isExtra)
                            request.parsing()
                            return response
                        }
                    )
                }
                let data = try await client.guideData(from: url, isExtra: isExtra)
                guard let loader else { throw ServerLiveTVError.unsupportedAPI }
                request.parsing()
                return try await loader(data, url, channels, from, to)
            }
            try Task.checkCancellation()
            diagnostics.record(request, endpoint: .xmltv, rows: programmes.count)
            return programmes
        } catch {
            if !isExtra, let failure = error as? LiveTVSourceImportError,
               failure == .invalidGuide || failure == .guideTooLarge {
                await client.discardInvalidGuideData(from: url, failure: failure)
            }
            diagnostics.record(request, endpoint: .xmltv, error: error)
            throw error
        }
    }

    public struct IPTVGuideChannel: Equatable, Sendable {
        public let id: String
        public let name: String
        public let guideID: String?
        public let guideName: String?
        public let country: String?
        /// The provider's group titles; with the name they tell which country a row belongs to.
        public let groups: [String]

        fileprivate var hasGuideID: Bool {
            guideID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }

        public init(
            id: String, name: String, guideID: String?, guideName: String? = nil, country: String? = nil, groups: [String] = []
        ) {
            self.groups = groups
            self.id = id
            self.name = name
            self.guideID = guideID
            self.guideName = guideName
            self.country = country
        }
    }

    public typealias IPTVGuideLoader = @Sendable (
        Data, URL, [IPTVGuideChannel], Date, Date
    ) async throws -> [ServerLiveTVProgramme]

    public func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        let record = try await client.record(id)
        guard record.isLive else { throw ServerLiveTVError.invalidChannel }
        let locator = try await open(id, record: record)
        return IPTVLiveLease(locator: locator, sessions: playback)
    }

    public func warmLiveTVConnection() async {
        await playback.warmConnection()
    }

    public var supportsLiveTVChannelScanning: Bool {
        client.credential.mode != .file
    }

    public var maxConcurrentLiveTVChannelProbes: Int { 1 }

    public func probeLiveTVChannel(id: String) async throws -> ServerLiveTVChannelProbeResult {
        try await playback.probeLiveChannel(id: id)
    }

    #if DEBUG
    var hasSharedPlaybackHTTPForTesting: Bool {
        get async { await playback.hasSharedPlaybackHTTPForTesting }
    }
    #endif

    public func teardown() async {
        await guideIndex?.cancel()
        await client.cancel()
        await playback.closeAll()
    }

    private func open(_ id: String, record: IPTVRecord) async throws -> AuthenticatedHTTPPlaybackLocator {
        let session = UUID().uuidString
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: .iptv, accountID: context.accountID, credentialRevision: context.credentialRevision,
            itemID: id, deliveryMode: record.streamURL?.pathExtension.lowercased() == "m3u8" ? .hls : .directFile,
            resource: AuthenticatedHTTPResource(pathBase: .configuredBaseURL, path: "iptv/" + session),
            playSessionID: session
        )
        try await playback.register(locator, isLive: record.isLive, record: record)
        return locator
    }

    /// Every item leaves the provider through here: local watch state and the user's artwork-source order.
    private func applyingWatch(_ items: [MediaItem]) async -> [MediaItem] {
        if let trackerWatchHistory, trackerWatchHistory.enabled {
            return items.map { trackerWatchHistory.project($0.taggingSource(context.accountID)) }
        }
        let records = await watch.records(for: items.map(\.id))
        let artwork = artworkSources()
        let played: [String: PlayedStreamFacts]
        do { played = try await client.playedFacts(for: items) } catch {
            PlozzLog.playback.error("IPTV played stream facts could not be read")
            played = [:]
        }
        let matched: [String: String]
        do { matched = try await client.matchedTMDBIDs(for: items) } catch {
            PlozzLog.networking.error("IPTV title matches could not be read")
            matched = [:]
        }
        return items.map { original in
            var identified = original
            if let tmdb = matched[original.id] { identified.providerIDs["tmdb"] = tmdb }
            var item = IPTVArtworkSources.applying(artwork, to: identified)
            if let facts = played[item.id] { item = item.applyingPlayedStreamFacts(facts) }
            item.sourceAccountID = context.accountID
            if let record = records[item.id] {
                item.resumePosition = record.position
                item.isPlayed = record.played
                item.lastPlayedAt = record.updatedAt
                item.runtime = record.duration ?? item.runtime
            }
            return projectingWatchHistory(item)
        }
    }
}

/// Resolves a locator registered with this provider's own playback sessions.
private struct IPTVSessionResolver: AuthenticatedHTTPResourceResolving {
    let sessions: IPTVPlaybackSessions
    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        try await sessions.resolve(locator)
    }
}

extension IPTVProvider: StreamQualityProbing {
    /// One header probe of a VOD movie/episode's playback URL, through the same
    /// session/proxy path Play uses, closed again as soon as the probe returns.
    /// Called only after an explicit user action (panels often allow 1-2 connections).
    public func probeStreamQuality(for item: MediaItem) async -> ProbedStreamFacts? {
        guard let streamDetailsProber, item.kind == .movie || item.kind == .episode,
              !Task.isCancelled,
              let record = try? await client.record(item.id, details: true), !record.isLive,
              let locator = try? await open(item.id, record: record), let sessionID = locator.playSessionID
        else { return nil }
        let facts = await streamDetailsProber.probeStreamDetails(locator: locator)
        await playback.close(sessionID)
        return facts
    }
}

extension IPTVProvider: PlayedStreamFactsRecording {
    public func recordPlayedStreamFacts(_ facts: PlayedStreamFacts, itemID: String) async {
        do { try await client.recordPlayedFacts(facts, itemID: itemID) } catch {
            PlozzLog.playback.error("IPTV played stream facts could not be kept")
        }
    }
}

extension IPTVProvider: ExternalPlaybackProviding {
    public func externalPlaybackInfo(
        for itemID: String, mediaSourceID: String?, player: ExternalPlayer,
        streaming: StreamingPlaybackOptions?
    ) async throws -> PlaybackRequest {
        guard streaming?.requiresConversionPolicy != true else { throw ExternalPlayerError.unsupportedSource }
        let record = try await client.record(itemID, details: true)
        guard !record.isLive, record.item.kind == .movie || record.item.kind == .episode,
              mediaSourceID == nil else {
            throw ExternalPlayerError.unsupportedSource
        }
        let delivery = try await client.delivery(itemID)
        // App-link APIs do not carry arbitrary HTTP headers. Never silently drop
        // authentication, referer or user-agent requirements, or export the proxy.
        guard delivery.headers.isEmpty, ExternalPlayerURL.isSupportedMediaURL(delivery.url, player: player) else {
            throw ExternalPlayerError.unsupportedSource
        }
        let item = await applyingWatch([record.item])[0]
        try Task.checkCancellation()
        return PlaybackRequest(
            item: item, streamURL: delivery.url, startPosition: item.resumePosition ?? 0,
            sourceProvider: .iptv, serverName: session.server.name
        )
    }
}

private struct IPTVLiveLease: LiveTVStreamLease {
    let locator: AuthenticatedHTTPPlaybackLocator
    let sessions: IPTVPlaybackSessions
    var playbackSource: PlaybackSource { .authenticatedHTTP(locator) }
    func report(_ update: LiveTVPlaybackUpdate) async {}
    func preconnectIfSupported() async {
        if let id = locator.playSessionID { await sessions.preconnect(id) }
    }
    func close() async {
        if let id = locator.playSessionID { await sessions.close(id) }
    }
}

private actor IPTVPlaybackSessions {
    private struct Delivery: Sendable {
        let url: URL
        let proxy: IPTVPlaybackProxy?
    }
    private struct Entry {
        let locator: AuthenticatedHTTPPlaybackLocator
        let isLive: Bool
        var record: IPTVRecord?
        var pending: Task<Delivery, Error>?
        var delivery: Delivery?
        var started = false
    }
    private let client: IPTVClient
    private let configuration: URLSessionConfiguration?
    /// Per-account pooled playback HTTP client so channel switches reuse DNS, TCP sockets,
    /// and TLS session tickets on the same IPTV origin without sharing state across accounts.
    private var sharedPlaybackHTTP: IPTVHTTP?
    private var activeProbeTask: Task<Void, Never>?
    private var lastWarmedAt: TimeInterval?
    private var warmupTask: Task<Void, Never>?
    private var warmupID: UUID?
    private var warmupWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var isClosed = false
    private var entries: [String: Entry] = [:]

    #if DEBUG
    var hasSharedPlaybackHTTPForTesting: Bool { sharedPlaybackHTTP != nil }
    #endif

    init(client: IPTVClient, configuration: URLSessionConfiguration?) {
        self.client = client
        self.configuration = configuration
    }

    private func playbackHTTP(sensitiveValues: [String]) -> IPTVHTTP {
        if let sharedPlaybackHTTP { return sharedPlaybackHTTP }
        let http = IPTVHTTP(
            configuration: configuration, resourceTimeout: 86_400,
            sensitiveValues: sensitiveValues, redirectScope: .playback
        )
        sharedPlaybackHTTP = http
        return http
    }

    /// Probes configured IPTV server origins in parallel (0 stream slots) on bare origins without
    /// credentials or redirects to rank by RTT, keep the fastest healthy server's TCP/TLS
    /// connection warm, and pre-authenticate account-based providers before the first channel tune.
    func warmConnection() async {
        guard !isClosed, !Task.isCancelled else { return }
        if warmupTask == nil {
            guard !entries.values.contains(where: { $0.isLive }) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if let lastWarmedAt, now - lastWarmedAt < 30 { return }
            let credential = client.credential
            let hasAlternates = !credential.alternateAddresses.isEmpty
            guard credential.mode == .xtream || (credential.mode == .playlist && hasAlternates) else { return }
            let pooledHTTP = playbackHTTP(sensitiveValues: [credential.password])
            let id = UUID()
            warmupID = id
            warmupTask = Task { [client, pooledHTTP, credential] in
                let recordTimestamp: Bool
                do {
                    if hasAlternates {
                        await client.warmPortals(using: pooledHTTP)
                    }
                    try Task.checkCancellation()
                    if credential.mode == .xtream {
                        try await client.authenticate()
                    }
                    if !hasAlternates, !Task.isCancelled {
                        await pooledHTTP.warmOrigin(credential.address)
                    }
                    recordTimestamp = !Task.isCancelled
                } catch {
                    recordTimestamp = !Task.isCancelled && !(error is CancellationError)
                }
                await self.finishWarmup(id: id, recordTimestamp: recordTimestamp)
            }
        }
        await waitForWarmup()
    }

    private func finishWarmup(id: UUID, recordTimestamp: Bool) {
        guard warmupID == id else { return }
        warmupID = nil
        warmupTask = nil
        if !isClosed, recordTimestamp {
            lastWarmedAt = ProcessInfo.processInfo.systemUptime
        }
        let waiters = warmupWaiters.values
        warmupWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func waitForWarmup() async {
        guard warmupTask != nil, !isClosed else { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            if Task.isCancelled {
                cancelWarmupWaiter(waiterID)
                return
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                warmupWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelWarmupWaiter(waiterID) }
        }
    }

    private func cancelWarmupWaiter(_ waiterID: UUID) {
        warmupWaiters.removeValue(forKey: waiterID)?.resume()
        if warmupWaiters.isEmpty {
            warmupID = nil
            warmupTask?.cancel()
            warmupTask = nil
        }
    }

    var hasLiveSession: Bool { entries.values.contains { $0.isLive } }

    func register(_ locator: AuthenticatedHTTPPlaybackLocator, isLive: Bool, record: IPTVRecord? = nil) throws {
        guard !isClosed else { throw CancellationError() }
        guard let id = locator.playSessionID, entries.count < 32 else { throw AppError.invalidResponse }
        entries[id] = Entry(locator: locator, isLive: isLive, record: record)
    }

    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        guard !isClosed else { throw CancellationError() }
        guard let id = locator.playSessionID, let entry = entries[id], entry.locator == locator else {
            throw AppError.unauthorized
        }
        if let delivery = entry.delivery { return delivery.url }
        let task: Task<Delivery, Error>
        if let pending = entry.pending { task = pending }
        else {
            let cachedRecord = entry.record
            entries[id]?.record = nil
            let credential = client.credential
            let pooledHTTP = playbackHTTP(sensitiveValues: [credential.password])
            task = Task { [client, pooledHTTP, cachedRecord, isLive = entry.isLive] in
                let delivery: IPTVStreamDelivery
                if let cachedRecord {
                    delivery = try await client.delivery(for: cachedRecord)
                } else {
                    delivery = try await client.delivery(locator.itemID)
                }
                let proxy = try IPTVPlaybackProxy(
                    origin: delivery.url, headers: delivery.headers, formatHint: delivery.formatHint,
                    sharedHTTP: pooledHTTP,
                    originPortal: delivery.originPortal,
                    alternateOrigins: delivery.alternateOrigins,
                    portalPool: client.portalPool,
                    sensitiveValues: [credential.password], content: isLive ? .live : .onDemand
                )
                do { return try await Delivery(url: proxy.start(), proxy: proxy) }
                catch { await proxy.stop(); throw error }
            }
            entries[id]?.pending = task
        }
        let delivery: Delivery
        do {
            delivery = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
        } catch {
            await close(id)
            throw error
        }
        guard !isClosed, entries[id] != nil, !Task.isCancelled else {
            await delivery.proxy?.stop()
            await close(id)
            throw CancellationError()
        }
        entries[id]?.delivery = delivery
        entries[id]?.pending = nil
        return delivery.url
    }

    func recordEvent(_ event: PlaybackEvent, sessionID: String, itemID: String) throws -> Bool {
        guard var entry = entries[sessionID] else {
            if event == .stop { return false }
            throw AppError.unauthorized
        }
        guard entry.locator.itemID == itemID else { throw AppError.unauthorized }
        if event == .start { entry.started = true; entries[sessionID] = entry }
        return entry.started
    }

    func preconnect(_ id: String) async {
        guard let entry = entries[id], entry.isLive, let proxy = entry.delivery?.proxy else { return }
        await proxy.preconnectDirectLive()
    }

    func close(_ id: String) async {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.pending?.cancel()
        await entry.delivery?.proxy?.stop()
        if let pending = entry.pending, case .success(let delivery) = await pending.result {
            await delivery.proxy?.stop()
        }
    }

    func probeLiveChannel(id: String) async throws -> ServerLiveTVChannelProbeResult {
        guard !isClosed else { throw CancellationError() }
        // Never open a probe stream while a live playback session is active on this IPTV account
        // (avoids tripping 1-connection provider limits or killing active playback).
        guard !hasLiveSession else {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
        }
        // Serialize probes strictly to 1 upstream connection at a time.
        while let previous = activeProbeTask {
            await previous.value
            try Task.checkCancellation()
            guard !isClosed else { throw CancellationError() }
            guard !hasLiveSession else {
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
            }
        }
        let record: IPTVRecord
        do {
            record = try await client.record(id)
        } catch {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }
        guard record.isLive else {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }
        let delivery: IPTVStreamDelivery
        do {
            delivery = try await client.delivery(for: record)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return Self.probeResult(for: error)
        }
        let pooledHTTP = playbackHTTP(sensitiveValues: [client.credential.password])
        let probeTask = Task<ServerLiveTVChannelProbeResult, Error> {
            try await Self.executeLiveChannelProbe(delivery: delivery, http: pooledHTTP)
        }
        let waiter = Task<Void, Never> { _ = try? await probeTask.value }
        activeProbeTask = waiter
        defer {
            if activeProbeTask == waiter { activeProbeTask = nil }
        }
        return try await withTaskCancellationHandler {
            try await probeTask.value
        } onCancel: {
            probeTask.cancel()
        }
    }

    private static let probeMaxBinaryBytes = 2_097_152
    private static let probeMaxManifestBytes = 262_144
    private static let probeRequestTimeout: TimeInterval = 8
    private static let probeReadBudgetSeconds: TimeInterval = 3
    private static let probeRetryMissingDelayNanoseconds: UInt64 = 300_000_000

    private static func executeLiveChannelProbe(
        delivery: IPTVStreamDelivery,
        http: IPTVHTTP
    ) async throws -> ServerLiveTVChannelProbeResult {
        let first = try await probeURLOnce(
            requestURL: delivery.url,
            headers: delivery.headers,
            timeout: probeRequestTimeout,
            http: http
        )
        if first.reason == .repeatedlyMissing {
            try await Task.sleep(nanoseconds: probeRetryMissingDelayNanoseconds)
            let second = try await probeURLOnce(
                requestURL: delivery.url,
                headers: delivery.headers,
                timeout: probeRequestTimeout,
                http: http
            )
            if second.reason == .repeatedlyMissing {
                return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .repeatedlyMissing)
            }
            return second
        }
        return first
    }

    private static func probeURLOnce(
        requestURL: URL,
        headers: [String: String],
        timeout: TimeInterval,
        http: IPTVHTTP
    ) async throws -> ServerLiveTVChannelProbeResult {
        let opened: (IPTVHTTPChunkStream, HTTPURLResponse)
        do {
            opened = try await http.chunks(url: requestURL, headers: headers, timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return probeResult(for: error)
        }
        let (stream, response) = opened
        defer { stream.cancel() }
        let finalURL = response.url ?? requestURL

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        let readStart = ProcessInfo.processInfo.systemUptime
        let deadline = readStart + probeReadBudgetSeconds
        var hitEOF = false

        // Read initial chunk(s) to classify manifest vs binary and validate body.
        do {
            while buffer.count < 16 {
                try Task.checkCancellation()
                if let chunk = try await stream.nextChunk() {
                    buffer.append(chunk)
                } else {
                    hitEOF = true
                    break
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return probeResult(for: error)
        }

        if let _ = IPTVPlaybackProxy.nonVideoBodyFormat(buffer) {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }

        // Case 1: HLS manifest
        if IPTVPlaybackProxy.isManifest(response, prefix: buffer) {
            do {
                while buffer.count < probeMaxManifestBytes {
                    try Task.checkCancellation()
                    if let chunk = try await stream.nextChunk() {
                        buffer.append(chunk)
                    } else {
                        break
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return probeResult(for: error)
            }
            stream.cancel()
            guard let text = String(data: buffer, encoding: .utf8),
                  let facts = IPTVStreamResolutionParser.parseHLSPlaylist(text, baseURL: finalURL) else {
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .invalidManifest)
            }
            if facts.hasEndList {
                return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .offlinePlaceholder)
            }
            var dimensions = facts.declaredResolution
            var bitrateKbps = facts.declaredBitrateKbps
            var segmentURL: URL? = facts.isMaster ? nil : facts.targetURL
            if facts.isMaster, let variantURL = facts.targetURL {
                if let variantFacts = try await fetchHLSPlaylist(url: variantURL, http: http) {
                    if variantFacts.hasEndList {
                        return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .offlinePlaceholder)
                    }
                    segmentURL = variantFacts.targetURL
                }
            }
            if (dimensions == nil || bitrateKbps == nil), let segmentURL {
                let seg = try await probeSegmentMedia(url: segmentURL, http: http)
                if dimensions == nil { dimensions = seg.dimensions }
                if bitrateKbps == nil { bitrateKbps = seg.bitrateKbps }
            }
            return ServerLiveTVChannelProbeResult(
                status: .reachable,
                reason: .mediaObserved,
                measuredWidth: dimensions?.width,
                measuredHeight: dimensions?.height,
                measuredBitrateKbps: bitrateKbps
            )
        }

        // Case 2: Raw live binary stream (MPEG-TS / M2TS / etc.)
        if IPTVPlaybackProxy.isFiniteLiveMediaResponse(response, prefix: buffer) {
            return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .offlinePlaceholder)
        }

        var dimensions = IPTVStreamResolutionParser.parseTransportStream(buffer)
        var bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(buffer)
        let bitrateDeadline = min(deadline, readStart + 0.6)
        var nextDimensionParseBytes = 16_384
        var nextBitrateParseBytes = 32_768
        if !hitEOF {
            do {
                while buffer.count < probeMaxBinaryBytes,
                      ProcessInfo.processInfo.systemUptime < deadline {
                    let hasCore = dimensions != nil && IPTVPlaybackProxy.hasTransportStreamSync(buffer)
                    let activeDeadline = hasCore ? bitrateDeadline : deadline
                    let remaining = activeDeadline - ProcessInfo.processInfo.systemUptime
                    if hasCore && (bitrateKbps != nil || remaining <= 0) {
                        break
                    }
                    guard remaining > 0 else { break }
                    try Task.checkCancellation()
                    switch try await nextChunkBefore(stream: stream, timeout: remaining) {
                    case .chunk(let chunk):
                        buffer.append(chunk)
                        if dimensions == nil, buffer.count >= nextDimensionParseBytes {
                            dimensions = IPTVStreamResolutionParser.parseTransportStream(buffer)
                            nextDimensionParseBytes = min(probeMaxBinaryBytes, nextDimensionParseBytes * 2)
                        }
                        if bitrateKbps == nil, buffer.count >= nextBitrateParseBytes {
                            bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(buffer)
                            nextBitrateParseBytes = min(probeMaxBinaryBytes, nextBitrateParseBytes * 2)
                        }
                    case .eof:
                        hitEOF = true
                    case .timedOut:
                        break
                    }
                    if hitEOF || (hasCore && bitrateKbps == nil && ProcessInfo.processInfo.systemUptime >= bitrateDeadline) {
                        break
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // If we already observed valid live TS sync & dimensions before a read error, still accept only if not EOF.
                if dimensions == nil { return probeResult(for: error) }
            }
        }
        stream.cancel()

        if hitEOF {
            return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .offlinePlaceholder)
        }

        if dimensions == nil {
            dimensions = IPTVStreamResolutionParser.parseTransportStream(buffer)
        }
        if bitrateKbps == nil {
            bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(buffer)
        }
        let hasMedia = IPTVPlaybackProxy.hasTransportStreamSync(buffer) || dimensions != nil
            || hasAudioOrMP4Magic(buffer)
        guard hasMedia else {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }
        return ServerLiveTVChannelProbeResult(
            status: .reachable,
            reason: .mediaObserved,
            measuredWidth: dimensions?.width,
            measuredHeight: dimensions?.height,
            measuredBitrateKbps: bitrateKbps
        )
    }

    private static func fetchHLSPlaylist(url: URL, http: IPTVHTTP) async throws -> IPTVStreamResolutionParser.HLSPlaylistFacts? {
        let opened: (IPTVHTTPChunkStream, HTTPURLResponse)
        do { opened = try await http.chunks(url: url, headers: [:], timeout: 5) }
        catch is CancellationError { throw CancellationError() }
        catch { return nil }
        let (stream, response) = opened
        defer { stream.cancel() }
        var data = Data()
        do {
            while data.count < probeMaxManifestBytes, let chunk = try await stream.nextChunk() {
                try Task.checkCancellation()
                data.append(chunk)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return IPTVStreamResolutionParser.parseHLSPlaylist(text, baseURL: response.url ?? url)
    }

    private static func probeSegmentMedia(
        url: URL, http: IPTVHTTP
    ) async throws -> (dimensions: IPTVStreamDimensions?, bitrateKbps: Int?) {
        let opened: (IPTVHTTPChunkStream, HTTPURLResponse)
        do { opened = try await http.chunks(url: url, headers: [:], timeout: 5) }
        catch is CancellationError { throw CancellationError() }
        catch { return (nil, nil) }
        let (stream, _) = opened
        defer { stream.cancel() }
        var data = Data()
        data.reserveCapacity(65_536)
        var dimensions: IPTVStreamDimensions?
        var bitrateKbps: Int?
        do {
            while data.count < probeMaxBinaryBytes, let chunk = try await stream.nextChunk() {
                try Task.checkCancellation()
                data.append(chunk)
                if dimensions == nil, data.count >= 4_096 {
                    dimensions = IPTVStreamResolutionParser.parseTransportStream(data)
                }
                if bitrateKbps == nil, data.count >= 16_384 {
                    bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(data)
                }
                if dimensions != nil && bitrateKbps != nil { break }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { /* fall through to parse what arrived */ }
        if dimensions == nil { dimensions = IPTVStreamResolutionParser.parseTransportStream(data) }
        if bitrateKbps == nil { bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(data) }
        return (dimensions, bitrateKbps)
    }

    private enum ProbeChunkOutcome: Sendable {
        case chunk(Data)
        case eof
        case timedOut
    }

    private static func nextChunkBefore(
        stream: IPTVHTTPChunkStream,
        timeout: TimeInterval
    ) async throws -> ProbeChunkOutcome {
        let nanos = UInt64(max(10_000_000, timeout * 1_000_000_000))
        return try await withThrowingTaskGroup(of: ProbeChunkOutcome.self) { group in
            group.addTask {
                if let chunk = try await stream.nextChunk() {
                    return .chunk(chunk)
                }
                return .eof
            }
            group.addTask {
                try await Task.sleep(nanoseconds: nanos)
                return .timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { return .timedOut }
            if case .timedOut = first {
                stream.cancel()
            }
            return first
        }
    }

    private static func hasAudioOrMP4Magic(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        if bytes.count >= 8 {
            let box = String(bytes: bytes[4..<8], encoding: .ascii)
            if box == "ftyp" || box == "styp" || box == "moof" || box == "mdat" { return true }
        }
        return bytes.count >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xF6) == 0xF0
    }

    private static func probeResult(for error: Error) -> ServerLiveTVChannelProbeResult {
        if let iptvError = error as? IPTVError {
            switch iptvError {
            case .authentication, .expired, .httpStatus(401), .httpStatus(403), .httpStatus(407):
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .authorizationRequired)
            case .httpStatus(404), .httpStatus(410):
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .repeatedlyMissing)
            case .httpStatus(451):
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .restricted)
            case .httpStatus(429):
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
            case .httpStatus:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .serverFailure)
            case .unsupported:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
            case .malformed:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .invalidManifest)
            case .invalidAddress:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsafeOrigin)
            default:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .serverFailure)
            }
        }
        if error is LiveTVSourceImportError {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsafeOrigin)
        }
        if let appError = error as? AppError {
            switch appError {
            case .notFound:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .repeatedlyMissing)
            case .unauthorized, .invalidCredentials:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .authorizationRequired)
            case .accessRestricted:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .restricted)
            case .rateLimited, .conflict:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
            case .serverUnreachable:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .networkUnavailable)
            case .invalidResponse:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .serverFailure)
            default:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
            }
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .timedOut)
        }
        return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .networkUnavailable)
    }

    func closeAll() async {
        isClosed = true
        let pendingWarmup = warmupTask
        warmupID = nil
        warmupTask = nil
        lastWarmedAt = nil
        let waiters = warmupWaiters.values
        warmupWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        pendingWarmup?.cancel()
        await pendingWarmup?.value
        activeProbeTask?.cancel()
        await activeProbeTask?.value
        activeProbeTask = nil
        for id in Array(entries.keys) { await close(id) }
        sharedPlaybackHTTP?.cancel()
        sharedPlaybackHTTP = nil
    }
}

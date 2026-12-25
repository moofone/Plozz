import CoreModels
import CoreNetworking
import Foundation

extension LiveTVPrototypeImportModel {
    public func restoreCachedServerCatalogs(into model: LiveTVPrototypeModel) async {
        _ = await restoreCachedServerCatalogs(into: model, replacingPreviewOnly: false, replacing: nil)
    }

    func restoreCachedServerCatalogs(into model: LiveTVPrototypeModel, replacingPreviewOnly: Bool) async {
        _ = await restoreCachedServerCatalogs(into: model, replacingPreviewOnly: replacingPreviewOnly, replacing: nil)
    }

    /// Accept an already fetched lineup through the same authorization and budget
    /// checks as a local restore, without starting another discovery or guide load.
    package func restoreCachedServerCatalogs(
        into model: LiveTVPrototypeModel,
        replacingPreviewOnly: Bool = false,
        replacing replacement: (source: LiveTVServerSource, authorizationID: String, snapshot: ServerLiveTVCatalogSnapshot)?
    ) async -> Bool {
        let request = serverRevision
        for source in configuration.servers where source.isEnabled {
            if let replacement, replacement.source != source { continue }
            guard request == serverRevision, !Task.isCancelled,
                  ensureCatalogAuthorization(into: model) else { return false }
            guard let context = authorizedContext(for: source) else {
                discardUnauthorizedSource(source.id, into: model)
                continue
            }
            if replacingPreviewOnly {
                guard context.kind == .iptv, cachedServerCatalogs[source.id]?.isProvisional == true else { continue }
            }
            if serverSources.first(where: { $0.id == source.id })?.phase == .loading { continue }
            if let replacement {
                guard replacement.authorizationID == context.authorizationID else { return false }
                serverSourceRevisions[source.id, default: 0] &+= 1
            }
            let sourceRevision = serverSourceRevisions[source.id, default: 0]
            if replacement == nil, let cached = cachedServerCatalogs[source.id], !cached.isProvisional,
               cached.authorizationID == context.authorizationID, cached.kind == context.kind,
               serverSources.first(where: { $0.id == source.id })?.phase == .loaded { continue }
            do {
                let snapshot: ServerLiveTVCatalogSnapshot
                if let replacement {
                    snapshot = replacement.snapshot
                } else {
                    guard let saved = try await context.provider.cachedLiveTVCatalog() else { continue }
                    snapshot = saved
                }
                try Task.checkCancellation()
                // Runs beside the lineup mapping below, after the provider's lineup read it would otherwise hold up.
                if snapshot.supportsGuide {
                    warmSavedGuideRead(snapshot.channels.prefix(16).map(\.id), provider: context.provider, now: model.now)
                }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                let lineup = serverLineupInput(model)
                let mapping = Task.detached {
                    let read = Self.normalized(snapshot.channels, context: context)
                    let rows = Self.applyingLineup(lineup, to: read, source: source, context: context)
                    return (try await LiveTVServerCatalog.build(source: source, context: context, channels: rows?.kept ?? read), rows)
                }
                let (mapped, lineupRows) = try await withTaskCancellationHandler {
                    try await mapping.value
                } onCancel: { mapping.cancel() }
                try Task.checkCancellation()
                let previous = cachedServerCatalogs[source.id]
                var restored = mapped
                if replacement != nil {
                    await preparePublication(replacing: source.id, with: restored, into: model)
                    try Task.checkCancellation()
                }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                // Published directly, not through `preparePublication`: its full off-main build (the channel-tag index alone
                // is about 4.5 s of a 56k-channel lineup) holds the saved lineup back well past the 2 s launch budget.
                // The committed IPTV lineup can have no inline programmes. Do not let its
                // pre-hydration save erase the airing listings needed by the next open.
                if snapshot.supportsGuide, let previous, previous.isProvisional,
                   previous.kind == restored.kind, previous.authorizationID == restored.authorizationID,
                   previous.viewerScopeID == restored.viewerScopeID {
                    let inline = Set(restored.programs.map(\.channelID))
                    let references = restored.references
                    restored.programs += previous.programs.filter {
                        references[$0.channelID] != nil && !inline.contains($0.channelID) && $0.end > model.now
                    }
                }
                cachedServerCatalogs[source.id] = restored
                do {
                    try validateCacheBudget()
                    try publishPlaylists(into: model)
                } catch {
                    cachedServerCatalogs[source.id] = previous
                    throw error
                }
                recordServerLineup(lineupRows, source: source, kind: context.kind)
                if replacement != nil { removeServerGuideWindows(source.id) }
                updateServerStatus(source.id) {
                    $0.phase = .loaded
                    if replacement != nil { $0.guidePhase = .idle }
                    $0.failure = nil
                    $0.channelCount = lineupRows?.kept.count ?? snapshot.channels.count
                    $0.programCount = restored.programs.count
                    $0.availability = .init(
                        status: snapshot.channels.isEmpty ? .noChannels : .available,
                        channelCount: snapshot.channels.count, supportsGuide: snapshot.supportsGuide
                    )
                    $0.guideFailure = restored.inlineGuideFailure
                }
                if snapshot.supportsGuide {
                    Task { @MainActor [weak self] in
                        await self?.refreshServerDiscontinuedChannels(
                            for: source, context: context, request: request, sourceRevision: sourceRevision, into: model
                        )
                    }
                }
                if replacement != nil { return true }
            } catch {
                guard currentServerRequest(source, request: request, sourceRevision: sourceRevision),
                      !isCancellation(error) else { continue }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                PlozzLog.app.error("Saved server Live TV catalogue could not be restored")
                updateServerStatus(source.id) {
                    $0.phase = .failed
                    $0.failure = .sanitized(error, fallback: .invalidCatalog)
                }
            }
        }
        captureServerGuideSnapshot(now: model.now)
        return replacement == nil
    }

    /// The first saved-listings read after launch prepares the provider's lineup and each saved guide's matching
    /// (about 2 s for a large IPTV lineup); later reads take milliseconds. Doing that once here, as soon as the saved
    /// lineup is back, means the guide's first rows open with their text. Reads only: nothing is published or written.
    private func warmSavedGuideRead(_ nativeIDs: [String], provider: any ServerLiveTVProviding, now: Date) {
        guard !nativeIDs.isEmpty else { return }
        Task.detached(priority: .background) {
            _ = try? await provider.cachedLiveTVGuide(channelIDs: nativeIDs, from: now, to: now.addingTimeInterval(3_600))
        }
    }

    /// The lineup and the always-kept ids a server list is cut with; nil when Live TV has no lineup (every row loads).
    func serverLineupInput(_ model: LiveTVPrototypeModel) -> (lineup: LiveTVLineup, keepIDs: Set<String>)? {
        lineupState.map { ($0.applied, model.favoriteIDs.union(model.recentChannelIDs)) }
    }

    /// An IPTV account's list in the one form the rest of the app reads. Media servers name their channels themselves.
    nonisolated static func normalized(
        _ channels: [ServerLiveTVChannel], context: LiveTVAuthorizedServerProvider
    ) -> [ServerLiveTVChannel] {
        context.kind == .iptv ? LiveTVCountryConvention.normalizing(channels) : channels
    }

    /// One shared cut for every way a server's list is read (fresh, saved). Runs off the main actor.
    nonisolated static func applyingLineup(
        _ input: (lineup: LiveTVLineup, keepIDs: Set<String>)?, to channels: [ServerLiveTVChannel],
        source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider
    ) -> LiveTVLineupFilter.Result<ServerLiveTVChannel>? {
        guard let input else { return nil }
        return LiveTVLineupFilter.apply(
            input.lineup, to: channels, keepIDs: input.keepIDs,
            scopedID: { LiveTVServerCatalog.channelID(source: source, nativeID: $0.id) }, audit: LiveTVLineupAudit(source: "server"))
    }

    func recordServerLineup(
        _ result: LiveTVLineupFilter.Result<ServerLiveTVChannel>?, source: LiveTVServerSource, kind: LiveTVPrototypeSource
    ) {
        guard let result else { return }
        // Called after the list is published: a debug audit does its tag derivation and writing now, not before.
        result.audit?.finishInBackground()
        recordLineup(
            sourceID: "server:" + source.id, inventory: result.inventory, leftOut: result.leftOut,
            summary: result.summary, kind: kind.rawValue)
    }

    public func setServerEnabled(
        _ sourceID: String, enabled: Bool, into model: LiveTVPrototypeModel
    ) throws {
        guard let index = configuration.servers.firstIndex(where: { $0.id == sourceID }) else {
            throw LiveTVSourcesValidationError.invalidSourceID
        }
        var updated = configuration
        updated.servers[index].isEnabled = enabled
        try applyConfiguration(updated, into: model)
    }

    /// Replacing the active-profile resolver synchronously removes catalogs whose authorization expired.
    public func setServerProviderResolver(
        _ resolver: @escaping LiveTVServerProviderResolver, into model: LiveTVPrototypeModel
    ) throws {
        serverRevision &+= 1
        cancelServerGuideRequests()
        serverProviderResolver = resolver
        _ = retireUnauthorizedCatalogs(resetLoading: true)
        try publishPlaylists(into: model)
    }

    func retireUnauthorizedCatalogs(resetLoading: Bool = false) -> Bool {
        var retired = false
        for index in serverSources.indices {
            if !resetLoading && cachedServerCatalogs[serverSources[index].id] == nil { continue }
            if resetLoading {
                if serverSources[index].phase == .loading { serverSources[index].phase = .idle }
                if serverSources[index].guidePhase == .loading { serverSources[index].guidePhase = .idle }
            }
            let source = serverSources[index].source
            guard source.isEnabled else { continue }
            let context = authorizedContext(for: source)
            if context == nil || cachedServerCatalogs[source.id].map({
                $0.authorizationID != context?.authorizationID || $0.kind != context?.kind
                    || $0.viewerScopeID != context?.viewerScopeID
            }) == true {
                retired = true
                cachedServerCatalogs[source.id] = nil
                removeServerGuideWindows(source.id)
                serverSources[index] = LiveTVServerSourceStatus(source: source)
                if context == nil {
                    serverSources[index].phase = .failed
                    serverSources[index].failure = .accountUnavailable
                }
            }
        }
        return retired
    }

    @discardableResult
    public func reloadServers(into model: LiveTVPrototypeModel, forceRefresh: Bool = true) async -> ReloadResult {
        await reloadServersResult(into: model, forceRefresh: forceRefresh)
    }

    func reloadServersResult(
        into model: LiveTVPrototypeModel, forceRefresh: Bool, sourceID: String? = nil, warmGuides: Bool = true
    ) async -> ReloadResult {
        openTrace("server.reloadEntry")
        if let sourceID { serverSourceRevisions[sourceID, default: 0] &+= 1 }
        else { serverRevision &+= 1 }
        cancelServerGuideRequests(sourceID: sourceID)
        let request = serverRevision
        do { try configuration.validate() }
        catch {
            for index in serverSources.indices {
                serverSources[index].phase = .failed
                serverSources[index].failure = .invalidCatalog
                serverSources[index].guidePhase = .idle
            }
            return .completed
        }
        for index in serverSources.indices where sourceID == nil || serverSources[index].id == sourceID {
            if serverSources[index].phase == .loading { serverSources[index].phase = .idle }
            if serverSources[index].guidePhase == .loading { serverSources[index].guidePhase = .idle }
        }
        let sources = serverSources.map(\.source).filter {
            $0.isEnabled && (sourceID == nil || $0.id == sourceID)
        }
        var result = ReloadResult.completed
        var pendingGuides: [
            (source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider,
             revision: Int, availability: ServerLiveTVAvailability, savedRows: Task<Void, Never>?)
        ] = []
        defer { for pending in pendingGuides { pending.savedRows?.cancel() } }
        for source in sources {
            guard request == serverRevision, !Task.isCancelled else { return .cancelled }
            let sourceRevision = serverSourceRevisions[source.id, default: 0]
            guard configuration.servers.contains(where: {
                $0.id == source.id && $0.accountID == source.accountID && $0.isEnabled
            }) else { continue }
            guard let context = authorizedContext(for: source) else {
                discardUnauthorizedSource(source.id, into: model)
                continue
            }
            if forceRefresh && context.provider.usesPerChannelLiveTVGuide {
                removeServerGuideWindows(source.id)
            }
            if let cached = cachedServerCatalogs[source.id],
               cached.authorizationID != context.authorizationID || cached.kind != context.kind {
                cachedServerCatalogs[source.id] = nil
                removeServerGuideWindows(source.id)
                try? publishPlaylists(into: model)
            }
            updateServerStatus(source.id) {
                $0.phase = .loading
                $0.failure = nil
                $0.guideFailure = nil
                $0.guidePhase = .idle
            }
            var provisionalGuide: Task<Void, Never>?
            defer { provisionalGuide?.cancel() }
            do {
                let started = Date()
                let discovery = try await context.provider.discoverLiveTV(forceRefresh: forceRefresh)
                let availability = discovery.availability
                let availabilityElapsed = HandoffDiagnostics.ms(started)
                openTrace("server.availabilityDone")
                try Task.checkCancellation()
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                updateServerStatus(source.id) { $0.availability = availability }
                switch availability.status {
                case .notConfigured, .noChannels, .permissionDenied, .subscriptionRequired,
                     .serviceUnavailable, .unsupportedAPI:
                    if availability.status != .serviceUnavailable {
                        cachedServerCatalogs[source.id] = nil
                        removeServerGuideWindows(source.id)
                    }
                    updateServerStatus(source.id) {
                        $0.channelCount = cachedServerCatalogs[source.id]?.channels.count ?? 0
                        $0.programCount = cachedServerCatalogs[source.id]?.programs.count ?? 0
                        $0.lastRefresh = Date()
                        switch availability.status {
                        case .permissionDenied: $0.failure = .permissionDenied
                        case .subscriptionRequired: $0.failure = .subscriptionRequired
                        case .serviceUnavailable: $0.failure = .serviceUnavailable
                        case .unsupportedAPI: $0.failure = .unsupportedAPI
                        default: $0.failure = nil
                        }
                        $0.phase = $0.failure == nil ? .loaded : .failed
                    }
                    try publishPlaylists(into: model)
                    continue
                case .available, .unsupportedPlaybackMode:
                    break
                }
                // Keep the independent saved-row request for server providers. IPTV guide lookups share the
                // catalog actor with the lineup read, and a cache miss can start a full XMLTV import. For IPTV
                // wait until the full lineup is visible before asking for any listings.
                if context.kind != .iptv, availability.supportsGuide,
                   let provisional = cachedServerCatalogs[source.id], provisional.isProvisional,
                   provisional.authorizationID == context.authorizationID {
                    openTrace("guide.boundedBegin")
                    let provisionalIDs = provisional.channels.map(\.id)
                    provisionalGuide = Task { [self] in
                        _ = await reloadServerGuidesResult(
                            channelIDs: provisionalIDs, from: model.now, to: model.now.addingTimeInterval(21_600),
                            into: model, force: false
                        )
                        openTrace("guide.boundedDone")
                        HandoffDiagnostics.emit(
                            "LIVE_TV event=lastSeenGuide rows=\(provisionalIDs.count) elapsed=\(HandoffDiagnostics.ms(started))")
                    }
                }
                let readChannels = try await discovery.lineup(from: context.provider)
                let lineupElapsed = HandoffDiagnostics.ms(started)
                openTrace("lineup.readDone")
                try Task.checkCancellation()
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                // Your Lineup: the list is cut here, before mapping, preparing, publishing, guides, logos or tags see a row.
                let lineup = serverLineupInput(model)
                let mapping = Task.detached(priority: .userInitiated) {
                    let read = Self.normalized(readChannels, context: context)
                    let rows = Self.applyingLineup(lineup, to: read, source: source, context: context)
                    return (try await LiveTVServerCatalog.build(source: source, context: context, channels: rows?.kept ?? read), rows)
                }
                var (catalog, lineupRows) = try await withTaskCancellationHandler {
                    try await mapping.value
                } onCancel: { mapping.cancel() }
                let channels = lineupRows?.kept ?? readChannels
                let mappingElapsed = HandoffDiagnostics.ms(started)
                openTrace("lineup.mapped")
                try Task.checkCancellation()
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                await preparePublication(replacing: source.id, with: catalog, into: model)
                let preparedElapsed = HandoffDiagnostics.ms(started)
                openTrace("lineup.prepared")
                try Task.checkCancellation()
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                let previous = cachedServerCatalogs[source.id]
                if let previous {
                    let known = Set(catalog.channels.map(\.id))
                    var programs = Dictionary(uniqueKeysWithValues: previous.programs.filter {
                        known.contains($0.channelID)
                    }.map { ($0.id, $0) })
                    for program in catalog.programs { programs[program.id] = program }
                    catalog.programs = programs.values.sorted { $0.id < $1.id }
                    if !forceRefresh {
                        catalog.pendingGuideChannelIDs.subtract(previous.references.keys.filter {
                            !previous.pendingGuideChannelIDs.contains($0)
                        })
                        catalog.discontinuedChannelIDs = previous.discontinuedChannelIDs.intersection(known)
                    }
                }
                cachedServerCatalogs[source.id] = catalog
                do {
                    try validateCacheBudget()
                    try publishPlaylists(into: model)
                } catch {
                    cachedServerCatalogs[source.id] = previous
                    throw LiveTVServerImportError.invalidCatalog
                }
                openTrace("lineup.published")
                recordServerLineup(lineupRows, source: source, kind: context.kind)
                // Cumulative stage times: where a slow first lineup spends its wait.
                HandoffDiagnostics.emit(
                    "LIVE_TV event=serverLineupReady kind=\(context.kind.rawValue) channels=\(channels.count) read=\(readChannels.count)"
                        + " availability=\(availabilityElapsed) lineup=\(lineupElapsed)"
                        + " mapped=\(mappingElapsed) prepared=\(preparedElapsed) published=\(HandoffDiagnostics.ms(started))")
                saveLastSeen(from: model)
                retainServerGuideChannels(Set(catalog.channels.map(\.id)), sourceID: source.id)
                updateServerStatus(source.id) {
                    $0.phase = .loaded
                    if readChannels.isEmpty {
                        $0.availability = ServerLiveTVAvailability(
                            status: .noChannels, supportsGuide: availability.supportsGuide
                        )
                    }
                    $0.channelCount = channels.count
                    $0.programCount = catalog.programs.count
                    $0.lastRefresh = Date()
                    $0.guideFailure = catalog.inlineGuideFailure
                }
                if !channels.isEmpty {
                    pendingGuides.append((source, context, sourceRevision, availability, provisionalGuide))
                    provisionalGuide = nil
                }
            } catch {
                guard currentServerRequest(source, request: request, sourceRevision: sourceRevision) else {
                    continue
                }
                if isCancellation(error) {
                    updateServerStatus(source.id) { $0.phase = .idle; $0.guidePhase = .idle }
                    return .cancelled
                }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                let failure = LiveTVServerImportError.sanitized(error, fallback: .serviceUnavailable)
                if failure == .permissionDenied || failure == .subscriptionRequired || failure == .accountUnavailable {
                    cachedServerCatalogs[source.id] = nil
                    removeServerGuideWindows(source.id)
                    try? publishPlaylists(into: model)
                }
                updateServerStatus(source.id) {
                    $0.phase = .failed
                    $0.failure = failure
                    $0.channelCount = cachedServerCatalogs[source.id]?.channels.count ?? 0
                }
            }
        }
        // Every lineup is published before a slow guide can hold up browsing another source.
        for pending in pendingGuides {
            guard request == serverRevision, !Task.isCancelled else { return .cancelled }
            let source = pending.source
            let context = pending.context
            guard acceptServerResult(
                source, context: context, request: request, sourceRevision: pending.revision, into: model
            ) else { continue }
            do {
                if !pending.availability.supportsGuide {
                    guard let supportsGuide = try await context.provider.completeLiveTVGuideDiscovery() else { continue }
                    try Task.checkCancellation()
                    guard acceptServerResult(
                        source, context: context, request: request, sourceRevision: pending.revision, into: model
                    ), let catalog = cachedServerCatalogs[source.id] else { continue }
                    updateServerStatus(source.id) {
                        $0.availability = .init(
                            status: pending.availability.status,
                            channelCount: catalog.channels.count, supportsGuide: supportsGuide
                        )
                    }
                    guard supportsGuide else { continue }
                }
                await pending.savedRows?.value
                guard warmGuides else {
                    await refreshServerDiscontinuedChannels(
                        for: source, context: context, request: request, sourceRevision: pending.revision, into: model
                    )
                    continue
                }
                guard request == serverRevision, !Task.isCancelled else { return .cancelled }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: pending.revision, into: model
                ), let catalog = cachedServerCatalogs[source.id] else { continue }
                let warmup = context.kind == .plex || context.provider.usesPerChannelLiveTVGuide
                    ? Array(catalog.channels.prefix(Self.serverGuideWarmupChannelLimit)) : catalog.channels
                // Match the grid's first block so either request can reuse the other's coverage.
                let start = context.provider.usesPerChannelLiveTVGuide ? Self.guideStart(at: model.now) : model.now
                // An explicit per-channel refresh already invalidated its windows at admission.
                // Reuse coverage the viewport obtained while another guide was pending.
                result = result.merging(await reloadServerGuidesResult(
                    channelIDs: warmup.map(\.id), from: start, to: start.addingTimeInterval(21_600),
                    into: model, force: !context.provider.usesPerChannelLiveTVGuide
                ))
            } catch {
                if isCancellation(error) { return .cancelled }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: pending.revision, into: model
                ) else { continue }
                updateServerStatus(source.id) {
                    $0.guidePhase = .failed
                    $0.guideFailure = .sanitizedGuide(error)
                }
                result = .failed
            }
        }
        captureServerGuideSnapshot(now: model.now)
        return result
    }

    func applyServerConfiguration(_ sources: [LiveTVServerSource]) {
        let previous = serverSources.reduce(into: [String: LiveTVServerSourceStatus]()) { $0[$1.id] = $1 }
        let current = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        for id in Set(previous.keys).union(current.keys) {
            if previous[id]?.source.accountID != current[id]?.accountID
                || previous[id]?.source.isEnabled != current[id]?.isEnabled {
                serverSourceRevisions[id, default: 0] &+= 1
                removeServerGuideWindows(id)
            }
        }
        let retained = Set(sources.filter {
            $0.isEnabled && previous[$0.id]?.source.accountID == $0.accountID
        }.map(\.id))
        cachedServerCatalogs = cachedServerCatalogs.filter { retained.contains($0.key) }
        serverSources = sources.map { source in
            var status = LiveTVServerSourceStatus(source: source)
            if retained.contains(source.id), let old = previous[source.id] {
                status.phase = old.phase
                status.guidePhase = old.guidePhase
                status.availability = old.availability
                status.failure = old.failure
                status.guideFailure = old.guideFailure
                status.channelCount = old.channelCount
                status.programCount = old.programCount
                status.lastRefresh = old.lastRefresh
                status.lastGuideRefresh = old.lastGuideRefresh
            }
            return status
        }
    }

    func authorizedContext(for source: LiveTVServerSource) -> LiveTVAuthorizedServerProvider? {
        guard let context = serverProviderResolver(source.accountID), context.accountID == source.accountID,
              !context.authorizationID.isEmpty, [.jellyfin, .plex, .emby, .iptv].contains(context.kind)
        else { return nil }
        return context
    }

    func currentServerRequest(_ source: LiveTVServerSource, request: Int, sourceRevision: Int) -> Bool {
        request == serverRevision && serverSourceRevisions[source.id, default: 0] == sourceRevision
            && configuration.servers.contains { $0.id == source.id && $0.accountID == source.accountID && $0.isEnabled }
    }

    func acceptServerResult(
        _ source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider,
        request: Int, sourceRevision: Int, into model: LiveTVPrototypeModel
    ) -> Bool {
        guard currentServerRequest(source, request: request, sourceRevision: sourceRevision) else { return false }
        guard let current = authorizedContext(for: source),
              current.authorizationID == context.authorizationID, current.kind == context.kind,
              current.viewerScopeID == context.viewerScopeID else {
            discardUnauthorizedSource(source.id, into: model)
            return false
        }
        return true
    }

    func discardUnauthorizedSource(_ id: String, into model: LiveTVPrototypeModel) {
        cachedServerCatalogs[id] = nil
        removeServerGuideWindows(id)
        updateServerStatus(id) {
            $0.phase = .failed
            $0.guidePhase = .idle
            $0.availability = nil
            $0.failure = .accountUnavailable
            $0.guideFailure = nil
            $0.channelCount = 0
            $0.programCount = 0
        }
        try? publishPlaylists(into: model)
    }

    func updateServerStatus(_ id: String, _ update: (inout LiveTVServerSourceStatus) -> Void) {
        guard let index = serverSources.firstIndex(where: { $0.id == id }) else { return }
        update(&serverSources[index])
    }
}

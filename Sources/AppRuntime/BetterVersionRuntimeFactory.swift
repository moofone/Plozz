import CoreModels
import CoreNetworking
import FeaturePlayback
import Foundation
import SeerService

/// Shared discovery and submission wiring for post-play and on-demand better-version
/// coordination, used by both `AppShell` (tvOS) and `AppShelliOS` (iOS/iPadOS).
public enum BetterVersionRuntimeFactory {
    private static let maxConcurrentPlaybackFetches = 4
    private static let perServerSearchDeadlineSeconds: Double = 4

    private struct AccountSnapshot: Sendable {
        let resolvedAccounts: [ResolvedAccount]
        let activeAccountIDs: Set<String>
        let signInGeneration: UInt64
        let isLocalMode: Bool
        let expectedRevisions: [String: CredentialRevision]
    }

    private struct SourcePair: Hashable, Sendable {
        let accountID: String
        let itemID: String
    }

    @MainActor
    public static func makeDependencies(
        item: MediaItem,
        accounts: AccountsProvidersModel,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        seer: SeerService,
        resumeStore: any BetterVersionResumeStoring,
        sampleCurrentQuality: @MainActor @escaping @Sendable () -> PlaybackQualitySnapshot,
        currentPlaybackPosition: @MainActor @escaping @Sendable () -> (position: TimeInterval, duration: TimeInterval?),
        capabilities: @MainActor @escaping @Sendable () -> MediaCapabilities,
        isSessionCurrent: @MainActor @escaping @Sendable () -> Bool,
        onSelectPlayable: @MainActor @escaping @Sendable (BetterVersionCandidate, MediaItem, String, String?) -> Void,
        onFeedback: @MainActor @escaping @Sendable (String, LocalizedStringResource) -> Void,
        clock: BetterVersionDiscoveryCoordinator.Clock = .live
    ) -> BetterVersionDiscoveryCoordinator.Dependencies {
        let discoverPlayable: @Sendable (MediaItem) async -> [BetterVersionPlayableInput] = { targetItem in
            await Self.discoverPlayableInputs(
                for: targetItem,
                accounts: accounts,
                identitySources: identitySources,
                isSessionCurrent: isSessionCurrent
            )
        }

        let discoverRequests: @Sendable (MediaItem, BetterVersionQualityTarget) async -> [BetterVersionRequestInput] = { targetItem, target in
            await Self.discoverRequestInputs(
                for: targetItem,
                target: target,
                accounts: accounts,
                seer: seer,
                isSessionCurrent: isSessionCurrent
            )
        }

        let onSubmitSeerRequest: @MainActor @Sendable (
            Int, String, MediaRequestVideo, MediaRequestAudio, Bool
        ) async -> LocalizedStringResource = { tmdbID, mediaType, video, audio, replacesExisting in
            await Self.submitSeerRequest(
                originItem: item,
                tmdbID: tmdbID,
                mediaType: mediaType,
                video: video,
                audio: audio,
                replacesExisting: replacesExisting,
                seer: seer,
                isSessionCurrent: isSessionCurrent,
                onFeedback: onFeedback
            )
        }

        let onSubmitArrUpgrade: @MainActor @Sendable (MediaItem) async -> LocalizedStringResource = { targetItem in
            await Self.submitArrUpgrade(
                for: targetItem,
                accounts: accounts,
                seer: seer,
                isSessionCurrent: isSessionCurrent,
                onFeedback: onFeedback
            )
        }

        return BetterVersionDiscoveryCoordinator.Dependencies(
            sampleCurrentQuality: sampleCurrentQuality,
            discoverPlayable: discoverPlayable,
            discoverRequests: discoverRequests,
            isSessionCurrent: isSessionCurrent,
            capabilities: capabilities,
            onSelectPlayable: onSelectPlayable,
            onSubmitSeerRequest: onSubmitSeerRequest,
            onSubmitArrUpgrade: onSubmitArrUpgrade,
            currentPlaybackPosition: currentPlaybackPosition,
            resumeStore: resumeStore,
            clock: clock
        )
    }

    // MARK: - Playable discovery

    private static func discoverPlayableInputs(
        for item: MediaItem,
        accounts: AccountsProvidersModel,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        isSessionCurrent: @MainActor @escaping @Sendable () -> Bool
    ) async -> [BetterVersionPlayableInput] {
        let snapshot: AccountSnapshot? = await MainActor.run {
            guard isSessionCurrent() else { return nil }
            let resolved = accounts.resolvedActiveAccounts
            let activeIDs = accounts.activeAccountIDs
            let revisions = Dictionary(
                uniqueKeysWithValues: resolved.map { ($0.account.id, $0.credentialRevision) }
            )
            return AccountSnapshot(
                resolvedAccounts: resolved,
                activeAccountIDs: activeIDs,
                signInGeneration: accounts.activeSignInGeneration,
                isLocalMode: accounts.localProviders != nil,
                expectedRevisions: revisions
            )
        }
        guard let snapshot, !snapshot.resolvedAccounts.isEmpty, !Task.isCancelled else {
            return []
        }

        let accountsByID = Dictionary(
            snapshot.resolvedAccounts.map { ($0.account.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var orderedPairs: [SourcePair] = []
        var seenPairs = Set<SourcePair>()
        func addPair(accountID: String, itemID: String) {
            guard !accountID.isEmpty, !itemID.isEmpty,
                  snapshot.activeAccountIDs.contains(accountID),
                  accountsByID[accountID] != nil
            else { return }
            let pair = SourcePair(accountID: accountID, itemID: itemID)
            if seenPairs.insert(pair).inserted {
                orderedPairs.append(pair)
            }
        }

        let selfIDs = Set([item.sourceAccountID.map { "\($0):\(item.id)" }].compactMap { $0 })

        // Include the currently playing item and any same-account alternate editions attached to it.
        if let originAccountID = item.sourceAccountID {
            addPair(accountID: originAccountID, itemID: item.id)
        }
        for version in item.versions where !version.isExternalSource {
            if let accountID = version.sourceAccountID ?? item.sourceAccountID,
               let sourceItemID = version.sourceItemID {
                addPair(accountID: accountID, itemID: sourceItemID)
            }
        }

        // Include kind-compatible peer sources already attached to the item.
        let ownCompatibleSources = MediaSourceRef.retainingKindCompatible(
            item.sources,
            itemKind: item.kind,
            selfIDs: selfIDs
        )
        for source in ownCompatibleSources
        where snapshot.activeAccountIDs.contains(source.accountID) && !item.rejectedSourceIDs.contains(source.id) {
            addPair(accountID: source.accountID, itemID: source.itemID)
            for version in source.versions where !version.isExternalSource {
                if let versionAccountID = version.sourceAccountID ?? Optional(source.accountID),
                   let versionItemID = version.sourceItemID {
                    addPair(accountID: versionAccountID, itemID: versionItemID)
                }
            }
        }

        // Include kind-compatible matches from the eager identity index.
        let indexedCompatibleSources = MediaSourceRef.retainingKindCompatible(
            identitySources(item),
            itemKind: item.kind,
            selfIDs: selfIDs
        )
        for source in indexedCompatibleSources
        where snapshot.activeAccountIDs.contains(source.accountID) && !item.rejectedSourceIDs.contains(source.id) {
            addPair(accountID: source.accountID, itemID: source.itemID)
        }

        switch item.kind {
        case .movie:
            if let resolver = crossServerSourceResolver(
                in: snapshot.resolvedAccounts,
                identitySources: identitySources
            ) {
                let resolution = await resolver(item)
                guard !Task.isCancelled else { return [] }
                let resolvedCompatible = MediaSourceRef.retainingKindCompatible(
                    resolution.sources,
                    itemKind: item.kind,
                    selfIDs: selfIDs
                )
                for source in resolvedCompatible
                where snapshot.activeAccountIDs.contains(source.accountID) && !item.rejectedSourceIDs.contains(source.id) {
                    addPair(accountID: source.accountID, itemID: source.itemID)
                }
            }

        case .episode:
            let twinPairs = await discoverEpisodeTwins(
                for: item,
                snapshot: snapshot,
                accountsByID: accountsByID,
                identitySources: identitySources
            )
            guard !Task.isCancelled else { return [] }
            for pair in twinPairs {
                addPair(accountID: pair.accountID, itemID: pair.itemID)
            }

        default:
            break
        }

        guard !orderedPairs.isEmpty, !Task.isCancelled else { return [] }

        let fetchedInputs = await fetchAuthoritativePlayableInputs(
            for: orderedPairs,
            originItem: item,
            accountsByID: accountsByID
        )
        guard !Task.isCancelled else { return [] }

        // Fence results against profile, sign-in generation, active accounts, and credential revisions.
        return await MainActor.run {
            guard isSessionCurrent(),
                  accounts.activeSignInGeneration == snapshot.signInGeneration,
                  (accounts.localProviders != nil) == snapshot.isLocalMode
            else { return [] }

            let liveActive = accounts.activeAccountIDs
            let liveRevisions = Dictionary(
                uniqueKeysWithValues: accounts.accounts.map { ($0.id, accounts.credentialRevision($0)) }
            )
            return fetchedInputs.filter { input in
                guard liveActive.contains(input.accountID),
                      let expected = snapshot.expectedRevisions[input.accountID],
                      liveRevisions[input.accountID] == expected
                else { return false }
                return true
            }
        }
    }

    private static func discoverEpisodeTwins(
        for episode: MediaItem,
        snapshot: AccountSnapshot,
        accountsByID: [String: ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef]
    ) async -> [SourcePair] {
        guard let seasonNumber = episode.seasonNumber,
              let episodeNumber = episode.episodeNumber
        else { return [] }

        let otherAccountIDs = snapshot.resolvedAccounts
            .map(\.account.id)
            .filter { $0 != episode.sourceAccountID && snapshot.activeAccountIDs.contains($0) }
        guard !otherAccountIDs.isEmpty else { return [] }

        guard let originSeries = await resolveOriginSeries(
            for: episode,
            accountsByID: accountsByID
        ), !Task.isCancelled else {
            return []
        }

        let knownSeriesByAccount: [String: String] = {
            var map: [String: String] = [:]
            for source in identitySources(originSeries)
            where source.kind == .series && snapshot.activeAccountIDs.contains(source.accountID) {
                map[source.accountID] = source.itemID
            }
            return map
        }()

        let providersByAccountID = Dictionary(
            snapshot.resolvedAccounts.map { ($0.account.id, $0.provider) },
            uniquingKeysWith: { first, _ in first }
        )
        let deadline = perServerSearchDeadlineSeconds

        let expansion = await EpisodeTwinResolver.resolve(
            originSeries: originSeries,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            otherAccountIDs: otherAccountIDs,
            searchSeries: { accountID, query in
                guard !Task.isCancelled else { return nil }
                if let knownID = knownSeriesByAccount[accountID] {
                    var synthetic = originSeries
                    synthetic.id = knownID
                    synthetic.sourceAccountID = accountID
                    return [synthetic]
                }
                guard let provider = providersByAccountID[accountID] else { return nil }
                return await searchSeriesWithDeadline(provider, query: query, seconds: deadline)
            },
            children: { accountID, containerID in
                guard !Task.isCancelled, let provider = providersByAccountID[accountID] else { return nil }
                return try? await provider.children(of: containerID)
            },
            providerKind: { providersByAccountID[$0]?.kind }
        )

        return expansion.targets.map { SourcePair(accountID: $0.accountID, itemID: $0.itemID) }
    }

    private static func resolveOriginSeries(
        for episode: MediaItem,
        accountsByID: [String: ResolvedAccount]
    ) async -> MediaItem? {
        if let originAccountID = episode.sourceAccountID,
           let seriesID = episode.seriesID,
           !seriesID.isEmpty,
           let provider = accountsByID[originAccountID]?.provider,
           let fetched = try? await provider.item(id: seriesID) {
            return fetched
        }

        // Fallback for episodes without a fetchable parent series (e.g. IPTV): synthesize
        // a series identity from parentTitle + series-level external IDs when present.
        var providerIDs: [String: String] = [:]
        if let tmdb = episode.providerID(.seriesTmdb) { providerIDs["Tmdb"] = tmdb }
        if let tvdb = episode.providerID(.seriesTvdb) { providerIDs["Tvdb"] = tvdb }
        if let imdb = episode.providerID(.seriesImdb) { providerIDs["Imdb"] = imdb }
        guard !providerIDs.isEmpty,
              let parentTitle = episode.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !parentTitle.isEmpty
        else { return nil }

        return MediaItem(
            id: episode.seriesID ?? "series:\(episode.id)",
            title: parentTitle,
            kind: .series,
            providerIDs: providerIDs
        )
    }

    private static func searchSeriesWithDeadline(
        _ provider: any MediaProvider,
        query: String,
        seconds: Double
    ) async -> [MediaItem]? {
        let searchTask = Task<[MediaItem]?, Never> {
            guard let hits = try? await provider.search(query: query, limit: 25) else { return nil }
            guard provider.catalogIdentityRequiresEnrichment else { return hits }
            let prepared = await IdentityEnrichment.prepare(hits, enrichIdentifiedItems: true) { item in
                try await provider.item(id: item.id)
            }
            guard !Task.isCancelled else { return nil }
            let fullByID = Dictionary(
                prepared.indexable.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            return hits.compactMap { hit in
                guard hit.kind == .series else { return nil }
                return fullByID[hit.id] ?? hit
            }
        }
        let timeout = DispatchWorkItem { searchTask.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: timeout)
        let result = await withTaskCancellationHandler {
            await searchTask.value
        } onCancel: {
            searchTask.cancel()
        }
        timeout.cancel()
        return result
    }

    private static func fetchAuthoritativePlayableInputs(
        for pairs: [SourcePair],
        originItem: MediaItem,
        accountsByID: [String: ResolvedAccount]
    ) async -> [BetterVersionPlayableInput] {
        let concurrencyLimit = max(1, min(maxConcurrentPlaybackFetches, pairs.count))

        return await withTaskGroup(of: (Int, [BetterVersionPlayableInput]).self) { group in
            var nextIndex = 0

            func enqueue(_ index: Int) {
                let pair = pairs[index]
                let resolved = accountsByID[pair.accountID]
                group.addTask {
                    guard !Task.isCancelled, let resolved else { return (index, []) }
                    let accountName = Self.displayName(for: resolved.account)
                    let fetched = try? await resolved.provider.playbackItem(id: pair.itemID)
                    guard !Task.isCancelled else { return (index, []) }
                    if let fetched {
                        let tagged = fetched.taggingSource(resolved.account.id)
                        return (index, Self.mapPlayableInputs(
                            item: tagged,
                            accountID: resolved.account.id,
                            accountName: accountName,
                            providerKind: resolved.account.server.provider
                        ))
                    }
                    // If fetching the origin item failed (e.g. transient blip), fall back to
                    // already-known versions owned by the playing item so alternate local editions stay visible.
                    if pair.accountID == originItem.sourceAccountID,
                       pair.itemID == originItem.id {
                        let ownVersions = originItem.versions.filter { version in
                            (version.sourceAccountID ?? pair.accountID) == pair.accountID
                                && (version.sourceItemID ?? originItem.id) == originItem.id
                        }
                        if !ownVersions.isEmpty {
                            var fallbackItem = originItem
                            fallbackItem.versions = ownVersions
                            return (index, Self.mapPlayableInputs(
                                item: fallbackItem,
                                accountID: resolved.account.id,
                                accountName: accountName,
                                providerKind: resolved.account.server.provider
                            ))
                        }
                    }
                    return (index, [])
                }
            }

            while nextIndex < concurrencyLimit {
                enqueue(nextIndex)
                nextIndex += 1
            }

            var resultsByIndex: [Int: [BetterVersionPlayableInput]] = [:]
            while let (index, inputs) = await group.next() {
                resultsByIndex[index] = inputs
                if nextIndex < pairs.count && !Task.isCancelled {
                    enqueue(nextIndex)
                    nextIndex += 1
                }
            }

            var ordered: [BetterVersionPlayableInput] = []
            for index in pairs.indices {
                if let batch = resultsByIndex[index] {
                    ordered.append(contentsOf: batch)
                }
            }
            return ordered
        }
    }

    private static func mapPlayableInputs(
        item: MediaItem,
        accountID: String,
        accountName: String,
        providerKind: ProviderKind
    ) -> [BetterVersionPlayableInput] {
        guard !item.opensExternalSource else { return [] }
        let usableVersions = item.versions.filter { !$0.isExternalSource }
        if !usableVersions.isEmpty {
            return usableVersions.map { version in
                // Synthetic versions carry a `"synth:"` placeholder id; pass `nil` so
                // `BetterVersionRanker` derives quality from `item.mediaInfo` and keeps
                // `versionID` clean for provider playback resolution.
                let concreteVersion: MediaVersion? = version.id.hasPrefix("synth:") ? nil : version
                return BetterVersionPlayableInput(
                    accountID: accountID,
                    accountName: accountName,
                    providerKind: providerKind,
                    item: item,
                    version: concreteVersion
                )
            }
        }
        return [
            BetterVersionPlayableInput(
                accountID: accountID,
                accountName: accountName,
                providerKind: providerKind,
                item: item,
                version: nil
            )
        ]
    }

    private static func displayName(for account: Account) -> String {
        let serverName = account.server.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !serverName.isEmpty { return serverName }
        if let host = account.server.baseURL.host, !host.isEmpty { return host }
        return account.server.provider.displayName
    }

    // MARK: - Request & upgrade discovery

    private static func discoverRequestInputs(
        for item: MediaItem,
        target: BetterVersionQualityTarget,
        accounts: AccountsProvidersModel,
        seer: SeerService,
        isSessionCurrent: @MainActor @escaping @Sendable () -> Bool
    ) async -> [BetterVersionRequestInput] {
        let initialAuthorized: Bool = await MainActor.run {
            isSessionCurrent() && !Task.isCancelled
        }
        guard initialAuthorized else { return [] }

        async let seerOption: BetterVersionRequestInput? = seer.lookupBetterVersionOption(
            for: item,
            target: target,
            replacesExisting: item.locallyValidatedPlayableSource
        )
        async let arrOption: BetterVersionRequestInput? = MainActor.run {
            Self.arrUpgradeOption(
                for: item,
                target: target,
                accounts: accounts,
                seer: seer,
                isSessionCurrent: isSessionCurrent
            )
        }

        let (resolvedSeer, resolvedArr) = await (seerOption, arrOption)
        guard !Task.isCancelled else { return [] }

        return await MainActor.run {
            guard isSessionCurrent(), !Task.isCancelled else { return [] }
            var results: [BetterVersionRequestInput] = []
            if let resolvedSeer {
                results.append(resolvedSeer)
            }
            // Re-verify Arr eligibility after the async Seerr lookup in case profile/account changed.
            if resolvedArr != nil,
               let liveArr = Self.arrUpgradeOption(
                   for: item,
                   target: target,
                   accounts: accounts,
                   seer: seer,
                   isSessionCurrent: isSessionCurrent
               ) {
                results.append(liveArr)
            }
            return results
        }
    }

    @MainActor
    private static func arrUpgradeOption(
        for item: MediaItem,
        target: BetterVersionQualityTarget,
        accounts: AccountsProvidersModel,
        seer: SeerService,
        isSessionCurrent: @MainActor () -> Bool
    ) -> BetterVersionRequestInput? {
        guard isSessionCurrent(),
              accounts.localProviders == nil,
              let sourceAccountID = item.sourceAccountID,
              accounts.activeAccountIDs.contains(sourceAccountID),
              let manager = ArrManager(ownedItem: item),
              seer.upgradeSearchProfile(for: item) != nil
        else { return nil }

        return BetterVersionRequestInput(
            channel: .arrUpgrade(
                managerID: manager.rawValue,
                managerName: manager.name,
                item: item
            ),
            video: target.video,
            audio: item.kind == .movie ? target.audio : .bestAvailable,
            replacesExisting: true
        )
    }

    // MARK: - Submission handlers

    @MainActor
    private static func submitSeerRequest(
        originItem: MediaItem,
        tmdbID: Int,
        mediaType: String,
        video: MediaRequestVideo,
        audio: MediaRequestAudio,
        replacesExisting: Bool,
        seer: SeerService,
        isSessionCurrent: @MainActor () -> Bool,
        onFeedback: @MainActor (String, LocalizedStringResource) -> Void
    ) async -> LocalizedStringResource {
        guard isSessionCurrent() else { return "Request cancelled." }

        let title: String = {
            if mediaType == "tv",
               let parent = originItem.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !parent.isEmpty {
                return parent
            }
            return originItem.title
        }()
        let seasonNumber: Int? = mediaType == "tv" ? originItem.seasonNumber : nil

        let outcome = await seer.requestBetterVersion(
            tmdbID: tmdbID,
            mediaType: mediaType,
            title: title,
            seasonNumber: seasonNumber,
            video: video,
            audio: audio
        )
        guard isSessionCurrent(), !Task.isCancelled else {
            return "Request cancelled."
        }

        switch outcome {
        case .success(.available):
            let message: LocalizedStringResource = "Already available on Seerr."
            onFeedback("checkmark.circle", message)
            return message
        case .success:
            let message: LocalizedStringResource = replacesExisting
                ? "Replacement request submitted via Seerr."
                : "Request submitted via Seerr."
            onFeedback("checkmark.circle", message)
            return message
        case let .successElsewhere(message):
            onFeedback("checkmark.circle", message)
            return message
        case .failure(.cancelled):
            return "Request cancelled."
        case let .failure(reason):
            let message = reason.userMessage
            onFeedback("exclamationmark.circle", message)
            return message
        }
    }

    @MainActor
    private static func submitArrUpgrade(
        for targetItem: MediaItem,
        accounts: AccountsProvidersModel,
        seer: SeerService,
        isSessionCurrent: @MainActor () -> Bool,
        onFeedback: @MainActor (String, LocalizedStringResource) -> Void
    ) async -> LocalizedStringResource {
        guard isSessionCurrent(),
              accounts.localProviders == nil,
              let profileID = seer.upgradeSearchProfile(for: targetItem),
              let source = targetItem.sourceAccountID,
              accounts.activeAccountIDs.contains(source),
              let account = accounts.accounts.first(where: { $0.id == source }),
              let provider = accounts.provider(forAccountID: source)
        else {
            let message = ArrUpgradeFailure.unauthorized.message
            if isSessionCurrent() {
                onFeedback("exclamationmark.circle", message)
            }
            return message
        }

        let generation = accounts.activeSignInGeneration
        let revision = accounts.credentialRevision(account)
        let authorization = seer.requestAuthorizationGeneration
        func current() -> Bool {
            guard isSessionCurrent(),
                  seer.upgradeSettingsProfileID == profileID,
                  seer.requestAuthorizationGeneration == authorization,
                  accounts.activeSignInGeneration == generation,
                  accounts.localProviders == nil,
                  accounts.activeAccountIDs.contains(source),
                  let liveAccount = accounts.accounts.first(where: { $0.id == source })
            else { return false }
            return accounts.credentialRevision(liveAccount) == revision
                && accounts.tokenResolver(source) != nil
        }

        do {
            try await seer.searchForUpgrade(
                of: targetItem,
                expectedProfileID: profileID,
                sourceIsAuthorized: current,
                onStarted: { onFeedback("magnifyingglass", "Submitting upgrade search…") }
            ) { seriesID in
                let series = try await provider.item(id: seriesID)
                guard series.sourceAccountID == nil || series.sourceAccountID == source else {
                    throw ArrUpgradeFailure.noExactMatch
                }
                return series
            }
            guard current() else { return ArrUpgradeFailure.cancelled.message }
            let message: LocalizedStringResource = "Upgrade search queued. A replacement isn’t guaranteed."
            onFeedback("checkmark.circle", message)
            return message
        } catch let error as ArrUpgradeFailure {
            guard current(), error != .cancelled else { return ArrUpgradeFailure.cancelled.message }
            onFeedback("exclamationmark.circle", error.message)
            return error.message
        } catch {
            guard current(), !Task.isCancelled else { return ArrUpgradeFailure.cancelled.message }
            let message = ArrUpgradeFailure.unavailable.message
            onFeedback("exclamationmark.circle", message)
            return message
        }
    }
}

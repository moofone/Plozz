import CoreModels
import CoreNetworking
import CoreSecureStore
import HeroKit
import Foundation
import MetadataKit
import SeerService

@MainActor
public enum DiscoverRuntime {
    public static func makeModel(
        namespace: String?,
        accounts: [ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        visibility: HomeLibraryVisibility,
        seer: SeerService,
        language: String,
        defaults: UserDefaults = .standard,
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation],
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> DiscoverBrowseModel {
        let revision = seer.connectionRevision
        let configured = seer.isConfigured
        let current: @MainActor @Sendable () -> Bool = {
            isCurrent() && seer.connectionRevision == revision
        }
        let resolve: DiscoverBrowseModel.LibraryResolver = { items, lookup in
            await resolveLibrarySources(items, accounts: accounts, identitySources: identitySources,
                                        visibility: visibility, lookup: lookup, isCurrent: current)
        }
        return DiscoverBrowseModel(
            store: DiscoverFiltersStore(namespace: namespace, defaults: defaults),
            isCurrent: current,
            trackerHistory: accounts.lazy.compactMap { $0.provider.trackerWatchHistory }.first,
            prioritizesOpeningCards: accounts.contains { $0.provider.kind == .jellyfin },
            pendingWatchedStates: {
                await pendingWatchMutations()
                    .sorted { $0.capturedAt < $1.capturedAt }
                    .compactMap(MediaItemMutation.init(watchMutation:))
            },
            resolveLibrarySources: resolve
        ) { feed, page in
            guard current() else { throw CancellationError() }
            let result: DiscoverPage
            if configured {
                result = try await seer.discover(feed, page: page, language: language)
            } else {
                do {
                    result = try await publicPage(feed, page: page, language: language)
                } catch let error as MetadataDiscoveryHTTPError {
                    switch error {
                    case .status(429, let delay): throw AppError.rateLimited(retryAfter: delay)
                    case .status(401, _), .status(403, _): throw DiscoverFeedError.metadataUnavailable
                    case .status: throw AppError.serverUnreachable
                    case .invalidResponse, .responseTooLarge: throw AppError.invalidResponse
                    }
                }

            }
            try Task.checkCancellation()
            guard current() else { throw CancellationError() }
            return result
        }
    }

    /// Without `includesDiscovery` (a kids profile, or Discover turned off in Search) the
    /// answer stays in the library and no name is looked up online.
    public static func makeSearchCatalog(
        accounts: [ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        visibility: HomeLibraryVisibility,
        includesDiscovery: Bool,
        language: String,
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation],
        configurationLoader: @escaping @Sendable () -> MetadataProviderConfig = DiscoverRuntime.storedConfiguration,
        http: MetadataDiscoveryHTTPClient = .init(),
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> MediaSearchCatalog {
        let tmdb: @Sendable () async -> TMDbDiscoveryProvider = {
            guard includesDiscovery else { return TMDbDiscoveryProvider(access: .disabled) }
            let access = await Task.detached(priority: .userInitiated) { configurationLoader().tmdb }.value
            return TMDbDiscoveryProvider(access: access, http: http)
        }
        let discover: @Sendable (MediaSearchFilters, MediaItemKind, MediaSearchDiscoveryPage.Cursor?) async throws -> MediaSearchDiscoveryPage = {
            try await tmdb().search($0, kind: $1, after: $2, language: language)
        }
        return MediaSearchCatalog(
            resolve: { mentions, filters in try await tmdb().resolve(mentions, into: filters) },
            discover: includesDiscovery ? discover : nil,
            matchLibrary: { items in
                let resolved = await resolveLibrarySources(items, accounts: accounts, identitySources: identitySources,
                                                           visibility: visibility, isCurrent: isCurrent)
                try Task.checkCancellation()
                return resolved
            },
            applyPendingWatches: { items in
                let pending = await pendingWatchMutations().sorted { $0.capturedAt < $1.capturedAt }
                    .compactMap(MediaItemMutation.init(watchMutation:))
                guard !pending.isEmpty else { return items }
                return items.map { item in pending.reduce(item) { $1.applied(to: $0) } }
            },
            portrait: { person in await tmdb().portrait(of: person) },
            names: { request in await tmdb().names(request) },
            title: { title in
                // A disabled provider throws before sending anything.
                guard let item = try? await tmdb().title(tmdbID: title.tmdbID, kind: title.kind, language: language)
                else { return nil }
                // Empty once cancelled or out of date.
                return await resolveLibrarySources([item], accounts: accounts, identitySources: identitySources,
                                                   visibility: visibility, isCurrent: isCurrent).first
            },
            show: { reference, wanted in
                let provider = await tmdb()
                return provider.isEnabled ? try await provider.show(reference, wanting: wanted, language: language) : nil
            }
        )
    }

    public nonisolated static func storedConfiguration() -> MetadataProviderConfig {
        let keys = TMDBUserKeyStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
        return MetadataProviderConfig.resolved().withUserToken(keys.load())
    }

    package nonisolated static func resolveLibrarySources(
        _ items: [MediaItem], accounts: [ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        visibility: HomeLibraryVisibility, lookup: DiscoverBrowseModel.LibraryLookup = .catalog,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> [MediaItem] {
        guard !Task.isCancelled, await isCurrent() else { return [] }
        let accountIDs = Set(accounts.map(\.account.id))
        let resolver = HeroLibraryResolver(accounts: accounts, identitySources: { item in
            identitySources(item).filter { accountIDs.contains($0.accountID) }
        }, allowsDiscovery: { await isCurrent() })
        var result = await resolver.resolveLibrarySources(in: items, visibility: visibility)
        guard result.count == items.count, !Task.isCancelled, await isCurrent() else { return [] }
        let missing = result.indices.filter {
            !result[$0].locallyValidatedPlayableSource && (lookup != .indexUpdate || items[$0].locallyValidatedPlayableSource)
                && MediaItemIdentity.hasStrongRetargetIdentity(items[$0])
        }
        guard !missing.isEmpty else { return result }
        // Search suggestions are specific to this viewer and page, not evidence of
        // ownership for the shared identity index.
        let suggestions = IdentityIndex()
        let candidates = missing.map { items[$0] }
        let scope = LibraryMatchScope(accountIDs: accountIDs, disabledKeys: visibility.disabledKeys)
        for account in accounts {
            guard let provider = account.provider as? any LibraryCatalogCandidateProviding else { continue }
            do {
                for kind in [MediaItemKind.movie, .series] {
                    let titles = candidates.filter { $0.kind == kind }
                    for start in stride(from: 0, to: titles.count, by: 20) {
                        guard !Task.isCancelled, await isCurrent() else { return [] }
                        let batch = Array(titles[start..<min(start + 20, titles.count)])
                        let records = try await provider.libraryCandidates(
                            for: batch, kind: kind, excludingLibraries: scope.disabledLibraryIDs(for: account.account.id)
                        )
                        let eligible = records.filter { item in
                            item.kind == kind && !item.id.isEmpty && item.locallyValidatedPlayableSource
                                && (item.libraryID.map { visibility.isEnabled("\(account.account.id):\($0)") } ?? true)
                        }
                        await suggestions.ingest(eligible, accountID: account.account.id)
                    }
                }
            } catch {
                guard !Task.isCancelled, await isCurrent() else { return [] }
                PlozzLog.app.error("Discover library candidate lookup failed; continuing with verified sources.")
            }
        }
        let snapshot = await suggestions.snapshot()
        let recovery = HeroLibraryResolver(accounts: accounts, identitySources: { item in
            snapshot.sourceRefs(for: item)
        }, allowsDiscovery: { await isCurrent() })
        let recovered = await recovery.resolveLibrarySources(in: candidates, visibility: visibility)
        guard recovered.count == missing.count, !Task.isCancelled, await isCurrent() else { return [] }
        for (index, item) in zip(missing, recovered) { result[index] = item }
        return result
    }

    package static func publicPage(
        _ feed: DiscoverFeed, page: Int, language: String,
        configurationLoader: @escaping @Sendable () -> MetadataProviderConfig = DiscoverRuntime.storedConfiguration,
        browse: @escaping @Sendable (DiscoverFeed, Int, String, MetadataProviderConfig) async throws -> DiscoverPage = {
            try await TMDbDiscoveryProvider(access: $3.tmdb).browse($0, page: $1, language: $2)
        }
    ) async throws -> DiscoverPage {
        try Task.checkCancellation()
        let configuration = Task.detached(priority: .utility) { configurationLoader() }
        return try await withTaskCancellationHandler {
            let config = await configuration.value
            try Task.checkCancellation()
            return try await browse(feed, page, language, config)
        } onCancel: {
            configuration.cancel()
        }
    }
}

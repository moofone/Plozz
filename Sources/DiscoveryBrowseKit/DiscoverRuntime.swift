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
        indexedAccountIDs: @escaping @Sendable () -> Set<String> = { [] },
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
                                        indexedAccountIDs: indexedAccountIDs,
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
        indexedAccountIDs: @escaping @Sendable () -> Set<String> = { [] },
        visibility: HomeLibraryVisibility,
        includesDiscovery: Bool,
        language: String,
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation],
        configurationLoader: @escaping @Sendable () -> MetadataProviderConfig = DiscoverRuntime.storedConfiguration,
        http: MetadataDiscoveryHTTPClient = .init(),
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> MediaSearchCatalog {
        let cachedTMDb = CachedSearchTMDbProvider(
            includesDiscovery: includesDiscovery,
            configurationLoader: configurationLoader,
            http: http
        )
        let tmdb: @Sendable () async -> TMDbDiscoveryProvider = {
            await cachedTMDb.provider()
        }
        let discover: @Sendable (MediaSearchFilters, MediaItemKind, MediaSearchDiscoveryPage.Cursor?) async throws -> MediaSearchDiscoveryPage = {
            try await tmdb().search($0, kind: $1, after: $2, language: language)
        }
        return MediaSearchCatalog(
            resolve: { mentions, filters in try await tmdb().resolve(mentions, into: filters) },
            discover: includesDiscovery ? discover : nil,
            matchLibrary: { items in
                let resolved = await resolveLibrarySources(items, accounts: accounts, identitySources: identitySources,
                                                           indexedAccountIDs: indexedAccountIDs,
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
                                                   indexedAccountIDs: indexedAccountIDs,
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
        indexedAccountIDs: @escaping @Sendable () -> Set<String> = { [] },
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
        let warmAccounts = indexedAccountIDs()
        let coldAccounts = accounts.filter {
            (!warmAccounts.contains($0.account.id) || $0.provider.catalogIdentityRequiresEnrichment)
                && $0.provider is any LibraryCatalogCandidateProviding
        }
        guard !coldAccounts.isEmpty else { return result }
        // Search suggestions are specific to this viewer and page, not evidence of
        // ownership for the shared identity index.
        let suggestions = IdentityIndex()
        let candidates = missing.map { items[$0] }
        let scope = LibraryMatchScope(accountIDs: accountIDs, disabledKeys: visibility.disabledKeys)
        await withTaskGroup(of: Void.self) { group in
            for account in coldAccounts {
                guard let provider = account.provider as? any LibraryCatalogCandidateProviding else { continue }
                let disabled = scope.disabledLibraryIDs(for: account.account.id)
                for kind in [MediaItemKind.movie, .series] {
                    let titles = candidates.filter { $0.kind == kind }
                    guard !titles.isEmpty else { continue }
                    group.addTask {
                        do {
                            for start in stride(from: 0, to: titles.count, by: 20) {
                                guard !Task.isCancelled, await isCurrent() else { return }
                                let batch = Array(titles[start..<min(start + 20, titles.count)])
                                let records = try await provider.libraryCandidates(
                                    for: batch, kind: kind, excludingLibraries: disabled
                                )
                                let eligible = records.filter { item in
                                    item.kind == kind && !item.id.isEmpty && item.locallyValidatedPlayableSource
                                        && (item.libraryID.map { visibility.isEnabled("\(account.account.id):\($0)") } ?? true)
                                }
                                await suggestions.ingest(eligible, accountID: account.account.id)
                            }
                        } catch {
                            guard !Task.isCancelled, await isCurrent() else { return }
                            PlozzLog.app.error("Discover library candidate lookup failed; continuing with verified sources.")
                        }
                    }
                }
            }
        }
        guard !Task.isCancelled, await isCurrent() else { return [] }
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

private actor CachedSearchTMDbProvider {
    private let includesDiscovery: Bool
    private let configurationLoader: @Sendable () -> MetadataProviderConfig
    private let http: MetadataDiscoveryHTTPClient
    private var cached: TMDbDiscoveryProvider?

    init(
        includesDiscovery: Bool,
        configurationLoader: @escaping @Sendable () -> MetadataProviderConfig,
        http: MetadataDiscoveryHTTPClient
    ) {
        self.includesDiscovery = includesDiscovery
        self.configurationLoader = configurationLoader
        self.http = http
    }

    func provider() async -> TMDbDiscoveryProvider {
        guard includesDiscovery, !Task.isCancelled else {
            return TMDbDiscoveryProvider(access: .disabled, http: http)
        }
        if let cached { return cached }
        let loader = configurationLoader
        let load = Task.detached(priority: .userInitiated) { loader().tmdb }
        let access = await withTaskCancellationHandler {
            await load.value
        } onCancel: {
            load.cancel()
        }
        guard !Task.isCancelled else { return TMDbDiscoveryProvider(access: .disabled, http: http) }
        let resolved = TMDbDiscoveryProvider(access: access, http: http)
        cached = resolved
        return resolved
    }
}

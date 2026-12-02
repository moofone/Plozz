#if canImport(UIKit)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import Foundation

/// Prepares both theme variants of Live TV channel logos when a saved-guide refresh commits new inputs, so display only ever
/// looks them up (``ThemedChannelLogoArtworkCache``).
///
/// Input is the shared refresh's verified `committedInputs` per account, never `transferredAccountIDs`. For each such account the
/// committed saved lineup is read through the provider's already-saved catalogue (no fetch, no credentials), the affected channels
/// are resolved to the logo Live TV would draw (override, TMDB, Wikidata) and each distinct logo is restored from the prepared store
/// or downloaded once through the shared logo store and built. A refresh that committed nothing submits no work at all.
///
/// The first time an account is seen after launch nothing is reported as changed (the provider only baselines), so that run
/// restores every drawn logo that is already persisted — restore-only, no download or pixel work. Logos never prepared before stay
/// uncached until their inputs change.
public actor LiveTVSyncArtworkWriter {
    /// What one run submitted. All zero when nothing was submitted.
    public struct Summary: Equatable, Sendable {
        public var built = 0
        public var restored = 0
        public var unavailable = 0
        public var submitted: Int { built + restored + unavailable }
        public init() {}
    }

    public struct Scope: Sendable {
        public let accountIDs: [String]
        public let resolver: LiveTVServerProviderResolver
        /// The profile's current Live TV sources, read when a run needs them.
        public let sources: @Sendable () -> [LiveTVServerSource]
        /// False once the profile, authorization or foreground state the run started under is gone.
        public let isCurrent: @MainActor @Sendable () -> Bool

        public init(
            accountIDs: [String], resolver: @escaping LiveTVServerProviderResolver,
            sources: @escaping @Sendable () -> [LiveTVServerSource], isCurrent: @escaping @MainActor @Sendable () -> Bool
        ) {
            self.accountIDs = accountIDs
            self.resolver = resolver
            self.sources = sources
            self.isCurrent = isCurrent
        }
    }

    /// At most this many distinct logos are considered per account per run.
    public static let maximumLogosPerAccount = 1_500

    private let cache: ThemedChannelLogoArtworkCache
    private let logoService: LiveTVChannelLogoService
    private let logoData: @Sendable (URL) async -> Data?
    private let stationMarks: LiveTVGuideStationMarkIndex
    private var bootstrapped = Set<String>()

    public init(
        cache: ThemedChannelLogoArtworkCache = .shared, logoService: LiveTVChannelLogoService = .shared,
        logoData: @escaping @Sendable (URL) async -> Data? = { await LiveTVLogoImageStore.shared.data(for: $0) },
        stationMarks: LiveTVGuideStationMarkIndex = .shared
    ) {
        self.stationMarks = stationMarks
        self.cache = cache
        self.logoService = logoService
        self.logoData = logoData
    }

    /// Forgets which accounts were bootstrapped; called when the profile or authorization changes.
    public func reset() { bootstrapped.removeAll() }

    @discardableResult
    public func publish(_ result: LiveTVGuideRefreshResult, scope: Scope) async -> Summary {
        var summary = Summary()
        // A commit made under an older revision (the profile, accounts or authorization changed since) is dropped by the index.
        let revision = stationMarks.currentRevision
        for accountID in scope.accountIDs.sorted() {
            guard !Task.isCancelled, await scope.isCurrent() else { return summary }
            let committed = result.committedInputs[accountID].flatMap { $0.isEmpty ? nil : $0 }
            guard let context = await scope.resolver(accountID), context.kind == .iptv else { continue }
            let bootstrapKey = accountID + "\u{1F}" + context.authorizationID
            // A revoked index must be refilled even though this writer already bootstrapped the account.
            let needsBootstrap = !bootstrapped.contains(bootstrapKey) || !stationMarks.hasCommitted(accountID: accountID)
            guard committed != nil || needsBootstrap else { continue }
            guard let snapshot = try? await context.provider.cachedLiveTVCatalog() else { continue }
            let sources = scope.sources()
            let plans = LiveTVSyncArtworkPlanner.channelPlans(
                channels: snapshot.channels, sources: sources, accountID: accountID, kind: context.kind, logoService: logoService)
            if needsBootstrap {
                let all = LiveTVSyncArtworkPlanner.candidates(
                    channels: snapshot.channels, onlyChannelIDs: nil, sources: sources, accountID: accountID,
                    kind: context.kind, logoService: logoService, limit: Self.maximumLogosPerAccount)
                guard await submit(all, downloads: false, scope: scope, into: &summary) else { return summary }
                guard await commitStationMarks(plans, accountID: accountID, sources: sources, revision: revision, scope: scope) else {
                    return summary
                }
                bootstrapped.insert(bootstrapKey)
            }
            if let committed {
                let affected = LiveTVSyncArtworkPlanner.affectedChannelIDs(in: snapshot.channels, committed: committed)
                let changed = LiveTVSyncArtworkPlanner.candidates(
                    channels: snapshot.channels, onlyChannelIDs: affected, sources: sources, accountID: accountID,
                    kind: context.kind, logoService: logoService, limit: Self.maximumLogosPerAccount)
                guard await submit(changed, downloads: true, scope: scope, into: &summary) else { return summary }
                guard await commitStationMarks(plans, accountID: accountID, sources: sources, revision: revision, scope: scope) else {
                    return summary
                }
            }
        }
        return summary
    }

    /// Publishes the channel-keyed presentations the guide rows read. Returns false when the run was cancelled or its scope retired.
    private func commitStationMarks(
        _ plans: [LiveTVSyncArtworkChannelPlan], accountID: String, sources: [LiveTVServerSource], revision: Int, scope: Scope
    ) async -> Bool {
        guard !Task.isCancelled, await scope.isCurrent() else { return false }
        var presentations: [String: LiveTVGuideStationMarkPresentation] = [:]
        for plan in plans {
            presentations[plan.channelID] = LiveTVGuideStationMarkPresentation(
                identity: plan.candidate.map {
                    ThemedChannelLogoIdentity(url: $0.url, providerRequestsDarkBackground: $0.providerRequestsDarkBackground)
                },
                regionLabel: plan.regionLabel, sportsGlyphSymbol: plan.sportsGlyphSymbol)
        }
        let sourceIDs = Set(sources.filter { $0.accountID == accountID && $0.isEnabled }.map(\.id))
        stationMarks.commit(accountID: accountID, sourceIDs: sourceIDs, presentations: presentations, revision: revision)
        return true
    }

    /// Returns false when the run was cancelled or its scope retired; nothing is published after that point.
    private func submit(
        _ candidates: [LiveTVSyncArtworkCandidate], downloads: Bool, scope: Scope, into summary: inout Summary
    ) async -> Bool {
        let cache = cache
        for candidate in candidates {
            guard !Task.isCancelled, await scope.isCurrent() else { return false }
            let identity = ThemedChannelLogoIdentity(
                url: candidate.url, providerRequestsDarkBackground: candidate.providerRequestsDarkBackground)
            if cache.contains(identity) { continue }
            let restored = await Task.detached(priority: .utility) {
                cache.restoreFromStore(identity: identity, variants: candidate.variants)
            }.value
            if restored { summary.restored += 1; continue }
            guard downloads else { continue }
            let urls = candidate.variants.map { Array($0.prefix(5)) } ?? [candidate.url]
            var data: [URL: Data] = [:]
            for url in urls {
                guard !Task.isCancelled else { return false }
                if let bytes = await logoData(url) { data[url] = bytes }
            }
            // Re-checked after the downloads: a retired scope must not publish.
            guard !Task.isCancelled, await scope.isCurrent() else { return false }
            let fetched = data
            let outcome = await Task.detached(priority: .utility) { () -> ThemedChannelLogoArtworkCache.WriteOutcome in
                if let variants = candidate.variants {
                    return cache.storeNetworkLogo(identity: identity, variants: variants, variantData: { fetched[$0] })
                }
                return cache.store(identity: identity, logoData: { fetched[candidate.url] })
            }.value
            switch outcome {
            case .built: summary.built += 1
            case .restoredFromStore: summary.restored += 1
            case .unavailable: summary.unavailable += 1
            }
        }
        return true
    }
}
#endif

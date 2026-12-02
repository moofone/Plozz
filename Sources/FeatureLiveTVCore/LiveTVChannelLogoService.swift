import CoreModels
import Foundation
import MetadataKit

/// A channel as the logo service sees it.
public struct LiveTVLogoRequest: Equatable, Sendable {
    public let identity: LiveTVChannelLogoIdentity
    public let query: LiveTVTMDbChannelQuery
    public var key: LiveTVChannelLogoKey { identity.key }
    /// Whether TMDB may be matched automatically. Overrides apply to every channel.
    public let matchesAutomatically: Bool

    public init(identity: LiveTVChannelLogoIdentity, query: LiveTVTMDbChannelQuery, matchesAutomatically: Bool) {
        self.identity = identity
        self.query = query
        self.matchesAutomatically = matchesAutomatically
    }

    public init(channel: LiveTVPrototypeChannel) {
        let query = LiveTVTMDbChannelQuery(channel: channel)
        self.init(
            identity: LiveTVChannelLogoIdentity(channel: channel), query: Self.broadcasterQuery(for: query) ?? query,
            matchesAutomatically: channel.source == .iptv
        )
    }

    /// An event channel names no network and no league, only the service it streams on ("US| FLO VIP PPV"). Its logo is that
    /// service's, found by the normal resolver, so the query is the service's name in the channel's country. Events whose league is
    /// known keep their name: the league badge is looked up for them.
    static func broadcasterQuery(for query: LiveTVTMDbChannelQuery) -> LiveTVTMDbChannelQuery? {
        guard LiveTVChannelKind.isEvent(name: query.name, groups: query.groups),
              LiveTVSportsEventParser.parse(query.name, groups: query.groups) == nil,
              let broadcaster = LiveTVSportsBroadcaster.broadcaster(name: query.name, groups: query.groups) else { return nil }
        return LiveTVTMDbChannelQuery(
            name: broadcaster.displayName, groups: [], country: LiveTVTMDbLogoMatcher.country(for: query)
        )
    }
}

/// One network from a search in the Change Logo sheet.
public struct LiveTVLogoNetworkResult: Identifiable, Equatable, Sendable {
    public let entry: TMDbNetworkEntry
    public var id: Int { entry.id }
}

/// Picks and remembers the logo each Live TV channel is drawn with.
///
/// Precedence is the user's override, then the TMDB network match, then the provider's
/// own logo (which the caller falls back to when no URL is returned here). Matches and
/// network details are stored permanently, so each is requested from TMDB once. With
/// TMDB access disabled nothing is requested and matches are ignored; the user's own
/// overrides still apply.
public actor LiveTVChannelLogoService {
    public typealias AccessProvider = @Sendable () -> TMDbAccess

    /// Channels matched between two published updates.
    public static let batchSize = 100

    public nonisolated let store: LiveTVChannelLogoStore
    public nonisolated let directory: TMDbNetworkDirectory
    public nonisolated let wikidata: WikidataLogoDirectory
    private nonisolated let accessProvider: AccessProvider
    private let http: MetadataDiscoveryHTTPClient
    private let limiter = RateLimiter(requestsPerSecond: 10, burst: 5)
    private let breaker = ProviderCircuitBreaker()
    private var matcher: (refreshedAt: Date, value: LiveTVTMDbLogoMatcher)?
    private var wikidataMatchers: [String: (refreshedAt: Date, value: LiveTVWikidataLogoMatcher)] = [:]
    private var inFlightNetworks: [Int: Task<TMDbNetworkLogo?, Error>] = [:]
    private var lastAccess: TMDbAccess?

    public init(
        store: LiveTVChannelLogoStore, directory: TMDbNetworkDirectory, wikidata: WikidataLogoDirectory,
        accessProvider: @escaping AccessProvider,
        http: MetadataDiscoveryHTTPClient = MetadataDiscoveryHTTPClient()
    ) {
        self.store = store
        self.directory = directory
        self.wikidata = wikidata
        self.accessProvider = accessProvider
        self.http = http
    }

    /// The shared instance, created with ``configureShared(accessProvider:)`` at app start.
    /// Until then TMDB access is disabled, so nothing is requested.
    public static let shared = LiveTVChannelLogoService(
        store: LiveTVChannelLogoStore(fileURL: LiveTVChannelLogoStore.defaultFileURL()),
        directory: TMDbNetworkDirectory(fileURL: TMDbNetworkDirectory.defaultFileURL()),
        wikidata: WikidataLogoDirectory(fileURL: WikidataLogoDirectory.defaultFileURL()),
        accessProvider: { SharedAccess.current }
    )

    /// Sets how the shared service reads the current TMDB access (bundled token, the user's key, or a proxy).
    public static func configureShared(accessProvider: @escaping AccessProvider) {
        SharedAccess.set(accessProvider)
    }

    private final class SharedAccess: @unchecked Sendable {
        private static let box = SharedAccess()
        private let lock = NSLock()
        private var provider: AccessProvider = { .disabled }
        static var current: TMDbAccess { box.lock.withLock { box.provider }() }
        static func set(_ value: @escaping AccessProvider) { box.lock.withLock { box.provider = value } }
    }

    public nonisolated var isTMDbEnabled: Bool { accessProvider().isEnabled }

    // MARK: Reading choices

    /// The logo URL for `key` from stored choices, honouring the override and access state.
    public nonisolated func storedLogoURL(for identity: LiveTVChannelLogoIdentity) -> URL? {
        storedLogoURL(for: identity, tmdbEnabled: isTMDbEnabled)
    }

    /// Stored logo URLs for many channels; the TMDB access is read once.
    public nonisolated func storedLogoURLs(for identities: [LiveTVChannelLogoIdentity]) -> [LiveTVChannelLogoKey: URL] {
        let enabled = isTMDbEnabled
        var urls: [LiveTVChannelLogoKey: URL] = [:]
        for identity in identities {
            if let url = storedLogoURL(for: identity, tmdbEnabled: enabled) { urls[identity.key] = url }
        }
        return urls
    }

    private nonisolated func storedLogoURL(for identity: LiveTVChannelLogoIdentity, tmdbEnabled: Bool) -> URL? {
        storedLogoURL(for: identity.key, nameKey: identity.nameKey, tmdbEnabled: tmdbEnabled)
    }

    private nonisolated func storedLogoURL(
        for key: LiveTVChannelLogoKey, nameKey: String?, tmdbEnabled: Bool
    ) -> URL? {
        if let override = store.override(for: key) {
            switch override {
            case .url(let url): return url
            case .tmdbNetwork(let id):
                if let url = store.network(id: id)?.logoURL { return url }
            }
        }
        var candidates: [LiveTVLogoCandidate] = []
        if tmdbEnabled, let candidate = tmdbCandidate(for: key, nameKey: nameKey) { candidates.append(candidate) }
        if case .logo(_, let file)? = store.wikidataMatch(for: key, nameKey: nameKey),
           let url = WikidataLogoDirectory.imageURL(file: file) {
            candidates.append(LiveTVLogoCandidate(source: .wikidata, url: url, size: Self.isVectorFile(file) ? .vector : nil))
        }
        return LiveTVLogoQuality.choose(candidates)?.url
    }

    private nonisolated func tmdbCandidate(for key: LiveTVChannelLogoKey, nameKey: String?) -> LiveTVLogoCandidate? {
        guard let match = store.match(for: key, nameKey: nameKey) else { return nil }
        switch match {
        case .network(let id, let path):
            guard let url = TMDbNetworkLogoClient.imageURL(filePath: path) else { return nil }
            return LiveTVLogoCandidate(source: .tmdb, url: url, size: Self.rasterSize(store.network(id: id)))
        case .show(_, let path):
            return TMDbNetworkLogoClient.imageURL(filePath: path).map { LiveTVLogoCandidate(source: .tmdb, url: $0, size: nil) }
        case .none: return nil
        }
    }

    private static func rasterSize(_ network: TMDbNetworkLogo?) -> LiveTVLogoSize? {
        guard let width = network?.pixelWidth, let height = network?.pixelHeight else { return nil }
        return .raster(width: width, height: height)
    }

    /// Commons renders an SVG at any width; any other file is measured by the evaluation only.
    static func isVectorFile(_ file: String) -> Bool { file.lowercased().hasSuffix(".svg") }

    /// A TMDB logo already measured below the size the panel draws, which a Wikidata logo of the same channel may beat.
    private nonisolated func tmdbLogoIsSoft(_ identity: LiveTVChannelLogoIdentity) -> Bool {
        guard case .network(let id, _)? = store.match(for: identity.key, nameKey: identity.nameKey),
              let size = Self.rasterSize(store.network(id: id)) else { return false }
        return !LiveTVLogoQuality.isCrisp(size, for: .hero)
    }

    /// The logo to draw for a channel already on screen: the stored choice, else the provider's own.
    public nonisolated func effectiveLogoURL(for channel: LiveTVPrototypeChannel) -> URL? {
        storedLogoURL(for: LiveTVChannelLogoKey(channel: channel), nameKey: nil, tmdbEnabled: isTMDbEnabled)
            ?? channel.logoURL
    }

    // MARK: Automatic matching

    /// Publishes stored choices at once, then matches the remaining channels in batches.
    /// `publish` receives only URLs that changed. Stops promptly when the task is cancelled.
    public func resolve(
        _ requests: [LiveTVLogoRequest],
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        let published = storedLogoURLs(for: requests.map(\.identity))
        if !published.isEmpty { await publish(published) }
        let access = accessProvider()
        noteAccess(access)
        guard !Task.isCancelled else { return }
        let automatic = requests.filter { $0.matchesAutomatically && store.override(for: $0.key) == nil }
        guard !automatic.isEmpty else { return }
        // The requests arrive in priority order (visible channels first). Each chunk runs TMDB, then Wikidata
        // for what TMDB left, so the first rows get logos in seconds rather than after a whole-catalog pass.
        var index = 0
        while index < automatic.count, !Task.isCancelled {
            let chunk = Array(automatic[index..<min(index + Self.batchSize, automatic.count)])
            index += Self.batchSize
            if access.isEnabled { await matchTMDb(chunk, access: access, publish: publish) }
            guard !Task.isCancelled else { return }
            await matchWikidata(chunk, tmdbEnabled: access.isEnabled, publish: publish)
            guard !Task.isCancelled else { return }
            await matchSportsLeagues(chunk, tmdbEnabled: access.isEnabled, publish: publish)
        }
    }

    /// A league-tagged event channel with no better logo gets its league's Wikidata badge. Nothing is
    /// stored when the lookup fails, so the glyph shows and the next run tries again.
    private func matchSportsLeagues(
        _ automatic: [LiveTVLogoRequest], tmdbEnabled: Bool,
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        var byLeague: [LiveTVSportsLeague: [LiveTVLogoRequest]] = [:]
        for request in automatic {
            if tmdbEnabled, let match = store.match(for: request.identity), !Self.isNoMatch(match) { continue }
            if case .logo? = store.wikidataMatch(for: request.identity) { continue }
            guard let event = LiveTVSportsEventParser.parse(request.query.name, groups: request.query.groups) else { continue }
            byLeague[event.league, default: []].append(request)
        }
        guard !byLeague.isEmpty else { return }
        let entries = await wikidata.items(byLeague.keys.map(\.wikidataItem))
        var updates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
        var urls: [LiveTVChannelLogoKey: URL] = [:]
        for (league, requests) in byLeague {
            guard let entry = entries.first(where: { $0.qid == league.wikidataItem }),
                  let url = WikidataLogoDirectory.imageURL(file: entry.file) else { continue }
            for request in requests {
                updates[request.identity] = .logo(qid: entry.qid, file: entry.file)
                urls[request.key] = url
            }
        }
        store.recordWikidataMatches(updates)
        if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
        for file in Set(updates.values.compactMap { if case .logo(_, let f) = $0 { f } else { nil } }).sorted() {
            if Task.isCancelled { return }
            _ = await wikidata.licence(forFile: file)
        }
    }

    private static func isNoMatch(_ match: LiveTVChannelLogoMatch) -> Bool {
        if case .none = match { return true }
        return false
    }

    private func matchTMDb(
        _ automatic: [LiveTVLogoRequest], access: TMDbAccess,
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        let client = TMDbNetworkLogoClient(access: access, http: http, limiter: limiter, breaker: breaker)
        // A refreshed network list is a reason to try unmatched channels again.
        if await directory.refreshIfNeeded() == .refreshed { store.clearNegativeMatches() }
        let networks = await directory.networks()
        guard !networks.isEmpty, let refreshedAt = await directory.refreshedAt() else { return }
        let matcher = self.matcher(for: networks, refreshedAt: refreshedAt)
        let stillPending = automatic.filter { store.match(for: $0.identity) == nil }

        var index = 0
        while index < stillPending.count, !Task.isCancelled {
            let batch = stillPending[index..<min(index + Self.batchSize, stillPending.count)]
            index += Self.batchSize
            var matches: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch] = [:]
            var urls: [LiveTVChannelLogoKey: URL] = [:]
            for request in batch {
                if Task.isCancelled { break }
                guard let outcome = await outcome(for: request, matcher: matcher, client: client) else { continue }
                switch outcome {
                case .matched(let id, let path):
                    matches[request.identity] = .network(id: id, filePath: path)
                    if let url = TMDbNetworkLogoClient.imageURL(filePath: path) { urls[request.key] = url }
                case .matchedShow(let id, let path):
                    matches[request.identity] = .show(id: id, filePath: path)
                    if let url = TMDbNetworkLogoClient.imageURL(filePath: path) { urls[request.key] = url }
                case .unmatched:
                    matches[request.identity] = .none(directoryDate: refreshedAt)
                }
            }
            store.recordMatches(matches)
            if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
        }
    }

    // MARK: Wikidata

    /// Matches channels that TMDB did not (or could not) cover against Wikidata's keyless logos.
    /// Channels in a country without a Wikidata list are left alone, since a name without a
    /// country cannot be told from another country's namesake.
    private func matchWikidata(
        _ automatic: [LiveTVLogoRequest], tmdbEnabled: Bool,
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        let pending = automatic.filter { request in
            if tmdbEnabled, let match = store.match(for: request.identity), !Self.isNoMatch(match), !tmdbLogoIsSoft(request.identity) { return false }
            return LiveTVChannelKind.showLoopTitle(name: request.query.name, groups: request.query.groups) == nil
        }
        var byCountry: [String: [LiveTVLogoRequest]] = [:]
        for request in pending {
            guard let country = LiveTVTMDbLogoMatcher.country(for: request.query),
                  WikidataLogoDirectory.countryItems[country] != nil else { continue }
            byCountry[country, default: []].append(request)
        }
        var files = Set<String>()
        for country in byCountry.keys.sorted() {
            if Task.isCancelled { return }
            let entries = await wikidata.channels(country: country)
            guard !entries.isEmpty, let refreshedAt = await wikidata.refreshedAt(country: country) else { continue }
            let matcher = wikidataMatcher(country: country, entries: entries, refreshedAt: refreshedAt)
            var updates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
            var urls: [LiveTVChannelLogoKey: URL] = [:]
            for request in byCountry[country] ?? [] {
                // A "no match" is final until the list is downloaded again.
                if case .none(let date)? = store.wikidataMatch(for: request.identity), date >= refreshedAt { continue }
                if case .logo? = store.wikidataMatch(for: request.identity) { continue }
                if let entry = matcher.match(request.query, country: country) {
                    updates[request.identity] = .logo(qid: entry.qid, file: entry.file)
                    files.insert(entry.file)
                } else {
                    updates[request.identity] = .none(directoryDate: refreshedAt)
                }
            }
            store.recordWikidataMatches(updates)
            // What is drawn is the better of the TMDB and Wikidata logos, not necessarily Wikidata's.
            for request in byCountry[country] ?? [] {
                guard case .logo? = updates[request.identity], let url = storedLogoURL(for: request.identity) else { continue }
                urls[request.key] = url
            }
            if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
        }
        // Each matched file's licence is read once and kept with the list.
        for file in files.sorted() {
            if Task.isCancelled { return }
            _ = await wikidata.licence(forFile: file)
        }
    }

    private func wikidataMatcher(
        country: String, entries: [WikidataLogoEntry], refreshedAt: Date
    ) -> LiveTVWikidataLogoMatcher {
        if let cached = wikidataMatchers[country], cached.refreshedAt == refreshedAt { return cached.value }
        let value = LiveTVWikidataLogoMatcher(entries: entries)
        wikidataMatchers[country] = (refreshedAt, value)
        return value
    }

    private enum Outcome {
        case matched(id: Int, filePath: String)
        case matchedShow(id: Int, filePath: String)
        case unmatched
    }

    /// `nil` when TMDB could not answer, so nothing is stored and the channel is retried later.
    private func outcome(
        for request: LiveTVLogoRequest, matcher: LiveTVTMDbLogoMatcher, client: TMDbNetworkLogoClient
    ) async -> Outcome? {
        if let title = LiveTVChannelKind.showLoopTitle(name: request.query.name, groups: request.query.groups) {
            // A 24/7 single-show channel shows the show's title logo; a failed lookup is retried, not stored.
            do {
                guard let logo = try await client.showLogo(forTitle: title) else { return .unmatched }
                return .matchedShow(id: logo.showID, filePath: logo.filePath)
            } catch {
                return nil
            }
        }
        let candidates = matcher.candidates(for: request.query)
        guard !candidates.isEmpty else { return .unmatched }
        var confirmed: [LiveTVTMDbCandidate] = []
        var countries: [Int: String?] = [:]
        var paths: [Int: String] = [:]
        for candidate in candidates {
            guard let logo = try? await networkLogo(id: candidate.networkID, client: client) else {
                return nil
            }
            guard !logo.name.isEmpty,
                  LiveTVTMDbLogoMatcher.normalized(logo.name) == LiveTVTMDbLogoMatcher.normalized(candidate.networkName),
                  let path = logo.filePath else { continue }
            confirmed.append(candidate)
            countries[candidate.networkID] = logo.originCountry
            paths[candidate.networkID] = path
        }
        guard let selected = LiveTVTMDbLogoMatcher.select(
            from: confirmed, originCountries: countries,
            channelCountry: LiveTVTMDbLogoMatcher.country(for: request.query)
        ), let path = paths[selected.networkID] else { return .unmatched }
        return .matched(id: selected.networkID, filePath: path)
    }

    private func matcher(for networks: [TMDbNetworkEntry], refreshedAt: Date) -> LiveTVTMDbLogoMatcher {
        if let matcher, matcher.refreshedAt == refreshedAt { return matcher.value }
        let value = LiveTVTMDbLogoMatcher(networks: networks)
        matcher = (refreshedAt, value)
        return value
    }

    private func noteAccess(_ access: TMDbAccess) {
        if let lastAccess, lastAccess != access {
            Task { await breaker.reset() }
        }
        lastAccess = access
        store.noteAccess(enabled: access.isEnabled)
    }

    // MARK: Network details

    /// Details and chosen logo for a network, requested at most once and then stored.
    private func networkLogo(id: Int, client: TMDbNetworkLogoClient) async throws -> TMDbNetworkLogo {
        if let stored = store.network(id: id), !(stored.name.isEmpty && stored.filePath != nil) { return stored }
        if let running = inFlightNetworks[id], let result = try await running.value { return result }
        let task = Task<TMDbNetworkLogo?, Error> {
            try await client.logo(forNetworkID: id)
        }
        inFlightNetworks[id] = task
        defer { inFlightNetworks[id] = nil }
        let logo = try await task.value ?? TMDbNetworkLogo(networkID: id, name: "", originCountry: nil, filePath: nil)
        store.recordNetwork(logo)
        return logo
    }

    // MARK: Override sheet

    /// Networks whose name contains the query. Searching needs no TMDB key, only the
    /// stored list, and refreshes it first when it is older than 30 days.
    public func searchNetworks(_ query: String, limit: Int = 20) async -> [LiveTVLogoNetworkResult] {
        await directory.search(query, limit: limit).map(LiveTVLogoNetworkResult.init(entry:))
    }

    /// Name, country and logo for a network shown in search results. `nil` when TMDB
    /// access is off or the request fails.
    public func networkLogo(id: Int) async -> TMDbNetworkLogo? {
        let access = accessProvider()
        guard access.isEnabled else { return store.network(id: id) }
        let client = TMDbNetworkLogoClient(access: access, http: http, limiter: limiter, breaker: breaker)
        return try? await networkLogo(id: id, client: client)
    }

    /// Stores a TMDB network as the channel's logo. `nil` when TMDB cannot supply one.
    public func chooseNetwork(id: Int, for key: LiveTVChannelLogoKey) async -> URL? {
        guard let logo = await networkLogo(id: id), let url = logo.logoURL,
              store.setOverride(.tmdbNetwork(id), for: key) else { return nil }
        return url
    }

    /// Stores an image URL as the channel's logo. `nil` when the URL is not acceptable.
    public nonisolated func chooseURL(_ text: String, for key: LiveTVChannelLogoKey) -> URL? {
        guard let url = LiveTVChannelLogoStore.validatedURL(text),
              store.setOverride(.url(url), for: key) else { return nil }
        return url
    }

    /// Removes the override. Returns the automatic logo's URL, if one is stored.
    public nonisolated func resetOverride(for identity: LiveTVChannelLogoIdentity) -> URL? {
        store.setOverride(nil, for: identity.key)
        return storedLogoURL(for: identity)
    }
}

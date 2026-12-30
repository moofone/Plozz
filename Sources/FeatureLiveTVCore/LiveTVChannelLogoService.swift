import CoreModels
import Foundation
import os
import MetadataKit
#if canImport(OSLog)
import OSLog
#endif

/// A channel as the logo service sees it.
public struct LiveTVLogoRequest: Equatable, Sendable {
    public let identity: LiveTVChannelLogoIdentity
    public let query: LiveTVTMDbChannelQuery
    public var key: LiveTVChannelLogoKey { identity.key }
    /// Whether TMDB may be matched automatically. Overrides apply to every channel.
    public let matchesAutomatically: Bool
    // Part of request equality: a change in feed or language changes reuse eligibility.
    private var artworkEvidence: LiveTVArtworkIdentity.Evidence?
    var artworkIdentity: LiveTVArtworkIdentity? {
        artworkEvidence.flatMap { LiveTVArtworkIdentity(query: query, evidence: $0) }
    }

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
        if query == self.query, !identity.nameKey.hasPrefix("event:") {
            artworkEvidence = LiveTVArtworkIdentity.Evidence(channel)
        }
    }

    /// An event channel names no network and no league, only the service it streams on ("US| FLO VIP PPV"). Its logo is that
    /// service's, found by the normal resolver, so the query is the service's name in the channel's country. Events whose league is
    /// known keep their name: the league badge is looked up for them.
    static func broadcasterQuery(for query: LiveTVTMDbChannelQuery) -> LiveTVTMDbChannelQuery? {
        guard LiveTVChannelKind.isEvent(name: query.name, groups: query.groups),
              LiveTVEventLogo.numberedTag(name: query.name, groups: query.groups) == nil,
              LiveTVSportsEventParser.parse(query.name, groups: query.groups) == nil,
              let broadcaster = LiveTVSportsBroadcaster.broadcaster(name: query.name, groups: query.groups) else { return nil }
        return LiveTVTMDbChannelQuery(
            name: broadcaster.displayName, groups: [], country: LiveTVTMDbLogoMatcher.country(for: query)
        )
    }
}

/// Which source the logo seam answers from, per channel, for the DEBUG `logoSeam` summary.
struct LiveTVLogoSeamCounts: Equatable, Sendable {
    var override = 0
    var tmdb = 0
    var wikidata = 0
    var xmltv = 0
    var text = 0
    var tmdbAccess = false

    var line: String {
        "LIVE_TV event=logoSeam tmdbAccess=\(tmdbAccess) override=\(override) tmdb=\(tmdb) wikidata=\(wikidata) xmltv=\(xmltv) text=\(text)"
    }
}

/// The DEBUG `logoSeam` summary line. It goes straight to the unified log at notice level, public, so `log show` sees it;
/// `HandoffDiagnostics` is off in a default build and swallowed it.
enum LiveTVLogoSeamLog {
    nonisolated(unsafe) static var sink: (@Sendable (String) -> Void) = { line in
        #if canImport(OSLog)
        Logger(subsystem: "com.plozz.app", category: "livetv").notice("PLZXHAND \(line, privacy: .public)")
        #endif
    }
    static func emit(_ line: String) { sink(line) }
}

/// One network from a search in the Change Logo sheet.
public struct LiveTVLogoNetworkResult: Identifiable, Equatable, Sendable {
    public let entry: TMDbNetworkEntry
    public var id: Int { entry.id }
}

/// Picks and remembers the logo each Live TV channel is drawn with.
///
/// Precedence is the user's override, TMDB, Wikidata/Commons, a measured crisp XMLTV icon,
/// then the identified station's iptv-org logo. The playlist provider's own logo is never
/// drawn. With TMDB access disabled automatic TMDB matches are ignored; overrides still apply.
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
    private let measureGuideIcon: @Sendable (URL) async -> LiveTVLogoSize?
    /// Measured guide icons, kept for the session; `nil` records an icon that could not be measured.
    private var guideIconSizes: [URL: LiveTVLogoSize?] = [:]
    /// What the display seam may draw of the guide's XMLTV icons: measured sharp in the guide row, and not rejected as a placeholder.
    private nonisolated let guideIconState: GuideIconState

    private final class GuideIconState: @unchecked Sendable {
        private let lock = NSLock()
        private var crisp = Set<URL>()
        private var rejected = Set<URL>()
        /// Sizes measured in an earlier session: an icon known to be crisp is drawable before anything measures this session, so the
        /// sync-time artwork writer, which runs before Live TV is opened, draws it too.
        private let store: LiveTVChannelLogoStore
        init(store: LiveTVChannelLogoStore) { self.store = store }
        func record(_ sizes: [URL: LiveTVLogoSize]) {
            lock.withLock { for (url, size) in sizes where Self.isSharp(size) { crisp.insert(url) } }
        }
        func reject(_ urls: Set<URL>) { lock.withLock { rejected = urls } }
        func isDrawable(_ url: URL) -> Bool {
            let (known, isRejected) = lock.withLock { (crisp.contains(url), rejected.contains(url)) }
            if isRejected { return false }
            if known { return true }
            guard case let size?? = store.iconSize(for: url) else { return false }
            return Self.isSharp(size)
        }
        /// A guide icon is drawn when it is sharp in the guide row it is chosen for (``LiveTVLogoTarget/guide``): a channel with only
        /// its guide's icon shows that rather than its name, though the larger channel panel may draw it slightly soft.
        static func isSharp(_ size: LiveTVLogoSize) -> Bool { LiveTVLogoQuality.isCrisp(size, for: .guide) }
        var count: Int { lock.withLock { crisp.count } }
    }

    private let measureLogoColour: @Sendable (URL) async -> Bool?
    /// Which logo images are black/white/grey (`true`) or coloured (`false`), measured once per session.
    private nonisolated let colourState: ColourState

    private final class ColourState: @unchecked Sendable {
        private let store: LiveTVChannelLogoStore
        init(store: LiveTVChannelLogoStore) { self.store = store }
        /// Measured once per image URL, ever: the answer lives in the logo store (an in-memory read), so a relaunch measures nothing.
        func isMonochrome(_ url: URL) -> Bool? { store.isMonochrome(url) ?? nil }
        /// A failed measurement (network) is not kept: it is not tried again this session, and is tried again next one.
        func record(_ url: URL, _ value: Bool?) {
            guard let value else { lock.withLock { _ = failed.insert(url) }; return }
            store.recordMonochrome(value, for: url)
        }
        func wasAttempted(_ url: URL) -> Bool { store.isMonochrome(url) != nil || lock.withLock { failed.contains(url) } }
        private let lock = NSLock()
        private var failed = Set<URL>()
    }

    /// Logo images measured for colour per session; the first (priority-ordered) channels' logos are measured, the rest keep source order.
    static let maximumColourMeasurements = 150

    public init(
        store: LiveTVChannelLogoStore, directory: TMDbNetworkDirectory, wikidata: WikidataLogoDirectory,
        accessProvider: @escaping AccessProvider,
        http: MetadataDiscoveryHTTPClient = MetadataDiscoveryHTTPClient(),
        measureGuideIcon: @escaping @Sendable (URL) async -> LiveTVLogoSize? = { await LiveTVGuideIconMeasurer.measure($0) },
        measureLogoColour: @escaping @Sendable (URL) async -> Bool? = { await LiveTVLogoColourMeasurer.isMonochrome(at: $0) }
    ) {
        self.measureLogoColour = measureLogoColour
        self.colourState = ColourState(store: store)
        self.measureGuideIcon = measureGuideIcon
        self.guideIconState = GuideIconState(store: store)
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
        storedLogoCandidate(for: key, nameKey: nameKey, tmdbEnabled: tmdbEnabled)?.url
    }

    private nonisolated func storedLogoCandidate(
        for key: LiveTVChannelLogoKey, nameKey: @autoclosure () -> String?,
        legacyNameKey: @autoclosure () -> String? = nil, tmdbEnabled: Bool
    ) -> LiveTVLogoCandidate? {
        if let override = store.override(for: key) {
            switch override {
            case .url(let url): return LiveTVLogoCandidate(source: .override, url: url, size: nil)
            case .tmdbNetwork(let id):
                if let network = store.network(id: id), let url = network.logoURL {
                    registerNetworkLogo(url, network)
                    return LiveTVLogoCandidate(source: .override, url: url, size: nil)
                }
            }
        }
        guard let nameKey = nameKey() else { return nil }
        let legacy = store.needsNameKeyMigration ? legacyNameKey() : nil
        let match = tmdbEnabled ? store.match(for: key, nameKey: nameKey, legacyNameKey: legacy) : nil
        var candidates: [LiveTVLogoCandidate] = []
        if let match, let candidate = tmdbCandidate(for: match) { candidates.append(candidate) }
        if case .logo(_, let file)? = store.wikidataMatch(for: key, nameKey: nameKey, legacyNameKey: legacy),
           let url = WikidataLogoDirectory.imageURL(file: file) {
            candidates.append(LiveTVLogoCandidate(source: .wikidata, url: url, size: Self.isVectorFile(file) ? .vector : nil))
        }
        // A stored miss is common on the scrolling path. Only competing logos need ranking.
        guard candidates.count > 1 else { return candidates.first }
        var isNetwork = false
        if case .network? = match { isNetwork = true }
        return LiveTVLogoQuality.choose(candidates, tmdbIsNetworkMatch: isNetwork, isMonochrome: { colourState.isMonochrome($0) })
    }

    private nonisolated func tmdbCandidate(for key: LiveTVChannelLogoKey, nameKey: String?) -> LiveTVLogoCandidate? {
        guard let match = store.match(for: key, nameKey: nameKey) else { return nil }
        return tmdbCandidate(for: match)
    }

    private nonisolated func tmdbCandidate(for match: LiveTVChannelLogoMatch) -> LiveTVLogoCandidate? {
        switch match {
        case .network(let id, let path):
            guard let url = TMDbNetworkLogoClient.imageURL(filePath: path) else { return nil }
            let network = store.network(id: id)
            registerNetworkLogo(url, network)
            return LiveTVLogoCandidate(source: .tmdb, url: url, size: Self.rasterSize(network))
        case .show(_, let path):
            return TMDbNetworkLogoClient.imageURL(filePath: path).map { LiveTVLogoCandidate(source: .tmdb, url: $0, size: nil) }
        case .none: return nil
        }
    }

    /// Marks `url` as a network logo and lists the other files TMDB offers for the network, so the artwork never replaces it with the
    /// channel's name and may pick the variant that reads best per theme.
    private nonisolated func registerNetworkLogo(_ url: URL, _ network: TMDbNetworkLogo?) {
        let variants = network?.variantURLs ?? []
        let known = LiveTVNetworkLogoRegistry.shared.variants(for: url)
        if known == nil || known?.count != max(variants.count, 1) {
            LiveTVNetworkLogoRegistry.shared.register(defaultURL: url, variants: variants)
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

    /// A TMDB logo already measured black, white or grey, which a Wikidata logo of the same channel may beat by having colour.
    private nonisolated func tmdbLogoIsMonochrome(_ identity: LiveTVChannelLogoIdentity) -> Bool {
        guard let url = tmdbCandidate(for: identity.key, nameKey: identity.nameKey)?.url else { return false }
        return colourState.isMonochrome(url) == true
    }

    /// Prefers a colour logo over a black/white one. Measures the TMDB logos of `requests` (in order, at most
    /// ``maximumColourMeasurements`` images per session), matches Wikidata for channels whose TMDB logo is monochrome, measures
    /// those logos too, and publishes the URLs that changed.
    public func preferColourLogos(
        _ requests: [LiveTVLogoRequest], publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        let automatic = requests.filter { $0.matchesAutomatically && store.override(for: $0.key) == nil }
        guard !automatic.isEmpty, isTMDbEnabled else { return }
        let before = storedLogoURLs(for: automatic.map(\.identity))
        await measureColour(of: automatic.compactMap { tmdbCandidate(for: $0.key, nameKey: $0.identity.nameKey)?.url })
        let monochrome = automatic.filter { tmdbLogoIsMonochrome($0.identity) }
        guard !monochrome.isEmpty, !Task.isCancelled else { return }
        var lookup = LiveTVArtworkLookup<WikidataLogoEntry>()
        await matchWikidata(monochrome, tmdbEnabled: true, lookup: &lookup, publish: { _ in })
        await measureColour(of: monochrome.compactMap { request in
            guard case .logo(_, let file)? = store.wikidataMatch(for: request.identity) else { return nil }
            return WikidataLogoDirectory.imageURL(file: file)
        })
        guard !Task.isCancelled else { return }
        let changed = storedLogoURLs(for: automatic.map(\.identity)).filter { before[$0.key] != $0.value }
        if !changed.isEmpty { await publish(changed) }
    }

    private func measureColour(of urls: [URL]) async {
        var seen = Set<URL>()
        for url in urls where seen.insert(url).inserted && !colourState.wasAttempted(url) {
            if Task.isCancelled || colourMeasurements >= Self.maximumColourMeasurements { return }
            colourMeasurements += 1
            colourState.record(url, await measureLogoColour(url))
        }
    }

    private var colourMeasurements = 0

    /// The one answer to "what logo does Live TV draw for this channel": the user's override, else TMDB, Wikidata/Commons, then a crisp
    /// XMLTV guide icon (the user's extra guides), else `nil` (the channel's name is drawn as text). Plozz bundles no logos. The playlist
    /// provider's own logo is never drawn. A Plozz channel keeps its own artwork.
    public nonisolated func displayedLogoURL(for channel: LiveTVPrototypeChannel) -> URL? {
        displayedLogo(for: channel)?.url
    }

    /// What ``displayedLogoURL(for:)`` answers and which source it came from; `nil` draws the channel's name.
    nonisolated func displayedLogo(for channel: LiveTVPrototypeChannel) -> LiveTVLogoCandidate? {
        displayedLogo(for: channel, tmdbEnabled: isTMDbEnabled)
    }

    /// ``displayedLogoURL(for:)`` for a loop over many channels: the caller reads ``isTMDbEnabled`` once (it reads the Keychain), never per channel.
    public nonisolated func displayedLogoURL(for channel: LiveTVPrototypeChannel, tmdbEnabled: Bool) -> URL? {
        displayedLogo(for: channel, tmdbEnabled: tmdbEnabled)?.url
    }

    nonisolated func displayedLogo(for channel: LiveTVPrototypeChannel, tmdbEnabled: Bool) -> LiveTVLogoCandidate? {
        // A provider may reuse a row ID before the next matching pass. Check the same
        // name as pendingRequests; a manual choice is still keyed to the row alone.
        let key = LiveTVChannelLogoKey(channel: channel)
        let hasAutomatic = store.hasAutomaticLogo(for: key, tmdbEnabled: tmdbEnabled)
        if let stored = storedLogoCandidate(
            for: key,
            nameKey: hasAutomatic ? LiveTVChannelLogoIdentity.nameKey(for: channel) : nil,
            legacyNameKey: hasAutomatic ? LiveTVChannelLogoIdentity.legacyNameKey(for: channel) : nil,
            tmdbEnabled: tmdbEnabled
        ) {
            return stored
        }
        if channel.source == .plozz { return channel.logoURL.map { LiveTVLogoCandidate(source: .curated, url: $0, size: nil) } }
        if let icon = channel.guideLogoURL, guideIconState.isDrawable(icon) {
            return LiveTVLogoCandidate(source: .xmltv, url: icon, size: nil)
        }
        return nil
    }

    /// How many of `channels` draw a logo from each source, and how many draw their name. Own artwork of Plozz channels is not counted.
    nonisolated func logoSeamCounts(for channels: [LiveTVPrototypeChannel]) -> LiveTVLogoSeamCounts {
        var counts = LiveTVLogoSeamCounts()
        let enabled = isTMDbEnabled
        counts.tmdbAccess = enabled
        for channel in channels where channel.source != .plozz && !channel.isSectionMarker {
            let candidate = displayedLogo(for: channel, tmdbEnabled: enabled)
            switch candidate?.source {
            case .override?: counts.override += 1
            case .tmdb?: counts.tmdb += 1
            case .wikidata?: counts.wikidata += 1
            case .xmltv?: counts.xmltv += 1
            case .curated?, nil: counts.text += 1
            }
        }
        return counts
    }

    /// How many guide icons are measured crisp; it changes when a drawable icon appears.
    public nonisolated var drawableGuideIconCount: Int { guideIconState.count }

    /// Guide icons shared by several unrelated channels (flags, brand images); they are never drawn.
    public nonisolated func rejectGuideIcons(_ urls: Set<URL>) { guideIconState.reject(urls) }

    /// Guide icons downloaded at once while measuring; the first ones in `urls` (visible channels) are measured first.
    static let guideIconMeasureWidth = 6
    /// Measured icons between two `progress` reports, so drawable icons appear while a large lineup is still measuring.
    static let guideIconBatchSize = 24

    /// The pixel size of each guide icon, downloading each one once per session, in order, until cancelled.
    /// An icon that cannot be measured is left out, so it is never drawn.
    /// A size is measured once per icon URL, ever: the answer is kept in the logo store, so a relaunch measures nothing.
    /// Known sizes become drawable at once; the rest are measured a few at a time, and each batch is recorded and reported through
    /// `progress` as it finishes, never only after the whole lineup.
    public func guideIconSizes(
        for urls: [URL], progress: @Sendable () async -> Void = {}
    ) async -> [URL: LiveTVLogoSize] {
        var sizes: [URL: LiveTVLogoSize] = [:]
        var unknown: [URL] = []
        for url in urls {
            // Outer nil: never measured. `.some(nil)`: measured, and could not be measured.
            var cached: LiveTVLogoSize?? = guideIconSizes[url]
            if cached == nil { cached = store.iconSize(for: url) }
            if let known = cached {
                guideIconSizes[url] = .some(known)
                if let size = known { sizes[url] = size }
            } else {
                unknown.append(url)
            }
        }
        guideIconState.record(sizes)
        if !sizes.isEmpty { await progress() }
        let measure = measureGuideIcon
        var start = 0
        while start < unknown.count, !Task.isCancelled {
            let batch = Array(unknown[start..<min(start + Self.guideIconBatchSize, unknown.count)])
            start += batch.count
            var measured: [URL: LiveTVLogoSize?] = [:]
            await withTaskGroup(of: (URL, LiveTVLogoSize?).self) { group in
                var next = 0
                func add() {
                    let url = batch[next]
                    next += 1
                    group.addTask { (url, await measure(url)) }
                }
                while next < min(Self.guideIconMeasureWidth, batch.count) { add() }
                while let (url, size) = await group.next() {
                    measured[url] = .some(size)
                    if next < batch.count, !Task.isCancelled { add() }
                }
            }
            if Task.isCancelled { break }
            var batchSizes: [URL: LiveTVLogoSize] = [:]
            for (url, size) in measured {
                guideIconSizes[url] = .some(size)
                if let size { batchSizes[url] = size; sizes[url] = size }
            }
            store.recordIconSizes(measured)
            guideIconState.record(batchSizes)
            if !batchSizes.isEmpty { await progress() }
        }
        return sizes
    }

    // MARK: Regional logo counts

    /// How many times the saved regional counts were read back and how many were computed and saved (tests, diagnostics).
    public nonisolated var regionalCountStats: (loaded: Int, saved: Int) { regionalStats.withLock { $0 } }
    private nonisolated let regionalStats = OSAllocatedUnfairLock(initialState: (loaded: 0, saved: 0))

    private struct RegionalCountsFile: Codable {
        var inputKey: UInt64
        var urls: [String]
        var counts: [Int]
    }

    /// The regional counts last saved for exactly these inputs, or `nil`. Only counts of two or more are kept: nothing else is read.
    public nonisolated func storedRegionalLogoCounts(inputKey: UInt64) -> [URL: Int]? {
        let url = store.sidecarURL(named: "regional-logo-counts.json")
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(RegionalCountsFile.self, from: data),
              file.inputKey == inputKey, file.urls.count == file.counts.count else { return nil }
        var counts: [URL: Int] = [:]
        for (text, count) in zip(file.urls, file.counts) { if let key = URL(string: text) { counts[key] = count } }
        regionalStats.withLock { $0.loaded += 1 }
        return counts
    }

    public nonisolated func saveRegionalLogoCounts(_ counts: [URL: Int], inputKey: UInt64) {
        let ordered = counts.sorted { $0.key.absoluteString < $1.key.absoluteString }
        let file = RegionalCountsFile(inputKey: inputKey, urls: ordered.map(\.key.absoluteString), counts: ordered.map(\.value))
        guard let data = try? JSONEncoder().encode(file) else { return }
        let url = store.sidecarURL(named: "regional-logo-counts.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: url, options: .atomic)) != nil { regionalStats.withLock { $0.saved += 1 } }
    }

    // MARK: What needs matching

    /// The channels whose matching inputs have no stored result: a new channel, a renamed one (its identity's name changed) or one
    /// whose last attempt was cleared by a refreshed TMDB catalogue. Matching is never repeated for the others, so a lineup that
    /// has not changed, and every launch, filter change, focus change or remote iCloud change, costs no matching at all. Reads the
    /// store only (no network, no parsing beyond the identities already derived), in the order given.
    private nonisolated func legacyNameKey(for request: LiveTVLogoRequest) -> String? {
        guard store.needsNameKeyMigration, !request.identity.nameKey.hasPrefix("event:") else { return nil }
        return LiveTVTMDbLogoMatcher.normalized(LiveTVTMDbLogoMatcher.primaryKey(request.query.name))
    }

    public nonisolated func pendingRequests(_ requests: [LiveTVLogoRequest]) -> [LiveTVLogoRequest] {
        let tmdbEnabled = isTMDbEnabled
        let migrate = store.needsNameKeyMigration
        return requests.filter { request in
            guard request.matchesAutomatically, !store.hasOverride(request.key) else { return false }
            let legacy = migrate ? legacyNameKey(for: request) : nil
            let match = store.match(for: request.key, nameKey: request.identity.nameKey, legacyNameKey: legacy)
            if tmdbEnabled, match == nil { return true }
            if tmdbEnabled, let match, !Self.isNoMatch(match) { return false }
            let wikidataMatch = store.wikidataMatch(for: request.key, nameKey: request.identity.nameKey, legacyNameKey: legacy)
            if case .logo? = wikidataMatch { return false }
            // A league badge is stored once the league's list answers; until then the event is asked again.
            if Self.eventLeague(of: request.identity) != nil { return true }
            if wikidataMatch == nil {
                return Self.hasWikidataList(request.query) || Self.hasCuratedWikidata(request.query)
            }
            return false
        }
    }

    private nonisolated static func eventLeague(of identity: LiveTVChannelLogoIdentity) -> LiveTVSportsLeague? {
        guard identity.nameKey.hasPrefix("event:") else { return nil }
        return LiveTVSportsLeague(rawValue: String(identity.nameKey.dropFirst("event:".count)))
    }

    private nonisolated static func hasWikidataList(_ query: LiveTVTMDbChannelQuery) -> Bool {
        LiveTVChannelKind.showLoopTitle(name: query.name, groups: query.groups) == nil
            && LiveTVTMDbLogoMatcher.country(for: query).map { WikidataLogoDirectory.countryItems[$0] != nil } == true
    }

    private nonisolated static func hasCuratedWikidata(_ query: LiveTVTMDbChannelQuery) -> Bool {
        guard LiveTVChannelKind.showLoopTitle(name: query.name, groups: query.groups) == nil else { return false }
        let country = LiveTVTMDbLogoMatcher.country(for: query)
        return LiveTVTMDbLogoMatcher.curatedWikidataQID(for: query, country: country) != nil
    }

    /// Lineup maintenance after a complete lineup fetch (see ``LiveTVChannelLogoStore/noteCompleteLineup(channelIDsBySource:iconURLs:)``).
    @discardableResult
    public nonisolated func noteCompleteLineup(channelIDsBySource: [String: Set<String>], iconURLs: Set<URL>) -> Int {
        store.noteCompleteLineup(channelIDsBySource: channelIDsBySource, iconURLs: iconURLs)
    }

    // MARK: Automatic matching

    /// Publishes stored choices at once, then matches the remaining channels in batches.
    /// `publish` receives only URLs that changed. Stops promptly when the task is cancelled.
    public func resolve(
        _ requests: [LiveTVLogoRequest],
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        guard !requests.isEmpty, !Task.isCancelled else { return }
        let published: [LiveTVChannelLogoKey: URL]
        if store.needsNameKeyMigration {
            let enabled = isTMDbEnabled
            var urls: [LiveTVChannelLogoKey: URL] = [:]
            for request in requests {
                if let url = storedLogoCandidate(
                    for: request.key, nameKey: request.identity.nameKey,
                    legacyNameKey: legacyNameKey(for: request), tmdbEnabled: enabled
                )?.url {
                    urls[request.key] = url
                }
            }
            published = urls
        } else {
            published = storedLogoURLs(for: requests.map(\.identity))
        }
        if !published.isEmpty { await publish(published) }
        let access = accessProvider()
        noteAccess(access)
        guard !Task.isCancelled else { return }
        let automatic = requests.filter { $0.matchesAutomatically && store.override(for: $0.key) == nil }
        guard !automatic.isEmpty else { return }
        // The requests arrive in priority order (visible channels first). Pre-fetch all distinct curated & league QIDs
        // in one batched Wikidata call so per-chunk matching resolves from cache in milliseconds instead of 60+ SPARQL calls.
        var prefetchedQIDs = Set<String>()
        for request in automatic {
            if case .logo? = store.wikidataMatch(for: request.identity) { continue }
            if LiveTVChannelKind.showLoopTitle(name: request.query.name, groups: request.query.groups) == nil {
                let country = LiveTVTMDbLogoMatcher.country(for: request.query)
                if let qid = LiveTVTMDbLogoMatcher.curatedWikidataQID(for: request.query, country: country) {
                    prefetchedQIDs.insert(qid)
                }
            }
            if let league = Self.sportsLeagueBadge(for: request.query) {
                prefetchedQIDs.insert(league.wikidataItem)
            }
        }
        if !prefetchedQIDs.isEmpty, !Task.isCancelled {
            _ = await wikidata.items(Array(prefetchedQIDs))
        }
        // Keep these per invocation: the actor may interleave different lineups at any await.
        var tmdbLookup = LiveTVArtworkLookup<Outcome>()
        var wikiLookup = LiveTVArtworkLookup<WikidataLogoEntry>()
        var matchedFiles = Set<String>()
        var index = 0
        while index < automatic.count, !Task.isCancelled {
            let chunk = Array(automatic[index..<min(index + Self.batchSize, automatic.count)])
            index += Self.batchSize
            var deferredForeign: [DeferredForeignMatch] = []
            if access.isEnabled {
                deferredForeign = await matchTMDb(chunk, access: access, lookup: &tmdbLookup, publish: publish)
            }
            guard !Task.isCancelled else { return }
            let wdFiles = await matchWikidata(chunk, tmdbEnabled: access.isEnabled, lookup: &wikiLookup, publish: publish)
            matchedFiles.formUnion(wdFiles)
            guard !Task.isCancelled else { return }
            // Foreign-origin exact TMDB is only a fallback after domestic TMDB and domestic Wikidata both miss.
            if access.isEnabled, !deferredForeign.isEmpty {
                await resolveDeferredForeign(deferredForeign, publish: publish)
            }
            guard !Task.isCancelled else { return }
            let leagueFiles = await matchSportsLeagues(chunk, tmdbEnabled: access.isEnabled, publish: publish)
            matchedFiles.formUnion(leagueFiles)
        }
        if !matchedFiles.isEmpty, !Task.isCancelled {
            await wikidata.prefetchLicences(forFiles: Array(matchedFiles))
        }
    }

    private struct DeferredForeignMatch {
        let request: LiveTVLogoRequest
        let networkID: Int
        let filePath: String
        let directoryDate: Date
    }

    /// Commits deferred foreign-origin exact TMDB matches only when domestic Wikidata did not match a logo.
    private func resolveDeferredForeign(
        _ deferred: [DeferredForeignMatch],
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        var matches: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch] = [:]
        var urls: [LiveTVChannelLogoKey: URL] = [:]
        for item in deferred {
            if case .logo? = store.wikidataMatch(for: item.request.identity) {
                matches[item.request.identity] = .none(directoryDate: item.directoryDate)
            } else {
                matches[item.request.identity] = .network(id: item.networkID, filePath: item.filePath)
                if let url = TMDbNetworkLogoClient.imageURL(filePath: item.filePath) {
                    urls[item.request.key] = url
                }
            }
        }
        store.recordMatches(matches)
        if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
    }

    /// A league-tagged event channel with no better logo gets its league's Wikidata badge. Nothing is
    /// stored when the lookup fails, so the glyph shows and the next run tries again.
    private func matchSportsLeagues(
        _ automatic: [LiveTVLogoRequest], tmdbEnabled: Bool,
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async -> Set<String> {
        var byLeague: [LiveTVSportsLeague: [LiveTVLogoRequest]] = [:]
        var updates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
        var urls: [LiveTVChannelLogoKey: URL] = [:]
        for request in automatic {
            if tmdbEnabled, let match = store.match(for: request.identity), !Self.isNoMatch(match) { continue }
            if case .logo? = store.wikidataMatch(for: request.identity) { continue }
            if let tag = LiveTVEventLogo.numberedTag(name: request.query.name, groups: request.query.groups),
               let url = WikidataLogoDirectory.imageURL(file: tag.file) {
                updates[request.identity] = .logo(qid: tag.qid, file: tag.file)
                urls[request.key] = url
                continue
            }
            guard let league = Self.sportsLeagueBadge(for: request.query) else { continue }
            byLeague[league, default: []].append(request)
        }
        guard !byLeague.isEmpty || !updates.isEmpty else { return [] }
        let entries = byLeague.isEmpty ? [] : await wikidata.items(byLeague.keys.map(\.wikidataItem))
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
        return Set(updates.values.compactMap { if case .logo(_, let f) = $0 { f } else { nil } })
    }

    /// Returns the league badge for an actual sports event slot, or for a channel whose cleaned name (after removing
    /// any distributor prefix such as `PRIME`) is literally the bare league name (e.g. `"US: PRIME MLB"` -> `.mlb`).
    /// Team PPV rows (`"NBA: ATLANTA HAWKS"`) and named networks (`"NBA: NBA TV HD"`) never match a bare league badge.
    private static func sportsLeagueBadge(for query: LiveTVTMDbChannelQuery) -> LiveTVSportsLeague? {
        if LiveTVChannelKind.isEvent(name: query.name, groups: query.groups) {
            return LiveTVSportsEventParser.parse(query.name, groups: query.groups)?.league
        }
        let alternate = LiveTVTMDbLogoMatcher.alternateKey(query.name)
        let bare = LiveTVTMDbLogoMatcher.removingCarrier(alternate) ?? alternate
        return LiveTVSportsLeague.league(forTag: bare)
    }

    private static func isNoMatch(_ match: LiveTVChannelLogoMatch) -> Bool {
        if case .none = match { return true }
        return false
    }

    private func matchTMDb(
        _ automatic: [LiveTVLogoRequest], access: TMDbAccess, lookup: inout LiveTVArtworkLookup<Outcome>,
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async -> [DeferredForeignMatch] {
        let client = TMDbNetworkLogoClient(access: access, http: http, limiter: limiter, breaker: breaker)
        // A refreshed network list is a reason to try unmatched channels again.
        if await directory.refreshIfNeeded() == .refreshed { store.clearNegativeMatches() }
        let networks = await directory.networks()
        guard !networks.isEmpty, let refreshedAt = await directory.refreshedAt() else { return [] }
        let matcher = self.matcher(for: networks, refreshedAt: refreshedAt)
        let stillPending = automatic.filter { store.match(for: $0.identity) == nil }
        var deferred: [DeferredForeignMatch] = []

        var index = 0
        while index < stillPending.count, !Task.isCancelled {
            let batch = stillPending[index..<min(index + Self.batchSize, stillPending.count)]
            index += Self.batchSize
            var matches: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch] = [:]
            var urls: [LiveTVChannelLogoKey: URL] = [:]
            for request in batch {
                if Task.isCancelled { break }
                guard let outcome = await outcome(for: request, matcher: matcher, client: client,
                                                  date: refreshedAt, lookup: &lookup) else { continue }
                switch outcome {
                case .matched(let id, let path):
                    matches[request.identity] = .network(id: id, filePath: path)
                    if let url = TMDbNetworkLogoClient.imageURL(filePath: path) { urls[request.key] = url }
                case .matchedShow(let id, let path):
                    matches[request.identity] = .show(id: id, filePath: path)
                    if let url = TMDbNetworkLogoClient.imageURL(filePath: path) { urls[request.key] = url }
                case .deferredForeign(let id, let path):
                    if case .logo? = store.wikidataMatch(for: request.identity) {
                        matches[request.identity] = .none(directoryDate: refreshedAt)
                    } else {
                        deferred.append(DeferredForeignMatch(
                            request: request, networkID: id, filePath: path, directoryDate: refreshedAt
                        ))
                    }
                case .unmatched:
                    matches[request.identity] = .none(directoryDate: refreshedAt)
                }
            }
            store.recordMatches(matches)
            if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
        }
        return deferred
    }

    // MARK: Wikidata

    /// Matches channels that TMDB did not (or could not) cover against Wikidata's keyless logos.
    /// Channels in a country without a Wikidata list are left alone, since a name without a
    /// country cannot be told from another country's namesake.
    private func matchWikidata(
        _ automatic: [LiveTVLogoRequest], tmdbEnabled: Bool, lookup: inout LiveTVArtworkLookup<WikidataLogoEntry>,
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async -> Set<String> {
        let pending = automatic.filter { request in
            if tmdbEnabled, let match = store.match(for: request.identity), !Self.isNoMatch(match), !tmdbLogoIsSoft(request.identity), !tmdbLogoIsMonochrome(request.identity) { return false }
            return LiveTVChannelKind.showLoopTitle(name: request.query.name, groups: request.query.groups) == nil
        }
        var byCountry: [String: [LiveTVLogoRequest]] = [:]
        var exactCurated: [(request: LiveTVLogoRequest, qid: String)] = []
        var descriptorCurated: [LiveTVChannelLogoIdentity: (request: LiveTVLogoRequest, qid: String)] = [:]
        for request in pending {
            let country = LiveTVTMDbLogoMatcher.country(for: request.query)
            if let qid = LiveTVTMDbLogoMatcher.exactCuratedWikidataQID(for: request.query, country: country) {
                exactCurated.append((request, qid))
            } else if let qid = LiveTVTMDbLogoMatcher.descriptorCuratedWikidataQID(for: request.query, country: country) {
                descriptorCurated[request.identity] = (request, qid)
            }
            guard let country, WikidataLogoDirectory.countryItems[country] != nil else { continue }
            byCountry[country, default: []].append(request)
        }
        var files = Set<String>()
        // 1. Exact curated Wikidata QIDs (`descriptors: false`) run before country lists.
        let unresolvedExact = exactCurated.filter { pair in
            if case .logo? = store.wikidataMatch(for: pair.request.identity) { return false }
            return true
        }
        if !unresolvedExact.isEmpty, !Task.isCancelled {
            let entries = await wikidata.items(unresolvedExact.map(\.qid))
            let byQID = Dictionary(uniqueKeysWithValues: entries.map { ($0.qid, $0) })
            var curatedUpdates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
            var curatedURLs: [LiveTVChannelLogoKey: URL] = [:]
            for pair in unresolvedExact {
                guard let entry = byQID[pair.qid] else { continue }
                curatedUpdates[pair.request.identity] = .logo(qid: entry.qid, file: entry.file)
                files.insert(entry.file)
            }
            if !curatedUpdates.isEmpty {
                store.recordWikidataMatches(curatedUpdates)
                for pair in unresolvedExact {
                    guard case .logo? = curatedUpdates[pair.request.identity], let url = storedLogoURL(for: pair.request.identity) else { continue }
                    curatedURLs[pair.request.key] = url
                }
                if !curatedURLs.isEmpty, !Task.isCancelled { await publish(curatedURLs) }
            }
        }
        // 2. Match remaining channels against their country's Wikidata list (with CA -> US cross-border fallback for shared US networks),
        // deferring `.none` for channels that have a descriptor curated fallback (`descriptors: true`) so specific sub-channels win first.
        var usFallbackMatcher: LiveTVWikidataLogoMatcher?
        var deferredNone: [LiveTVChannelLogoIdentity: Date] = [:]
        for country in byCountry.keys.sorted() {
            if Task.isCancelled { return files }
            let entries = await wikidata.channels(country: country)
            guard !entries.isEmpty, let refreshedAt = await wikidata.refreshedAt(country: country) else { continue }
            let matcher = wikidataMatcher(country: country, entries: entries, refreshedAt: refreshedAt)
            if country == "CA", usFallbackMatcher == nil {
                let usEntries = await wikidata.channels(country: "US")
                if !usEntries.isEmpty, let usRefreshedAt = await wikidata.refreshedAt(country: "US") {
                    usFallbackMatcher = wikidataMatcher(country: "US", entries: usEntries, refreshedAt: usRefreshedAt)
                }
            }
            var updates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
            var urls: [LiveTVChannelLogoKey: URL] = [:]
            for request in byCountry[country] ?? [] {
                // A "no match" is final until the list is downloaded again.
                if case .none(let date)? = store.wikidataMatch(for: request.identity), LiveTVChannelLogoStore.isSameInstant(date, orLater: refreshedAt) { continue }
                if case .logo? = store.wikidataMatch(for: request.identity) { continue }
                if let entry = matcher.match(request, country: country, date: refreshedAt, lookup: &lookup) {
                    updates[request.identity] = .logo(qid: entry.qid, file: entry.file)
                    files.insert(entry.file)
                } else if country == "CA", let usFallbackMatcher,
                          let entry = usFallbackMatcher.match(request.query, country: "US"),
                          LiveTVTMDbLogoMatcher.isCrossBorderNetwork(entry.label),
                          Self.crossBorderMatchesPrimaryLabel(queryName: request.query.name, entryLabel: entry.label) {
                    updates[request.identity] = .logo(qid: entry.qid, file: entry.file)
                    files.insert(entry.file)
                } else if descriptorCurated[request.identity] != nil {
                    deferredNone[request.identity] = refreshedAt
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
        // 3. Descriptor curated Wikidata fallbacks (`descriptors: true`) run only for channels left unmatched by country lists.
        let unresolvedDescriptor = descriptorCurated.values.filter { pair in
            if case .logo? = store.wikidataMatch(for: pair.request.identity) { return false }
            return true
        }
        if !unresolvedDescriptor.isEmpty, !Task.isCancelled {
            let entries = await wikidata.items(unresolvedDescriptor.map(\.qid))
            let byQID = Dictionary(uniqueKeysWithValues: entries.map { ($0.qid, $0) })
            var fallbackUpdates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
            var fallbackURLs: [LiveTVChannelLogoKey: URL] = [:]
            for pair in unresolvedDescriptor {
                if let entry = byQID[pair.qid] {
                    fallbackUpdates[pair.request.identity] = .logo(qid: entry.qid, file: entry.file)
                    files.insert(entry.file)
                } else if let refreshedAt = deferredNone[pair.request.identity] {
                    fallbackUpdates[pair.request.identity] = .none(directoryDate: refreshedAt)
                }
            }
            if !fallbackUpdates.isEmpty {
                store.recordWikidataMatches(fallbackUpdates)
                for pair in unresolvedDescriptor {
                    guard case .logo? = fallbackUpdates[pair.request.identity], let url = storedLogoURL(for: pair.request.identity) else { continue }
                    fallbackURLs[pair.request.key] = url
                }
                if !fallbackURLs.isEmpty, !Task.isCancelled { await publish(fallbackURLs) }
            }
        }
        return files
    }

    /// Prevents short US aliases (`"Max"` on Cinemax) from hijacking distinct Canadian channels (`CA: MAX` in Quebec)
    /// during CA -> US cross-border fallback.
    private static func crossBorderMatchesPrimaryLabel(queryName: String, entryLabel: String) -> Bool {
        let queryKey = LiveTVTMDbLogoMatcher.collapsedKey(LiveTVTMDbLogoMatcher.alternateKey(queryName))
        let labelKey = LiveTVTMDbLogoMatcher.collapsedKey(entryLabel)
        guard !queryKey.isEmpty, !labelKey.isEmpty else { return false }
        return queryKey == labelKey || queryKey.hasPrefix(labelKey) || labelKey.hasPrefix(queryKey)
    }

    private func wikidataMatcher(
        country: String, entries: [WikidataLogoEntry], refreshedAt: Date
    ) -> LiveTVWikidataLogoMatcher {
        if let cached = wikidataMatchers[country], cached.refreshedAt == refreshedAt,
           cached.value.entries == entries { return cached.value }
        let value = LiveTVWikidataLogoMatcher(entries: entries)
        wikidataMatchers[country] = (refreshedAt, value)
        return value
    }

    private enum Outcome {
        case matched(id: Int, filePath: String)
        case matchedShow(id: Int, filePath: String)
        case deferredForeign(id: Int, filePath: String)
        case unmatched
    }

    /// `nil` when TMDB could not answer, so nothing is stored and the channel is retried later.
    private func outcome(
        for request: LiveTVLogoRequest, matcher: LiveTVTMDbLogoMatcher, client: TMDbNetworkLogoClient,
        date: Date, lookup: inout LiveTVArtworkLookup<Outcome>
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
        let key = request.artworkIdentity
        if let hit = lookup.result(for: key, date: date, candidates: candidates) { return hit }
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
        let channelCountry = LiveTVTMDbLogoMatcher.country(for: request.query)
        let result: Outcome
        if let selected = LiveTVTMDbLogoMatcher.select(
            from: confirmed, originCountries: countries,
            channelCountry: channelCountry, allowForeignExact: false
        ), let path = paths[selected.networkID] {
            result = .matched(id: selected.networkID, filePath: path)
        } else if let foreign = LiveTVTMDbLogoMatcher.select(
            from: confirmed, originCountries: countries,
            channelCountry: channelCountry, allowForeignExact: true
        ), let path = paths[foreign.networkID] {
            result = .deferredForeign(id: foreign.networkID, filePath: path)
        } else {
            return .unmatched
        }
        lookup.record(result, for: key, date: date, candidates: candidates)
        return result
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
        if let stored = store.network(id: id), !(stored.name.isEmpty && stored.filePath != nil),
           !(stored.filePath != nil && stored.variantPaths == nil) { return stored }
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

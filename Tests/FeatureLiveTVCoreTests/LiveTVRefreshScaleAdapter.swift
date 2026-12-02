import CoreModels
import CryptoKit
import Foundation
import MetadataKit
@testable import FeatureLiveTVCore

// Baseline (before-arm) adapter for the HIGH_CPU 1916 scale probe (CPU-06 item 2).
//
// It drives this tree's old public production paths: a real `LiveTVPrototypeModel` with a real profile preference store and the
// real logo store/service, and a real `LiveTVPrototypeImportModel` whose `reload(into:)` runs the whole import, publication,
// stable-number adoption, guide publication, last-seen restore/save and logo resolution. Only the three edges are fixtures: the
// playlist/guide loader, the server provider and the HTTP/directory transports. Nothing here builds catalog output, numbers or
// guide rows by hand, and every figure it reports is read from the model, the stores or a counter on one of those edges.
//
// What it cannot observe is reported as not observable, never as zero: the tail of the model's detached logo task (sports crests)
// and the work-tree completion proof need the measurement-only overlays (MB/MP). Until those exist `barrier.workTreeProof` stays
// false and the probe rejects the sample, as CPU-06 item 3 requires.

/// Floors the browsing assertions use. They are derived from the frozen fixture, never from production output.
struct ScaleBrowseFloors: Sendable {
    var regionalShared = 0
    var british = 0
}

final class ScaleBrowseFloorBox: @unchecked Sendable {
    static let shared = ScaleBrowseFloorBox()
    private let lock = NSLock()
    private var floors = ScaleBrowseFloors()
    var value: ScaleBrowseFloors {
        get { lock.withLock { floors } }
        set { lock.withLock { floors = newValue } }
    }
}

extension ScaleExpectations {
    /// Visible, non-event channels whose name carries the regional broadcaster used by the browse query.
    var regionalSharedCount: Int { ScaleBrowseFloorBox.shared.value.regionalShared }
    /// Visible channels the fixture tags as country `GB`.
    var britishCount: Int { ScaleBrowseFloorBox.shared.value.british }
}

private enum ScaleOfflineError: Error { case noNetwork }

private final class ScaleTransportCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ScaleTransportEvidence()
    func add(_ update: (inout ScaleTransportEvidence) -> Void) { lock.withLock { update(&value) } }
    var snapshot: ScaleTransportEvidence { lock.withLock { value } }
}

@MainActor
private final class ScaleLatch {
    var isSet = false
}

// MARK: Edges (fixtures at the provider boundary only)

/// Deterministic playlist/guide loader. It returns the fixture's raw rows; production scopes IDs, publishes and numbers them.
private final class ScaleSourceLoader: LiveTVSourceLoading, @unchecked Sendable {
    private let lock = NSLock()
    private var revision = 0
    private var failingGuideURLs: Set<URL> = []
    private let rows: [Int: [String: [LiveTVPrototypeChannel]]]
    private let playlistSourceByURL: [URL: String]
    private let guidedGuideIDs: Set<String>
    private let clock: Date
    private let counters: ScaleTransportCounters

    init(fixture: FixtureManifest, counters: ScaleTransportCounters) {
        rows = fixture.playlistRows
        playlistSourceByURL = Dictionary(uniqueKeysWithValues: fixture.playlistSources.compactMap { source in
            source.playlistURL.map { ($0, source.id) }
        })
        guidedGuideIDs = Set(fixture.channels.filter(\.hasGuide).compactMap(\.guideID))
        clock = fixture.clock
        self.counters = counters
    }

    func configure(revision: Int, failingGuideURLs: Set<URL>) {
        lock.withLock {
            self.revision = revision
            self.failingGuideURLs = failingGuideURLs
        }
    }

    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        counters.add { $0.playlistLoads += 1 }
        let revision = lock.withLock { self.revision }
        guard let sourceID = playlistSourceByURL[url], let channels = rows[revision]?[sourceID] else {
            throw LiveTVSourceImportError.invalidPlaylist
        }
        return LiveTVPlaylistImport(channels: channels, entryCount: channels.count, skippedEntryCount: 0)
    }

    func loadGuide(from url: URL, channels: [LiveTVPrototypeChannel], now: Date) async throws -> LiveTVGuideImport {
        counters.add { $0.guideLoads += 1 }
        if lock.withLock({ failingGuideURLs.contains(url) }) { throw LiveTVSourceImportError.invalidGuide }
        var programs: [LiveTVPrototypeProgram] = []
        var matches: [String: LiveTVGuideMatch] = [:]
        var guideChannels: [String: [String]] = [:]
        for channel in channels {
            guard let guideID = channel.guideID, guidedGuideIDs.contains(guideID) else { continue }
            matches[channel.id] = LiveTVGuideMatch(guideChannelID: guideID, method: .exactID)
            guideChannels[guideID] = [channel.guideName ?? channel.name]
            for index in 0..<LiveTVRefreshScaleFixture.programmesPerGuidedChannel {
                let start = clock.addingTimeInterval(Double(index) * 3_600 - 1_800)
                programs.append(LiveTVPrototypeProgram(
                    id: "\(guideID)-\(index)", channelID: channel.id, title: "Programme \(guideID) \(index)",
                    subtitle: "", start: start, end: start.addingTimeInterval(3_600)))
            }
        }
        return LiveTVGuideImport(
            programs: programs, matchedChannelCount: matches.count, guideChannelCount: guideChannels.count,
            programCount: programs.count, coverageStart: clock.addingTimeInterval(-1_800),
            coverageEnd: clock.addingTimeInterval(Double(LiveTVRefreshScaleFixture.programmesPerGuidedChannel) * 3_600 - 1_800),
            matches: matches, guideChannels: guideChannels)
    }
}

/// Deterministic server provider: the fixture's server rows and guide, with every read counted.
private final class ScaleServerProvider: ServerLiveTVProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var revision = 0
    private let rows: [Int: [ServerLiveTVChannel]]
    private let guidedLocalIDs: Set<String>
    private let clock: Date
    private let counters: ScaleTransportCounters

    init(fixture: FixtureManifest, counters: ScaleTransportCounters) {
        rows = fixture.serverRows
        guidedLocalIDs = fixture.guidedLocalIDs[fixture.serverSource.id] ?? []
        clock = fixture.clock
        self.counters = counters
    }

    func configure(revision: Int) { lock.withLock { self.revision = revision } }
    private var currentRows: [ServerLiveTVChannel] { lock.withLock { rows[revision] ?? [] } }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        counters.add { $0.serverAvailabilityReads += 1 }
        return ServerLiveTVAvailability(status: .available, channelCount: currentRows.count, supportsGuide: true)
    }

    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability {
        try await liveTVAvailability()
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        counters.add { $0.serverChannelReads += 1 }
        return currentRows
    }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        counters.add { $0.serverGuideReads += 1 }
        var programmes: [ServerLiveTVProgramme] = []
        for id in channelIDs where guidedLocalIDs.contains(id) {
            for index in 0..<LiveTVRefreshScaleFixture.programmesPerGuidedChannel {
                let start = clock.addingTimeInterval(Double(index) * 3_600 - 1_800)
                programmes.append(ServerLiveTVProgramme(
                    id: "\(id)-\(index)", channelID: id, title: "Programme \(id) \(index)",
                    startDate: start, endDate: start.addingTimeInterval(3_600)))
            }
        }
        return programmes
    }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.invalidChannel
    }
}

/// The profile's preference record, file backed and counting every save.
private final class ScalePreferencesStore: LiveTVPreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL
    private var saved = 0
    var saveCount: Int { lock.withLock { saved } }

    init(fileURL: URL) { self.fileURL = fileURL }

    func load() throws -> LiveTVPreferences {
        try lock.withLock { try JSONDecoder().decode(LiveTVPreferences.self, from: Data(contentsOf: fileURL)) }
    }

    func save(_ preferences: LiveTVPreferences) throws {
        try lock.withLock {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(preferences).write(to: fileURL, options: .atomic)
            saved += 1
        }
    }
}

private final class ScaleSecrets: SecureStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func setString(_ value: String, for key: String) throws { lock.withLock { values[key] = value } }
    func string(for key: String) -> String? { lock.withLock { values[key] } }
    func readString(for key: String) throws -> String? { lock.withLock { values[key] } }
    func removeValue(for key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}

/// The production last-seen store, counting save admissions (at scheduling) and completions.
private final class ScaleLastSeenStore: LiveTVLastSeenStoring, @unchecked Sendable {
    let base: LiveTVLastSeenStore
    private let lock = NSLock()
    private var admittedCount = 0
    private var completedCount = 0
    var admitted: Int { lock.withLock { admittedCount } }
    var completed: Int { lock.withLock { completedCount } }

    init(base: LiveTVLastSeenStore) { self.base = base }

    func load() async -> LiveTVLastSeenSnapshot? { await base.load() }

    func save(_ snapshot: LiveTVLastSeenSnapshot?) async {
        await base.save(snapshot)
        lock.withLock { completedCount += 1 }
    }

    func prepareSave() -> LiveTVLastSeenSaveOperation {
        lock.withLock { admittedCount += 1 }
        return { [self] snapshot in await save(snapshot) }
    }
}

// MARK: Adapter

@MainActor
final class LiveTVRefreshScaleAdapter: LiveTVRefreshScaleArm {
    let identity = "baseline-public-production-paths"
    let role = ScaleArmRole.baseline

    private static let reloadTimeout: TimeInterval = 600
    private static let settleTimeout: TimeInterval = 180
    private static let lastSeenTimeout: TimeInterval = 30
    private static let logoWorkTimeout: TimeInterval = 180
    private static let remoteLogoTimeout: TimeInterval = 10
    private static let pollInterval = Duration.milliseconds(2)

    private struct Sandbox {
        let root: URL
        var logos: URL { root.appendingPathComponent("logos/channel-logos.json") }
        var tmdb: URL { root.appendingPathComponent("tmdb/directory.json") }
        var wikidata: URL { root.appendingPathComponent("wikidata/directory.json") }
        var preferences: URL { root.appendingPathComponent("preferences.json") }
        var lastSeen: URL { root.appendingPathComponent("lastseen", isDirectory: true) }
    }

    private final class Session {
        let model: LiveTVPrototypeModel
        let imports: LiveTVPrototypeImportModel
        let service: LiveTVChannelLogoService
        let preferences: ScalePreferencesStore
        let remoteApplied: RemoteApplyCounter
        let remoteObserver: NSObjectProtocol
        init(
            model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel, service: LiveTVChannelLogoService,
            preferences: ScalePreferencesStore, remoteApplied: RemoteApplyCounter, remoteObserver: NSObjectProtocol
        ) {
            self.model = model
            self.imports = imports
            self.service = service
            self.preferences = preferences
            self.remoteApplied = remoteApplied
            self.remoteObserver = remoteObserver
        }
        deinit { NotificationCenter.default.removeObserver(remoteObserver) }
        var store: LiveTVChannelLogoStore { service.store }
    }

    private final class RemoteApplyCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func note() { lock.withLock { value += 1 } }
    }

    private var sandbox: Sandbox?
    private var counters = ScaleTransportCounters()
    private var loader: ScaleSourceLoader?
    private var provider: ScaleServerProvider?
    private var lastSeen: ScaleLastSeenStore?
    private var session: Session?
    private var logoDigest: (bytes: Int, sha256: String) = (0, "")

    // MARK: Prepare

    func prepare(fixture: FixtureManifest, repetition: Int) async throws {
        await teardown()
        let root = fixture.root.appendingPathComponent("sandbox-\(repetition)", isDirectory: true)
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: root)
        let sandbox = Sandbox(root: root)
        for (source, destination) in [
            (fixture.logoStoreURL, sandbox.logos), (fixture.tmdbDirectoryURL, sandbox.tmdb),
            (fixture.wikidataDirectoryURL, sandbox.wikidata),
            (fixture.root.appendingPathComponent("preferences.json"), sandbox.preferences)
        ] {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: destination)
        }
        try fileManager.createDirectory(at: sandbox.lastSeen, withIntermediateDirectories: true)
        self.sandbox = sandbox

        let counters = ScaleTransportCounters()
        self.counters = counters
        loader = ScaleSourceLoader(fixture: fixture, counters: counters)
        provider = ScaleServerProvider(fixture: fixture, counters: counters)

        // The authorized last-seen slice, written by the production writer: the first 150 installed server rows.
        let secrets = ScaleSecrets()
        let base = LiveTVLastSeenStore(
            profileID: LiveTVRefreshScaleFixture.profileID, directory: sandbox.lastSeen, secureStore: secrets)
        lastSeen = ScaleLastSeenStore(base: base)
        let source = fixture.serverSource
        let serverSource = fixture.configuration.servers[0]
        let context = authorizedContext()
        let guaranteed = Set(fixture.expected.guaranteedIDs)
        let seedRows = (fixture.serverRows[0] ?? []).filter {
            guaranteed.contains(LiveTVServerCatalog.channelID(source: serverSource, nativeID: $0.id))
        }.prefix(LiveTVLastSeenSnapshot.maximumChannels)
        let catalog = try LiveTVServerCatalog(source: serverSource, context: context, channels: Array(seedRows))
        let entries = zip(seedRows, catalog.channels).map {
            LiveTVLastSeenSnapshot.Entry(nativeID: $0.id, channel: $1)
        }
        guard entries.count == LiveTVLastSeenSnapshot.maximumChannels else { throw ScaleFixtureError.notEnoughChannels }
        let categoryCounts = Dictionary(grouping: catalog.channels, by: \.category).mapValues(\.count)
        await base.save(LiveTVLastSeenSnapshot(
            sources: [.init(
                sourceID: source.id, accountID: serverSource.accountID, kind: context.kind, entries: entries,
                viewerScopeID: context.viewerScopeID)],
            browse: LiveTVBrowseSummary(
                categories: categoryCounts.keys.sorted(), categoryCounts: categoryCounts, totalCount: entries.count)))
        guard await base.load() != nil else { throw ScaleProbeError.timedOut("seeded last-seen slice is not readable") }

        let hidden = Set(fixture.expected.hiddenIDs)
        ScaleBrowseFloorBox.shared.value = ScaleBrowseFloors(
            regionalShared: fixture.channels.filter {
                $0.tier == .regionalShared && !hidden.contains($0.finalID)
            }.count,
            british: fixture.channels.filter {
                $0.country == "GB" && $0.tier == .foreign && !hidden.contains($0.finalID)
            }.count)
        logoDigest = await Self.digest(of: sandbox.logos)
    }

    func teardown() async {
        if let session {
            let store = session.store
            self.session = nil
            await Task.detached { store.flush() }.value
        }
        loader = nil
        provider = nil
        lastSeen = nil
        sandbox = nil
    }

    private func authorizedContext() -> LiveTVAuthorizedServerProvider {
        LiveTVAuthorizedServerProvider(
            accountID: "scale-account", authorizationID: LiveTVRefreshScaleFixture.authorizationID, kind: .jellyfin,
            provider: provider!, viewerScopeID: LiveTVRefreshScaleFixture.viewerScopeID)
    }

    // MARK: Open (first use of the stores, model creation)

    private func open(fixture: FixtureManifest) throws -> Session {
        guard let sandbox, let loader, let lastSeen else { throw ScaleProbeError.timedOut("adapter not prepared") }
        let clock = fixture.clock
        let counters = counters
        let store = LiveTVChannelLogoStore(fileURL: sandbox.logos, now: { clock })
        let directory = TMDbNetworkDirectory(
            fileURL: sandbox.tmdb,
            fetch: { _ in counters.add { $0.directoryFetches += 1 }; throw ScaleOfflineError.noNetwork },
            now: { clock })
        let wikidata = WikidataLogoDirectory(
            fileURL: sandbox.wikidata,
            fetch: { _ in counters.add { $0.directoryFetches += 1 }; throw ScaleOfflineError.noNetwork },
            now: { clock }, sleep: { _ in })
        let service = LiveTVChannelLogoService(
            store: store, directory: directory, wikidata: wikidata, accessProvider: { .disabled },
            http: MetadataDiscoveryHTTPClient(send: { _ in
                counters.add { $0.httpRequests += 1 }
                throw ScaleOfflineError.noNetwork
            }),
            measureGuideIcon: { _ in nil }, measureLogoColour: { _ in nil })
        let preferences = ScalePreferencesStore(fileURL: sandbox.preferences)
        let model = LiveTVPrototypeModel(
            now: clock, scenario: .noGuide, channels: [], preferencesStore: preferences, logoService: service)
        let context = authorizedContext()
        let imports = LiveTVPrototypeImportModel(
            configuration: fixture.configuration, loader: loader,
            serverProviderResolver: { accountID in accountID == context.accountID ? context : nil },
            cache: nil, lastSeen: lastSeen, catalogIsAuthorized: { true }, guideClock: { clock })
        let remoteApplied = RemoteApplyCounter()
        let observer = NotificationCenter.default.addObserver(
            forName: LiveTVChannelLogoStore.didApplyRemoteChangesNotification, object: store, queue: nil
        ) { _ in remoteApplied.note() }
        return Session(
            model: model, imports: imports, service: service, preferences: preferences,
            remoteApplied: remoteApplied, remoteObserver: observer)
    }

    // MARK: Exercise

    func exercise(_ phase: ScalePhase, fixture: FixtureManifest) async throws -> PhaseEvidence {
        guard sandbox != nil, let loader, let provider, let lastSeen else {
            throw ScaleProbeError.timedOut("adapter not prepared")
        }
        var evidence = PhaseEvidence(phase: phase)
        var notes: [String] = []
        let transportBefore = counters.snapshot
        let digestBefore = logoDigest

        loader.configure(
            revision: phase.revision,
            failingGuideURLs: phase == .partialFailure ? Set(fixture.playlistSources.dropFirst().compactMap(\.guideURL)) : [])
        provider.configure(revision: phase.revision)

        let startNanos = ScaleHeartbeat.now()
        evidence.measuredStartNanos = startNanos

        let opensStores = phase == .coldLaunch || phase == .warmReopen
        if opensStores {
            if let existing = session {
                let store = existing.store
                session = nil
                await Task.detached { store.flush() }.value
            }
            session = try open(fixture: fixture)
        }
        guard let session else { throw ScaleProbeError.timedOut("\(phase.rawValue): no open session") }
        let preferenceSavesBefore = session.preferences.saveCount
        let lastSeenBefore = lastSeen.completed
        let writesBefore = opensStores ? 0 : session.store.writeCount

        var reloadMilliseconds: Double?
        if phase.reloads {
            try await runReload(session: session, fixture: fixture, phase: phase, start: startNanos, evidence: &evidence)
            reloadMilliseconds = Double(ScaleHeartbeat.now() - startNanos) / 1_000_000
        }
        if phase == .remoteApply {
            notes += try await applyRemoteChanges(session: session, fixture: fixture)
        }
        if phase == .browsing {
            evidence.browse = LiveTVRefreshScaleObserver.browse(model: session.model)
        }

        // Settle: everything this adapter can observe. The logo task's crest tail is not one of them.
        let settleStart = ScaleHeartbeat.now()
        let logosSettled = await waitUntil(Self.settleTimeout) {
            !session.model.isResolvingLogos && !session.imports.isLoading
        }
        let lastSeenSettled = await waitUntil(Self.lastSeenTimeout) { lastSeen.completed >= lastSeen.admitted }
        let store = session.store
        await Task.detached { store.flush() }.value
        let writesAfterFirstFlush = store.writeCount
        await Task.detached { store.flush() }.value
        let writerDrained = store.writeCount == writesAfterFirstFlush && store.isLoaded
        let logoWork = await settleLogoWork(session: session, store: store, writesAfterFlush: writesAfterFirstFlush)
        let digestAfter = await Self.digest(of: sandbox!.logos)
        logoDigest = digestAfter
        let end = ScaleHeartbeat.now()
        evidence.measuredEndNanos = end
        evidence.wallMilliseconds = reloadMilliseconds ?? Double(end - startNanos) / 1_000_000
        notes.append("wall is start-to-reload-return for reload phases (settle \(Int(Double(end - settleStart) / 1_000_000)) ms separate); otherwise start-to-settled")
        if opensStores {
            notes.append("first rows/guide measured from before store/model creation, polled every 2 ms on the main actor")
        }

        evidence.transport = Self.delta(counters.snapshot, transportBefore)
        var mutation = ScaleMutationEvidence()
        mutation.logoStoreWrites = store.writeCount - writesBefore
        mutation.logoStoreWroteOnMain = mutation.logoStoreWrites > 0 && store.lastWriteWasOnMainThread
        mutation.preferenceSaves = session.preferences.saveCount - preferenceSavesBefore
        mutation.lastSeenSaves = lastSeen.completed - lastSeenBefore
        mutation.logoStoreBytes = digestAfter.bytes
        mutation.logoStoreSHA256 = digestAfter.sha256
        mutation.logoStoreChanged = digestAfter.sha256 != digestBefore.sha256
        evidence.mutation = mutation

        evidence.model = LiveTVRefreshScaleObserver.observe(
            model: session.model, imports: session.imports, fixture: fixture, revision: phase.revision)
        var barrier = ScaleBarrierEvidence()
        barrier.kind = "baseline: reload() returned, model.isResolvingLogos false, last-seen admissions completed, logo writer flushed twice; "
            + "then every registered logo task (launch incl. crest tail, follow-ups, hops) balanced, writer drain, last main ack, stable re-check; "
            + "work done inside the logo service/store/directories beyond awaited calls is not registered"
        let installed = evidence.model
        barrier.inputInstalled = installed.guaranteedMissing == 0 && installed.renamedMismatched == 0
            && !session.imports.isLoading && session.imports.catalogPhase == .loaded
        barrier.workTreeProof = logoWork.proven
        notes.append("logo work tree: \(logoWork.detail)")
        barrier.writerDrained = writerDrained
        barrier.logosSettled = logosSettled
        evidence.barrier = barrier
        if !lastSeenSettled {
            notes.append("last-seen save admitted \(lastSeen.admitted) but only \(lastSeen.completed) completed within \(Int(Self.lastSeenTimeout)) s (a superseded save never completes)")
        }
        notes.append("not observable at baseline: per-operation signposts and unstructured tasks inside the logo service/store; reported as absent, not zero")
        evidence.notes = notes
        return evidence
    }

    // MARK: Reload with first-rows / first-guide observation

    private func runReload(
        session: Session, fixture: FixtureManifest, phase: ScalePhase, start: UInt64, evidence: inout PhaseEvidence
    ) async throws {
        let latch = ScaleLatch()
        let imports = session.imports
        let model = session.model
        let reload = Task { @MainActor in
            await imports.reload(into: model)
            latch.isSet = true
        }
        let observesFirstUse = phase == .coldLaunch || phase == .warmReopen
        let sampleID = fixture.expected.guidedGuaranteedIDs.first
        let deadline = ScaleHeartbeat.now() + UInt64(Self.reloadTimeout * 1_000_000_000)
        while !latch.isSet {
            if observesFirstUse {
                let elapsed = Double(ScaleHeartbeat.now() - start) / 1_000_000
                if evidence.firstRowsMilliseconds == nil, !model.channels.isEmpty { evidence.firstRowsMilliseconds = elapsed }
                if evidence.firstGuideMilliseconds == nil, let sampleID, model.currentProgram(for: sampleID) != nil {
                    evidence.firstGuideMilliseconds = elapsed
                }
            }
            if ScaleHeartbeat.now() > deadline {
                reload.cancel()
                throw ScaleProbeError.timedOut("\(phase.rawValue): reload did not return in \(Int(Self.reloadTimeout)) s")
            }
            try await Task.sleep(for: Self.pollInterval)
        }
        await reload.value
    }

    // MARK: Remote apply

    /// Peer logo choices arrive as iCloud records with a later stamp, through the production sync mapping onto the real store.
    private func applyRemoteChanges(session: Session, fixture: FixtureManifest) async throws -> [String] {
        let stamp = Int64(fixture.clock.timeIntervalSince1970 * 1_000) + 86_400_000
        var changes: [String: Data?] = [:]
        let encoder = JSONEncoder()
        for change in fixture.remoteChanges {
            guard let name = LiveTVChannelLogoSync.recordName(for: change.key) else {
                throw ScaleProbeError.timedOut("remote change has no record name")
            }
            let record = LiveTVChannelLogoSyncRecord(
                sourceID: change.key.sourceID, channelID: change.key.channelID, modifiedAt: stamp,
                override: .init(kind: "url", url: change.url.absoluteString), match: nil, wikidata: nil)
            changes[name] = try encoder.encode(record)
        }
        let store = session.store
        let notificationsBefore = session.remoteApplied.count
        let changed = await Task.detached(priority: .utility) { LiveTVChannelLogoSync.apply(changes, to: store) }.value
        var notes = ["remote apply applied=\(changed) records=\(changes.count)"]
        let appliedToStore = fixture.remoteChanges.filter { change in
            if case .url(let url)? = store.override(for: change.key) { return url == change.url }
            return false
        }.count
        notes.append("store holds \(appliedToStore)/\(fixture.remoteChanges.count) remote overrides; notifications \(session.remoteApplied.count - notificationsBefore)")
        if appliedToStore != fixture.remoteChanges.count {
            throw ScaleProbeError.timedOut("remote apply: store holds \(appliedToStore)/\(fixture.remoteChanges.count) overrides")
        }
        // The model re-reads stored logos asynchronously; observe, within a bound, how many drawn logos now show the remote URLs.
        let model = session.model
        let expected = Dictionary(uniqueKeysWithValues: fixture.remoteChanges.map { ($0.key.channelID, $0.url) })
        func shown() -> Int {
            expected.filter { id, url in model.channel(id: id).map { model.effectiveLogoURL(for: $0) == url } ?? false }.count
        }
        _ = await waitUntil(Self.remoteLogoTimeout) { shown() == expected.count }
        notes.append("model draws remote logo for \(shown())/\(expected.count) channels (server rows key under their provider kind, not the fixture source ID)")
        return notes
    }

    // MARK: Logo work tree

    /// Waits, bounded, for every registered logo task (launch with its crest tail, stored-refresh and single-match follow-ups, and the
    /// notification hops) to balance, then orders the final proof: writer flushed twice, one main-actor ack, and a re-check that
    /// nothing was registered and no write happened since. It never proves more than the observer registered: see `detail`.
    private func settleLogoWork(session: Session, store: LiveTVChannelLogoStore, writesAfterFlush: Int) async -> (proven: Bool, detail: String) {
        #if DEBUG
        let observer = session.model.logoWorkObserver
        let balanced = await waitUntil(Self.logoWorkTimeout) { observer.snapshot.isBalanced }
        guard balanced else {
            return (false, "NOT balanced within \(Int(Self.logoWorkTimeout)) s: \(observer.snapshot.summary)")
        }
        // Order: balanced -> writer drained -> last main ack -> re-check. Late follow-ups would change `registered` or `writeCount`.
        let registeredBefore = observer.snapshot.totalRegistered
        await Task.detached { store.flush() }.value
        let writesAfterDrain = store.writeCount
        await Task { @MainActor in observer.noteMainAck() }.value
        let after = observer.snapshot
        let stable = after.isBalanced && after.totalRegistered == registeredBefore && after.crestTailsOpen == 0
            && !session.model.isResolvingLogos && store.writeCount == writesAfterDrain
        let detail = (stable ? "balanced and stable after last main ack: " : "UNSTABLE after last main ack: ")
            + after.summary + "; writes since first flush \(writesAfterDrain - writesAfterFlush). "
            + "Not covered: tasks the logo service/store/directories start internally, importer tasks, other model tasks"
        return (stable, detail)
        #else
        return (false, "logo work observer is a DEBUG test-build hook; not available in this configuration")
        #endif
    }

    // MARK: Helpers

    private func waitUntil(_ seconds: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = ScaleHeartbeat.now() + UInt64(seconds * 1_000_000_000)
        while ScaleHeartbeat.now() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: Self.pollInterval)
        }
        return condition()
    }

    private static func delta(_ after: ScaleTransportEvidence, _ before: ScaleTransportEvidence) -> ScaleTransportEvidence {
        var result = ScaleTransportEvidence()
        result.playlistLoads = after.playlistLoads - before.playlistLoads
        result.guideLoads = after.guideLoads - before.guideLoads
        result.serverAvailabilityReads = after.serverAvailabilityReads - before.serverAvailabilityReads
        result.serverChannelReads = after.serverChannelReads - before.serverChannelReads
        result.serverGuideReads = after.serverGuideReads - before.serverGuideReads
        result.httpRequests = after.httpRequests - before.httpRequests
        result.directoryFetches = after.directoryFetches - before.directoryFetches
        return result
    }

    /// Size and SHA-256 of the logo store file, read off the main actor.
    private static func digest(of url: URL) async -> (bytes: Int, sha256: String) {
        await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else { return (0, "unreadable") }
            return (data.count, LiveTVRefreshScaleFixture.hex(SHA256.hash(data: data)))
        }.value
    }
}

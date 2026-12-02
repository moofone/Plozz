import CoreModels
import CryptoKit
import Foundation
import XCTest
@testable import FeatureLiveTVCore
@testable import TestSupportPerformance

// Common (arm independent) half of the HIGH_CPU 1916 scale probe (CPU-06 items 2, 4, 5).
//
// This file is frozen: the same phases, heartbeat, observations and assertions drive the baseline arm and, later, the candidate arm.
// An arm is only an adapter (`LiveTVRefreshScaleArm`) that invokes that tree's real production import, publication and
// persistence paths with the fixture loader/transport and reports what it did. Hard bounds for the candidate (CPU-06 item 5) are
// enforced when the arm declares itself a candidate; for the baseline they are recorded, not asserted. The baseline is not
// expected to meet them and a manual refresh does not exist there (N/A).

enum ScalePhase: String, CaseIterable, Codable, Sendable {
    case coldLaunch, warmReopen, fetchedChange, unchangedValidation, singleChangedInput, partialFailure
    case remoteApply, browsing, drain

    /// The fixture revision the installed lineup must be at when the phase is complete.
    var revision: Int {
        switch self {
        case .coldLaunch, .warmReopen: 0
        case .fetchedChange, .unchangedValidation: 1
        case .singleChangedInput, .partialFailure, .remoteApply, .browsing, .drain: 2
        }
    }

    /// Phases that run the whole import (`reload(into:)`): playlists then the server, and then the guides.
    var reloads: Bool {
        switch self {
        case .coldLaunch, .warmReopen, .fetchedChange, .unchangedValidation, .singleChangedInput, .partialFailure: true
        case .remoteApply, .browsing, .drain: false
        }
    }

    /// Launch and lineup apply may stall the main thread for up to 250 ms (including init and install); steady phases 50 ms.
    var isLaunchOrApply: Bool {
        switch self {
        case .coldLaunch, .warmReopen, .fetchedChange, .singleChangedInput: true
        default: false
        }
    }
}

enum ScaleArmRole: String, Codable, Sendable { case baseline, candidate }

struct ScaleHeartbeatEvidence: Codable, Sendable {
    var sawFirstAck = false
    var sawLastAck = false
    var samples = 0
    var maxGapMilliseconds = 0.0
    var gapsOver50 = 0
    var gapsOver250 = 0
}

struct ScaleTransportEvidence: Codable, Sendable, Equatable {
    var playlistLoads = 0
    var guideLoads = 0
    var serverAvailabilityReads = 0
    var serverChannelReads = 0
    var serverGuideReads = 0
    var httpRequests = 0
    var directoryFetches = 0
}

struct ScaleMutationEvidence: Codable, Sendable {
    var logoStoreWrites = 0
    var logoStoreWroteOnMain = false
    var preferenceSaves = 0
    var lastSeenSaves = 0
    var logoStoreBytes = 0
    var logoStoreSHA256 = ""
    var logoStoreChanged = false
}

struct ScaleBarrierEvidence: Codable, Sendable {
    /// How the arm proved the work tree of the run complete (installed input, deferred logo/crest work, writer drained).
    var kind = ""
    var inputInstalled = false
    /// The arm observed completion of the whole work tree, including deferred measurements and crests. `false` is a failure:
    /// a missing completion is never an idle sample.
    var workTreeProof = false
    var writerDrained = false
    var logosSettled = false
}

struct ScaleModelObservation: Codable, Sendable {
    var catalogCount = 0
    var visibleCount = 0
    var guaranteedPresent = 0
    var guaranteedMissing = 0
    var wrongNumbers = 0
    var markersPresent = 0
    var guidedWithProgramme = 0
    var guidedWithoutProgramme = 0
    var guideChannelCount = 0
    var favoriteCount = 0
    var hiddenCount = 0
    var renamedChecked = 0
    var renamedMismatched = 0
    var installedRevision = 0
    var failedSourceCount = 0
    var catalogDigest = ""
    var numberDigest = ""
}

struct ScaleBrowseEvidence: Codable, Sendable {
    var queryHits = 0
    var queryAllNamesMatch = false
    var countryHits = 0
    var favoritesOnlyCount = 0
    var tagSectionCount = 0
    var searchableChannelCount = 0
    var restored = false
}

struct PhaseEvidence: Codable, Sendable {
    var phase: ScalePhase
    var arm = ""
    var role = ScaleArmRole.baseline
    var measuredStartNanos: UInt64 = 0
    var measuredEndNanos: UInt64 = 0
    var wallMilliseconds = 0.0
    /// Milliseconds from selection until the first rows / the first programme of an authorized saved guide were installed.
    var firstRowsMilliseconds: Double?
    var firstGuideMilliseconds: Double?
    var heartbeat = ScaleHeartbeatEvidence()
    var transport = ScaleTransportEvidence()
    var mutation = ScaleMutationEvidence()
    var barrier = ScaleBarrierEvidence()
    var model = ScaleModelObservation()
    var browse: ScaleBrowseEvidence?
    var notes: [String] = []
    var boundViolations: [String] = []

    init(phase: ScalePhase) { self.phase = phase }
}

/// One tree's way of running the production paths. Everything it reports is observed from those paths.
@MainActor
protocol LiveTVRefreshScaleArm: AnyObject {
    var identity: String { get }
    var role: ScaleArmRole { get }
    /// Restores an identical initial sandbox from the fixture and seeds the authorized last-seen slice through the production
    /// writer. Untimed, and before the heartbeat's measured phases.
    func prepare(fixture: FixtureManifest, repetition: Int) async throws
    func exercise(_ phase: ScalePhase, fixture: FixtureManifest) async throws -> PhaseEvidence
    func teardown() async
}

// MARK: Heartbeat

/// A worker thread that repeatedly asks the main queue for an acknowledgement and records how long each took. A synchronous main
/// block shows up as one long gap, whatever its cause. Start it before the first store/model initialisation.
final class ScaleHeartbeat: @unchecked Sendable {
    private struct Sample { let endNanos: UInt64; let gapNanos: UInt64 }
    private let lock = NSLock()
    private var running = false
    private var samples: [Sample] = []

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    var hasAcknowledged: Bool { lock.withLock { !samples.isEmpty } }

    func start() {
        let alreadyRunning: Bool = lock.withLock {
            if running { return true }
            running = true
            samples = []
            return false
        }
        guard !alreadyRunning else { return }
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                let sent = Self.now()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let end = Self.now()
                lock.withLock { samples.append(Sample(endNanos: end, gapNanos: end - sent)) }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        thread.name = "ScaleHeartbeat"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() { lock.withLock { running = false } }

    /// Waits (bounded) until the main queue has acknowledged after `nanos`.
    func awaitAck(after nanos: UInt64, timeout: TimeInterval = 5) async -> Bool {
        let deadline = Self.now() + UInt64(timeout * 1_000_000_000)
        while Self.now() < deadline {
            if lock.withLock({ samples.last.map { $0.endNanos > nanos } ?? false }) { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }

    func evidence(from start: UInt64, to end: UInt64) -> ScaleHeartbeatEvidence {
        let window = lock.withLock { samples.filter { $0.endNanos >= start && $0.endNanos <= end } }
        var result = ScaleHeartbeatEvidence()
        result.sawFirstAck = hasAcknowledged
        result.samples = window.count
        for sample in window {
            let milliseconds = Double(sample.gapNanos) / 1_000_000
            result.maxGapMilliseconds = max(result.maxGapMilliseconds, milliseconds)
            if milliseconds > 50 { result.gapsOver50 += 1 }
            if milliseconds > 250 { result.gapsOver250 += 1 }
        }
        return result
    }

    /// Positive control: a synchronous main-thread stall longer than the 250 ms budget must be reported as a gap over 250 ms.
    @MainActor
    static func positiveControlTrips() async -> Bool {
        let heartbeat = ScaleHeartbeat()
        heartbeat.start()
        defer { heartbeat.stop() }
        guard await heartbeat.awaitAck(after: 0) else { return false }
        try? await Task.sleep(for: .milliseconds(50))
        let start = now()
        Thread.sleep(forTimeInterval: 0.4)
        guard await heartbeat.awaitAck(after: start + 400_000_000) else { return false }
        return heartbeat.evidence(from: start, to: now()).gapsOver250 >= 1
    }
}

// MARK: Model observation (common reads of the real installed model)

@MainActor
enum LiveTVRefreshScaleObserver {
    static func observe(
        model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel, fixture: FixtureManifest, revision: Int
    ) -> ScaleModelObservation {
        let expected = fixture.expected
        var result = ScaleModelObservation()
        for id in expected.guaranteedIDs {
            guard let channel = model.channel(id: id) else { result.guaranteedMissing += 1; continue }
            result.guaranteedPresent += 1
            if channel.number != expected.numbers[id] { result.wrongNumbers += 1 }
        }
        for id in expected.guidedGuaranteedIDs {
            if model.currentProgram(for: id) != nil { result.guidedWithProgramme += 1 } else { result.guidedWithoutProgramme += 1 }
        }
        result.markersPresent = expected.markerIDs.filter { model.channel(id: $0) != nil }.count
        for (id, name) in expected.renamed[revision] ?? [:] {
            result.renamedChecked += 1
            let suffix = name.split(separator: " ").last.map(String.init) ?? name
            if model.channel(id: id)?.name.hasSuffix(suffix) != true { result.renamedMismatched += 1 }
        }
        let channels = model.channels
        result.catalogCount = channels.count
        result.visibleCount = model.visibleChannels.count
        result.guideChannelCount = model.guideChannelCount
        result.favoriteCount = model.favoriteIDs.count
        result.hiddenCount = model.hiddenChannels.count
        result.installedRevision = model.catalogRevision
        result.failedSourceCount = imports.failedSourceCount
        var ids = SHA256()
        for id in channels.map(\.id).sorted() { ids.update(data: Data((id + "\n").utf8)) }
        result.catalogDigest = LiveTVRefreshScaleFixture.hex(ids.finalize())
        var numbers = SHA256()
        for line in channels.map({ "\($0.id)=\($0.number)" }).sorted() { numbers.update(data: Data((line + "\n").utf8)) }
        result.numberDigest = LiveTVRefreshScaleFixture.hex(numbers.finalize())
        return result
    }

    /// Drives the installed model's browsing reads the way a viewer does, then puts the filters back.
    static func browse(model: LiveTVPrototypeModel) -> ScaleBrowseEvidence {
        var result = ScaleBrowseEvidence()
        model.query = "CBC"
        let hits = model.visibleChannels
        result.queryHits = hits.count
        result.queryAllNamesMatch = hits.allSatisfy { $0.name.localizedCaseInsensitiveContains("CBC") }
        model.query = ""
        model.country = "GB"
        result.countryHits = model.visibleChannels.count
        model.country = nil
        model.favoritesOnly = true
        result.favoritesOnlyCount = model.visibleChannels.count
        model.favoritesOnly = false
        result.tagSectionCount = model.filterTagSections(query: "", region: "CA").count
        result.searchableChannelCount = model.programmeSearchChannelIDs.count
        result.restored = model.query.isEmpty && model.country == nil && !model.favoritesOnly
        return result
    }
}

// MARK: Common assertions

enum LiveTVRefreshScaleAssertions {
    struct Verdict {
        var correctness: [String] = []
        var bounds: [String] = []
    }

    static func evaluate(
        _ evidence: PhaseEvidence, earlier: [ScalePhase: PhaseEvidence], fixture: FixtureManifest
    ) -> Verdict {
        var verdict = Verdict()
        let phase = evidence.phase
        let expected = fixture.expected
        let model = evidence.model
        func require(_ condition: Bool, _ message: @autoclosure () -> String) {
            if !condition { verdict.correctness.append("\(phase.rawValue): \(message())") }
        }
        // Heartbeat and barrier: a sample without them is rejected, never treated as idle.
        require(evidence.heartbeat.sawFirstAck, "heartbeat never saw a main-queue acknowledgement before the phase")
        require(evidence.heartbeat.sawLastAck, "no main-queue acknowledgement after the final install/ack barrier")
        require(evidence.barrier.inputInstalled, "expected input generation was not observed installed")
        require(evidence.barrier.workTreeProof, "completion of the run's whole work tree was not proven (\(evidence.barrier.kind))")
        require(evidence.barrier.writerDrained, "durable writer was not drained")
        require(evidence.barrier.logosSettled, "logo resolution did not settle")
        // Real membership, numbers, installed content.
        require(model.guaranteedMissing == 0, "\(model.guaranteedMissing) guaranteed channels missing from the installed catalog")
        require(model.guaranteedPresent == expected.guaranteedIDs.count, "present \(model.guaranteedPresent) != \(expected.guaranteedIDs.count)")
        require(model.wrongNumbers == 0, "\(model.wrongNumbers) installed channel numbers differ from the seeded/provider numbers")
        require(model.markersPresent == 0, "\(model.markersPresent) section markers entered the catalog")
        require(model.guidedWithoutProgramme == 0 && model.guidedWithProgramme == expected.guidedGuaranteedIDs.count,
                "guided channels with a current programme \(model.guidedWithProgramme)/\(expected.guidedGuaranteedIDs.count)")
        require(model.favoriteCount == expected.favoriteIDs.count, "favourites \(model.favoriteCount) != \(expected.favoriteIDs.count)")
        require(model.hiddenCount == expected.hiddenIDs.count, "hidden \(model.hiddenCount) != \(expected.hiddenIDs.count)")
        require(model.renamedMismatched == 0, "\(model.renamedMismatched)/\(model.renamedChecked) renamed channels not installed")
        require(model.catalogCount >= expected.guaranteedIDs.count + expected.hiddenIDs.count
                    && model.catalogCount <= expected.lineupIDs.count - expected.markerIDs.count,
                "catalog count \(model.catalogCount) outside the lineup bounds")
        // Requests by phase: a reload asks each configured source once; the rest ask nothing.
        let transport = evidence.transport
        if phase.reloads {
            require(transport.playlistLoads == 2, "playlist loads \(transport.playlistLoads) != 2")
            require(transport.serverChannelReads == 1, "server lineup reads \(transport.serverChannelReads) != 1")
            require(transport.serverAvailabilityReads == 1, "server availability reads \(transport.serverAvailabilityReads) != 1")
            if phase != .partialFailure {
                require(transport.guideLoads == 2, "guide loads \(transport.guideLoads) != 2")
                require(transport.serverGuideReads >= 1, "server guide reads \(transport.serverGuideReads) < 1")
            }
        } else {
            require(transport.playlistLoads == 0 && transport.guideLoads == 0 && transport.serverChannelReads == 0
                        && transport.serverGuideReads == 0 && transport.serverAvailabilityReads == 0,
                    "a non-reload phase issued provider requests: \(transport)")
        }
        if phase == .partialFailure {
            require(model.failedSourceCount >= 1, "no source reported the injected failure")
        } else if phase.reloads {
            require(model.failedSourceCount == 0, "\(model.failedSourceCount) sources failed in an all-success phase")
        }
        // Cross-phase identity: the same input must install the same catalog and numbers.
        let sameInput: [ScalePhase: ScalePhase] = [
            .warmReopen: .coldLaunch, .unchangedValidation: .fetchedChange, .partialFailure: .singleChangedInput,
            .remoteApply: .singleChangedInput, .browsing: .singleChangedInput, .drain: .singleChangedInput
        ]
        if let reference = sameInput[phase].flatMap({ earlier[$0] }) {
            require(model.catalogDigest == reference.model.catalogDigest, "catalog digest changed from \(reference.phase.rawValue)")
            require(model.numberDigest == reference.model.numberDigest, "number digest changed from \(reference.phase.rawValue)")
        }
        if phase == .browsing {
            let browse = evidence.browse
            require(browse != nil, "no browse evidence")
            require((browse?.queryHits ?? 0) >= expected.regionalSharedCount, "query hits \(browse?.queryHits ?? 0) < \(expected.regionalSharedCount)")
            require((browse?.countryHits ?? 0) >= expected.britishCount, "country hits \(browse?.countryHits ?? 0) < \(expected.britishCount)")
            require(browse?.restored == true, "browse filters were not restored")
            require((browse?.tagSectionCount ?? 0) > 0, "no tag sections")
        }

        // Hard bounds for every retained candidate run (CPU-06 item 5); recorded for the baseline.
        let ceiling = phase.isLaunchOrApply ? 250.0 : 50.0
        if evidence.heartbeat.maxGapMilliseconds > ceiling {
            verdict.bounds.append("\(phase.rawValue): main gap \(Int(evidence.heartbeat.maxGapMilliseconds)) ms > \(Int(ceiling)) ms")
        }
        if let guide = evidence.firstGuideMilliseconds, guide > 100 {
            verdict.bounds.append("\(phase.rawValue): saved guide usable after \(Int(guide)) ms > 100 ms")
        }
        if phase == .coldLaunch || phase == .warmReopen, evidence.firstGuideMilliseconds == nil {
            verdict.bounds.append("\(phase.rawValue): authorized saved guide never became usable before the full import")
        }
        if evidence.mutation.logoStoreWroteOnMain { verdict.bounds.append("\(phase.rawValue): logo store written on the main thread") }
        switch phase {
        case .unchangedValidation, .drain:
            let mutation = evidence.mutation
            if mutation.logoStoreWrites != 0 || mutation.preferenceSaves != 0 || mutation.lastSeenSaves != 0 || mutation.logoStoreChanged {
                verdict.bounds.append("\(phase.rawValue): mutations on an identical pass: writes \(mutation.logoStoreWrites), prefs \(mutation.preferenceSaves), last-seen \(mutation.lastSeenSaves), changed \(mutation.logoStoreChanged)")
            }
        case .fetchedChange, .singleChangedInput, .remoteApply:
            if evidence.mutation.logoStoreWrites > 1 {
                verdict.bounds.append("\(phase.rawValue): \(evidence.mutation.logoStoreWrites) logo-store transactions in one settle window")
            }
        default: break
        }
        return verdict
    }
}

// MARK: Report

struct ScaleStatistics: Codable, Sendable {
    var raw: [Double]
    var max: Double
    var median: Double
    var spread: Double

    init(_ values: [Double]) {
        raw = values
        let sorted = values.sorted()
        max = sorted.last ?? 0
        median = sorted.isEmpty ? 0 : (sorted.count.isMultiple(of: 2)
            ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2 : sorted[sorted.count / 2])
        spread = (sorted.last ?? 0) - (sorted.first ?? 0)
    }
}

struct ScaleReport: Codable, Sendable {
    var arm: String
    var role: ScaleArmRole
    var fixture: ScaleFixtureSummary
    var warmupRuns: Int
    var retainedRuns: Int
    var heartbeatPositiveControl: Bool
    var wallMilliseconds: [String: ScaleStatistics]
    var mainGapMilliseconds: [String: ScaleStatistics]
    var firstGuideMilliseconds: [String: ScaleStatistics]
    var logoStoreWrites: [String: ScaleStatistics]
    var evidence: [[PhaseEvidence]]
    var failures: [String]
    var boundViolations: [String]
}

@MainActor
final class LiveTVRefreshScaleProbeTests: XCTestCase {
    static let seed: UInt64 = 0x1916_C0DE_5CA1_E043
    static let warmupRuns = 1
    static let retainedRuns = 5

    func testHeartbeatPositiveControlTripsOnAnInjectedMainStall() async {
        let tripped = await ScaleHeartbeat.positiveControlTrips()
        XCTAssertTrue(tripped, "A 400 ms synchronous main stall must register as a gap over the 250 ms budget")
    }

    func testFrozenLaunchApplyBrowseAndSettle43k55k() async throws {
        try PerformanceProbe.requireEnabled()
        let control = await ScaleHeartbeat.positiveControlTrips()
        XCTAssertTrue(control, "heartbeat positive control did not trip")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveTVRefreshScale-\(UUID().uuidString)", isDirectory: true)
        let keep = ProcessInfo.processInfo.environment["PLOZZ_SCALE_KEEP"] == "1"
            || ProcessInfo.processInfo.environment["TEST_RUNNER_PLOZZ_SCALE_KEEP"] == "1"
        addTeardownBlock { if !keep { try? FileManager.default.removeItem(at: root) } }
        let fixture = try LiveTVRefreshScaleFixture.materialize(seed: Self.seed, root: root)
        let summary = fixture.summary
        XCTAssertEqual(summary.lineupCount, 43_000)
        XCTAssertEqual(Set(fixture.expected.lineupIDs).count, 43_000, "source-qualified lineup IDs must be distinct")
        XCTAssertEqual(summary.logoStoreKeyCount, 55_000)
        XCTAssertEqual(summary.staleKeyCount, 12_000)
        XCTAssertEqual(summary.favoriteCount, 9_700)
        XCTAssertGreaterThan(summary.programmeCount, 0)
        XCTAssertGreaterThan(fixture.summary.markerCount, 0)
        XCTAssertGreaterThan(fixture.summary.eventCount, 0)
        XCTAssertEqual(summary.seededNumberCount, LiveTVStableChannelNumbers.maximumAssignments)

        let arm = LiveTVRefreshScaleAdapter()
        var failures: [String] = []
        var bounds: [String] = []
        var retained: [[PhaseEvidence]] = []
        for repetition in 0..<(Self.warmupRuns + Self.retainedRuns) {
            let heartbeat = ScaleHeartbeat()
            heartbeat.start()
            defer { heartbeat.stop() }
            do {
                try await arm.prepare(fixture: fixture, repetition: repetition)
                guard await heartbeat.awaitAck(after: 0) else { throw ScaleProbeError.noInitialAcknowledgement }
                var earlier: [ScalePhase: PhaseEvidence] = [:]
                var run: [PhaseEvidence] = []
                for phase in ScalePhase.allCases {
                    var evidence = try await arm.exercise(phase, fixture: fixture)
                    evidence.arm = arm.identity
                    evidence.role = arm.role
                    evidence.heartbeat = heartbeat.evidence(from: evidence.measuredStartNanos, to: evidence.measuredEndNanos)
                    evidence.heartbeat.sawLastAck = await heartbeat.awaitAck(after: evidence.measuredEndNanos)
                    let verdict = LiveTVRefreshScaleAssertions.evaluate(evidence, earlier: earlier, fixture: fixture)
                    evidence.boundViolations = verdict.bounds
                    let label = "run \(repetition)"
                    failures += verdict.correctness.map { "\(label) \($0)" }
                    if arm.role == .candidate { failures += verdict.bounds.map { "\(label) \($0)" } }
                    if repetition >= Self.warmupRuns { bounds += verdict.bounds.map { "\(label) \($0)" } }
                    earlier[phase] = evidence
                    run.append(evidence)
                }
                if repetition >= Self.warmupRuns { retained.append(run) }
            } catch {
                // A timeout or error is never a passing sample.
                failures.append("run \(repetition) did not complete: \(error)")
            }
            await arm.teardown()
        }

        let report = Self.report(arm: arm, fixture: summary, control: control, retained: retained, failures: failures, bounds: bounds)
        Self.write(report, to: root.appendingPathComponent("report.json"))
        if let path = ProcessInfo.processInfo.environment["PLOZZ_SCALE_REPORT"]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_PLOZZ_SCALE_REPORT"] {
            Self.write(report, to: URL(fileURLWithPath: path))
        }
        print("SCALEPROBE arm=\(arm.identity) role=\(arm.role.rawValue) retained=\(retained.count) failures=\(failures.count) bounds=\(bounds.count) report=\(root.appendingPathComponent("report.json").path)")
        for failure in failures { XCTFail(failure) }
        XCTAssertEqual(retained.count, Self.retainedRuns, "every retained run must complete; a skipped or timed-out run is not a sample")
    }

    private static func report(
        arm: any LiveTVRefreshScaleArm, fixture: ScaleFixtureSummary, control: Bool,
        retained: [[PhaseEvidence]], failures: [String], bounds: [String]
    ) -> ScaleReport {
        func stats(_ value: (PhaseEvidence) -> Double?) -> [String: ScaleStatistics] {
            var result: [String: ScaleStatistics] = [:]
            for phase in ScalePhase.allCases {
                let values = retained.compactMap { run in run.first { $0.phase == phase }.flatMap(value) }
                if !values.isEmpty { result[phase.rawValue] = ScaleStatistics(values) }
            }
            return result
        }
        return ScaleReport(
            arm: arm.identity, role: arm.role, fixture: fixture, warmupRuns: warmupRuns, retainedRuns: retained.count,
            heartbeatPositiveControl: control, wallMilliseconds: stats { $0.wallMilliseconds },
            mainGapMilliseconds: stats { $0.heartbeat.maxGapMilliseconds },
            firstGuideMilliseconds: stats { $0.firstGuideMilliseconds },
            logoStoreWrites: stats { Double($0.mutation.logoStoreWrites) },
            evidence: retained, failures: failures, boundViolations: bounds)
    }

    private static func write(_ report: ScaleReport, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(report).write(to: url, options: .atomic)
        } catch {
            XCTFail("could not write the scale report: \(error)")
        }
    }
}

enum ScaleProbeError: Error {
    case noInitialAcknowledgement
    case timedOut(String)
    case workTreeBarrierUnavailable
}

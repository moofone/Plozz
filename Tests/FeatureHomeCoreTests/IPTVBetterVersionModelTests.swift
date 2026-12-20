import CoreModels
import XCTest
@testable import FeatureHomeCore

/// Thread-safe call log shared with the suspending fakes.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [String] = []
    private var cancelled: [String] = []
    private var finished: [String] = []

    func start(_ name: String) { lock.withLock { started.append(name) } }
    func cancel(_ name: String) { lock.withLock { cancelled.append(name) } }
    func hasStarted(_ name: String) -> Bool { lock.withLock { started.contains(name) } }
    func hasCancelled(_ name: String) -> Bool { lock.withLock { cancelled.contains(name) } }
    func finish(_ name: String) { lock.withLock { finished.append(name) } }
    func hasFinished(_ name: String) -> Bool { lock.withLock { finished.contains(name) } }
    var startedCount: Int { lock.withLock { started.count } }
}

/// A suspension point a test opens explicitly. Waiting resumes on task cancellation too,
/// so a fake never keeps a task group alive after its task is cancelled.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = lock.withLock { () -> Bool in
                    if isOpen || Task.isCancelled { return true }
                    waiter = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            release()
        }
    }

    func open() {
        lock.withLock { isOpen = true }
        release()
    }

    private func release() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { waiter = nil }
            return waiter
        }
        continuation?.resume()
    }
}

@MainActor
private final class Flag {
    var value = true
}

@MainActor
final class IPTVBetterVersionModelTests: XCTestCase {
    private let probeName = "probe"
    private let seerrName = "seerr"

    private func movie(info: MediaSourceMetadata? = nil) -> MediaItem {
        var item = MediaItem(id: "movie:1", title: "Movie", kind: .movie, providerIDs: ["tmdb": "603"])
        item.mediaInfo = info
        return item
    }

    private func resolutionInfo(width: Int, height: Int) -> MediaSourceMetadata {
        MediaSourceMetadata(video: MediaSourceMetadata.VideoStream(width: width, height: height))
    }

    private func waitUntil(
        _ message: String, timeout: TimeInterval = 3, _ condition: () -> Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out: \(message)", file: file, line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Suspends until `gate` opens or the task is cancelled (which it logs).
    private func fakes(
        recorder: Recorder, probeGate: Gate? = nil, seerrGate: Gate? = nil,
        facts: ProbedStreamFacts? = nil,
        availability: MediaRequestAvailability? = MediaRequestAvailability(status: .unknown)
    ) -> (probe: IPTVBetterVersionModel.StreamProbe, lookup: IPTVBetterVersionModel.AvailabilityLookup) {
        let probeName = probeName, seerrName = seerrName
        let probe: IPTVBetterVersionModel.StreamProbe = { _ in
            recorder.start(probeName)
            if let probeGate {
                await withTaskCancellationHandler { await probeGate.wait() } onCancel: { recorder.cancel(probeName) }
            }
            recorder.finish(probeName)
            return facts
        }
        let lookup: IPTVBetterVersionModel.AvailabilityLookup = { _ in
            recorder.start(seerrName)
            if let seerrGate {
                await withTaskCancellationHandler { await seerrGate.wait() } onCancel: { recorder.cancel(seerrName) }
            }
            recorder.finish(seerrName)
            return availability
        }
        return (probe, lookup)
    }

    private func makeModel(
        item: MediaItem, probe: IPTVBetterVersionModel.StreamProbe?,
        lookup: @escaping IPTVBetterVersionModel.AvailabilityLookup,
        allowed: Flag? = nil, deadline: Duration = .seconds(30)
    ) -> IPTVBetterVersionModel {
        let allowed = allowed ?? Flag()
        return IPTVBetterVersionModel(
            item: item, seerrSubject: item, lookupAvailability: lookup, probeStream: probe,
            isAllowed: { allowed.value }, deadline: deadline
        )!
    }

    // MARK: Concurrency

    func testNothingIsReadBeforeTheSheetStarts() {
        let recorder = Recorder()
        let f = fakes(recorder: recorder)
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
        XCTAssertEqual(recorder.startedCount, 0)
        XCTAssertEqual(model.stream, .scanning)
        XCTAssertEqual(model.seerr, .checking)
    }

    func testBothLookupsStartBeforeEitherFinishes() async {
        let recorder = Recorder()
        let probeGate = Gate(), seerrGate = Gate()
        let f = fakes(
            recorder: recorder, probeGate: probeGate, seerrGate: seerrGate,
            facts: ProbedStreamFacts(videoWidth: 1920, videoHeight: 1080, audioCodec: "aac", audioChannels: 2)
        )
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
        model.start()
        await waitUntil("both lookups started") { recorder.hasStarted("probe") && recorder.hasStarted("seerr") }
        XCTAssertEqual(model.stream, .scanning)
        XCTAssertEqual(model.seerr, .checking)

        probeGate.open()
        seerrGate.open()
        await waitUntil("both results published") {
            model.stream != .scanning && model.seerr != .checking
        }
        XCTAssertEqual(model.verdict, .belowTarget)
        XCTAssertEqual(model.seerr, .status(.request))
    }

    func testDismissCancelsBothLookups() async {
        let recorder = Recorder()
        let f = fakes(recorder: recorder, probeGate: Gate(), seerrGate: Gate())
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
        model.start()
        await waitUntil("both lookups started") { recorder.hasStarted("probe") && recorder.hasStarted("seerr") }
        model.cancel()
        await waitUntil("both lookups cancelled") { recorder.hasCancelled("probe") && recorder.hasCancelled("seerr") }
        await waitUntil("both fakes returned, so the group can finish") {
            recorder.hasFinished("probe") && recorder.hasFinished("seerr")
        }
    }

    func testDeadlineCancelsProbeWhileSeerrKeepsRunning() async {
        let recorder = Recorder()
        let f = fakes(recorder: recorder, probeGate: Gate(), seerrGate: Gate())
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup, deadline: .milliseconds(50))
        model.start()
        await waitUntil("deadline published and probe cancelled") {
            model.stream == .unknown && recorder.hasCancelled("probe")
        }
        XCTAssertEqual(model.seerr, .checking)
        XCTAssertFalse(recorder.hasCancelled("seerr"), "Seerr lookup continues independently")
        model.cancel()
        await waitUntil("Seerr cancelled on dismiss") { recorder.hasCancelled("seerr") }
    }

    func testDeadlinePublishesUnknownEvenWhileTheProbeIgnoresCancellation() async {
        let release = Gate()
        let stubbornProbe: IPTVBetterVersionModel.StreamProbe = { _ in
            // Ignores cancellation, like an engine read that only stops at its own bound.
            await Task.detached { await release.wait() }.value
            return nil
        }
        let f = fakes(recorder: Recorder(), seerrGate: Gate())
        let model = makeModel(item: movie(), probe: stubbornProbe, lookup: f.lookup, deadline: .milliseconds(50))
        model.start()
        await waitUntil("deadline published without waiting for the probe") { model.stream == .unknown }
        XCTAssertEqual(model.seerr, .checking)
        release.open()
        model.cancel()
    }

    func testRequestIsDisabledWhileSeerrIsChecking() async {
        let recorder = Recorder()
        let seerrGate = Gate()
        let f = fakes(recorder: recorder, seerrGate: seerrGate)
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
        model.start()
        await waitUntil("Seerr started") { recorder.hasStarted("seerr") }
        XCTAssertEqual(model.seerr, .checking)
        XCTAssertTrue(model.showsRequest)
        XCTAssertFalse(model.canRequest)
        XCTAssertFalse(model.requestIsDefaultFocus)
        var submitted = 0
        XCTAssertFalse(model.submitRequest { submitted += 1 })
        XCTAssertEqual(submitted, 0)

        seerrGate.open()
        await waitUntil("Seerr answered") { model.seerr != .checking }
        XCTAssertTrue(model.canRequest)
        model.cancel()
    }

    func testProbeDeadlineReadsAsUnknown() async {
        let recorder = Recorder()
        let f = fakes(recorder: recorder, probeGate: Gate())
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup, deadline: .milliseconds(50))
        model.start()
        await waitUntil("deadline reached") { model.stream == .unknown && model.seerr != .checking }
        XCTAssertEqual(model.verdict, .unknown)
        XCTAssertTrue(model.canRequest)
        XCTAssertTrue(model.requestIsDefaultFocus)
        model.cancel()
    }

    func testFailedProbeReadsAsUnknown() async {
        let recorder = Recorder()
        let f = fakes(recorder: recorder, facts: nil)
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
        model.start()
        await waitUntil("probe finished") { model.stream == .unknown }
    }

    func testItemFactsWithResolutionSkipTheProbe() async {
        let recorder = Recorder()
        let f = fakes(recorder: recorder)
        let item = movie(info: resolutionInfo(width: 1920, height: 1080))
        let model = makeModel(item: item, probe: f.probe, lookup: f.lookup)
        XCTAssertEqual(model.stream, .known(item.mediaInfo!))
        model.start()
        await waitUntil("Seerr answered") { model.seerr != .checking }
        XCTAssertFalse(recorder.hasStarted("probe"))
        XCTAssertEqual(model.verdict, .belowTarget)
    }

    func testItemWithoutResolutionProbesAndMergesFacts() async {
        let recorder = Recorder()
        var info = MediaSourceMetadata(bitrate: 4_000_000)
        info.container = "mkv"
        let f = fakes(
            recorder: recorder,
            facts: ProbedStreamFacts(videoWidth: 3840, videoHeight: 2160, audioCodec: "truehd", audioChannels: 8)
        )
        let model = makeModel(item: movie(info: info), probe: f.probe, lookup: f.lookup)
        model.start()
        await waitUntil("probe and Seerr finished") { model.stream != .scanning && model.seerr != .checking }
        XCTAssertEqual(model.verdict, .meetsTarget)
        guard case .known(let merged) = model.stream else { return XCTFail("expected known facts") }
        XCTAssertEqual(merged.container, "mkv")
        XCTAssertFalse(model.requestIsDefaultFocus, "Close is the default when the stream meets the target")
        XCTAssertTrue(model.canRequest, "Request stays available")
    }

    func testProviderWithoutProbeIsUnknownWithoutScanning() {
        let f = fakes(recorder: Recorder())
        let model = makeModel(item: movie(), probe: nil, lookup: f.lookup)
        XCTAssertEqual(model.stream, .unknown)
    }

    // MARK: Policy

    func testStaleResultsAfterPolicyFlipAreDropped() async {
        let recorder = Recorder()
        let probeGate = Gate(), seerrGate = Gate()
        let f = fakes(
            recorder: recorder, probeGate: probeGate, seerrGate: seerrGate,
            facts: ProbedStreamFacts(videoWidth: 3840, videoHeight: 2160, audioCodec: "truehd")
        )
        let allowed = Flag()
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup, allowed: allowed)
        model.start()
        await waitUntil("both lookups started") { recorder.hasStarted("probe") && recorder.hasStarted("seerr") }

        allowed.value = false
        probeGate.open()
        seerrGate.open()
        await waitUntil("sheet revoked") { model.isRevoked }
        XCTAssertEqual(model.stream, .scanning)
        XCTAssertEqual(model.seerr, .checking)
        XCTAssertFalse(model.canRequest)
    }

    func testSubmitRechecksThePolicy() async {
        let f = fakes(recorder: Recorder())
        let allowed = Flag()
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup, allowed: allowed)
        model.start()
        await waitUntil("Seerr answered") { model.seerr != .checking }
        var submitted = 0
        XCTAssertTrue(model.submitRequest { submitted += 1 })
        XCTAssertEqual(submitted, 1)

        allowed.value = false
        XCTAssertFalse(model.submitRequest { submitted += 1 })
        XCTAssertEqual(submitted, 1)
        XCTAssertTrue(model.isRevoked)
    }

    // MARK: Seerr

    func testSeerrAvailableHidesRequest() async {
        let f = fakes(recorder: Recorder(), availability: MediaRequestAvailability(status: .available))
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
        model.start()
        await waitUntil("Seerr answered") { model.seerr != .checking }
        XCTAssertEqual(model.seerr, .inLibrary)
        XCTAssertFalse(model.canRequest)
        XCTAssertFalse(model.requestIsDefaultFocus)
    }

    func testSeerrRequestedAndDownloadingHideRequest() async {
        for (status, progress) in [(MediaAvailabilityStatus.pending, nil), (.processing, 0.4)] as [(MediaAvailabilityStatus, Double?)] {
            let f = fakes(
                recorder: Recorder(),
                availability: MediaRequestAvailability(
                    status: status, downloadProgress: progress, hasDownloadActivity: progress != nil
                )
            )
            let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
            model.start()
            await waitUntil("Seerr answered") { model.seerr != .checking }
            XCTAssertFalse(model.canRequest, "\(status)")
            if case .status(let presentation) = model.seerr {
                XCTAssertFalse(presentation.isActionable)
            } else {
                XCTFail("expected a status for \(status)")
            }
        }
    }

    func testSeerrFailureKeepsRequestOffered() async {
        let f = fakes(recorder: Recorder(), availability: nil)
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
        model.start()
        await waitUntil("Seerr answered") { model.seerr != .checking }
        XCTAssertEqual(model.seerr, .failed)
        XCTAssertTrue(model.canRequest)
    }

    func testBelowTargetMakesRequestTheDefaultFocus() async {
        let f = fakes(
            recorder: Recorder(),
            facts: ProbedStreamFacts(videoWidth: 1920, videoHeight: 1080, audioCodec: "ac3", audioChannels: 6)
        )
        let model = makeModel(item: movie(), probe: f.probe, lookup: f.lookup)
        model.start()
        await waitUntil("probe and Seerr finished") { model.stream != .scanning && model.seerr != .checking }
        XCTAssertEqual(model.verdict, .belowTarget)
        XCTAssertTrue(model.requestIsDefaultFocus)
    }
}

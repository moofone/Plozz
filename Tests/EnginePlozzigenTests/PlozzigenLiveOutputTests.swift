import AetherEngine
import CoreModels
import FeaturePlayback
import XCTest
@testable import EnginePlozzigen

final class PlozzigenLiveOutputTests: XCTestCase {
    @MainActor
    func testFirstFrameReleasesChannelAudioWithoutWaitingForProgressReporting() async throws {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "no-chapters", withExtension: "mp4", subdirectory: "Fixtures"
        ))
        let decoder = try PlozzigenVideoEngine()
        let channel = LibraryLiveChannelEngine(engine: decoder)
        defer { channel.stop() }
        var readinessChanges = 0
        channel.onLiveOutputReadinessChanged = { readinessChanges += 1 }
        await channel.load(
            request: PlaybackRequest(item: .init(id: "channel", title: "Fixture", kind: .movie), streamURL: url),
            startPosition: 0
        )
        let deadline = ContinuousClock.now + .seconds(20)
        while !channel.hasPresentedVideoFrame, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(channel.hasPresentedVideoFrame)
        let audioDeadline = ContinuousClock.now + .seconds(1)
        while readinessChanges == 0, ContinuousClock.now < audioDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(readinessChanges, 1, "The initially muted output must become audible at first-frame readiness.")
        channel.stop()
        await channel.drainTransport()
    }

    func testEveryCushionPreservesRoutingStorageAndAudioPolicy() throws {
        for path in ["live.ts", "live.m3u8"] {
            let url = try XCTUnwrap(URL(string: "https://example.invalid/\(path)"))
            for buffer in LivePlaybackBuffer.allCases {
                let options = PlozzigenVideoEngine.liveLoadOptions(
                    httpHeaders: ["X-Fixture": "live"], url: url, buffer: buffer
                )
                XCTAssertEqual(options.liveEdgeCushionSeconds, buffer.seconds)
                XCTAssertTrue(options.isLive)
                XCTAssertEqual(options.nativeRemoteHLS, path.hasSuffix("m3u8"))
                XCTAssertEqual(options.objectAudioRendering, .off)
                XCTAssertNil(options.forwardBufferSegments)
                XCTAssertNil(options.sessionCacheByteBudget)
                XCTAssertNil(options.dvrWindowSeconds)
                XCTAssertEqual(options.softwarePacketCacheStorage, .automatic)
            }
        }
    }

    @MainActor
    func testAdaptiveCushionAppliesToAutomaticOnlyAndFollowsRecordedStalls() throws {
        let suite = "PlozzigenLiveOutputTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = LiveBufferAdaptationScope(
            namespace: nil, sourceID: "source", store: LiveBufferAdaptationStore(defaults: defaults)
        )
        var preference = LivePlaybackBuffer.automatic
        let engine = try PlozzigenVideoEngine(
            liveBufferPreference: { preference }, liveAdaptiveCushion: { scope.targetSeconds() }
        )
        defer { engine.stop() }
        XCTAssertNil(engine.liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds)
        XCTAssertNil(engine.liveStartupCushionSeconds)

        scope.recordStall()
        let adapted = engine.liveLoadOptions(httpHeaders: [:])
        XCTAssertEqual(adapted.liveEdgeCushionSeconds, 4, "a stall must raise the next tune's cushion")
        XCTAssertEqual(engine.liveStartupCushionSeconds, 4)
        XCTAssertEqual(engine.liveStartupBuffer, .automatic)

        preference = .tenSeconds
        XCTAssertEqual(engine.liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds, 10)
        XCTAssertEqual(engine.liveStartupCushionSeconds, 10)
        engine.stop()
        XCTAssertNil(engine.liveStartupCushionSeconds)
    }

    @MainActor
    func testCushionAndStartupAllowanceAreSampledTogetherForEachLoadAndResetOnStop() throws {
        var preference = LivePlaybackBuffer.automatic
        let engine = try PlozzigenVideoEngine(liveBufferPreference: { preference })
        defer { engine.stop() }
        XCTAssertEqual(engine.liveStartupBuffer, .automatic)
        XCTAssertNil(engine.liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds)
        preference = .fortyFiveSeconds
        let options = engine.liveLoadOptions(httpHeaders: [:])
        XCTAssertEqual(options.liveEdgeCushionSeconds, 45)
        XCTAssertEqual(engine.liveStartupBuffer, .fortyFiveSeconds)
        preference = .tenSeconds
        XCTAssertEqual(engine.liveStartupBuffer, .fortyFiveSeconds)
        XCTAssertEqual(options.liveEdgeCushionSeconds, 45)
        XCTAssertEqual(engine.liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds, 10)
        XCTAssertEqual(engine.liveStartupBuffer, .tenSeconds)
        engine.stop()
        XCTAssertEqual(engine.liveStartupBuffer, .automatic)
        XCTAssertNil(try PlozzigenVideoEngine().liveLoadOptions(httpHeaders: [:]).liveEdgeCushionSeconds)
    }

    func testLiveLoadOptionsOptIntoAetherFastJoinForSingleChannelLiveOnly() throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1/opaque.ts"))
        var options = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: url)
        XCTAssertTrue(options.liveFastJoin)
        XCTAssertEqual(options.liveJoinProfile, .fastZap)

        PlozzigenVideoEngine.applyLiveOutputPolicy(LiveChannelOutputPolicy(), to: &options)
        XCTAssertTrue(options.liveFastJoin, "the single-channel player keeps the fast join")

        // tvOS initial Watch from the guide and inline previews suppress display matching while
        // still being single-channel live sessions — they must retain fast join.
        PlozzigenVideoEngine.applyLiveOutputPolicy(
            LiveChannelOutputPolicy(isAudible: true, suppressesDisplayMatching: true, allowsFastJoin: true),
            to: &options)
        XCTAssertTrue(options.liveFastJoin, "display-matching suppression alone must not disable fast join")

        // A multiview tile (even the display-owning pane 1) explicitly opts out of fast join.
        PlozzigenVideoEngine.applyLiveOutputPolicy(
            LiveChannelOutputPolicy(isAudible: true, suppressesDisplayMatching: false, allowsFastJoin: false),
            to: &options)
        XCTAssertFalse(options.liveFastJoin, "a multiview tile keeps today's join")
    }

    func testOnDemandLoadOptionsDoNotUseAetherFastJoin() {
        XCTAssertFalse(PlozzigenVideoEngine.onDemandLoadOptions().liveFastJoin)
    }

    func testLiveLoadOptionsSoftwareDecodeHintDisablesNativeRemoteHLS() throws {
        let playlist = try XCTUnwrap(URL(string: "http://127.0.0.1/opaque.m3u8"))
        let automatic = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: playlist)
        XCTAssertTrue(automatic.nativeRemoteHLS)
        XCTAssertEqual(automatic.preferredDecodePath, .automatic)

        let software = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: playlist, decodeHint: .software)
        XCTAssertFalse(software.nativeRemoteHLS, "the bypass demuxes nothing, so .software has nothing to act on")
        XCTAssertEqual(software.preferredDecodePath, .software)
        XCTAssertTrue(software.isLive)
    }

    func testRawTransportStreamsDoNotUseTheHLSOnlyNativeBypass() throws {
        for suffix in ["ts", "m2ts", "mts", "TS"] {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1/opaque.\(suffix)"))
            let options = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: url)
            XCTAssertTrue(options.isLive)
            XCTAssertEqual(options.objectAudioRendering, .off)
            XCTAssertFalse(options.nativeRemoteHLS, suffix)
            XCTAssertEqual(options.liveJoinProfile, .fastZap, suffix)
        }
        let playlist = try XCTUnwrap(URL(string: "http://127.0.0.1/opaque.m3u8"))
        XCTAssertTrue(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: playlist).nativeRemoteHLS)
        let opaque = try XCTUnwrap(URL(string: "http://127.0.0.1/extensionless"))
        XCTAssertFalse(PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: opaque).nativeRemoteHLS)
        let detected = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:], url: opaque, sourceFormat: .hls)
        XCTAssertTrue(detected.nativeRemoteHLS)
        XCTAssertEqual(detected.objectAudioRendering, .off)
        XCTAssertEqual(detected.liveJoinProfile, .standard)
    }

    func testOutputPoliciesLeavePanelModeInferenceToAether() {
        for var options in [
            LoadOptions(matchContentEnabled: true),
            PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:]),
        ] {
            for suppressesDisplayMatching in [true, false] {
                PlozzigenVideoEngine.applyLiveOutputPolicy(
                    .init(isAudible: true, sharesAudioSession: false,
                          suppressesDisplayMatching: suppressesDisplayMatching),
                    to: &options)
                XCTAssertFalse(options.panelIsInHDRMode)
                XCTAssertTrue(options.attemptsHDRMasterOnUnprovenPanel)
                #if os(tvOS)
                XCTAssertEqual(options.displayCriteriaOwner, suppressesDisplayMatching ? .host : .engine)
                #else
                XCTAssertEqual(options.displayCriteriaOwner, .engine)
                #endif
                XCTAssertEqual(options.suppressDisplayCriteria, suppressesDisplayMatching)
                XCTAssertEqual(options.matchContentEnabled, !suppressesDisplayMatching)
            }
        }
    }

    func testScheduledFilesAndNetworkStreamsShareDisplaySuppression() {
        var file = LoadOptions(matchContentEnabled: true)
        var stream = PlozzigenVideoEngine.liveLoadOptions(httpHeaders: [:])
        PlozzigenVideoEngine.applyLiveOutputPolicy(
            .init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true), to: &file
        )
        PlozzigenVideoEngine.applyLiveOutputPolicy(
            .init(isAudible: true, sharesAudioSession: true, suppressesDisplayMatching: true), to: &stream
        )
        XCTAssertTrue(file.suppressDisplayCriteria)
        XCTAssertTrue(stream.suppressDisplayCriteria)
        XCTAssertFalse(file.matchContentEnabled)
        XCTAssertFalse(stream.matchContentEnabled)
        XCTAssertTrue(stream.isLive)
        XCTAssertFalse(file.isLive)
    }

    func testSinglePlayerPolicyPreservesMatchingOnSubsequentLoad() {
        var options = LoadOptions(matchContentEnabled: false)
        options.suppressDisplayCriteria = true
        PlozzigenVideoEngine.applyLiveOutputPolicy(.init(), to: &options)
        XCTAssertTrue(options.matchContentEnabled)
        XCTAssertFalse(options.suppressDisplayCriteria)
    }
}

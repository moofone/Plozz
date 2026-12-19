@testable import AetherEngine
import CoreModels
import FeaturePlayback
import XCTest
@testable import EnginePlozzigen

@MainActor
final class SpatialAudioLayoutPreferenceTests: XCTestCase {
    func testOptionalEngineComponentsAreExcluded() {
        #if PLOZZ_LOCAL_OBJECT_AUDIO && DEBUG
        XCTAssertTrue(AetherEngine.OptionalComponent.trueHDObjectAudio.isBuiltIn,
                      "Expected TrueHDObjectAudio trait to be built in when PLOZZ_LOCAL_OBJECT_AUDIO=1")
        XCTAssertTrue(AetherEngine.OptionalComponent.dtsxObjectAudio.isBuiltIn,
                      "Expected DTSXObjectAudio trait to be built in when PLOZZ_LOCAL_OBJECT_AUDIO=1")
        #else
        XCTAssertFalse(AetherEngine.OptionalComponent.trueHDObjectAudio.isBuiltIn)
        XCTAssertFalse(AetherEngine.OptionalComponent.dtsxObjectAudio.isBuiltIn)
        #endif
        XCTAssertFalse(AetherEngine.OptionalComponent.dualLayerDolbyVision.isBuiltIn)
        XCTAssertFalse(AetherEngine.OptionalComponent.dolbyVisionStillReshaping.isBuiltIn)
    }

    func testStillExtractionRequiresAnOrdinaryBaseLayer() {
        XCTAssertFalse(FrameDecodeContext.yieldsStill(dolbyVisionNoBaseLayer: true))
        XCTAssertTrue(FrameDecodeContext.yieldsStill(dolbyVisionNoBaseLayer: false))
    }

    func testLegacyLayoutsCannotEnableHeightConversionAcrossProvidersAndDownloads() throws {
        let defaults = UserDefaults.standard
        let previousLayout = defaults.object(forKey: SpatialAudioLayoutStore.storageKey)
        defer { defaults.set(previousLayout, forKey: SpatialAudioLayoutStore.storageKey) }
        let store = SpatialAudioLayoutStore(defaults: defaults)
        let engine = try PlozzigenVideoEngine()
        defer { engine.stop() }
        defaults.removeObject(forKey: SpatialAudioLayoutStore.storageKey)
        let earlier = engine.onDemandLoadOptions(for: request)
        #if PLOZZ_LOCAL_OBJECT_AUDIO && DEBUG
        XCTAssertEqual(earlier.objectAudioRendering, .render(.l714))
        for layout in SpatialAudioLayout.allCases {
            store.save(layout)
            let expected = try XCTUnwrap(SpatialSpeakerLayout(rawValue: layout.rawValue))
            XCTAssertEqual(engine.onDemandLoadOptions(for: request).objectAudioRendering, .render(expected))
        }
        #else
        for layout in SpatialAudioLayout.allCases {
            store.save(layout)
            for provider: ProviderKind in [.jellyfin, .emby, .plex, .silo, .mediaShare] {
                for channels: Int? in [nil, 2, 6, 8] {
                    var request = request
                    request.sourceProvider = provider
                    request.sourceMetadata = .init(audio: .init(codec: "dts", channels: channels))
                    XCTAssertEqual(engine.onDemandLoadOptions(for: request).objectAudioRendering, .off)
                    request.streamURL = URL(fileURLWithPath: "/fixture/download.mkv")
                    XCTAssertEqual(engine.onDemandLoadOptions(for: request).objectAudioRendering, .off)
                }
            }
        }
        XCTAssertEqual(earlier.objectAudioRendering, .off)
        #endif
    }

    func testEveryOutputPolicyKeepsHeightConversionOffAndPreservesOrdinaryBridge() {
        #if PLOZZ_LOCAL_OBJECT_AUDIO && DEBUG
        let defaults = UserDefaults.standard
        let previousLayout = defaults.object(forKey: SpatialAudioLayoutStore.storageKey)
        defaults.removeObject(forKey: SpatialAudioLayoutStore.storageKey)
        defer { defaults.set(previousLayout, forKey: SpatialAudioLayoutStore.storageKey) }
        #endif
        for lossless in [false, true] {
            for policy in [
                LiveChannelOutputPolicy(isAudible: true),
                .init(isAudible: false),
                .init(isAudible: true, sharesAudioSession: true),
                .init(isAudible: false, sharesAudioSession: true)
            ] {
                let options = PlozzigenVideoEngine.onDemandLoadOptions(
                    losslessAudioEnabled: lossless, outputPolicy: policy
                )
                #if PLOZZ_LOCAL_OBJECT_AUDIO && DEBUG
                let expected: ObjectAudioRendering = (policy.isAudible && !policy.sharesAudioSession)
                    ? .render(.l714)
                    : .off
                XCTAssertEqual(options.objectAudioRendering, expected)
                #else
                XCTAssertEqual(options.objectAudioRendering, .off)
                #endif
                XCTAssertEqual(options.audioBridgeMode, lossless ? .lossless : .surroundCompat)
            }
        }
    }

    func testHeightConversionStaysOffForOnDemandAndLiveStreams() {
        #if PLOZZ_LOCAL_OBJECT_AUDIO && DEBUG
        let defaults = UserDefaults.standard
        let previousLayout = defaults.object(forKey: SpatialAudioLayoutStore.storageKey)
        defaults.removeObject(forKey: SpatialAudioLayoutStore.storageKey)
        defer { defaults.set(previousLayout, forKey: SpatialAudioLayoutStore.storageKey) }
        #endif
        let onDemand = PlozzigenVideoEngine.onDemandLoadOptions()
        #if PLOZZ_LOCAL_OBJECT_AUDIO && DEBUG
        XCTAssertEqual(onDemand.objectAudioRendering, .render(.l714))
        #else
        XCTAssertEqual(onDemand.objectAudioRendering, .off)
        #endif
        XCTAssertFalse(onDemand.preferDualLayerDolbyVision)
        for suffix in ["ts", "m3u8"] {
            let options = PlozzigenVideoEngine.liveLoadOptions(
                httpHeaders: [:], url: URL(string: "https://example.invalid/live.\(suffix)")
            )
            XCTAssertEqual(options.objectAudioRendering, .off)
        }
    }

    func testActualRenderedPipelineLabelsAreRecognized() {
        for bed in SpatialSpeakerLayout.allCases {
            for codec in ["truehd", "dts"] {
                let track = TrackInfo(id: 0, name: "English", codec: codec, language: "en", isDefault: true)
                for (route, expected): (SoftwareAtmosRoute, LocalizedStringResource) in [
                    (.pcmBed(bed), "Rendered to PCM"), (.apac(bed), "Lossy encoding")
                ] {
                    let pipeline = AetherEngine.softwareAudioDecoderLabel(
                        audioTracks: [track], activeIndex: 0, route: route
                    )
                    XCTAssertEqual(PlaybackDiagnostics(
                        audioPipelineDescription: pipeline, mode: .plozzigen
                    ).audioEncodingDescription, expected)
                }
            }
        }
    }

    private var request: PlaybackRequest {
        PlaybackRequest(item: MediaItem(id: "movie", title: "Fixture", kind: .movie),
                        streamURL: URL(string: "https://example.invalid/movie.mkv")!)
    }
}

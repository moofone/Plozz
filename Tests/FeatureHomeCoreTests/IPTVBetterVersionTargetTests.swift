import CoreModels
import XCTest
@testable import FeatureHomeCore

final class IPTVBetterVersionTargetTests: XCTestCase {
    private func info(
        width: Int? = nil, height: Int? = nil,
        audioCodec: String? = nil, profile: String? = nil, channels: Int? = nil
    ) -> MediaSourceMetadata {
        MediaSourceMetadata(
            video: MediaSourceMetadata.VideoStream(width: width, height: height),
            audio: MediaSourceMetadata.AudioStream(codec: audioCodec, profile: profile, channels: channels)
        )
    }

    private let movie = IPTVBetterVersionTarget(kind: .movie)!
    private let episode = IPTVBetterVersionTarget(kind: .episode)!

    func testOnlyMoviesAndEpisodesHaveATarget() {
        XCTAssertNil(IPTVBetterVersionTarget(kind: .series))
        XCTAssertNil(IPTVBetterVersionTarget(kind: .folder))
    }

    // MARK: Movie

    func testMovie4KWithTrueHDMeetsTarget() {
        XCTAssertEqual(
            movie.assess(info(width: 3840, height: 2160, audioCodec: "truehd", channels: 8)), .meetsTarget
        )
    }

    func testMovie4KWithAACIsBelowTarget() {
        XCTAssertEqual(
            movie.assess(info(width: 3840, height: 2160, audioCodec: "aac", channels: 2)), .belowTarget
        )
    }

    func testMovie1080pWithAtmosIsBelowTarget() {
        XCTAssertEqual(
            movie.assess(info(width: 1920, height: 1080, audioCodec: "eac3", profile: "Dolby Atmos", channels: 6)),
            .belowTarget
        )
    }

    func testCropped4KWidescreenCountsAs4K() {
        XCTAssertEqual(
            movie.assess(info(width: 3840, height: 1600, audioCodec: "truehd", channels: 8)), .meetsTarget
        )
    }

    func testMovieDolbyDigitalPlusWithoutAtmosIsLossy() {
        XCTAssertEqual(
            movie.assess(info(width: 3840, height: 2160, audioCodec: "eac3", channels: 6)), .belowTarget
        )
        XCTAssertEqual(
            movie.assess(info(width: 3840, height: 2160, audioCodec: "eac3", profile: "Dolby Digital Plus + Dolby Atmos")),
            .meetsTarget
        )
    }

    func testMovieDTSVariants() {
        XCTAssertEqual(
            movie.assess(info(width: 3840, height: 2160, audioCodec: "dts", profile: "DTS-HD MA")), .meetsTarget
        )
        XCTAssertEqual(
            movie.assess(info(width: 3840, height: 2160, audioCodec: "dts", profile: "DTS")), .belowTarget
        )
        XCTAssertEqual(
            movie.assess(info(width: 3840, height: 2160, audioCodec: "dts", profile: "DTS:X")), .meetsTarget
        )
        // A bare codec could still be a DTS-HD MA file: not guessed.
        XCTAssertEqual(movie.assess(info(width: 3840, height: 2160, audioCodec: "dts")), .unknown)
    }

    func testMovieLowResolutionIsBelowEvenWithoutAudioFacts() {
        XCTAssertEqual(movie.assess(info(width: 1920, height: 1080)), .belowTarget)
    }

    func testMovieLossyAudioIsBelowEvenWithoutResolution() {
        XCTAssertEqual(movie.assess(info(audioCodec: "ac3", channels: 6)), .belowTarget)
    }

    // MARK: Episode

    func testEpisode1080pSurroundMeetsTarget() {
        XCTAssertEqual(
            episode.assess(info(width: 1920, height: 1080, audioCodec: "ac3", channels: 6)), .meetsTarget
        )
    }

    func testEpisodeStereoIsBelowTarget() {
        XCTAssertEqual(
            episode.assess(info(width: 1920, height: 1080, audioCodec: "aac", channels: 2)), .belowTarget
        )
    }

    func testEpisode720pSurroundIsBelowTarget() {
        XCTAssertEqual(
            episode.assess(info(width: 1280, height: 720, audioCodec: "ac3", channels: 6)), .belowTarget
        )
    }

    // MARK: Unknown

    func testMissingFactsAreUnknown() {
        XCTAssertEqual(movie.assess(nil), .unknown)
        XCTAssertEqual(movie.assess(MediaSourceMetadata()), .unknown)
        XCTAssertEqual(episode.assess(nil), .unknown)
        // Resolution met but audio missing: not enough to say.
        XCTAssertEqual(movie.assess(info(width: 3840, height: 2160)), .unknown)
        XCTAssertEqual(episode.assess(info(width: 1920, height: 1080)), .unknown)
    }

    func testHasResolutionIgnoresDeclaredTierAndBitrate() {
        XCTAssertFalse(IPTVBetterVersionTarget.hasResolution(nil))
        XCTAssertFalse(IPTVBetterVersionTarget.hasResolution(MediaSourceMetadata(bitrate: 5_000_000, declaredResolution: "4K")))
        XCTAssertTrue(IPTVBetterVersionTarget.hasResolution(info(width: 1280, height: 720)))
    }

    // MARK: Summary

    func testStreamSummaryListsOnlyKnownFacts() {
        var facts = info(width: 1920, height: 1080, audioCodec: "aac", channels: 2)
        facts.video?.codec = "h264"
        facts.video?.videoRangeType = "SDR"
        XCTAssertEqual(IPTVBetterVersionTarget.streamSummary(facts), "1080p · SDR · H.264 · AAC 2.0")
        XCTAssertEqual(IPTVBetterVersionTarget.streamSummary(info(width: 3840, height: 1600)), "4K")
        XCTAssertNil(IPTVBetterVersionTarget.streamSummary(nil))
        XCTAssertNil(IPTVBetterVersionTarget.streamSummary(MediaSourceMetadata()))
    }
}

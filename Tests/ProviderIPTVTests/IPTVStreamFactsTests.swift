import CoreModels
import Foundation
import XCTest
@testable import ProviderIPTV

/// Xtream panels report each series episode's probed streams in `get_series_info` (`info.video`,
/// `info.audio`, `info.bitrate`). The fixtures are trimmed copies of real panel answers.
final class IPTVStreamFactsTests: XCTestCase {
    private static func object(_ json: String) throws -> IPTVObject {
        try JSONDecoder().decode(IPTVObject.self, from: Data(json.utf8))
    }

    private static let series = IPTVRecord(
        item: MediaItem(id: "series:26804", title: "Before", kind: .series, libraryID: "series"), streamID: "26804"
    )

    private static func episode(_ info: String) throws -> MediaItem {
        let season = IPTVMapping.season(series, number: 1)
        let entry = try object(#"{"id":"1142436","episode_num":1,"title":"The Imposter","container_extension":"mkv","info":"# + info + "}")
        return try IPTVMapping.episode(entry, series: series, season: season).item
    }

    /// A 4K HDR10 episode: HEVC Main 10 at 3840×1920 (2:1 frame), PQ transfer, E-AC-3 5.1.
    private static let ultraHD = #"""
    {"duration_secs":2154,"bitrate":25009,
     "video":{"codec_name":"hevc","profile":"2","codec_tag_string":"[0][0][0][0]","width":3840,"height":1920,
              "pix_fmt":"yuv420p10le","color_transfer":"smpte2084","field_order":"progressive",
              "avg_frame_rate":"24000/1001","r_frame_rate":"24000/1001"},
     "audio":{"codec_name":"eac3","profile":"1","channels":6,"channel_layout":"5.1(side)","sample_rate":"48000",
              "bit_rate":"256000","tags":{"language":"eng"}}}
    """#

    func testEpisodeKeepsThePanelsStreamFacts() throws {
        let item = try Self.episode(Self.ultraHD)
        let facts = try XCTUnwrap(item.mediaInfo)
        XCTAssertEqual(facts.container, "mkv")
        XCTAssertEqual(facts.video?.codec, "hevc")
        XCTAssertNil(facts.video?.codecTag, "Matroska's empty tag is not a FourCC.")
        XCTAssertEqual(facts.video?.profile, "Main 10")
        XCTAssertEqual(facts.video?.width, 3840)
        XCTAssertEqual(facts.video?.height, 1920)
        XCTAssertEqual(facts.video?.bitDepth, 10)
        XCTAssertEqual(facts.video?.isInterlaced, false)
        XCTAssertEqual(facts.video?.colorTransfer, "smpte2084")
        XCTAssertEqual(facts.video?.bitrate, 25_009_000, "The file's total stands in for the missing per-stream rate.")
        XCTAssertEqual(try XCTUnwrap(facts.video?.frameRate), 23.976, accuracy: 0.001)
        XCTAssertEqual(facts.audio?.codec, "eac3")
        XCTAssertNil(facts.audio?.profile, "A numeric ffprobe profile id is dropped.")
        XCTAssertEqual(facts.audio?.channels, 6)
        XCTAssertEqual(facts.audio?.sampleRate, 48_000)
        XCTAssertEqual(facts.audio?.bitrate, 256_000)
        XCTAssertEqual(facts.audio?.language, "eng")
        XCTAssertEqual(item.runtime, 2154)
        XCTAssertEqual(item.technicalBadges.map(\.accessibilityText), ["4K", "HDR10", "Dolby Digital+ 5.1"])
    }

    func testStandardDynamicRangeEpisodeReadsItsRealResolution() throws {
        let item = try Self.episode(#"""
        {"bitrate":2198,
         "video":{"codec_name":"h264","profile":"100","width":1280,"height":720,"pix_fmt":"yuv420p",
                  "bits_per_raw_sample":"8","color_transfer":"bt709","avg_frame_rate":"25/1"},
         "audio":{"codec_name":"aac","profile":"1","channels":2,"channel_layout":"stereo"}}
        """#)
        XCTAssertEqual(item.mediaInfo?.video?.profile, "High")
        XCTAssertEqual(item.mediaInfo?.video?.bitDepth, 8)
        XCTAssertEqual(item.mediaInfo?.video?.frameRate, 25)
        XCTAssertEqual(item.technicalBadges.map(\.label), ["720p", "SDR"], "Stereo is not a highlight.")
    }

    func testDolbyVisionConfigurationRecordIsKept() throws {
        let item = try Self.episode(#"""
        {"video":{"codec_name":"hevc","width":3840,"height":2160,"pix_fmt":"yuv420p10le","color_transfer":"smpte2084",
                  "side_data_list":[{"side_data_type":"DOVI configuration record","dv_profile":8,
                                     "dv_bl_signal_compatibility_id":1}]},
         "audio":null}
        """#)
        XCTAssertEqual(item.mediaInfo?.video?.dolbyVisionProfile, 8)
        XCTAssertEqual(item.mediaInfo?.video?.videoRangeType, "DOVIWithHDR10")
        XCTAssertNil(item.mediaInfo?.audio)
        XCTAssertEqual(item.technicalBadges.map(\.accessibilityText), ["4K", "Dolby Vision HDR10"])
    }

    func testPanelWithoutStreamFactsStoresNone() throws {
        let movie = IPTVRecord(
            item: MediaItem(id: "movie:1", title: "Movie", kind: .movie, libraryID: "movies"),
            streamID: "1", container: "mkv"
        )
        let enriched = IPTVMapping.enrich(movie, with: try Self.object(
            #"{"plot":"Plot","bitrate":9150,"duration_secs":6000,"video":null,"audio":null}"#
        ))
        XCTAssertNil(enriched.item.mediaInfo, "A bare bitrate says nothing about the picture; nothing is invented.")
        XCTAssertEqual(enriched.item.runtime, 6000)
    }

    func testSeriesInfoNeverCarriesFileFacts() throws {
        let enriched = IPTVMapping.enrich(Self.series, with: try Self.object(
            #"{"plot":"Plot","video":{"codec_name":"hevc","width":3840,"height":2160}}"#
        ))
        XCTAssertNil(enriched.item.mediaInfo)
    }
}

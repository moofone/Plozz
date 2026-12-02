import XCTest
@testable import FeatureLiveTVCore

final class LiveTVLogoQualityTests: XCTestCase {
    private func candidate(_ source: LiveTVLogoSource, _ name: String, _ size: LiveTVLogoSize?) -> LiveTVLogoCandidate {
        LiveTVLogoCandidate(source: source, url: URL(string: "https://example.invalid/\(name)")!, size: size)
    }

    func testAVectorBeatsA96PixelProviderLogo() {
        let chosen = LiveTVLogoQuality.choose([
            candidate(.provider, "provider.jpg", .raster(width: 96, height: 96)), candidate(.wikidata, "wiki.svg", .vector)
        ])
        XCTAssertEqual(chosen?.source, .wikidata)
    }

    func testAnOverrideBeatsEverything() {
        let chosen = LiveTVLogoQuality.choose([
            candidate(.wikidata, "wiki.svg", .vector), candidate(.override, "mine.png", .raster(width: 20, height: 20)),
            candidate(.tmdb, "tmdb.png", .raster(width: 2_000, height: 800))
        ])
        XCTAssertEqual(chosen?.source, .override)
    }

    func testCrispCandidatesKeepSourceOrder() {
        let chosen = LiveTVLogoQuality.choose([
            candidate(.wikidata, "wiki.svg", .vector), candidate(.tmdb, "tmdb.png", .raster(width: 800, height: 300)),
            candidate(.curated, "curated.png", .raster(width: 1_000, height: 400))
        ])
        XCTAssertEqual(chosen?.source, .curated)
    }

    func testASoftTMDBLogoLosesToAVectorOfTheSameChannel() {
        let chosen = LiveTVLogoQuality.choose([
            candidate(.tmdb, "tmdb.png", .raster(width: 180, height: 60)), candidate(.wikidata, "wiki.svg", .vector)
        ])
        XCTAssertEqual(chosen?.source, .wikidata)
    }

    func testARealLogoBelowTheTargetStillBeatsTheProvidersLogo() {
        let chosen = LiveTVLogoQuality.choose([
            candidate(.provider, "provider.jpg", .raster(width: 96, height: 96)), candidate(.tmdb, "tmdb.png", .raster(width: 150, height: 50))
        ])
        XCTAssertEqual(chosen?.source, .tmdb)
    }

    func testAnUnmeasuredLogoBeatsAMeasuredSoftOne() {
        let chosen = LiveTVLogoQuality.choose([
            candidate(.tmdb, "tmdb.png", .raster(width: 150, height: 50)), candidate(.wikidata, "wiki.png", nil)
        ])
        XCTAssertEqual(chosen?.source, .wikidata)
    }

    func testTheLargerSoftRasterWins() {
        let chosen = LiveTVLogoQuality.choose([
            candidate(.tmdb, "small.png", .raster(width: 100, height: 40)), candidate(.xmltv, "bigger.png", .raster(width: 300, height: 90))
        ])
        XCTAssertEqual(chosen?.source, .xmltv)
    }

    func testOnlyAProviderLogoIsUsedWhenNothingElseExists() {
        XCTAssertEqual(LiveTVLogoQuality.choose([candidate(.provider, "p.jpg", .raster(width: 96, height: 96))])?.source, .provider)
        XCTAssertNil(LiveTVLogoQuality.choose([]))
    }

    func testCrispnessUsesTheLimitingAxis() {
        XCTAssertFalse(LiveTVLogoQuality.isCrisp(.raster(width: 96, height: 96), for: .guide))
        XCTAssertTrue(LiveTVLogoQuality.isCrisp(.raster(width: 400, height: 90), for: .guide), "wide enough along the width")
        XCTAssertTrue(LiveTVLogoQuality.isCrisp(.raster(width: 120, height: 110), for: .guide), "tall enough along the height")
        XCTAssertTrue(LiveTVLogoQuality.isCrisp(.vector, for: .hero))
        XCTAssertFalse(LiveTVLogoQuality.isCrisp(.raster(width: 400, height: 90), for: .hero))
    }

    func testNoUpscalingOfARasterAndTheCommonsCap() {
        XCTAssertEqual(LiveTVLogoQuality.renditionWidth(for: .raster(width: 300, height: 100), target: .hero), 300, "never above its own width")
        XCTAssertEqual(LiveTVLogoQuality.renditionWidth(for: .vector, target: .hero), 702)
        XCTAssertEqual(LiveTVLogoQuality.renditionWidth(for: .vector, target: LiveTVLogoTarget(width: 5_000, height: 100)), 1_024)
        XCTAssertEqual(LiveTVLogoQuality.renditionWidth(for: nil, target: .guide), 328)
    }

    func testTheBestProviderLogoPerBrandIsTheLargest() {
        func row(_ brand: String, _ name: String, _ size: LiveTVLogoSize?) -> LiveTVProviderLogoPicker.Row {
            .init(brand: brand, url: URL(string: "https://example.invalid/\(name)")!, size: size)
        }
        let best = LiveTVProviderLogoPicker.bestPerBrand([
            row("cbc", "a", .raster(width: 96, height: 96)), row("cbc", "b", .raster(width: 400, height: 200)),
            row("ctv", "c", .raster(width: 96, height: 96)), row("ctv", "d", .vector), row("ctv", "e", .raster(width: 900, height: 900)),
            row("global", "f", nil)
        ])
        XCTAssertEqual(best["cbc"]?.lastPathComponent, "b")
        XCTAssertEqual(best["ctv"]?.lastPathComponent, "d")
        XCTAssertNil(best["global"], "an unmeasured brand keeps each row's own logo")
    }
}

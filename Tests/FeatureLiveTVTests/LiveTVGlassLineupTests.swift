import FeatureLiveTVCore
import XCTest
@testable import FeatureLiveTV

final class LiveTVGlassLineupLogicTests: XCTestCase {
    func testPageGeometryIsThePaddedTitleSubtitleAndSearchRow() {
        XCTAssertEqual(LiveTVGlassLineupMetrics.fixedRowTop, 48 + 52 + 14 + 34 + 22, "the mockup's topY")
        XCTAssertEqual(LiveTVGlassLineupMetrics.padding, 48)
        XCTAssertEqual(LiveTVGlassLineupMetrics.sheetSize(canvas: CGSize(width: 1_920, height: 1_080)), CGSize(width: 1_840, height: 1_000))
        XCTAssertEqual(LiveTVGlassLineupMetrics.fixedHeight, LiveTVGlassLineupMetrics.fixedRowTop + 56 + 18)
    }

    func testCopyMatchesTheMockup() {
        XCTAssertEqual(LiveTVGlassLineupText.title, "My Channels")
        XCTAssertEqual(LiveTVGlassLineupText.subtitle, "Only these channels are loaded, given guides and searched.")
        XCTAssertEqual(LiveTVGlassLineupText.findCountry, "Find a country")
        XCTAssertEqual(LiveTVGlassLineupText.apply, "Apply")
        XCTAssertEqual(LiveTVGlassLineupText.noMatch("zz"), "No countries match “zz”")
        XCTAssertEqual(LiveTVGlassLineupText.withoutCountryNote, "Kept unless you remove them — the 4K groups are here.")
        XCTAssertEqual(LiveTVGlassLineupText.adultNote, "Off unless turned on with the Parental PIN. Never on Kids profiles.")
        XCTAssertEqual(LiveTVGlassLineupText.alwaysKeep, "Always Keep")
        XCTAssertTrue(LiveTVGlassLineupText.count(kept: 14_835, total: 31_330).hasSuffix("channels"))
        XCTAssertTrue(LiveTVGlassLineupText.count(kept: 3, total: 9).hasPrefix("3 of 9"))
    }

    func testSourcePagesAndPlaysFirstCopyMatchesTheMockup() {
        XCTAssertEqual(LiveTVGlassLineupText.pageSubtitle(.logo), "Each channel takes its logo from the first source below that has one.")
        XCTAssertEqual(LiveTVGlassLineupText.pageSubtitle(.guide), "Each channel takes its listings from the first source below that has them.")
        XCTAssertEqual(LiveTVGlassLineupText.sourceName("wikidata"), "Wikipedia")
        XCTAssertEqual(LiveTVGlassLineupText.sourceName("extraGuides"), "iptv-org")
        XCTAssertEqual(LiveTVGlassLineupText.playsFirstNote(.provider("a"), providerNames: ["A", "B"]) { $0.uppercased() }, "A always plays.")
        XCTAssertEqual(LiveTVGlassLineupText.playsFirstNote(.roundRobin, providerNames: ["A", "B"]) { $0 }, "A and B take turns.")
        let entries = [LiveTVSourcePriority.Entry(id: "tmdb"), .init(id: "wikidata", isOn: false), .init(id: "guideIcons", isOn: false)]
        XCTAssertEqual(LiveTVGlassLineupText.sourceSummary(entries), "TMDB · 2 off")
    }

    @MainActor
    func testPlaysFirstAndLogosSectionsFollowTheEnabledProviders() {
        let state = LiveTVLineupState(store: nil)
        XCTAssertEqual(LiveTVGlassLineupSection.visible(state: state, query: "", isKidsProfile: false).prefix(1), [.logosAndGuide])
        state.setProviders([.init(id: "a", name: "A", isEnabled: true), .init(id: "b", name: "B", isEnabled: true)])
        XCTAssertEqual(LiveTVGlassLineupSection.visible(state: state, query: "", isKidsProfile: false).prefix(2), [.providers, .logosAndGuide])
        XCTAssertFalse(LiveTVGlassLineupSection.visible(state: state, query: "us", isKidsProfile: false).contains(.providers))
    }

    @MainActor
    func testAKidsProfileNeverSeesLogosAndGuide() {
        let state = LiveTVLineupState(store: nil, isKidsProfile: true)
        state.setProviders([.init(id: "a", name: "A", isEnabled: true), .init(id: "b", name: "B", isEnabled: true)])
        let sections = LiveTVGlassLineupSection.visible(state: state, query: "", isKidsProfile: false)
        XCTAssertFalse(sections.contains(.logosAndGuide))
        XCTAssertFalse(sections.contains(.adult))
        XCTAssertTrue(sections.contains(.providers))
        XCTAssertTrue(LiveTVGlassLineupSection.visible(state: LiveTVLineupState(store: nil), query: "", isKidsProfile: false).contains(.logosAndGuide))
    }

    func testSourceCountsReadAsTheMockupWordsThem() {
        let counts = LiveTVSourceCounts(logos: ["tmdb": 1_204], guides: ["providerGuides": 8_410])
        XCTAssertEqual(LiveTVGlassLineupText.sourceCount(.logo, id: "tmdb", counts: counts), "\(1_204.formatted()) logos")
        XCTAssertEqual(
            LiveTVGlassLineupText.sourceCount(.guide, id: "providerGuides", counts: counts), "\(8_410.formatted()) channels with listings")
        XCTAssertNil(LiveTVGlassLineupText.sourceCount(.guide, id: "extraGuides", counts: counts), "an unknown count shows nothing")
    }

    func testAlwaysKeepRowsAreTheMockupsThree() {
        let rows = LiveTVGlassLineupText.keepRows
        XCTAssertEqual(rows.map(\.keep), [.favouritesAndRecents, .liveEvents, .searchLeftOut])
        XCTAssertEqual(rows.map(\.title), ["Favourites and Recently Watched", "All Live Events", "Left-out Channels in Search"])
        XCTAssertEqual(rows.map(\.height), [60, 76, 76])
        XCTAssertEqual(rows.map(\.note), [nil, "From every country", "By name only, without guide"])
    }
}

#if os(tvOS)
import CoreModels
import CoreUI
import SwiftUI
import UIKit

/// A hosted render of Set Up My Channels (the real sheet, 1080p units, drawn at 1x for 1080 and 2x for 4K) measured against the
/// mockup's `lineupLayout` and `spLayout`: title at the page padding, the search row at 170, Apply at the title line's right edge,
/// the first section's label and row, and no Apply on a sources page.
@MainActor
final class LiveTVGlassLineupScreenHostedTests: XCTestCase {
    private struct Render {
        let width: Int
        let height: Int
        let rgba: [UInt8]

        func ink(_ rect: CGRect, above threshold: Int = 150) -> CGRect? {
            var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
            for y in Int(rect.minY)..<min(height, Int(rect.maxY)) {
                for x in Int(rect.minX)..<min(width, Int(rect.maxX)) {
                    let i = (y * width + x) * 4
                    if (Int(rgba[i]) * 299 + Int(rgba[i + 1]) * 587 + Int(rgba[i + 2]) * 114) / 1_000 > threshold {
                        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
            }
            return maxX < 0 ? nil : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
    }

    private func makeState() -> LiveTVLineupState {
        let state = LiveTVLineupState(store: nil)
        state.record(
            inventory: LiveTVLineupInventory(
                total: 31_330, codeCounts: ["US": 3_545, "GB": 1_317, "IN": 1_157, "DE": 979, "FR": 888, "CA": 495],
                groups: [.init(id: "Ultra HD", title: "Ultra HD", count: 45), .init(id: "", title: "Everything Else", count: 20_000)],
                adultCount: 14),
            leftOut: [])
        state.setSourceCounts(LiveTVSourceCounts(
            logos: ["tmdb": 1_204, "wikidata": 880, "guideIcons": 310], guides: ["providerGuides": 8_410, "extraGuides": 640]))
        state.togglePlace("FR")
        return state
    }

    /// Renders the sheet at `scale` (1 = 1080, 2 = 4K), 1080p units laid out as the app does.
    private func render(page: LiveTVGlassLineupSheet.Page, scale: CGFloat, name: String) throws -> Render {
        let state = makeState()
        let units = LiveTVGlassLineupMetrics.sheetSize(canvas: CGSize(width: 1_920, height: 1_080))
        let canvas = CGSize(width: 1_920 * scale, height: 1_080 * scale)
        let view = ZStack(alignment: .topLeading) {
            Color.black
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassLineupSheet(state: state, size: units, initialPage: page, onApply: {}, onBack: {})
            }
            .offset(x: LiveTVGlassLineupMetrics.margin * scale, y: LiveTVGlassLineupMetrics.margin * scale)
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        let window = UIWindow(frame: CGRect(origin: .zero, size: canvas))
        let host = UIHostingController(rootView: view.ignoresSafeArea())
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { context in window.layer.render(in: context.cgContext) }
        let directory = ProcessInfo.processInfo.environment["PLOZZ_LIVETV_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        try? image.pngData()?.write(to: directory.appendingPathComponent(name))
        let cg = try XCTUnwrap(image.cgImage)
        let width = cg.width, height = cg.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return Render(width: width, height: height, rgba: rgba)
    }

    /// A rect given in sheet units, in the render's pixels (the sheet sits at the 40-unit margin).
    private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, scale: CGFloat) -> CGRect {
        CGRect(x: (x + 40) * scale, y: (y + 40) * scale, width: width * scale, height: height * scale)
    }

    private func checkMainPage(scale: CGFloat, name: String) throws {
        let image = try render(page: .main, scale: scale, name: name)
        func units(_ value: CGFloat) -> CGFloat { value / scale - 40 }
        let title = try XCTUnwrap(image.ink(rect(20, 30, 500, 80, scale: scale)), "title")
        XCTAssertEqual(units(title.minX), 48, accuracy: 6, "title left = the page padding")
        XCTAssertEqual(units(title.midY), 48 + 26, accuracy: 10, "title centre y")
        let field = try XCTUnwrap(image.ink(rect(30, 150, 545, 100, scale: scale), above: 15), "search field capsule")
        XCTAssertEqual(units(field.minY), 170, accuracy: 6, "search row top")
        XCTAssertEqual(field.width / scale, 520, accuracy: 8, "the field is 520 wide")
        // Apply is lit (a change was made): a white capsule whose right edge is the page padding in from the sheet's right edge.
        let apply = try XCTUnwrap(image.ink(rect(1_500, 40, 340, 80, scale: scale)), "Apply")
        XCTAssertEqual(units(apply.maxX + 1), 1_840 - 48, accuracy: 6, "Apply right edge")
        XCTAssertEqual(apply.height / scale, 56, accuracy: 4, "Apply is a chip tall")
        // The first section is Logos and Guide (one provider): its label at the padding, then its first 76-tall row.
        let label = try XCTUnwrap(image.ink(rect(30, 254, 240, 76, scale: scale), above: 100), "first section label")
        XCTAssertEqual(units(label.minX), 48, accuracy: 6, "label column x")
        XCTAssertEqual(units(label.midY), 244 + 10 + 38, accuracy: 10, "label level with its first row")
        let row = try XCTUnwrap(image.ink(rect(280, 254, 1_560, 83, scale: scale), above: 15), "first row")
        XCTAssertEqual(units(row.minX), 48 + 250, accuracy: 6, "content column x")
        XCTAssertEqual(units(row.minY), 244 + 10, accuracy: 6, "first row top")
        XCTAssertEqual(row.height / scale, 76, accuracy: 4, "row height")
        XCTAssertEqual(units(row.maxX + 1), 1_840 - 48, accuracy: 6, "row right edge")
    }

    private func checkSourcesPage(scale: CGFloat, name: String) throws {
        let image = try render(page: .sources(.logo), scale: scale, name: name)
        func units(_ value: CGFloat) -> CGFloat { value / scale - 40 }
        let title = try XCTUnwrap(image.ink(rect(20, 30, 500, 80, scale: scale)), "title")
        XCTAssertEqual(units(title.minX), 48, accuracy: 6)
        XCTAssertNil(image.ink(rect(1_500, 40, 340, 80, scale: scale)), "no Apply on a sources page")
        let row = try XCTUnwrap(image.ink(rect(30, 172, 1_800, 70, scale: scale), above: 15), "first source row")
        XCTAssertEqual(units(row.minX), 48, accuracy: 6)
        XCTAssertEqual(units(row.minY), 170 + 10, accuracy: 6, "the list starts where the search row would")
        XCTAssertEqual(row.height / scale, 64, accuracy: 4, "source row height")
        XCTAssertEqual(units(row.maxX + 1), 1_840 - 48, accuracy: 6)
    }

    func testMainPageGeometryAt1080() throws { try checkMainPage(scale: 1, name: "lineup-main-1080.png") }
    func testMainPageGeometryAt4K() throws { try checkMainPage(scale: 2, name: "lineup-main-4k.png") }
    func testSourcesPageGeometryAt1080() throws { try checkSourcesPage(scale: 1, name: "lineup-sources-1080.png") }
    func testSourcesPageGeometryAt4K() throws { try checkSourcesPage(scale: 2, name: "lineup-sources-4k.png") }
}
#endif

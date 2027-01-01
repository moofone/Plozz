#if os(tvOS)
import CoreModels
import SwiftUI
import UIKit
import XCTest
@testable import CoreUI

@MainActor
final class SearchPosterBadgeTests: XCTestCase {
    private static let size = CGSize(width: 200, height: 300)
    /// Inside the badge's disc, clear of its glyph and rim.
    private static let onBadge = CGPoint(x: size.width - 12 - 26 + 15, y: 12 + 26 + 15)
    private static let mirrored = CGPoint(x: 12 + 26 - 15, y: 12 + 26 + 15)

    func testOnlyTitlesOutsideTheLibraryWearABadge() async throws {
        for (item, badge) in [
            (owned(), nil), (owned(isPlayed: true), nil), (series(), nil),
            (unowned(.unknown), MediaLibraryMark.requestable), (unowned(.pending), .requested),
            (unowned(.processing), .requested),
        ] {
            var environment = searchEnvironment()
            environment.plozzWatchStatusIndicator = .hidden
            environment.plozzShowsUnwatchedEpisodeCount = false
            let presentation = presentation(item, environment)
            XCTAssertEqual(presentation.searchBadge, badge)
            let image = try await composite(presentation, environment)
            let red = try pixel(image, at: Self.onBadge).red
            if badge == nil {
                XCTAssertGreaterThan(red, 240, "Nothing is drawn over an owned title")
                XCTAssertNil(NativeLibraryPosterBitmap.overlay(
                    key: key(nil, presentation), environment: environment
                ), "The viewer turned watch marks and episode counts off")
            } else {
                XCTAssertEqual(Int(red), 31, accuracy: 3, "A solid dark disc, whatever the poster behind it")
            }
        }
    }

    func testOwnedTitlesFollowTheWatchSettingsAsTheLibraryDoes() async throws {
        let started = owned(progress: 0.5)
        var marked = 0
        for mark in WatchStatusIndicator.allCases {
            for color in [WatchIndicatorColor.white, .blue] {
                for (count, style) in [(true, EpisodeCountBadgeStyle.attached), (true, .floating), (false, .attached)] {
                    for progress in [true, false] {
                        var library = EnvironmentValues()
                        library.plozzWatchStatusIndicator = mark
                        library.plozzWatchIndicatorColor = color
                        library.plozzShowsUnwatchedEpisodeCount = count
                        library.plozzEpisodeCountBadgeStyle = style
                        library.plozzShowsProgressBars = progress
                        var search = library
                        search.plozzSearchPosterBadges = true
                        for item in [owned(), owned(isPlayed: true), started, series()] {
                            let name = "\(item.id) played=\(item.isPlayed) \(mark) \(color) \(count) \(style) \(progress)"
                            let ours = presentation(item, search), theirs = presentation(item, library)
                            try assertSame(
                                try await composite(ours, search), try await composite(theirs, library), "Poster: " + name
                            )
                            let floating = NativeLibraryPosterBitmap.overlay(key: key(nil, ours), environment: search)
                            let expected = NativeLibraryPosterBitmap.overlay(key: key(nil, theirs), environment: library)
                            XCTAssertEqual(floating?.placement, expected?.placement, name)
                            if let floating, let expected {
                                marked += 1
                                try assertSame(floating.image, expected.image, "Over the poster: " + name)
                            }
                            try assertSame(try indicators(item, search), try indicators(item, library), "SwiftUI: " + name)
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(marked, 0)
    }

    /// The Library's posters are drawn off the main thread too, exactly as SwiftUI drew them.
    func testTheLibraryLooksTheSameDrawnOffTheMainThread() async throws {
        for mark in WatchStatusIndicator.allCases {
            for style in [EpisodeCountBadgeStyle.attached, .floating] {
                for seer in [true, false] {
                    var library = EnvironmentValues()
                    library.plozzWatchStatusIndicator = mark
                    library.plozzWatchIndicatorColor = .blue
                    library.plozzShowsUnwatchedEpisodeCount = true
                    library.plozzEpisodeCountBadgeStyle = style
                    library.plozzSeerConnected = seer
                    for item in [
                        owned(), owned(isPlayed: true), owned(progress: 0.5), series(), unowned(.unknown), unowned(.pending)
                    ] {
                        let name = "\(item.id) played=\(item.isPlayed) \(mark) \(style) \(seer)"
                        let look = presentation(item, library)
                        let before = NativePosterArtworkBitmap.compositionCounts
                        let ours = try await composite(look, library)
                        XCTAssertEqual(NativePosterArtworkBitmap.compositionCounts.main, before.main, name)
                        let source = red()
                        let original = try XCTUnwrap(NativeLibraryPosterBitmap.image(
                            source: source, key: key(source, look), environment: library
                        ))
                        try assertSame(ours, original, name)
                    }
                }
            }
        }
    }

    func testTilesWaitingForArtworkAreDrawnOnce() async throws {
        var environment = EnvironmentValues()
        environment.plozzShowsUnwatchedEpisodeCount = false
        environment.locale = Locale(identifier: "fr_CA") // Nothing else has drawn this one.
        let look = NativeLibraryPosterBitmap.Presentation(item: nil, spoilerSettings: .default, environment: environment)
        let before = NativePosterArtworkBitmap.compositionCounts
        var images: [UIImage] = []
        for task in (0..<6).map({ _ in
            Task { await NativeLibraryPosterBitmap.composite(source: nil, key: key(nil, look), environment: environment) }
        }) {
            let image = await task.value
            images.append(try XCTUnwrap(image))
        }
        XCTAssertTrue(images.allSatisfy { $0 === images[0] })
        XCTAssertLessThanOrEqual(NativePosterArtworkBitmap.compositionCounts.total - before.total, 2, "One marks layer, one tile")
    }

    /// Every watch mark on a tile without artwork starts from one plain tile drawn once.
    func testWaitingTilesWithMarksLookTheSameAndLeaveTheMainThreadAlone() async throws {
        for mark in WatchStatusIndicator.allCases {
            for hidesCaptions in [false, true] {
                var library = EnvironmentValues()
                library.plozzWatchStatusIndicator = mark
                library.plozzWatchIndicatorColor = .blue
                library.plozzShowsUnwatchedEpisodeCount = true
                library.plozzCardCaptionsHidden = hidesCaptions
                library.locale = Locale(identifier: "nb_NO") // Nothing else has drawn these.
                for badges in [false, true] {
                    library.plozzSearchPosterBadges = badges
                    let plain = presentation(owned(), library).unmarked
                    _ = await NativeLibraryPosterBitmap.composite(source: nil, key: key(nil, plain), environment: library)
                    for item in [owned(), owned(isPlayed: true), owned(progress: 0.3), series(), unowned(.pending)] {
                        let look = presentation(item, library)
                        let name = "\(item.id) played=\(item.isPlayed) \(mark) captions hidden=\(hidesCaptions) search=\(badges)"
                        let before = NativePosterArtworkBitmap.compositionCounts
                        let drawn = await NativeLibraryPosterBitmap.composite(source: nil, key: key(nil, look), environment: library)
                        if !hidesCaptions, look.symbol == plain.symbol {
                            XCTAssertEqual(NativePosterArtworkBitmap.compositionCounts.main, before.main, name)
                        }
                        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
                        let whole = NativeLibraryPosterBitmap.image(source: nil, key: key(nil, look), environment: library)
                        try assertSame(try XCTUnwrap(drawn), try XCTUnwrap(whole), name)
                        _ = await NativeLibraryPosterBitmap.composite(source: nil, key: key(nil, plain), environment: library)
                    }
                }
            }
        }
    }

    func testTheUnwatchedCornerIsTheViewersColor() async throws {
        var environment = searchEnvironment()
        environment.plozzWatchStatusIndicator = .unwatched
        let corner = CGPoint(x: Self.size.width - 8, y: 8)
        environment.plozzWatchIndicatorColor = .white
        let white = try pixel(await composite(presentation(owned(), environment), environment), at: corner)
        XCTAssertGreaterThan(white.blue, 200)
        environment.plozzWatchIndicatorColor = .blue
        let blue = try pixel(await composite(presentation(owned(), environment), environment), at: corner)
        XCTAssertGreaterThan(blue.blue, blue.red)
        let badged = try pixel(await composite(presentation(unowned(.unknown), environment), environment), at: corner)
        XCTAssertGreaterThan(badged.red, 240, "A title that isn't in the library has its badge and no corner")
        XCTAssertLessThan(badged.blue, 20)
    }

    func testTheBadgeIsSolidAndRightToLeftMirrors() async throws {
        var environment = searchEnvironment()
        let solid = try await composite(presentation(unowned(.unknown), environment), environment)
        let disc = try pixel(solid, at: Self.onBadge)
        XCTAssertEqual(disc.red, disc.blue, "Nothing of the red poster shows through")

        environment = searchEnvironment()
        environment.layoutDirection = .rightToLeft
        let mirrored = try await composite(presentation(unowned(.unknown), environment), environment)
        XCTAssertLessThan(try pixel(mirrored, at: Self.mirrored).red, 200)
        XCTAssertGreaterThan(try pixel(mirrored, at: Self.onBadge).red, 240)
    }

    func testTheBadgeIsDrawnOffTheMainThread() async throws {
        let environment = searchEnvironment()
        var watching = unowned(.unknown)
        watching.runtime = 7_200
        watching.resumePosition = 3_600
        watching.playedPercentage = 0.5
        for item in [unowned(.unknown), watching, owned(), owned(isPlayed: true), series()] {
            let before = NativePosterArtworkBitmap.compositionCounts
            _ = try await composite(presentation(item, environment), environment)
            let after = NativePosterArtworkBitmap.compositionCounts
            XCTAssertEqual(after.total - before.total, 1)
            XCTAssertEqual(after.main, before.main)
        }
    }

    func testACardOutsideSearchIsUnchanged() async throws {
        var environment = EnvironmentValues()
        environment.plozzWatchStatusIndicator = .watched
        for item in [owned(isPlayed: true), unowned(.pending)] {
            let ordinary = presentation(item, environment)
            XCTAssertFalse(ordinary.isSearchPoster)
            XCTAssertNil(ordinary.badge)
            XCTAssertNotNil(
                NativeLibraryPosterBitmap.overlay(key: key(nil, ordinary), environment: environment),
                "It keeps its own watch state and library mark"
            )
            var search = environment
            search.plozzSearchPosterBadges = true
            XCTAssertNotEqual(ordinary, presentation(item, search), "The cache keeps the two apart")
        }
    }

    func testTheSwiftUIIndicatorsChangeOnlyInSearch() throws {
        var environment = EnvironmentValues()
        environment.plozzWatchStatusIndicator = .watched
        // Inside the ordinary top-leading scrim, which search does not draw.
        let scrim = CGPoint(x: 4, y: 4)
        let watched = owned(isPlayed: true)
        XCTAssertTrue(try hasInk(indicators(watched, environment), in: topTrailing))
        XCTAssertGreaterThan(try pixel(indicators(unowned(.unknown), environment), at: scrim).alpha, 0)

        environment.plozzSearchPosterBadges = true
        XCTAssertTrue(try hasInk(indicators(watched, environment), in: topTrailing))
        let badged = try indicators(unowned(.unknown), environment)
        XCTAssertEqual(try pixel(badged, at: scrim).alpha, 0)
        XCTAssertEqual(try pixel(badged, at: Self.onBadge).alpha, 255)
    }

    private var topTrailing: CGRect { CGRect(x: Self.size.width - 80, y: 0, width: 80, height: 80) }

    private func owned(isPlayed: Bool = false, progress: Double? = nil) -> MediaItem {
        var item = MediaItem(id: "owned", title: "Owned", kind: .movie)
        item.isPlayed = isPlayed
        if let progress {
            item.runtime = 7_200
            item.resumePosition = 7_200 * progress
            item.playedPercentage = progress
        }
        return item
    }

    private func series() -> MediaItem {
        var item = MediaItem(id: "series", title: "Series", kind: .series)
        item.unwatchedEpisodeCount = 7
        return item
    }

    /// Alike to the eye: the two are drawn by different code, which may round an edge differently.
    private func assertSame(_ one: UIImage, _ other: UIImage, _ message: String) throws {
        XCTAssertEqual(one.size, other.size, message)
        let one = try pixels(one), other = try pixels(other)
        guard one.count == other.count else { return XCTFail(message) }
        let different = zip(one, other).count { abs(Int($0) - Int($1)) > 48 }
        XCTAssertLessThan(different, 120, message)
    }

    private func pixels(_ image: UIImage) throws -> [UInt8] {
        let bitmap = try XCTUnwrap(image.cgImage)
        var pixels = [UInt8](repeating: 0, count: bitmap.width * bitmap.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bytesPerRow: bitmap.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        return pixels
    }

    private func unowned(_ availability: MediaAvailabilityStatus) -> MediaItem {
        MediaItem(
            id: "tmdb:1", title: "Unowned", kind: .movie,
            availability: availability, locallyValidatedPlayableSource: false
        )
    }

    private func searchEnvironment() -> EnvironmentValues {
        var environment = EnvironmentValues()
        environment.plozzSearchPosterBadges = true
        return environment
    }

    private func presentation(_ item: MediaItem, _ environment: EnvironmentValues) -> NativeLibraryPosterBitmap.Presentation {
        .init(item: item, spoilerSettings: .default, environment: environment)
    }

    private func key(_ image: UIImage?, _ presentation: NativeLibraryPosterBitmap.Presentation) -> NativeLibraryPosterBitmap.Key {
        .init(image: image, presentation: presentation, size: Self.size, scale: 1)
    }

    /// Over a fresh red poster, so no cached composite answers.
    private func composite(
        _ presentation: NativeLibraryPosterBitmap.Presentation, _ environment: EnvironmentValues
    ) async throws -> UIImage {
        let source = red()
        let image = await NativeLibraryPosterBitmap.composite(
            source: source, key: key(source, presentation), environment: environment
        )
        return try XCTUnwrap(image)
    }

    private func red() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: Self.size, format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: Self.size))
        }
    }

    private func indicators(_ item: MediaItem, _ environment: EnvironmentValues) throws -> UIImage {
        let renderer = ImageRenderer(content: MediaCardPlaybackIndicators(item: item, badgeInset: 8)
            .frame(width: Self.size.width, height: Self.size.height)
            .environment(\.self, environment))
        renderer.scale = 1
        return try XCTUnwrap(renderer.uiImage)
    }

    private func hasInk(_ image: UIImage, in rect: CGRect) throws -> Bool {
        for x in stride(from: rect.minX, to: rect.maxX, by: 4) {
            for y in stride(from: rect.minY, to: rect.maxY, by: 4)
            where try pixel(image, at: CGPoint(x: x, y: y)).alpha > 0 {
                return true
            }
        }
        return false
    }

    private func pixel(_ image: UIImage, at point: CGPoint) throws -> (red: UInt8, blue: UInt8, alpha: UInt8) {
        let bitmap = try XCTUnwrap(image.cgImage)
        var pixels = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(bitmap, in: CGRect(
            x: -point.x, y: point.y - CGFloat(bitmap.height) + 1,
            width: CGFloat(bitmap.width), height: CGFloat(bitmap.height)
        ))
        return (pixels[0], pixels[2], pixels[3])
    }
}
#endif

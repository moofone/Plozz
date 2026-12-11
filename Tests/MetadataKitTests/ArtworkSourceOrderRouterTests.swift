import CoreModels
import Foundation
import Synchronization
import XCTest
@testable import MetadataKit

/// A picture the media provider listed but held back (``MetadataSource/providerListing``) is the last resort of the
/// user's Artwork Sources order: TMDB, then the other metadata providers, then the listed picture.
final class ArtworkSourceOrderRouterTests: XCTestCase {
    private static let listed = URL(string: "https://panel.example/stalker_portal/branded.jpg")!
    private static let tmdb = URL(string: "https://image.tmdb.org/t/p/w500/tmdb.jpg")!
    private static let tvdb = URL(string: "https://artworks.thetvdb.example/tvdb.jpg")!

    private final class ProviderSettings: MetadataProviderSettingsStoring, @unchecked Sendable {
        func load() -> MetadataProviderSettings { .init(orderMode: .custom, enabledOrder: ["tmdb", "tvdb"]) }
        func save(_ settings: MetadataProviderSettings) {}
    }

    private final class SourceSettings: ArtworkSourceSettingsStoring, Sendable {
        let value = Mutex(ArtworkSourceSettings.default)
        func load() -> ArtworkSourceSettings { value.withLock { $0 } }
        func save(_ settings: ArtworkSourceSettings) { value.withLock { $0 = settings } }
    }

    private func item() -> MediaItem {
        var movie = MediaItem(id: "movie:1", title: "Before", kind: .movie, posterURL: Self.listed)
        movie.providerIDs["tmdb"] = "240920"
        movie.recordArtworkMetadataSource(.providerListing, for: Self.listed)
        return movie
    }

    private func router(tmdb: URL?, tvdb: URL?, sources: SourceSettings) async -> ArtworkRouter {
        let cache = MetadataDiskCache(directory: nil)
        let query = MetadataQuery(item()).forArtworkLanguage("en")
        await cache.store(tmdb, for: ArtworkRouter.providerCacheKey(query: query, kind: .poster, source: .tmdb))
        await cache.store(tvdb, for: ArtworkRouter.providerCacheKey(query: query, kind: .poster, source: .tvdb))
        return ArtworkRouter(
            cache: cache, enrichmentBaseline: .init(order: [.tmdb, .tvdb], priority: .init(rules: [])),
            settingsStore: ProviderSettings(), artworkSourceSettings: sources
        )
    }

    private func poster(tmdb: URL?, tvdb: URL?, _ settings: ArtworkSourceSettings) async -> SourcedValue<URL>? {
        let sources = SourceSettings()
        sources.save(settings)
        let router = await router(tmdb: tmdb, tvdb: tvdb, sources: sources)
        return await router.sourcedArtworkURL(for: item(), placements: [.poster], language: "en")
    }

    func testEachSourceIsTriedInOrderUntilOneHasArtwork() async {
        var found = await poster(tmdb: Self.tmdb, tvdb: Self.tvdb, .default)
        XCTAssertEqual(found?.value, Self.tmdb)
        found = await poster(tmdb: nil, tvdb: Self.tvdb, .default)
        XCTAssertEqual(found?.value, Self.tvdb, "TMDB has nothing: the other metadata providers.")
        XCTAssertEqual(found?.source, .tvdb)
        found = await poster(tmdb: nil, tvdb: nil, .default)
        XCTAssertEqual(found?.value, Self.listed, "No online source has artwork: the provider's own picture.")
        XCTAssertEqual(found?.source, .providerListing)
    }

    func testTheUsersOrderDecides() async {
        var found = await poster(tmdb: Self.tmdb, tvdb: Self.tvdb, .init(enabled: [.metadataProviders, .tmdb, .provider]))
        XCTAssertEqual(found?.value, Self.tvdb)
        found = await poster(tmdb: Self.tmdb, tvdb: Self.tvdb, .init(enabled: [.provider, .tmdb, .metadataProviders]))
        XCTAssertEqual(found?.value, Self.listed)
    }

    func testDisabledSourcesAreSkipped() async {
        var found = await poster(
            tmdb: Self.tmdb, tvdb: Self.tvdb, .init(enabled: [.metadataProviders, .provider], disabled: [.tmdb])
        )
        XCTAssertEqual(found?.value, Self.tvdb)
        found = await poster(
            tmdb: nil, tvdb: Self.tvdb, .init(enabled: [.tmdb, .provider], disabled: [.metadataProviders])
        )
        XCTAssertEqual(found?.value, Self.listed, "TheTVDB is off, so TMDB's miss falls to the provider.")
        found = await poster(
            tmdb: nil, tvdb: nil, .init(enabled: [.tmdb, .metadataProviders], disabled: [.provider])
        )
        XCTAssertNil(found)
    }
}

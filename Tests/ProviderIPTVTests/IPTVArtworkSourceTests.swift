import CoreModels
import Foundation
import Synchronization
import XCTest
@testable import ProviderIPTV

/// Panels brand many of their own posters with "4K"/"8K" banners (`photo-tmdb.com/stalker_portal/...`), so the
/// user's artwork-source order decides whether TMDB's artwork replaces them.
final class IPTVArtworkSourceTests: XCTestCase {
    private static let branded = URL(string: "https://photo-tmdb.example/stalker_portal/misc/logos/320/26804.jpg")!
    private static let tmdb = URL(string: "https://image.tmdb.org/t/p/w600_and_h900_bestv2/5GZgJAmVh6AxPtVYo5hifO8QkZO.jpg")!

    private func resolve(_ url: URL, identified: Bool, _ sources: [ArtworkSource]) -> URL? {
        IPTVArtworkSources.resolve(url, identifiedOnTMDB: identified, sources: sources)
    }

    func testTMDBFirstDefersABrandedPosterToTheLookupByID() {
        XCTAssertNil(resolve(Self.branded, identified: true, [.tmdb, .provider]))
        XCTAssertEqual(resolve(Self.tmdb, identified: true, [.tmdb, .provider]), Self.tmdb, "Already TMDB's artwork.")
    }

    func testTMDBFirstKeepsTheProvidersPosterForATitleTMDBCannotIdentify() {
        XCTAssertEqual(resolve(Self.branded, identified: false, [.tmdb, .provider]), Self.branded)
    }

    func testProviderFirstKeepsWhatThePanelLists() {
        XCTAssertEqual(resolve(Self.branded, identified: true, [.provider, .tmdb]), Self.branded)
        XCTAssertEqual(resolve(Self.tmdb, identified: true, [.provider, .tmdb]), Self.tmdb)
    }

    func testDisabledProviderNeverShowsItsOwnPictures() {
        XCTAssertNil(resolve(Self.branded, identified: true, [.tmdb]))
        XCTAssertNil(resolve(Self.branded, identified: false, [.tmdb]), "Left to the title lookup or the title card.")
        XCTAssertEqual(resolve(Self.tmdb, identified: false, [.tmdb]), Self.tmdb)
    }

    func testDisabledTMDBKeepsTheProvidersPictures() {
        XCTAssertEqual(resolve(Self.branded, identified: true, [.provider]), Self.branded)
        XCTAssertNil(resolve(Self.branded, identified: true, []))
    }

    func testTMDBImageHosts() {
        XCTAssertTrue(IPTVArtworkSources.isTMDBImage(Self.tmdb))
        XCTAssertTrue(IPTVArtworkSources.isTMDBImage(URL(string: "https://www.themoviedb.org/t/p/w500/a.jpg")!))
        XCTAssertFalse(IPTVArtworkSources.isTMDBImage(Self.branded))
        XCTAssertFalse(IPTVArtworkSources.isTMDBImage(URL(string: "https://image.tmdb.org.example/a.jpg")!))
    }

    func testEpisodeKeepsItsSeriesPosterUnlessTheProviderIsOff() {
        var episode = MediaItem(id: "episode:26804:1", title: "The Imposter", kind: .episode)
        episode.seriesPosterURL = Self.branded
        episode.backdropURL = Self.tmdb
        let kept = IPTVArtworkSources.applying(.default, to: episode)
        XCTAssertEqual(kept.seriesPosterURL, Self.branded)
        let tmdbOnly = IPTVArtworkSources.applying(.init(enabled: [.tmdb], disabled: [.provider]), to: episode)
        XCTAssertNil(tmdbOnly.seriesPosterURL)
        XCTAssertEqual(tmdbOnly.backdropURL, Self.tmdb)
    }

    // MARK: - Through the provider

    private final class Sources: Sendable {
        let value = Mutex(ArtworkSourceSettings.default)
    }

    func testProviderAppliesTheCurrentOrderToEveryPage() async throws {
        IPTVFixture.state.reset()
        defer { IPTVFixture.state.reset() }
        let movies = """
        [{"stream_id":"1","name":"4K-A+ - Before (2024) (US)","tmdb":"240920","stream_icon":"\(Self.branded.absoluteString)"},
         {"stream_id":"2","name":"EN - Unknown Film (2020)","stream_icon":"\(Self.branded.absoluteString)"},
         {"stream_id":"3","name":"EN - Clean (2021)","tmdb":"7","stream_icon":"\(Self.tmdb.absoluteString)"}]
        """
        IPTVFixture.state.handler = { request in
            let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "action" }?.value
            let payload: String
            switch action {
            case nil: payload = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8"]}}"#
            case "get_vod_streams": payload = movies
            case "get_vod_info": payload = #"{"info":{"tmdb_id":"240920"},"movie_data":{"container_extension":"mkv"}}"#
            case "get_vod_categories", "get_series_categories", "get_live_categories", "get_series", "get_live_streams":
                payload = "[]"
            default: throw URLError(.unsupportedURL)
            }
            return (200, ["Content-Type": "application/json"], Data(payload.utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "fixture-user", password: "fixture-password"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let sources = Sources()
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "account", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "account", profileID: "fixture", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration(),
            artworkSources: { sources.value.withLock { $0 } }
        )
        addTeardownBlock { await provider.teardown() }

        func posters() async throws -> [String: URL?] {
            let page = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 50))
            return Dictionary(uniqueKeysWithValues: page.items.map { ($0.id, $0.posterURL) })
        }
        var current = try await posters()
        XCTAssertEqual(current["movie:1"], .some(nil), "TMDB first: the branded poster gives way to TMDB's.")
        XCTAssertEqual(current["movie:2"], Self.branded, "No TMDB id: the panel's poster is the fallback.")
        XCTAssertEqual(current["movie:3"], Self.tmdb)

        sources.value.withLock { $0 = .init(enabled: [.tmdb], disabled: [.provider]) }
        current = try await posters()
        XCTAssertEqual(current["movie:2"], .some(nil), "With the provider off its pictures never show.")
        XCTAssertEqual(current["movie:3"], Self.tmdb)

        sources.value.withLock { $0 = .init(enabled: [.provider, .tmdb]) }
        current = try await posters()
        XCTAssertEqual(current["movie:1"], Self.branded)
        let stored = try await provider.item(id: "movie:1")
        XCTAssertEqual(stored.title, "Before")
        XCTAssertEqual(stored.posterURL, Self.branded, "The catalogue keeps the panel's URL; only presentation changes.")
    }
}

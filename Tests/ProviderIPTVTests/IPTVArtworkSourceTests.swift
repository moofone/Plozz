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

    private typealias Treatment = IPTVArtworkSources.Treatment
    private static let online: [ArtworkSource] = [.tmdb, .metadataProviders]

    private func treatment(_ url: URL, identified: Bool = true, _ sources: [ArtworkSource]) -> Treatment {
        IPTVArtworkSources.treatment(of: url, identified: identified, sources: sources)
    }

    func testOnlineSourcesFirstHoldTheBrandedPosterBackInsteadOfDroppingIt() {
        XCTAssertEqual(treatment(Self.branded, ArtworkSourceSettings.defaultOrder), .deferred)
        XCTAssertEqual(treatment(Self.branded, [.metadataProviders, .provider]), .deferred)
        XCTAssertEqual(treatment(Self.tmdb, ArtworkSourceSettings.defaultOrder), .shown, "Already TMDB's artwork.")
    }

    func testATitleNoOnlineSourceCanIdentifyKeepsThePanelsPoster() {
        XCTAssertEqual(treatment(Self.branded, identified: false, ArtworkSourceSettings.defaultOrder), .shown)
    }

    func testProviderFirstShowsWhatThePanelLists() {
        XCTAssertEqual(treatment(Self.branded, [.provider, .tmdb, .metadataProviders]), .shown)
        XCTAssertEqual(treatment(Self.tmdb, [.provider, .tmdb]), .shown)
    }

    func testDisabledProviderNeverShowsItsOwnPictures() {
        XCTAssertEqual(treatment(Self.branded, Self.online), .removed)
        XCTAssertEqual(treatment(Self.branded, identified: false, Self.online), .removed)
        XCTAssertEqual(treatment(Self.tmdb, identified: false, [.tmdb]), .shown)
        XCTAssertEqual(treatment(Self.tmdb, [.metadataProviders]), .removed, "TMDB's own picture, but TMDB is off.")
        XCTAssertEqual(treatment(Self.branded, []), .removed)
    }

    func testTMDBImageHosts() {
        XCTAssertTrue(IPTVArtworkSources.isTMDBImage(Self.tmdb))
        XCTAssertTrue(IPTVArtworkSources.isTMDBImage(URL(string: "https://www.themoviedb.org/t/p/w500/a.jpg")!))
        XCTAssertFalse(IPTVArtworkSources.isTMDBImage(Self.branded))
        XCTAssertFalse(IPTVArtworkSources.isTMDBImage(URL(string: "https://image.tmdb.org.example/a.jpg")!))
    }

    /// The held-back picture stays on the item, tagged so first paint skips it and the artwork router can fall
    /// back to it.
    func testAHeldBackPosterIsTaggedForTheRouterNotRemoved() {
        var movie = MediaItem(id: "movie:1", title: "Before", kind: .movie, posterURL: Self.branded)
        movie.providerIDs["tmdb"] = "240920"
        let applied = IPTVArtworkSources.applying(.default, to: movie)
        XCTAssertEqual(applied.posterURL, Self.branded)
        XCTAssertEqual(applied.metadataArtworkURLs(for: .poster), [SourcedValue(value: Self.branded, source: .providerListing)])
        XCTAssertEqual(applied.artworkReferences(for: .poster), [], "First paint waits for the online sources.")
    }

    func testEpisodeKeepsItsOwnPicturesUnlessTheProviderIsOff() {
        var episode = MediaItem(id: "episode:26804:1", title: "The Imposter", kind: .episode)
        episode.providerIDs["tmdb"] = "1"
        episode.seriesPosterURL = Self.branded
        episode.posterURL = Self.branded
        let kept = IPTVArtworkSources.applying(.default, to: episode)
        XCTAssertEqual(kept.seriesPosterURL, Self.branded)
        XCTAssertEqual(kept.artworkReferences(for: .seriesPoster).first, .remote(Self.branded))
        let off = IPTVArtworkSources.applying(.init(enabled: Self.online, disabled: [.provider]), to: episode)
        XCTAssertNil(off.seriesPosterURL)
        XCTAssertEqual(off.posterURL, Self.branded, "An episode still is the episode's, not a poster to replace.")
    }

    func testLiveChannelsKeepTheirIcons() {
        let channel = MediaItem(id: "live:1", title: "BBC One", kind: .video, posterURL: Self.branded)
        XCTAssertEqual(IPTVArtworkSources.applying(.init(enabled: Self.online, disabled: [.provider]), to: channel), channel)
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

        func page() async throws -> [String: MediaItem] {
            let page = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 50))
            return Dictionary(uniqueKeysWithValues: page.items.map { ($0.id, $0) })
        }
        func posters() async throws -> [String: URL?] { try await page().mapValues(\.posterURL) }
        var items = try await page()
        XCTAssertEqual(items["movie:1"]?.posterURL, Self.branded, "Online sources first: the panel's poster is kept…")
        XCTAssertEqual(
            items["movie:1"]?.metadataArtworkURLs(for: .poster).map(\.source), [.providerListing],
            "…but held back behind them."
        )
        XCTAssertEqual(items["movie:2"]?.artworkReferences(for: .poster), [.remote(Self.branded)], "No id: shown at once.")
        XCTAssertEqual(items["movie:3"]?.artworkReferences(for: .poster), [.remote(Self.tmdb)])

        sources.value.withLock { $0 = .init(enabled: [.tmdb], disabled: [.metadataProviders, .provider]) }
        var current = try await posters()
        XCTAssertEqual(current["movie:1"], .some(nil), "With the provider off its pictures never show.")
        current = try await posters()
        XCTAssertEqual(current["movie:2"], .some(nil), "With the provider off its pictures never show.")
        XCTAssertEqual(current["movie:3"], Self.tmdb)

        sources.value.withLock { $0 = .init(enabled: [.provider, .tmdb]) }
        items = try await page()
        XCTAssertEqual(items["movie:1"]?.artworkReferences(for: .poster), [.remote(Self.branded)])
        let stored = try await provider.item(id: "movie:1")
        XCTAssertEqual(stored.title, "Before")
        XCTAssertEqual(stored.posterURL, Self.branded, "The catalogue keeps the panel's URL; only presentation changes.")
    }
}

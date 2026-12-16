import CoreModels
import Foundation
import Synchronization
import XCTest
@testable import ProviderIPTV

/// Movies and series the panel lists without an id get the TMDB id of an exact match, saved in the catalogue.
final class IPTVTitleMatchTests: XCTestCase {
    private final class StubMatcher: CatalogTitleMatching {
        let answers: [String: CatalogTitleMatch]
        let asked = Mutex<[CatalogTitleQuery]>([])
        init(_ answers: [String: CatalogTitleMatch]) { self.answers = answers }
        func match(_ query: CatalogTitleQuery) async -> CatalogTitleMatch {
            asked.withLock { $0.append(query) }
            return answers[query.title] ?? .notFound
        }
    }

    private func provider(_ matcher: StubMatcher, root: URL) async throws -> IPTVProvider {
        let movies = """
        [{"stream_id":"1","name":"EN - Rescue  (2022)"},
         {"stream_id":"2","name":"FR - Rescue (2022)"},
         {"stream_id":"3","name":"EN - Clean (2021)","tmdb":"7"},
         {"stream_id":"4","name":"SOC - Team A vs Team B"},
         {"stream_id":"5","name":"IR - Khafaghan (2024) فیلم کوتاه خفقان"},
         {"stream_id":"6","name":"EN - Nothing Like It (2019)"}]
        """
        let series = #"[{"series_id":"9","name":"MT - Qegħdin Sew"}]"#
        IPTVFixture.state.handler = { request in
            let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "action" }?.value
            let payload: String
            switch action {
            case nil: payload = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8"]}}"#
            case "get_vod_streams": payload = movies
            case "get_series": payload = series
            case "get_vod_info": payload = #"{"info":{},"movie_data":{"container_extension":"mkv"}}"#
            case "get_vod_categories", "get_series_categories", "get_live_categories", "get_live_streams":
                payload = "[]"
            default: throw URLError(.unsupportedURL)
            }
            return (200, ["Content-Type": "application/json"], Data(payload.utf8))
        }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "fixture-user", password: "fixture-password"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        return try IPTVProvider(
            context: .init(session: session, accountID: "account", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "account", profileID: "fixture", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration(),
            artworkSources: { .default }, titleMatcher: matcher
        )
    }

    func testExactMatchesAreSavedAndAddedToEveryPage() async throws {
        IPTVFixture.state.reset()
        defer { IPTVFixture.state.reset() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let matcher = StubMatcher([
            "Rescue": .matched(tmdbID: "900"), "Khafaghan": .matched(tmdbID: "77"), "Qegħdin Sew": .matched(tmdbID: "31"),
        ])
        let provider = try await provider(matcher, root: root)
        addTeardownBlock { await provider.teardown() }

        _ = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 50))
        await provider.waitForTitleMatching()
        let asked = matcher.asked.withLock { $0 }
        XCTAssertEqual(asked.filter { $0.title == "Rescue" }.count, 1, "Two copies of one title are one search.")
        XCTAssertEqual(asked.first { $0.title == "Khafaghan" }?.alternateTitle, "فیلم کوتاه خفقان")
        XCTAssertEqual(asked.first { $0.title == "Qegħdin Sew" }?.isSeries, true)
        XCTAssertFalse(asked.contains { $0.title == "Clean" }, "A title with an id is not searched.")
        XCTAssertFalse(asked.contains { $0.title.contains("Team") }, "Sports fixtures are not searched.")

        let items = Dictionary(uniqueKeysWithValues: try await provider.items(in: "movies", kind: .movie, page: .init(limit: 50))
            .items.map { ($0.id, $0) })
        XCTAssertEqual(items["movie:1"]?.providerIDs["tmdb"], "900")
        XCTAssertEqual(items["movie:2"]?.providerIDs["tmdb"], "900")
        XCTAssertEqual(items["movie:3"]?.providerIDs["tmdb"], "7")
        XCTAssertEqual(items["movie:5"]?.providerIDs["tmdb"], "77")
        XCTAssertNil(items["movie:6"]?.providerIDs["tmdb"], "No exact match: no id.")
        let series = try await provider.items(in: "series", kind: .series, page: .init(limit: 50)).items
        XCTAssertEqual(series.first?.providerIDs["tmdb"], "31")
        let detail = try await provider.item(id: "movie:1")
        XCTAssertEqual(detail.providerIDs["tmdb"], "900")
    }

    func testAMissIsNotSearchedAgainButAnUnavailableAnswerIs() async throws {
        IPTVFixture.state.reset()
        defer { IPTVFixture.state.reset() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let offline = StubMatcher(["Rescue": .unavailable])
        let provider = try await provider(offline, root: root)
        addTeardownBlock { await provider.teardown() }
        let client = await provider.clientForTesting
        try await client.matchTitles(offline)
        XCTAssertEqual(offline.asked.withLock { $0.count }, 1, "TMDB unavailable: the pass stops at once.")

        let first = StubMatcher([:])
        try await client.matchTitles(first)
        let searched = first.asked.withLock { $0.count }
        XCTAssertGreaterThan(searched, 0, "Nothing was saved for the unavailable answer, so everything is searched.")
        let again = StubMatcher([:])
        try await client.matchTitles(again)
        XCTAssertEqual(again.asked.withLock { $0.count }, 0, "Misses are kept for 30 days.")
        let later = StubMatcher([:])
        try await client.matchTitles(later, now: { Date().addingTimeInterval(31 * 86_400) })
        XCTAssertEqual(later.asked.withLock { $0.count }, searched, "…then searched again.")
    }

    /// Guards the Living Room report: a whole-panel pass paged with OFFSET held the IPTV actor, so Live TV never got
    /// past its 150 saved rows. One-row pages still visit every title exactly once.
    func testOneRowPagesVisitEveryTitleOnce() async throws {
        IPTVFixture.state.reset()
        defer { IPTVFixture.state.reset() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let matcher = StubMatcher([:])
        let provider = try await provider(matcher, root: root)
        addTeardownBlock { await provider.teardown() }
        let client = await provider.clientForTesting
        try await client.matchTitles(matcher, pageSize: 1)
        let asked = matcher.asked.withLock { $0.map(\.title) }
        XCTAssertEqual(asked.sorted(), ["Khafaghan", "Nothing Like It", "Qegħdin Sew", "Rescue"])
    }
}

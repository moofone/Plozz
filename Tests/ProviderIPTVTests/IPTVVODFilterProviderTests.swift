import CoreModels
import CoreNetworking
import Foundation
@testable import ProviderIPTV
import XCTest

final class IPTVVODFilterProviderTests: XCTestCase {
    private final class InMemoryFilterStore: IPTVVODFilterStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var filter: IPTVVODFilter
        private var inventory: IPTVVODInventory = .empty

        init(filter: IPTVVODFilter = .standard) {
            self.filter = filter
        }

        func loadFilter() -> IPTVVODFilter {
            lock.lock(); defer { lock.unlock() }
            return filter
        }

        func loadInventory() -> IPTVVODInventory {
            lock.lock(); defer { lock.unlock() }
            return inventory
        }

        func save(filter: IPTVVODFilter) throws {
            lock.lock(); defer { lock.unlock() }
            self.filter = filter
        }

        func save(inventory: IPTVVODInventory) throws {
            lock.lock(); defer { lock.unlock() }
            self.inventory = inventory
        }
    }

    func testCatalogVODFilterAndInventoryWithBackfill() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let key = Data(repeating: 0x42, count: 32)
        let catalog = try IPTVCatalog(url: dir.appendingPathComponent("catalog.sqlite"), key: key)

        let records: [IPTVRecord] = [
            IPTVRecord(
                item: MediaItem(id: "movie:1", title: "Dune", kind: .movie, tags: ["EN - 4K MOVIES"], libraryID: "movies"),
                streamID: "1"
            ),
            IPTVRecord(
                item: MediaItem(id: "movie:2", title: "A Pequena Amélie", kind: .movie, tags: ["PT/BR - ANIMAÇÃO"], libraryID: "movies", edition: "PT"),
                streamID: "2"
            ),
            IPTVRecord(
                item: MediaItem(id: "movie:3", title: "A Monster in Paris", kind: .movie, tags: ["GR - ΠΑΙΔΙΚΑ"], libraryID: "movies", edition: "GR"),
                streamID: "3"
            ),
            IPTVRecord(
                item: MediaItem(id: "movie:4", title: "Les Misérables", kind: .movie, tags: ["FR - FILMS"], libraryID: "movies", edition: "FR"),
                streamID: "4"
            ),
            IPTVRecord(
                item: MediaItem(id: "movie:5", title: "4K Demo", kind: .movie, tags: ["4K MOVIES"], libraryID: "movies"),
                streamID: "5"
            ),
            IPTVRecord(
                item: MediaItem(id: "series:10", title: "English Show", kind: .series, tags: ["US - SERIES"], libraryID: "series"),
                streamID: "10"
            ),
            IPTVRecord(
                item: MediaItem(id: "series:11", title: "French Show", kind: .series, tags: ["FR - SERIES"], libraryID: "series"),
                streamID: "11"
            ),
            IPTVRecord(
                item: MediaItem(id: "movie:99", title: "Adult Film", kind: .movie, officialRating: "18+", tags: ["XXX"], libraryID: "movies"),
                streamID: "99"
            )
        ]

        try catalog.beginImport(library: nil)
        for record in records {
            try catalog.stage(record)
        }
        try catalog.commitImport(library: nil, scope: "movies")

        XCTAssertTrue(try catalog.vodPlacesAreCurrent())

        let inventory = try catalog.vodInventory()
        XCTAssertEqual(inventory.total, 8)
        XCTAssertEqual(inventory.movieCount, 6)
        XCTAssertEqual(inventory.seriesCount, 2)
        XCTAssertEqual(inventory.codeCounts["EN"], 1)
        XCTAssertEqual(inventory.codeCounts["US"], 1)
        XCTAssertEqual(inventory.codeCounts["PT"], 1)
        XCTAssertEqual(inventory.codeCounts["GR"], 1)
        XCTAssertEqual(inventory.codeCounts["FR"], 2)
        XCTAssertEqual(inventory.adultCount, 1)
        XCTAssertEqual(inventory.groups.map(\.id), ["4K MOVIES"])

        // Filter to English + US only (no adult), keeping 4K MOVIES group
        let englishFilter = IPTVVODFilter(
            placeIDs: ["EN", "US"],
            includesEveryPlace: false,
            removedGroupIDs: [],
            includesAdult: false
        )
        XCTAssertEqual(inventory.keptCount(by: englishFilter), 3)

        let clause = try XCTUnwrap(IPTVCatalog.vodFilterClause(englishFilter))
        let keptMovies = try catalog.records(
            where: "library = ? AND kind = ? AND \(clause.sql)",
            values: ["movies", MediaItemKind.movie.rawValue] + clause.values
        )
        XCTAssertEqual(Set(keptMovies.map(\.item.id)), ["movie:1", "movie:5"])

        // Search excludes PT/GR/FR/Adult items
        let searchParis = try catalog.searchVOD("Monster", libraries: ["movies"], limit: 20, vodFilter: englishFilter)
        XCTAssertTrue(searchParis.isEmpty)
        let searchDune = try catalog.searchVOD("Dune", libraries: ["movies"], limit: 20, vodFilter: englishFilter)
        XCTAssertEqual(searchDune.map(\.id), ["movie:1"])

        // Simulate legacy catalog missing vod_places rows and verify rebuildVODPlaces restores them
        try catalog.execute("DELETE FROM vod_places")
        try catalog.removeState("vod-places-version")
        XCTAssertFalse(try catalog.vodPlacesAreCurrent())
        try catalog.rebuildVODPlaces()
        XCTAssertTrue(try catalog.vodPlacesAreCurrent())
        XCTAssertEqual(try catalog.vodInventory(), inventory)
    }

    func testProviderRespectsFilterAcrossLibrariesItemsSearchAndFingerprint() async throws {
        IPTVFixture.state.reset()
        defer { IPTVFixture.state.reset() }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vodCategories = #"[{"category_id":"1","category_name":"EN - MOVIES"},{"category_id":"2","category_name":"PT/BR - ANIMAÇÃO"}]"#
        let vodStreams = """
        [
            {"stream_id":"1","name":"EN - English Movie (2024)","category_id":"1"},
            {"stream_id":"2","name":"PT - A Pequena Amélie (2025)","category_id":"2"}
        ]
        """
        let seriesCategories = #"[{"category_id":"10","category_name":"FR - SERIES"}]"#
        let seriesStreams = #"[{"series_id":"1","name":"FR - French Series","category_id":"10"}]"#

        IPTVFixture.state.handler = { request in
            let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "action" }?.value
            let payload: String
            switch action {
            case nil:
                payload = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8"]}}"#
            case "get_vod_categories": payload = vodCategories
            case "get_vod_streams": payload = vodStreams
            case "get_vod_info":
                payload = #"{"info":{"tmdb_id":"555","name":"English Movie"},"movie_data":{"stream_id":1,"name":"EN - English Movie (2024)","container_extension":"mkv"}}"#
            case "get_series_categories": payload = seriesCategories
            case "get_series": payload = seriesStreams
            case "get_live_categories", "get_live_streams": payload = "[]"
            default: throw URLError(.unsupportedURL)
            }
            return (200, ["Content-Type": "application/json"], Data(payload.utf8))
        }

        let credential = try IPTVCredential(
            mode: .xtream,
            address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "viewer",
            password: "secret"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Test IPTV", deviceID: "dev",
            cacheDirectory: dir, configuration: IPTVFixture.configuration()
        )
        let context = ProviderResolutionContext(
            session: session, accountID: "acct-1", credentialRevision: .init(),
            localMediaContext: .init(accountID: "acct-1", profileID: "p1", profileNamespace: nil)
        )
        let store = InMemoryFilterStore()
        let provider = try IPTVProvider(
            context: context, cacheDirectory: dir, configuration: IPTVFixture.configuration(),
            vodFilterStore: store
        )
        addTeardownBlock { await provider.teardown() }

        // Unfiltered: both libraries and all items visible
        let unfilteredLibs = try await provider.libraries()
        XCTAssertEqual(Set(unfilteredLibs.map(\.id)), ["movies", "series"])
        let unfilteredPage = try await provider.items(in: "movies", kind: .movie, page: PageRequest(startIndex: 0, limit: 20))
        XCTAssertEqual(unfilteredPage.totalCount, 2)
        let fpUnfiltered = await provider.catalogListingFingerprint()

        // Inventory reflects full unfiltered catalog
        let inventory = try await provider.vodInventory()
        XCTAssertEqual(inventory.total, 3)
        XCTAssertEqual(inventory.codeCounts["EN"], 1)
        XCTAssertEqual(inventory.codeCounts["PT"], 1)
        XCTAssertEqual(inventory.codeCounts["FR"], 1)
        XCTAssertEqual(store.loadInventory(), inventory)

        // Mark both movies resumable in Continue Watching
        try await provider.setResumePosition(120, itemID: "movie:1", capturedAt: Date())
        try await provider.setResumePosition(180, itemID: "movie:2", capturedAt: Date())
        let unfilteredCW = try await provider.continueWatching(limit: 10)
        XCTAssertEqual(Set(unfilteredCW.map(\.id)), ["movie:1", "movie:2"])

        // Apply English-only filter: Portuguese movie and French series vanish; series library disappears
        let filter = IPTVVODFilter(placeIDs: ["EN"], includesEveryPlace: false, includesAdult: false)
        try store.save(filter: filter)

        let filteredLibs = try await provider.libraries()
        XCTAssertEqual(filteredLibs.map(\.id), ["movies"])
        let filteredPage = try await provider.items(in: "movies", kind: .movie, page: PageRequest(startIndex: 0, limit: 20))
        XCTAssertEqual(filteredPage.totalCount, 1)
        XCTAssertEqual(filteredPage.items.map(\.id), ["movie:1"])

        let filteredCW = try await provider.continueWatching(limit: 10)
        XCTAssertEqual(filteredCW.map(\.id), ["movie:1"], "Filtered-out titles must not appear in Continue Watching")

        let filteredSearch = try await provider.search(query: "Amélie", limit: 10)
        XCTAssertTrue(filteredSearch.isEmpty)

        // Library candidate matching (used by Search/Discover to clear '+' badge on IPTV VOD titles)
        let discoverEnglish = MediaItem(
            id: "tmdb:movie:555", title: "English Movie", kind: .movie,
            providerIDs: ["tmdb": "555"], locallyValidatedPlayableSource: false
        )
        let discoverPortuguese = MediaItem(
            id: "tmdb:movie:2", title: "A Pequena Amélie", kind: .movie,
            providerIDs: ["tmdb": "2"], locallyValidatedPlayableSource: false
        )
        let candidates = try await provider.libraryCandidates(
            for: [discoverEnglish, discoverPortuguese], kind: .movie, excludingLibraries: []
        )
        XCTAssertEqual(candidates.map(\.id), ["movie:1"], "Owned IPTV VOD title must match while filtered-out title is excluded")
        XCTAssertEqual(candidates.first?.providerID(.tmdb), "555", "Un-enriched IPTV VOD candidate must enrich tmdb_id so DiscoverRuntime verifies ownership")

        let fpFiltered = await provider.catalogListingFingerprint()
        XCTAssertNotEqual(fpUnfiltered, fpFiltered)
    }
}

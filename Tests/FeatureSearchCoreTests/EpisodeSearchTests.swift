import CoreModels
@testable import FeatureSearchCore
import XCTest

@MainActor
final class EpisodeSearchTests: XCTestCase {
    func testTheEpisodeComesFirstAndTheRestFollow() async throws {
        let model = model([ShowStub(show: owned, seasons: [2: 1...14])])
        await search(model, "discovery season 2 episode 6")
        let found = try XCTUnwrap(model.episodes)
        XCTAssertEqual(found.season, 2)
        XCTAssertEqual(found.requested?.id, "home-2x6")
        XCTAssertEqual(listed(model), (6...14).map { "home-2x\($0)" })
        XCTAssertEqual(found.seasonCount, 3)
        XCTAssertFalse(found.isMissing)
    }

    func testEpisodesOutsideTheLibraryFillTheGaps() async {
        let model = model([ShowStub(show: owned, seasons: [2: 1...3])])
        await search(model, "discovery season 2")
        XCTAssertEqual(listed(model).prefix(5), ["home-2x1", "home-2x2", "home-2x3", "tmdb:episode:204", "tmdb:episode:205"])
        XCTAssertNil(model.episodes?.requested)
        model.filterEpisodes(.owned)
        XCTAssertEqual(listed(model), ["home-2x1", "home-2x2", "home-2x3"])
        model.filterEpisodes(.notOwned)
        XCTAssertEqual(listed(model).count, 11)
        await model.showSeason(3)
        XCTAssertEqual(model.episodes?.season, 3)
        XCTAssertEqual(model.episodes?.ownership, .notOwned, "Another season keeps the filter")
        XCTAssertEqual(listed(model).first, "tmdb:episode:301")
    }

    func testAnEpisodeCountedFromTheStartTheNewestAndByName() async {
        let model = model([])
        await search(model, "discovery episode 17")
        XCTAssertEqual(model.episodes?.requested?.id, "tmdb:episode:202", "Fifteen in the first season")
        await search(model, "the last episode of discovery")
        XCTAssertEqual(model.episodes?.requested?.id, "tmdb:episode:304", "The rest haven't aired")
        await search(model, "the title 2x9 episode of discovery")
        XCTAssertEqual(model.episodes?.requested?.id, "tmdb:episode:209")
    }

    func testAnEpisodeThatDoesNotExistShowsTheSeason() async {
        let model = model([])
        await search(model, "discovery season 2 episode 40")
        XCTAssertEqual(model.episodes?.isMissing, true)
        XCTAssertEqual(listed(model).count, 14)
    }

    func testAKidsProfileFindsWhatItsLibraryHas() async {
        let asked = Asked()
        let model = model([ShowStub(show: owned, seasons: [1: 1...3, 2: 1...4])], show: { reference, _ in
            asked.add(reference)
            return nil
        })
        await search(model, "discovery season 2 episode 3")
        XCTAssertEqual(listed(model), ["home-2x3", "home-2x4"])
        XCTAssertNil(model.episodes?.title)
        await model.showSeason(1)
        XCTAssertEqual(listed(model), ["home-1x1", "home-1x2", "home-1x3"])
        await search(model, "discovery season 2 episode 9")
        XCTAssertEqual(model.episodes?.isMissing, true)
    }

    func testTheOwnedShowBeatsABetterKnownNamesake() async {
        var british = owned
        british.providerIDs = ["Tmdb": "2996"]
        let asked = Asked()
        let model = model([ShowStub(show: british, seasons: [:])], show: { reference, _ in
            asked.add(reference)
            return Self.discovery(reference == .tmdbID(2996) ? 2996 : 67198)
        })
        await search(model, "discovery season 2 episode 1")
        XCTAssertEqual(model.episodes?.title?.tmdbID, 2996)
        XCTAssertTrue(asked.references.contains(.tmdbID(2996)))
    }

    func testZeroTMDbPlaceholderDoesNotTriggerZeroIDLookup() async {
        var placeholder = owned
        placeholder.providerIDs = ["Tmdb": "0"]
        let asked = Asked()
        let model = model([ShowStub(show: placeholder, seasons: [:])], show: { reference, _ in
            asked.add(reference)
            return Self.discovery(67198)
        })
        await search(model, "discovery season 2 episode 1")
        XCTAssertFalse(asked.references.contains(.tmdbID(0)))
        XCTAssertEqual(model.episodes?.title?.tmdbID, 67198)
    }

    func testAHiddenLibraryStaysHidden() async {
        let model = model([ShowStub(show: owned, seasons: [2: 1...14])], disabled: ["home:shows"])
        await search(model, "discovery season 2 episode 6")
        XCTAssertEqual(listed(model).first, "tmdb:episode:206")
        XCTAssertFalse(listed(model).contains { $0.hasPrefix("home") })
    }

    func testAnExactTitleAndAnUnknownShowStayTitleSearches() async {
        let film = MediaItem(id: "film", title: "Open Season 2", kind: .movie, libraryID: "films")
        let exact = model([ShowStub(show: film, seasons: [:])])
        await search(exact, "open season 2")
        XCTAssertNil(exact.episodes)
        XCTAssertEqual(listed(exact), ["film"])

        let unknown = model([], show: { _, _ in nil })
        await search(unknown, "nonsense season 2 episode 6")
        XCTAssertNil(unknown.episodes)
        let offline = model([], show: { _, _ in throw AppError.serverUnreachable })
        await search(offline, "discovery season 2 episode 6")
        XCTAssertNil(offline.episodes)
    }

    func testAnotherShowKeepsTheSeasonAndEpisode() async {
        let model = model([], show: { reference, _ in Self.discovery(reference == .tmdbID(5) ? 5 : 67198) })
        await search(model, "discovery season 2 episode 6")
        await model.showEpisodes(of: .init(tmdbID: 5, name: "Another", kind: .series))
        XCTAssertEqual(model.episodes?.title?.tmdbID, 5)
        XCTAssertEqual(model.episodes?.requested?.episodeNumber, 6)
        await model.search()
        XCTAssertEqual(model.episodes?.title?.tmdbID, 5, "A refresh keeps the choice")
        model.query = "something else"
        XCTAssertNil(model.episodes)
    }

    func testAProfileChangeDiscardsTheEpisodes() async {
        let current = Switch()
        let model = model([], show: { _, _ in
            await MainActor.run { current.isOn = false }
            return Self.discovery()
        }, isCurrent: { current.isOn })
        await search(model, "discovery season 2 episode 6")
        XCTAssertNil(model.episodes)
    }

    func testCaptions() {
        let locale = Locale(identifier: "en_US")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var episode = MediaItem(id: "e", title: "The Sound of Thunder", kind: .episode, seasonNumber: 2, episodeNumber: 6,
                                releaseDate: Date(timeIntervalSince1970: 1_550_707_200), locallyValidatedPlayableSource: false)
        XCTAssertEqual(SearchResultList.episodeHeading(episode, name: episode.title), "S2 E6 · The Sound of Thunder")
        XCTAssertEqual(SearchResultList.episodeDetails(episode, locale: locale, now: now), "Feb 21, 2019")
        episode.releaseDate = now.addingTimeInterval(30 * 86_400)
        XCTAssertTrue(SearchResultList.episodeDetails(episode, locale: locale, now: now)?.hasSuffix("Not Yet Released") == true)
        episode.episodeNumberEnd = 7
        XCTAssertEqual(SearchResultList.episodeHeading(episode, name: ""), "S2 E6–7")
    }

    // MARK: Support

    private let owned = MediaItem(id: "show", title: "Star Trek: Discovery", originalTitle: "Discovery", kind: .series,
                                  providerIDs: ["Tmdb": "67198"], libraryID: "shows")

    private nonisolated static func discovery(_ id: Int = 67198) -> MediaSearchShow {
        let item = MediaItem(id: "tmdb:series:\(id)", title: "Star Trek: Discovery", kind: .series, productionYear: 2017,
                             providerIDs: ["Tmdb": String(id)], availability: .unknown, locallyValidatedPlayableSource: false)
        let counts = [1: 15, 2: 14, 3: 10]
        return .init(
            tmdbID: id, item: item, seasons: counts.map { .init(number: $0.key, episodeCount: $0.value) },
            episodes: Dictionary(uniqueKeysWithValues: counts.map { season, count in
                (season, (1...count).map { number in
                    MediaItem(id: "tmdb:episode:\(season * 100 + number)", title: "Title \(season)x\(number)", kind: .episode,
                              parentTitle: item.title, seasonNumber: season, episodeNumber: number,
                              providerIDs: ["Tmdb": String(season * 100 + number), "SeriesTmdb": String(id)],
                              availability: .unknown, locallyValidatedPlayableSource: false)
                })
            }),
            latest: (3, 4)
        )
    }

    private func model(
        _ servers: [ShowStub], disabled: Set<String> = [],
        show: @escaping @Sendable (MediaSearchShow.Reference, MediaSearchShow.Wanted) async throws -> MediaSearchShow? = { _, _ in EpisodeSearchTests.discovery() },
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) -> SearchViewModel {
        SearchViewModel(
            accounts: servers.map(\.account), debounceMilliseconds: 0, disabledLibraryKeys: { disabled }, libraryIsCurrent: isCurrent,
            catalog: MediaSearchCatalog(
                resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
                discover: { _, _, _ in .init(items: [], next: nil) }, show: show
            )
        )
    }

    private func search(_ model: SearchViewModel, _ words: String) async {
        model.query = words
        await model.search()
    }

    private func listed(_ model: SearchViewModel) -> [String] { model.state.value?.first?.items.map(\.id) ?? [] }
}

@MainActor private final class Switch { var isOn = true }

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [MediaSearchShow.Reference] = []
    var references: [MediaSearchShow.Reference] { lock.withLock { all } }
    func add(_ reference: MediaSearchShow.Reference) { lock.withLock { all.append(reference) } }
}

private final class ShowStub: MediaProvider, @unchecked Sendable {
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(id: "server", name: "Home", baseURL: URL(string: "http://host:8096")!, provider: .jellyfin),
        userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "fixture"
    )
    private let show: MediaItem
    private let seasons: [Int: ClosedRange<Int>]

    init(show: MediaItem, seasons: [Int: ClosedRange<Int>]) {
        self.show = show
        self.seasons = seasons
    }

    var account: ResolvedAccount { ResolvedAccount(account: .init(id: "home", from: session), provider: self) }

    func search(query: String, limit: Int) async throws -> [MediaItem] { [show] }
    func children(of itemID: String) async throws -> [MediaItem] {
        guard itemID == show.id else { return [] }
        return seasons.keys.sorted().map {
            MediaItem(id: "season-\($0)", title: "Season \($0)", kind: .season, seasonNumber: $0, seriesID: show.id)
        }
    }
    func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem] {
        guard let number = Int(seasonID.dropFirst("season-".count)), let episodes = seasons[number] else { return [] }
        return episodes.map {
            MediaItem(id: "home-\(number)x\($0)", title: "Owned \($0)", kind: .episode, seasonNumber: number, episodeNumber: $0,
                      seriesID: seriesID, seasonID: seasonID)
        }
    }
    func libraries() async throws -> [MediaLibrary] { [.init(id: "shows", title: "Shows", kind: .series)] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

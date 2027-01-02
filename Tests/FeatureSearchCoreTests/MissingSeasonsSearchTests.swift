import CoreModels
@testable import FeatureSearchCore
import XCTest

final class MissingSeasonsPhraseTests: XCTestCase {
    private typealias Phrase = MediaSearchMissingSeasonsPhrase

    func testMissingPhrasings() {
        XCTAssertEqual(
            Phrase("what seasons of breaking bad am I missing"),
            .init(show: "breaking bad", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("which seasons of the office are we missing"),
            .init(show: "the office", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("missing seasons of severance"),
            .init(show: "severance", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("severance missing seasons"),
            .init(show: "severance", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("what seasons of lost don't we have"),
            .init(show: "lost", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("seasons of lost I don't have"),
            .init(show: "lost", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("which seasons of the office am I missing?"),
            .init(show: "the office", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("can you tell me what seasons of dark we are missing in our library"),
            .init(show: "dark", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("are we missing any seasons of severance"),
            .init(show: "severance", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("which seasons are missing from breaking bad"),
            .init(show: "breaking bad", initialScope: .missing)
        )
        XCTAssertEqual(
            Phrase("which seasons of the last of us aren't in my library"),
            .init(show: "the last of us", initialScope: .missing)
        )
    }

    func testAllSeasonsPhrasings() {
        XCTAssertEqual(
            Phrase("do we have all seasons of game of thrones"),
            .init(show: "game of thrones", initialScope: .all)
        )
        XCTAssertEqual(
            Phrase("do I have all the seasons of The Office?"),
            .init(show: "The Office", initialScope: .all)
        )
        XCTAssertEqual(
            Phrase("do we have every season of lost"),
            .init(show: "lost", initialScope: .all)
        )
        XCTAssertEqual(
            Phrase("which seasons of friends do we have"),
            .init(show: "friends", initialScope: .all)
        )
        XCTAssertEqual(
            Phrase("what seasons of severance do I own"),
            .init(show: "severance", initialScope: .all)
        )
        XCTAssertEqual(
            Phrase("which seasons do we have of friends"),
            .init(show: "friends", initialScope: .all)
        )
        XCTAssertEqual(
            Phrase("seasons of breaking bad in my library"),
            .init(show: "breaking bad", initialScope: .all)
        )
    }

    func testRejectsFalsePositivesAndQuotedQueries() {
        for query in [
            "",
            "missing",
            "the missing",
            "missing season 2",
            "missing season 2 of lost",
            "lost season 2 missing",
            "breaking bad missing season 3",
            "missing in action",
            "the missing link",
            "missing persons",
            "missing seasons",
            "what seasons of",
            "shows with missing seasons",
            "shows with 3 seasons",
            "the office season 3",
            "discovery season 2 episode 6",
            "open season",
            "holiday season",
            "all seasons",
            "breaking bad",
            "missing seasons of my library",
            "\"what seasons of breaking bad am I missing\"",
            "\u{201C}missing seasons of severance\u{201D}",
        ] {
            XCTAssertNil(Phrase(query), "Expected nil for: \(query)")
        }
    }
}

@MainActor
final class MissingSeasonsSearchTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_750_000_000) // 2025-06-16

    func testReconcilesOwnedPartialMissingRequestedAndUnairedSeasons() async throws {
        let show = MediaItem(
            id: "show-1",
            title: "Example Show",
            kind: .series,
            productionYear: 2020,
            providerIDs: ["Tmdb": "1001"],
            libraryID: "shows"
        )
        let server = StubProvider(
            accountID: "home",
            show: show,
            seasons: [
                1: 1...10, // Owned (10/10)
                2: 1...6,  // Partial (6/13)
            ]
        )

        let catalogShow = MediaSearchShow(
            tmdbID: 1001,
            item: MediaItem(
                id: "tmdb:series:1001",
                title: "Example Show",
                kind: .series,
                productionYear: 2020,
                providerIDs: ["Tmdb": "1001"],
                availability: .unknown,
                locallyValidatedPlayableSource: false
            ),
            seasons: [
                .init(number: 1, name: "Season 1", episodeCount: 10, airDate: fixedNow.addingTimeInterval(-365 * 86_400)),
                .init(number: 2, name: "Season 2", episodeCount: 13, airDate: fixedNow.addingTimeInterval(-200 * 86_400)),
                .init(number: 3, name: "Season 3", episodeCount: 12, airDate: fixedNow.addingTimeInterval(-100 * 86_400)),
                .init(number: 4, name: "Season 4", episodeCount: 8, airDate: fixedNow.addingTimeInterval(-30 * 86_400)),
                .init(number: 5, name: "Season 5", episodeCount: 0, airDate: fixedNow.addingTimeInterval(120 * 86_400)),
                .init(number: 0, name: "Specials", episodeCount: 2),
            ]
        )

        let availability = MediaRequestAvailability(
            status: .partiallyAvailable,
            seasons: [
                .init(number: 1, title: "Season 1", status: .available),
                .init(number: 2, title: "Season 2", status: .partiallyAvailable),
                .init(number: 3, title: "Season 3", status: .pending, requestStatus: .pending),
                .init(number: 4, title: "Season 4", status: .unknown),
            ]
        )

        let searcher = MissingSeasonsSearch(
            accounts: [server.account],
            catalog: catalogReturning(catalogShow),
            scope: .unrestricted,
            requestAvailability: { _ in availability },
            now: fixedNow
        )

        let rawAnswer = try await searcher.answer(.init(show: "Example Show", initialScope: .missing))
        let answer = try XCTUnwrap(rawAnswer)
        XCTAssertTrue(answer.canRequest)
        XCTAssertEqual(answer.filter, .missing)
        XCTAssertEqual(answer.seasons.map(\.number), [1, 2, 3, 4, 5], "Specials (season 0) are excluded")
        XCTAssertEqual(answer.seasons[0].status, .owned(episodes: 10))
        XCTAssertEqual(answer.seasons[1].status, .partial(owned: 6, total: 13, isRequested: false))
        XCTAssertEqual(answer.seasons[2].status, .missing(total: 12, isRequested: true))
        XCTAssertEqual(answer.seasons[3].status, .missing(total: 8, isRequested: false))
        XCTAssertEqual(answer.seasons[4].status, .unaired)

        XCTAssertEqual(answer.listedSeasons.map(\.number), [2, 3, 4])
        XCTAssertEqual(answer.requestableSeasonNumbers, [2, 4])
        XCTAssertEqual(answer.missingCount, 3)
        XCTAssertEqual(answer.seasons[2].item.availability, .pending)
        XCTAssertEqual(answer.seasons[3].item.availability, .unknown)
        XCTAssertFalse(answer.seasons[3].item.locallyValidatedPlayableSource)

        let updated = answer.markingRequested([4])
        XCTAssertEqual(updated.seasons[3].status, .missing(total: 8, isRequested: true))
        XCTAssertEqual(updated.seasons[3].item.availability, .pending)
        XCTAssertEqual(updated.requestableSeasonNumbers, [2])
    }

    func testMergesEpisodesAcrossMultipleServers() async throws {
        let primaryShow = MediaItem(
            id: "s-primary",
            title: "Shared Show",
            kind: .series,
            productionYear: 2019,
            providerIDs: ["Tmdb": "2002"],
            libraryID: "tv"
        )
        let secondaryShow = MediaItem(
            id: "s-secondary",
            title: "Shared Show",
            kind: .series,
            productionYear: 2019,
            providerIDs: ["Tmdb": "2002"],
            libraryID: "tv"
        )

        let serverA = StubProvider(accountID: "serverA", show: primaryShow, seasons: [1: 1...6, 2: 1...4])
        let serverB = StubProvider(accountID: "serverB", show: secondaryShow, seasons: [1: 5...10, 2: 4...6])

        let catalogShow = MediaSearchShow(
            tmdbID: 2002,
            item: MediaItem(
                id: "tmdb:series:2002",
                title: "Shared Show",
                kind: .series,
                providerIDs: ["Tmdb": "2002"],
                availability: .unknown,
                locallyValidatedPlayableSource: false
            ),
            seasons: [
                .init(number: 1, name: "Season 1", episodeCount: 10, airDate: fixedNow.addingTimeInterval(-300 * 86_400)),
                .init(number: 2, name: "Season 2", episodeCount: 10, airDate: fixedNow.addingTimeInterval(-100 * 86_400)),
            ]
        )

        let searcher = MissingSeasonsSearch(
            accounts: [serverA.account, serverB.account],
            catalog: catalogReturning(catalogShow),
            scope: .unrestricted,
            now: fixedNow
        )

        let rawAnswer = try await searcher.answer(.init(show: "Shared Show", initialScope: .all))
        let answer = try XCTUnwrap(rawAnswer)
        XCTAssertEqual(answer.filter, .all)
        XCTAssertFalse(answer.canRequest)
        XCTAssertEqual(answer.seasons[0].status, .owned(episodes: 10), "Episodes 1..6 + 5..10 complete Season 1")
        XCTAssertEqual(answer.seasons[1].status, .partial(owned: 6, total: 10, isRequested: false), "Episodes 1..4 + 4..6 = 6 unique")
        XCTAssertEqual(answer.listedSeasons.map(\.number), [1, 2])
    }

    func testKidsOrLibraryOnlyProfileFallsBackToOwnedSeasons() async throws {
        let show = MediaItem(
            id: "kids-show",
            title: "Cartoon Show",
            kind: .series,
            libraryID: "kids"
        )
        let server = StubProvider(accountID: "home", show: show, seasons: [1: 1...5, 2: 1...8])

        let searcher = MissingSeasonsSearch(
            accounts: [server.account],
            catalog: MediaSearchCatalog(
                resolve: { _, filters in .init(filters: filters) },
                discover: nil,
                show: { _, _ in nil }
            ),
            scope: .unrestricted,
            requestAvailability: nil,
            now: fixedNow
        )

        let rawAnswer = try await searcher.answer(.init(show: "Cartoon Show", initialScope: .all))
        let answer = try XCTUnwrap(rawAnswer)
        XCTAssertNil(answer.title)
        XCTAssertFalse(answer.canRequest)
        XCTAssertEqual(answer.seasons.count, 2)
        XCTAssertEqual(answer.seasons[0].status, .owned(episodes: 5))
        XCTAssertEqual(answer.seasons[1].status, .owned(episodes: 8))
        XCTAssertEqual(answer.requestableSeasonNumbers, [])
    }

    func testPrefersOwnedShowVersionWhenTMDbIDDiffers() async throws {
        let british = MediaItem(
            id: "office-uk",
            title: "The Office",
            kind: .series,
            productionYear: 2001,
            providerIDs: ["Tmdb": "2996"],
            libraryID: "shows"
        )
        let server = StubProvider(accountID: "home", show: british, seasons: [1: 1...6])
        let requested = RecordedReferences()

        let searcher = MissingSeasonsSearch(
            accounts: [server.account],
            catalog: MediaSearchCatalog(
                resolve: { _, filters in .init(filters: filters) },
                discover: { _, _, _ in .init(items: [], next: nil) },
                show: { reference, _ in
                    requested.append(reference)
                    let id = reference == .tmdbID(2996) ? 2996 : 2316
                    return MediaSearchShow(
                        tmdbID: id,
                        item: MediaItem(
                            id: "tmdb:series:\(id)",
                            title: "The Office",
                            kind: .series,
                            providerIDs: ["Tmdb": String(id)],
                            availability: .unknown,
                            locallyValidatedPlayableSource: false
                        ),
                        seasons: id == 2996
                            ? [.init(number: 1, episodeCount: 6), .init(number: 2, episodeCount: 6)]
                            : (1...9).map { .init(number: $0, episodeCount: 22) }
                    )
                }
            ),
            scope: .unrestricted,
            now: fixedNow
        )

        let rawAnswer = try await searcher.answer(.init(show: "the office", initialScope: .missing))
        let answer = try XCTUnwrap(rawAnswer)
        XCTAssertEqual(answer.title?.tmdbID, 2996)
        XCTAssertEqual(answer.seasons.map(\.number), [1, 2])
        XCTAssertTrue(requested.values.contains(.tmdbID(2996)))
    }

    func testMarkingRequestedIgnoresOwnedUnairedAndAlreadyRequested() {
        let show = MediaItem(id: "s", title: "Show", kind: .series)
        func entry(_ number: Int, _ status: MissingSeasonsAnswer.SeasonStatus) -> MissingSeasonsAnswer.SeasonEntry {
            .init(
                number: number,
                name: "Season \(number)",
                status: status,
                item: MediaItem(id: "sn-\(number)", title: "Season \(number)", kind: .season, seasonNumber: number, locallyValidatedPlayableSource: false)
            )
        }
        let initial = MissingSeasonsAnswer(
            show: show,
            seasons: [
                entry(1, .owned(episodes: 10)),
                entry(2, .partial(owned: 3, total: 10, isRequested: false)),
                entry(3, .missing(total: 10, isRequested: true)),
                entry(4, .missing(total: 10, isRequested: false)),
                entry(5, .unaired),
            ],
            filter: .missing,
            canRequest: true
        )

        let updated = initial.markingRequested([1, 2, 3, 4, 5])
        XCTAssertEqual(updated.seasons[0].status, .owned(episodes: 10))
        XCTAssertEqual(updated.seasons[1].status, .partial(owned: 3, total: 10, isRequested: true))
        XCTAssertEqual(updated.seasons[2].status, .missing(total: 10, isRequested: true))
        XCTAssertEqual(updated.seasons[3].status, .missing(total: 10, isRequested: true))
        XCTAssertEqual(updated.seasons[4].status, .unaired)
        XCTAssertEqual(updated.requestableSeasonNumbers, [])
    }

    func testOngoingSeasonWithAllAiredEpisodesOwnedIsMarkedOwned() async throws {
        let show = MediaItem(
            id: "ongoing-1",
            title: "Ongoing Show",
            kind: .series,
            productionYear: 2025,
            providerIDs: ["Tmdb": "3003"],
            libraryID: "shows"
        )
        let server = StubProvider(accountID: "home", show: show, seasons: [1: 1...4])
        let episodes: [MediaItem] = (1...10).map { number in
            let offsetDays = number <= 4 ? Double(number - 10) : Double(number * 7)
            return MediaItem(
                id: "tmdb:1x\(number)",
                title: "Episode \(number)",
                kind: .episode,
                seasonNumber: 1,
                episodeNumber: number,
                releaseDate: fixedNow.addingTimeInterval(offsetDays * 86_400),
                providerIDs: ["Tmdb": String(3000 + number)],
                availability: .unknown,
                locallyValidatedPlayableSource: false
            )
        }
        let catalogShow = MediaSearchShow(
            tmdbID: 3003,
            item: MediaItem(
                id: "tmdb:series:3003",
                title: "Ongoing Show",
                kind: .series,
                providerIDs: ["Tmdb": "3003"],
                availability: .unknown,
                locallyValidatedPlayableSource: false
            ),
            seasons: [.init(number: 1, name: "Season 1", episodeCount: 10, airDate: fixedNow.addingTimeInterval(-30 * 86_400))],
            episodes: [1: episodes]
        )

        let searcher = MissingSeasonsSearch(
            accounts: [server.account],
            catalog: catalogReturning(catalogShow),
            scope: .unrestricted,
            now: fixedNow
        )

        let rawAnswer = try await searcher.answer(.init(show: "Ongoing Show", initialScope: .all))
        let answer = try XCTUnwrap(rawAnswer)
        XCTAssertEqual(answer.seasons.count, 1)
        XCTAssertEqual(answer.seasons[0].status, .owned(episodes: 4))
    }

    func testVirtualSeasonContainerCountsPlayableChildEpisodesAndIgnoresEmptyVirtualSeason() async throws {
        let show = MediaItem(
            id: "discovery-1",
            title: "Star Trek: Discovery",
            kind: .series,
            productionYear: 2017,
            providerIDs: ["Tmdb": "67198"],
            libraryID: "shows"
        )
        // Season 5 is a Jellyfin virtual season container (flat episode files in the series root)
        // with 10 real playable episodes; Season 4 is an empty virtual season container with 0 playable episodes.
        let server = StubProvider(
            accountID: "home",
            show: show,
            seasons: [5: 1...10],
            virtualSeasonContainers: [4, 5]
        )
        let catalogShow = MediaSearchShow(
            tmdbID: 67198,
            item: MediaItem(
                id: "tmdb:series:67198",
                title: "Star Trek: Discovery",
                kind: .series,
                providerIDs: ["Tmdb": "67198"],
                availability: .unknown,
                locallyValidatedPlayableSource: false
            ),
            seasons: [
                .init(number: 4, name: "Season 4", episodeCount: 13, airDate: fixedNow.addingTimeInterval(-400 * 86_400)),
                .init(number: 5, name: "Season 5", episodeCount: 10, airDate: fixedNow.addingTimeInterval(-200 * 86_400)),
            ],
            episodes: [:]
        )

        let searcher = MissingSeasonsSearch(
            accounts: [server.account],
            catalog: catalogReturning(catalogShow),
            scope: .unrestricted,
            now: fixedNow
        )

        let rawAnswer = try await searcher.answer(.init(show: "Star Trek: Discovery", initialScope: .all))
        let answer = try XCTUnwrap(rawAnswer)
        XCTAssertEqual(answer.seasons.count, 2)
        XCTAssertEqual(answer.seasons[0].number, 4)
        XCTAssertEqual(answer.seasons[0].status, .missing(total: 13, isRequested: false))
        XCTAssertFalse(answer.seasons[0].item.locallyValidatedPlayableSource)
        XCTAssertEqual(answer.seasons[1].number, 5)
        XCTAssertEqual(answer.seasons[1].status, .owned(episodes: 10))
        XCTAssertTrue(answer.seasons[1].item.locallyValidatedPlayableSource)
    }

    // MARK: - Support

    private func catalogReturning(_ show: MediaSearchShow) -> MediaSearchCatalog {
        MediaSearchCatalog(
            resolve: { _, filters in .init(filters: filters) },
            discover: { _, _, _ in .init(items: [], next: nil) },
            show: { _, _ in show }
        )
    }
}

private final class RecordedReferences: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MediaSearchShow.Reference] = []
    var values: [MediaSearchShow.Reference] { lock.withLock { storage } }
    func append(_ value: MediaSearchShow.Reference) { lock.withLock { storage.append(value) } }
}

private final class StubProvider: MediaProvider, @unchecked Sendable {
    let kind = ProviderKind.jellyfin
    let session: UserSession
    private let accountID: String
    private let show: MediaItem
    private let seasons: [Int: ClosedRange<Int>]
    private let virtualSeasonContainers: Set<Int>

    init(
        accountID: String,
        show: MediaItem,
        seasons: [Int: ClosedRange<Int>],
        virtualSeasonContainers: Set<Int> = []
    ) {
        self.accountID = accountID
        self.show = show
        self.seasons = seasons
        self.virtualSeasonContainers = virtualSeasonContainers
        self.session = UserSession(
            server: MediaServer(
                id: "server-\(accountID)",
                name: accountID,
                baseURL: URL(string: "http://host:8096")!,
                provider: .jellyfin
            ),
            userID: "viewer",
            userName: "Viewer",
            deviceID: "device",
            accessToken: "fixture"
        )
    }

    var account: ResolvedAccount {
        ResolvedAccount(account: .init(id: accountID, from: session), provider: self)
    }

    func search(query: String, limit: Int) async throws -> [MediaItem] { [show] }
    func children(of itemID: String) async throws -> [MediaItem] {
        guard itemID == show.id else { return [] }
        let numbers = Set(seasons.keys).union(virtualSeasonContainers).sorted()
        return numbers.map { number in
            MediaItem(
                id: "\(accountID)-season-\(number)",
                title: "Season \(number)",
                kind: .season,
                seasonNumber: number,
                seriesID: show.id,
                locallyValidatedPlayableSource: !virtualSeasonContainers.contains(number)
            )
        }
    }
    func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem] {
        let prefix = "\(accountID)-season-"
        guard seasonID.hasPrefix(prefix), let number = Int(seasonID.dropFirst(prefix.count)), let range = seasons[number] else {
            return []
        }
        let reportedSeasonID = virtualSeasonContainers.contains(number) ? "\(accountID)-merged-folder-\(number)" : seasonID
        return range.map { episode in
            MediaItem(
                id: "\(accountID)-\(number)x\(episode)",
                title: "Episode \(episode)",
                kind: .episode,
                seasonNumber: number,
                episodeNumber: episode,
                seriesID: seriesID,
                seasonID: reportedSeasonID
            )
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

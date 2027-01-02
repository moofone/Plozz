import CoreModels
import CoreNetworking
@testable import FeatureSearchCore
import XCTest

final class EpisodeDescriptionSearchTests: XCTestCase {
    private typealias Phrase = MediaSearchEpisodeDescriptionPhrase

    // MARK: Phrase Parsing

    func testParsesShowBeforeEpisodeDescriptions() {
        XCTAssertEqual(
            Phrase("the discovery episode where saru goes back to his home planet"),
            .init(show: "discovery", season: nil, clue: "saru goes back to his home planet")
        )
        XCTAssertEqual(
            Phrase("star trek discovery season 2 episode where saru goes home"),
            .init(show: "star trek discovery", season: 2, clue: "saru goes home")
        )
        XCTAssertEqual(
            Phrase("find the breaking bad episode where they're stuck in the desert"),
            .init(show: "breaking bad", season: nil, clue: "they're stuck in the desert")
        )
        XCTAssertEqual(
            Phrase("friends episode with the trivia game"),
            .init(show: "friends", season: nil, clue: "the trivia game")
        )
        XCTAssertEqual(
            Phrase("the office episode about the fire drill"),
            .init(show: "office", season: nil, clue: "the fire drill")
        )
        XCTAssertEqual(
            Phrase("the seinfeld episode when they get lost in the parking garage"),
            .init(show: "seinfeld", season: nil, clue: "they get lost in the parking garage")
        )
    }

    func testParsesEpisodeBeforeShowDescriptions() {
        XCTAssertEqual(
            Phrase("the one of friends where they play a trivia game for the apartment"),
            .init(show: "friends", season: nil, clue: "they play a trivia game for the apartment")
        )
        XCTAssertEqual(
            Phrase("which episode of the office has the fire drill"),
            .init(show: "the office", season: nil, clue: "the fire drill")
        )
        XCTAssertEqual(
            Phrase("what episode of breaking bad has the fly in the lab"),
            .init(show: "breaking bad", season: nil, clue: "the fly in the lab")
        )
        XCTAssertEqual(
            Phrase("the second season episode of discovery where saru goes home"),
            .init(show: "discovery", season: 2, clue: "saru goes home")
        )
        XCTAssertEqual(
            Phrase("which episode of keeping up with the kardashians has the wedding"),
            .init(show: "keeping up with the kardashians", season: nil, clue: "the wedding")
        )
        XCTAssertEqual(
            Phrase("what episode of the office is the one with the fire drill"),
            .init(show: "the office", season: nil, clue: "the fire drill")
        )
    }

    func testDoesNotInterfereWithOtherSearchForms() {
        let rejected = [
            "",
            "discovery",
            "\"the discovery episode where saru goes home\"",
            "\u{201C}the office episode about the fire drill\u{201D}",
            // Handled by MediaSearchEpisodePhrase:
            "discovery season 2 episode 6",
            "discovery s2e6",
            "the episode of breaking bad called ozymandias",
            "the red angel episode of discovery",
            "the last episode of lost",
            "friends season five episode twenty three",
            // General filter requests without a specific show episode:
            "shows about space",
            "movies where the world ends",
            "top rated nature documentaries",
            "comedies with Tom Hanks",
            // Missing show or missing clue:
            "the one where ross says rachel",
            "the episode where saru goes home",
            "the season 2 episode where saru goes home",
            "friends episode with the",
            // Movie + actor queries containing "One" + "with":
            "Air Force One with Harrison Ford",
            "Rogue One with Mads Mikkelsen",
            "Year One with Jack Black",
        ]
        for text in rejected {
            XCTAssertNil(Phrase(text), "Expected nil for: \(text)")
        }

        // Verify description queries are still ignored by MediaSearchEpisodePhrase.
        XCTAssertNil(MediaSearchEpisodePhrase("the discovery episode where saru goes back to his home planet"))
        XCTAssertNil(MediaSearchEpisodePhrase("which episode of the office has the fire drill"))
        XCTAssertNil(MediaSearchEpisodePhrase("what episode of breaking bad is about a fly"))
        XCTAssertNil(MediaSearchEpisodePhrase("the season 2 episode of discovery where saru goes home"))
        XCTAssertNil(MediaSearchEpisodePhrase("breaking bad season 3 episode featuring a fly"))
        XCTAssertNotNil(MediaSearchEpisodePhrase("discovery season 2 episode 6"))
        XCTAssertNotNil(MediaSearchEpisodePhrase("the episode of breaking bad called ozymandias"))

        // Leading "the" with a strong plot connector still parses for "one".
        XCTAssertEqual(
            Phrase("the breaking bad one where they chase a fly"),
            .init(show: "breaking bad", season: nil, clue: "they chase a fly")
        )
    }

    func testGeneralFilterPhrasesStayInMediaSearchPhrase() {
        XCTAssertTrue(MediaSearchPhrase("shows about space").isRequest)
        XCTAssertNil(Phrase("shows about space"))
        XCTAssertTrue(MediaSearchPhrase("movies from 2024").isRequest)
        XCTAssertNil(Phrase("movies from 2024"))
    }

    // MARK: EpisodeDescriptionSearch

    func testScriptedAIReplyMapsToRankedMergedEpisodes() async throws {
        let ownedEp = MediaItem(
            id: "home-2x6", title: "The Sound of Thunder", kind: .episode,
            overview: nil, seasonNumber: 2, episodeNumber: 6, seriesID: "home-show", seasonID: "season-2",
            availability: .available, locallyValidatedPlayableSource: true
        )
        let provider = DescriptionStubProvider(show: discoveryOwned, episodesBySeason: [2: [ownedEp]])
        let pendingCalled = Flag()
        let catalog = MediaSearchCatalog(
            resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
            discover: { _, _, _ in .init(items: [], next: nil) },
            applyPendingWatches: { items in
                pendingCalled.set(true)
                return items
            },
            show: { _, _ in Self.discoveryCatalog() }
        )
        let captured = CapturedMessages()
        let engine = EpisodeDescriptionSearch(
            accounts: [provider.account],
            catalog: catalog,
            scope: .unrestricted,
            answer: { messages in
                captured.set(messages)
                return """
                    Sure! Here are the best matches:
                    ```json
                    {"episodes":[{"season":2,"episode":6},{"season":2,"episode":7},{"season":3,"episode":1}]}
                    ```
                    """
            }
        )

        let phrase = try XCTUnwrap(Phrase("the discovery episode where saru goes back to his home planet"))
        let result = try await engine.search(phrase)
        let answer = try XCTUnwrap(result)

        XCTAssertTrue(answer.usedAI)
        XCTAssertNil(answer.aiFailure)
        XCTAssertTrue(pendingCalled.value)
        XCTAssertEqual(answer.matches.map(\.id), ["home-2x6", "tmdb:2x7", "tmdb:3x1"])
        // Owned copy replaces TMDb copy while keeping TMDb overview.
        XCTAssertTrue(answer.matches[0].locallyValidatedPlayableSource)
        XCTAssertEqual(answer.matches[0].overview, "A new signal appears over Saru's home planet Kaminar.")
        XCTAssertEqual(answer.seasonCount, 3)

        let sentText = captured.messages.map(\.content).joined(separator: "\n")
        XCTAssertTrue(sentText.contains("S02E06 | The Sound of Thunder"))
        XCTAssertTrue(sentText.contains("Viewer: saru goes back to his home planet"))
    }

    func testRejectsHallucinatedEpisodeNumbers() async throws {
        let catalog = MediaSearchCatalog(
            resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
            discover: { _, _, _ in .init(items: [], next: nil) },
            show: { _, _ in Self.discoveryCatalog() }
        )
        let mixed = EpisodeDescriptionSearch(
            accounts: [],
            catalog: catalog,
            scope: .unrestricted,
            answer: { _ in #"{"episodes":[{"season":99,"episode":9},{"season":2,"episode":6},{"season":2,"episode":40}]}"# }
        )
        let phrase = try XCTUnwrap(Phrase("the discovery episode where saru goes back to his home planet"))
        let mixedRaw = try await mixed.search(phrase)
        let mixedAnswer = try XCTUnwrap(mixedRaw)
        XCTAssertTrue(mixedAnswer.usedAI)
        XCTAssertEqual(mixedAnswer.matches.map(\.id), ["tmdb:2x6"])

        let allFake = EpisodeDescriptionSearch(
            accounts: [],
            catalog: catalog,
            scope: .unrestricted,
            answer: { _ in #"{"episodes":[{"season":9,"episode":9}]}"# }
        )
        let fakeRaw = try await allFake.search(phrase)
        let fakeAnswer = try XCTUnwrap(fakeRaw)
        XCTAssertTrue(fakeAnswer.usedAI)
        XCTAssertTrue(fakeAnswer.matches.isEmpty)
    }

    func testFallsBackToLexicalMatchesWhenAIIsUnconfiguredOrOffline() async throws {
        let catalog = MediaSearchCatalog(
            resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
            discover: { _, _, _ in .init(items: [], next: nil) },
            show: { _, _ in Self.discoveryCatalog() }
        )
        let phrase = try XCTUnwrap(Phrase("the discovery episode where saru goes back to his home planet"))

        let noAI = EpisodeDescriptionSearch(accounts: [], catalog: catalog, scope: .unrestricted, answer: nil)
        let noAIRaw = try await noAI.search(phrase)
        let noAIAnswer = try XCTUnwrap(noAIRaw)
        XCTAssertFalse(noAIAnswer.usedAI)
        XCTAssertNil(noAIAnswer.aiFailure)
        XCTAssertEqual(noAIAnswer.matches.first?.id, "tmdb:2x6")

        let offline = EpisodeDescriptionSearch(
            accounts: [],
            catalog: catalog,
            scope: .unrestricted,
            answer: { _ in throw AIEndpointFailure(reason: .unreachable) }
        )
        let offlineRaw = try await offline.search(phrase)
        let offlineAnswer = try XCTUnwrap(offlineRaw)
        XCTAssertFalse(offlineAnswer.usedAI)
        XCTAssertEqual(offlineAnswer.aiFailure, .unreachable)
        XCTAssertEqual(offlineAnswer.matches.first?.id, "tmdb:2x6")

        let malformed = EpisodeDescriptionSearch(
            accounts: [],
            catalog: catalog,
            scope: .unrestricted,
            answer: { _ in "Sorry, I cannot respond in JSON." }
        )
        let malformedRaw = try await malformed.search(phrase)
        let malformedAnswer = try XCTUnwrap(malformedRaw)
        XCTAssertFalse(malformedAnswer.usedAI)
        XCTAssertEqual(malformedAnswer.aiFailure, .notCompatible)
        XCTAssertEqual(malformedAnswer.matches.first?.id, "tmdb:2x6")
    }

    func testLongShowCapsPromptCandidatesToTopForty() async throws {
        let episodes = (1...80).map { index -> MediaItem in
            let season = ((index - 1) / 20) + 1
            let number = ((index - 1) % 20) + 1
            let overview = index == 73
                ? "Michael runs an unannounced fire drill that causes chaos in the office."
                : "Just another regular day at the branch dealing with paperwork \(index)."
            return MediaItem(
                id: "tmdb:\(season)x\(number)",
                title: index == 73 ? "Stress Relief" : "Episode \(index)",
                kind: .episode,
                overview: overview,
                seasonNumber: season,
                episodeNumber: number,
                providerIDs: ["Tmdb": String(1000 + index)],
                availability: .unknown,
                locallyValidatedPlayableSource: false
            )
        }
        let grouped = Dictionary(grouping: episodes, by: { $0.seasonNumber ?? 1 })
        let showItem = MediaItem(
            id: "tmdb:series:2316", title: "The Office", kind: .series, productionYear: 2005,
            providerIDs: ["Tmdb": "2316"], availability: .unknown, locallyValidatedPlayableSource: false
        )
        let show = MediaSearchShow(
            tmdbID: 2316,
            item: showItem,
            seasons: (1...4).map { .init(number: $0, episodeCount: 20) },
            episodes: grouped
        )
        let catalog = MediaSearchCatalog(
            resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
            discover: { _, _, _ in .init(items: [], next: nil) },
            show: { _, _ in show }
        )
        let captured = CapturedMessages()
        let engine = EpisodeDescriptionSearch(
            accounts: [],
            catalog: catalog,
            scope: .unrestricted,
            answer: { messages in
                captured.set(messages)
                return #"{"episodes":[{"season":4,"episode":13}]}"#
            }
        )

        let phrase = try XCTUnwrap(Phrase("the office episode about the fire drill"))
        let longRaw = try await engine.search(phrase)
        let answer = try XCTUnwrap(longRaw)
        XCTAssertEqual(answer.matches.map(\.id), ["tmdb:4x13"])

        let userText = captured.messages.last?.content ?? ""
        let candidateLines = userText.split(separator: "\n").filter { $0.hasPrefix("S0") || $0.hasPrefix("S1") }
        XCTAssertEqual(candidateLines.count, EpisodeDescriptionSearch.compactPromptLimit)
        XCTAssertTrue(candidateLines.contains { $0.contains("Stress Relief") })
    }

    func testSeasonAndOwnershipFiltering() async throws {
        let ownedEp = MediaItem(
            id: "home-2x6", title: "The Sound of Thunder", kind: .episode,
            overview: nil, seasonNumber: 2, episodeNumber: 6, seriesID: "home-show", seasonID: "season-2",
            availability: .available, locallyValidatedPlayableSource: true
        )
        let provider = DescriptionStubProvider(show: discoveryOwned, episodesBySeason: [2: [ownedEp]])
        let catalog = MediaSearchCatalog(
            resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
            discover: { _, _, _ in .init(items: [], next: nil) },
            show: { _, _ in Self.discoveryCatalog() }
        )
        let engine = EpisodeDescriptionSearch(
            accounts: [provider.account],
            catalog: catalog,
            scope: .unrestricted,
            answer: { _ in #"{"episodes":[{"season":2,"episode":6},{"season":2,"episode":7},{"season":3,"episode":1}]}"# }
        )

        let phrase = try XCTUnwrap(Phrase("the discovery episode where saru goes back to his home planet"))
        let filterRaw = try await engine.search(phrase)
        var answer = try XCTUnwrap(filterRaw)

        XCTAssertEqual(answer.listed.map(\.id), ["home-2x6", "tmdb:2x7", "tmdb:3x1"])
        answer.ownership = .owned
        XCTAssertEqual(answer.listed.map(\.id), ["home-2x6"])
        answer.ownership = .notOwned
        XCTAssertEqual(answer.listed.map(\.id), ["tmdb:2x7", "tmdb:3x1"])
        answer.ownership = .any
        answer.selectedSeason = 2
        XCTAssertEqual(answer.listed.map(\.id), ["home-2x6", "tmdb:2x7"])
        answer.selectedSeason = 1
        XCTAssertEqual(answer.listed.map(\.id), ["tmdb:1x1"])
    }

    func testMatchesOwnedTitleWithLeadingThe() async throws {
        let office = MediaItem(
            id: "office-home", title: "The Office", kind: .series,
            providerIDs: ["Tmdb": "2316"], libraryID: "shows"
        )
        let fireDrill = MediaItem(
            id: "office-5x14", title: "Stress Relief", kind: .episode,
            overview: "Dwight stages a fire drill in the office.",
            seasonNumber: 5, episodeNumber: 14, seriesID: "office-home", seasonID: "season-5"
        )
        let provider = DescriptionStubProvider(show: office, episodesBySeason: [5: [fireDrill]])
        let catalog = MediaSearchCatalog(
            resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
            discover: nil,
            show: { _, _ in nil }
        )
        let engine = EpisodeDescriptionSearch(accounts: [provider.account], catalog: catalog, scope: .unrestricted)
        let phrase = try XCTUnwrap(Phrase("the office episode about the fire drill"))
        let officeRaw = try await engine.search(phrase)
        let answer = try XCTUnwrap(officeRaw)
        XCTAssertNil(answer.title)
        XCTAssertEqual(answer.show.id, "office-home")
        XCTAssertEqual(answer.matches.map(\.id), ["office-5x14"])
    }

    func testFallsBackToLeadingTheInCatalogLookupAndPreloadsAllSeasons() async throws {
        let showItem = MediaItem(
            id: "tmdb:series:136315", title: "The Bear", kind: .series, productionYear: 2022,
            providerIDs: ["Tmdb": "136315"], availability: .unknown, locallyValidatedPlayableSource: false
        )
        let catalogShow = MediaSearchShow(
            tmdbID: 136315,
            item: showItem,
            seasons: [.init(number: 1, episodeCount: 1), .init(number: 2, episodeCount: 1)],
            episodes: [
                1: [MediaItem(
                    id: "tmdb:1x1", title: "System", kind: .episode,
                    overview: "Carmy runs the sandwich shop kitchen.", seasonNumber: 1, episodeNumber: 1,
                    providerIDs: ["Tmdb": "11"], availability: .unknown, locallyValidatedPlayableSource: false
                )],
                2: [MediaItem(
                    id: "tmdb:2x6", title: "Fishes", kind: .episode,
                    overview: "A chaotic holiday family dinner with the Seven Fishes.", seasonNumber: 2, episodeNumber: 6,
                    providerIDs: ["Tmdb": "26"], availability: .unknown, locallyValidatedPlayableSource: false
                )],
            ]
        )
        let seenNames = CapturedNames()
        let catalog = MediaSearchCatalog(
            resolve: { mentions, filters in .init(filters: filters, unresolved: mentions.map(\.text)) },
            discover: { _, _, _ in .init(items: [], next: nil) },
            show: { reference, wanted in
                seenNames.record(reference: reference, wanted: wanted)
                if case .name(let name) = reference, name.lowercased() == "the bear" {
                    return catalogShow
                }
                return nil
            }
        )
        let engine = EpisodeDescriptionSearch(accounts: [], catalog: catalog, scope: .unrestricted)
        let phrase = try XCTUnwrap(Phrase("the bear season 2 episode where they make seven fishes"))
        let bearRaw = try await engine.search(phrase)
        let answer = try XCTUnwrap(bearRaw)
        XCTAssertEqual(answer.title?.tmdbID, 136315)
        XCTAssertEqual(answer.selectedSeason, 2)
        XCTAssertEqual(answer.matches.first?.id, "tmdb:2x6")
        XCTAssertNotNil(answer.allEpisodesBySeason[1], "All seasons should be preloaded even when a season was specified")
        XCTAssertTrue(seenNames.wantedValues.allSatisfy { $0 == .all })
    }

    // MARK: Support

    private let discoveryOwned = MediaItem(
        id: "home-show", title: "Star Trek: Discovery", originalTitle: "Discovery", kind: .series,
        providerIDs: ["Tmdb": "67198"], libraryID: "shows"
    )

    private static func discoveryCatalog() -> MediaSearchShow {
        let item = MediaItem(
            id: "tmdb:series:67198", title: "Star Trek: Discovery", kind: .series, productionYear: 2017,
            providerIDs: ["Tmdb": "67198"], availability: .unknown, locallyValidatedPlayableSource: false
        )
        let episodes: [Int: [MediaItem]] = [
            1: [
                MediaItem(
                    id: "tmdb:1x1", title: "The Vulcan Hello", kind: .episode,
                    overview: "Michael Burnham discovers an unknown object in deep space.",
                    seasonNumber: 1, episodeNumber: 1,
                    providerIDs: ["Tmdb": "101"], availability: .unknown, locallyValidatedPlayableSource: false
                ),
            ],
            2: [
                MediaItem(
                    id: "tmdb:2x6", title: "The Sound of Thunder", kind: .episode,
                    overview: "A new signal appears over Saru's home planet Kaminar.",
                    seasonNumber: 2, episodeNumber: 6,
                    providerIDs: ["Tmdb": "206"], availability: .unknown, locallyValidatedPlayableSource: false
                ),
                MediaItem(
                    id: "tmdb:2x7", title: "Light and Shadows", kind: .episode,
                    overview: "While investigating a temporal anomaly on Kaminar, Burnham goes to Vulcan.",
                    seasonNumber: 2, episodeNumber: 7,
                    providerIDs: ["Tmdb": "207"], availability: .unknown, locallyValidatedPlayableSource: false
                ),
            ],
            3: [
                MediaItem(
                    id: "tmdb:3x1", title: "That Hope Is You", kind: .episode,
                    overview: "Burnham crash-lands far into the future and looks for Saru and the crew.",
                    seasonNumber: 3, episodeNumber: 1,
                    providerIDs: ["Tmdb": "301"], availability: .unknown, locallyValidatedPlayableSource: false
                ),
            ],
        ]
        return .init(
            tmdbID: 67198,
            item: item,
            seasons: [
                .init(number: 1, episodeCount: 1),
                .init(number: 2, episodeCount: 2),
                .init(number: 3, episodeCount: 1),
            ],
            episodes: episodes
        )
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false
    var value: Bool { lock.withLock { storage } }
    func set(_ newValue: Bool) { lock.withLock { storage = newValue } }
}

private final class CapturedMessages: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [AIChatMessage] = []
    var messages: [AIChatMessage] { lock.withLock { storage } }
    func set(_ newValue: [AIChatMessage]) { lock.withLock { storage = newValue } }
}

private final class CapturedNames: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MediaSearchShow.Wanted] = []
    var wantedValues: [MediaSearchShow.Wanted] { lock.withLock { storage } }
    func record(reference: MediaSearchShow.Reference, wanted: MediaSearchShow.Wanted) {
        lock.withLock { storage.append(wanted) }
    }
}

private final class DescriptionStubProvider: MediaProvider, @unchecked Sendable {
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(id: "server", name: "Home", baseURL: URL(string: "http://host:8096")!, provider: .jellyfin),
        userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "fixture"
    )
    private let show: MediaItem
    private let episodesBySeason: [Int: [MediaItem]]

    init(show: MediaItem, episodesBySeason: [Int: [MediaItem]]) {
        self.show = show
        self.episodesBySeason = episodesBySeason
    }

    var account: ResolvedAccount { ResolvedAccount(account: .init(id: "home", from: session), provider: self) }

    func search(query: String, limit: Int) async throws -> [MediaItem] { [show] }
    func children(of itemID: String) async throws -> [MediaItem] {
        guard itemID == show.id else { return [] }
        return episodesBySeason.keys.sorted().map {
            MediaItem(id: "season-\($0)", title: "Season \($0)", kind: .season, seasonNumber: $0, seriesID: show.id)
        }
    }
    func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem] {
        guard let number = Int(seasonID.dropFirst("season-".count)) else { return [] }
        return episodesBySeason[number] ?? []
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

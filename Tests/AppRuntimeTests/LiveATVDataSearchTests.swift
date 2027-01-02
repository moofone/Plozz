import CoreModels
import CoreNetworking
import DiscoveryBrowseKit
import FeatureSearchCore
import Foundation
import MetadataKit
import ProviderJellyfin
import SeerService
import TrackerRuntime
import XCTest
@testable import AppRuntime

/// Read-only end-to-end verification against live household Jellyfin, Seerr, and
/// TMDb data. Never part of normal CI: run `tools/live-atv-search-tests.sh`.
///
/// Safety rules enforced throughout this suite:
/// - Skips immediately via `XCTSkip` unless `PLOZZ_LIVE_ATV_SEARCH == "1"`.
/// - Strictly read-only: never invokes Seerr request/update/delete or Jellyfin
///   watch-state/library mutation endpoints.
/// - Never logs or embeds server URLs, IPs, hostnames, usernames, passwords,
///   API keys, bearer tokens, server IDs, user IDs, or account IDs.
@MainActor
final class LiveATVDataSearchTests: XCTestCase {
    private struct LiveEnvironment {
        let jellyfinURL: URL
        let jellyfinUser: String
        let jellyfinPassword: String
        let tmdbToken: String
        let seerrURL: URL?
        let seerrKey: String?
        let aiURL: URL?
        let aiKey: String?
        let aiModel: String?
    }

    private struct LiveContext {
        let account: ResolvedAccount
        let jellyfin: JellyfinProvider
        let moviesLibraryIDs: [String]
        let seriesLibraryIDs: [String]
        let seer: SeerService?
        let tmdb: TMDbDiscoveryProvider
        let catalog: MediaSearchCatalog
        let pacer: PacedTMDbRequests
        let scope: LibraryMatchScope
        let index: IdentityIndexModel
        let visibility: HomeLibraryVisibility
        let aiEndpoint: AIEndpoint?
    }

    private struct HouseholdSample {
        let movies: [MediaItem]
        let fourKMovies: [MediaItem]
        let watchedMovies: [MediaItem]
        let unwatchedMovies: [MediaItem]
        let inProgressMovies: [MediaItem]
        let inProgressSeries: [MediaItem]
        let series: [MediaItem]
        let multiSeasonSeries: [(item: MediaItem, ownedSeasons: Set<Int>)]
    }

    private final class LiveSiriSource: SiriVideoCatalogSource {
        var siriVideoSession: SiriVideoCatalog.Session?
        init(session: SiriVideoCatalog.Session) { self.siriVideoSession = session }
    }

    /// Strips any URL, hostname, or IP that `URLError` might embed in its description.
    private struct SanitizedLiveError: LocalizedError {
        let stage: String
        let category: String
        var errorDescription: String? { "\(stage) failed (\(category))" }

        init(stage: String, wrapping error: Error) {
            self.stage = stage
            if let urlError = error as? URLError {
                self.category = "URLError \(urlError.code.rawValue)"
            } else if let aiError = error as? AIEndpointFailure {
                self.category = "AIEndpointFailure.\(aiError.reason)"
            } else if let appError = error as? AppError {
                self.category = "AppError.\(String(describing: appError).prefix(32))"
            } else {
                self.category = String(describing: type(of: error))
            }
        }
    }

    // MARK: - Array 1: Siri & exact owned queries

    func testArray1_LiveSiriAndExactOwnedQueries() async throws {
        let env = try Self.loadEnvironment()
        let ctx = try await Self.makeContext(env: env)
        let sample = try await Self.sampleHousehold(ctx: ctx)

        let movie = try XCTUnwrap(sample.movies.first(where: { !$0.title.isEmpty && $0.title.count >= 3 }),
                                  "Household Jellyfin library must contain at least one movie")
        let show = try XCTUnwrap(sample.series.first(where: { !$0.title.isEmpty && $0.title.count >= 3 }),
                                 "Household Jellyfin library must contain at least one series")

        let siri = SiriVideoCatalog()
        let source = LiveSiriSource(session: .init(
            profile: "live-atv-profile",
            authorization: "live-atv-auth",
            accounts: [ctx.account],
            disabledLibraries: [],
            index: ctx.index,
            searchCatalog: ctx.catalog
        ))
        siri.source = source
        defer { withExtendedLifetime(source) { siri.source = nil } }

        // Prefer a real owned movie whose title starts with a genre/command word if present.
        let genreOrCommandMovie = sample.movies.first { item in
            let lower = item.title.lowercased()
            return lower.contains("scary movie") || lower.hasPrefix("action") || lower.hasPrefix("comedy")
                || lower.hasPrefix("horror") || lower.hasPrefix("play ")
        }
        let negativeControl = "zzyzxqwfp999"
        let hasExactNegativeTitle = sample.movies.contains {
            $0.title.caseInsensitiveCompare(negativeControl) == .orderedSame
        } || sample.series.contains {
            $0.title.caseInsensitiveCompare(negativeControl) == .orderedSame
        }

        enum Expectation {
            case exactTitle(String, MediaItemKind)
            case filteredOwned(require4K: Bool, genreHint: String?)
            case emptyIfNoExactTitle
        }

        var cases: [(label: String, query: String, expectation: Expectation)] = [
            ("exact-movie", movie.title, .exactTitle(movie.title, .movie)),
            ("play-movie", "play \(movie.title)", .exactTitle(movie.title, .movie)),
            ("watch-show", "watch \(show.title)", .exactTitle(show.title, .series)),
            ("exact-show", show.title, .exactTitle(show.title, .series)),
            ("comedies", "comedies", .filteredOwned(require4K: false, genreHint: "Comedy")),
            ("action-movies", "action movies", .filteredOwned(require4K: false, genreHint: "Action")),
            ("4k-movies", "4k movies", .filteredOwned(require4K: true, genreHint: nil)),
            ("partial-negative-control", negativeControl, .emptyIfNoExactTitle)
        ]
        if let special = genreOrCommandMovie {
            cases.append(("command-prefixed-genre-title", "play \(special.title)", .exactTitle(special.title, .movie)))
        }
        XCTAssertGreaterThanOrEqual(cases.count, 8, "Array 1 must run at least 8 live queries")

        let owned4KIDs = Set(sample.fourKMovies.map(\.id))

        for testCase in cases {
            if await ctx.pacer.wasRefused { return XCTFail("TMDb rate limit/allowance reached before \"\(testCase.label)\"") }
            let entries = try await siri.find(testCase.query, limit: 12)
            for entry in entries {
                XCTAssertTrue(entry.item.locallyValidatedPlayableSource,
                              "Array1[\(testCase.label)]: returned item must be locally validated playable")
                XCTAssertFalse(entry.id.isEmpty, "Array1[\(testCase.label)]: entry ID must be non-empty")
                XCTAssertEqual(entry.item.sourceAccountID, ctx.account.account.id,
                               "Array1[\(testCase.label)]: entry must belong to the live Jellyfin account")
            }

            switch testCase.expectation {
            case let .exactTitle(expectedTitle, expectedKind):
                XCTAssertFalse(entries.isEmpty, "Array1[\(testCase.label)]: expected exact owned match")
                XCTAssertTrue(entries.contains {
                    $0.item.kind == expectedKind && $0.item.title.caseInsensitiveCompare(expectedTitle) == .orderedSame
                }, "Array1[\(testCase.label)]: missing expected title \"\(expectedTitle)\"")
            case let .filteredOwned(require4K, genreHint):
                if require4K {
                    if !sample.fourKMovies.isEmpty {
                        XCTAssertFalse(entries.isEmpty, "Array1[\(testCase.label)]: household has 4K movies; expected results")
                        for entry in entries {
                            XCTAssertTrue(owned4KIDs.contains(entry.item.id),
                                          "Array1[\(testCase.label)]: \"\(entry.item.title)\" is not in the live 4K movie set")
                        }
                    }
                } else {
                    XCTAssertFalse(entries.isEmpty, "Array1[\(testCase.label)]: expected owned matches for \"\(testCase.query)\"")
                    if let genreHint {
                        let matchingGenres = entries.filter { item in
                            item.item.genres.contains { $0.localizedCaseInsensitiveContains(genreHint) }
                        }
                        if entries.contains(where: { !$0.item.genres.isEmpty }) {
                            XCTAssertEqual(matchingGenres.count, entries.filter { !$0.item.genres.isEmpty }.count,
                                           "Array1[\(testCase.label)]: every genre-labeled result must match \(genreHint)")
                        }
                    }
                }
            case .emptyIfNoExactTitle:
                if !hasExactNegativeTitle {
                    XCTAssertTrue(entries.isEmpty,
                                  "Array1[\(testCase.label)]: partial word must return [] instead of \(entries.map(\.item.title))")
                }
            }

            // Cross-check OwnedMediaSearch directly for filter requests.
            if case .filteredOwned = testCase.expectation {
                let owned = try await OwnedMediaSearch.items(
                    for: testCase.query, accounts: [ctx.account], scope: ctx.scope, catalog: ctx.catalog,
                    identitySources: ctx.index.identitySourcesProvider, limit: 12, isCurrent: { true }
                )
                for item in owned {
                    XCTAssertTrue(item.locallyValidatedPlayableSource,
                                  "Array1[\(testCase.label)] OwnedMediaSearch: must return owned playable items only")
                }
            }

            print("LIVE-ATV A1 [\(testCase.label)] results=\(entries.count) sample=\(entries.prefix(3).map(\.item.title))")
        }
        print("LIVE-ATV A1 tmdbRequests=\(await ctx.pacer.count)")
    }

    // MARK: - Array 2: Filtered search, watched states, disjunction, writers, 4K, ownership

    func testArray2_LiveFilteredSearchWatchedDisjunctionAndWriters() async throws {
        let env = try Self.loadEnvironment()
        let ctx = try await Self.makeContext(env: env)
        let sample = try await Self.sampleHousehold(ctx: ctx)
        let ownedMovieIDs = Set(sample.movies.map(\.id))
        let ownedMovieTMDBIDs = Set(sample.movies.compactMap { $0.providerID(.tmdb) })
        let owned4KIDs = Set(sample.fourKMovies.map(\.id))

        let model = SearchViewModel(
            accounts: [ctx.account],
            limit: 30,
            debounceMilliseconds: 0,
            identitySources: ctx.index.identitySourcesProvider,
            seerSearch: ctx.seer.map { seer in { try await seer.searchWithPeople($0) } },
            seerRequestAvailability: ctx.seer.map { seer in { await seer.requestAvailability(for: $0) } },
            catalog: ctx.catalog
        )

        enum Check {
            case defaultWatchedAny
            case unwatchedOnly
            case watchedOnly
            case inProgressOnly
            case genreDisjunction(tmdbIDs: Set<Int>, labels: [String])
            case writerCredits(expectedTitles: Set<String>)
            case similarTo(excluded: String, expectedAny: Set<String>)
            case fourKOwnedOnly
            case ownershipOwnedOnly
            case ownershipNotOwnedOnly
        }

        let queries: [(label: String, query: String, check: Check)] = [
            ("default-comedies", "comedies", .defaultWatchedAny),
            ("unwatched-comedies", "unwatched comedies", .unwatchedOnly),
            ("watched-movies", "movies we've already watched", .watchedOnly),
            ("in-progress-movies", "movies in progress", .inProgressOnly),
            ("in-progress-shows", "shows I'm halfway through", .inProgressOnly),
            ("disjunction-comedy-drama", "comedies or dramas",
             .genreDisjunction(tmdbIDs: [35, 18], labels: ["Comedy", "Drama"])),
            ("disjunction-horror-thriller", "horror or thriller movies",
             .genreDisjunction(tmdbIDs: [27, 53], labels: ["Horror", "Thriller"])),
            ("writer-sorkin", "movies written by aaron sorkin",
             .writerCredits(expectedTitles: [
                "The Social Network", "A Few Good Men", "Moneyball", "Steve Jobs",
                "Molly's Game", "The Trial of the Chicago 7", "Charlie Wilson's War"
             ])),
            ("writer-tarantino", "movies written by quentin tarantino",
             .writerCredits(expectedTitles: [
                "Pulp Fiction", "Reservoir Dogs", "Kill Bill: Vol. 1", "Inglourious Basterds",
                "Django Unchained", "Once Upon a Time in... Hollywood", "Jackie Brown",
                "The Hateful Eight", "True Romance", "Natural Born Killers"
             ])),
            ("similar-to-snatch", "movies similar to snatch",
             .similarTo(excluded: "Snatch", expectedAny: [
                "Lock, Stock and Two Smoking Barrels", "RocknRolla", "The Gentlemen", "Pulp Fiction"
             ])),
            ("4k-movies", "4k movies", .fourKOwnedOnly),
            ("ownership-in-library", "comedies in my library", .ownershipOwnedOnly),
            ("ownership-not-in-library", "comedies not in my library", .ownershipNotOwnedOnly)
        ]
        XCTAssertGreaterThanOrEqual(queries.count, 10, "Array 2 must run at least 10 live queries")

        for entry in queries {
            if await ctx.pacer.wasRefused { return XCTFail("TMDb rate limit/allowance reached before \"\(entry.label)\"") }
            model.query = entry.query
            await model.search()
            let sections = model.state.value ?? []
            let top = SearchSection.results(in: sections, scope: .topResults)
            let outside = SearchSection.results(in: sections, scope: .notInLibrary)
            let combined = top + outside
            let ownedReturned = combined.filter(\.locallyValidatedPlayableSource)

            switch entry.check {
            case .defaultWatchedAny:
                XCTAssertNotNil(model.interpretation, "Array2[\(entry.label)]: must parse as filtered request")
                XCTAssertEqual(model.interpretation?.filters.watchState, .any,
                               "Array2[\(entry.label)]: default watched filter must be .any")
                XCTAssertEqual(model.interpretation?.filters.isUnwatched, false,
                               "Array2[\(entry.label)]: default watched filter must not restrict to unwatched")
                XCTAssertFalse(combined.isEmpty, "Array2[\(entry.label)]: expected results")

            case .unwatchedOnly:
                XCTAssertEqual(model.interpretation?.filters.watchState, .unwatched,
                               "Array2[\(entry.label)]: expected unwatched watch state")
                XCTAssertEqual(model.interpretation?.filters.isUnwatched, true,
                               "Array2[\(entry.label)]: expected unwatched filter")
                XCTAssertFalse(combined.isEmpty, "Array2[\(entry.label)]: expected results")
                for item in ownedReturned {
                    XCTAssertFalse(item.isPlayed || item.hasBeenPlayed,
                                   "Array2[\(entry.label)]: \"\(item.title)\" is already played")
                }

            case .watchedOnly:
                XCTAssertNotNil(model.interpretation, "Array2[\(entry.label)]: must parse as filtered request")
                XCTAssertEqual(model.interpretation?.filters.watchState, .watched,
                               "Array2[\(entry.label)]: expected watched watch state")
                XCTAssertEqual(model.interpretation?.unapplied, [], "Array2[\(entry.label)]: watched phrase must be applied")
                if !sample.watchedMovies.isEmpty {
                    XCTAssertFalse(ownedReturned.isEmpty, "Array2[\(entry.label)]: household has watched movies; expected results")
                }
                for item in combined {
                    XCTAssertTrue(item.isPlayed || item.hasBeenPlayed,
                                  "Array2[\(entry.label)]: \"\(item.title)\" is not played on the live Jellyfin profile")
                }

            case .inProgressOnly:
                XCTAssertNotNil(model.interpretation, "Array2[\(entry.label)]: must parse as filtered request")
                XCTAssertEqual(model.interpretation?.filters.watchState, .inProgress,
                               "Array2[\(entry.label)]: expected in-progress watch state")
                XCTAssertEqual(model.interpretation?.unapplied, [], "Array2[\(entry.label)]: in-progress phrase must be applied")
                let expectedNonEmpty = entry.label.contains("shows")
                    ? !sample.inProgressSeries.isEmpty : !sample.inProgressMovies.isEmpty
                if expectedNonEmpty {
                    XCTAssertFalse(ownedReturned.isEmpty,
                                   "Array2[\(entry.label)]: live Jellyfin has in-progress items; expected results")
                }
                for item in ownedReturned {
                    let hasProgress = (item.resumePosition ?? 0) > 0 || (item.playedPercentage ?? 0) > 0
                    XCTAssertTrue(hasProgress,
                                  "Array2[\(entry.label)]: \"\(item.title)\" lacks live playback progress")
                }

            case let .genreDisjunction(tmdbIDs, labels):
                XCTAssertNotNil(model.interpretation, "Array2[\(entry.label)]: must parse as filtered request")
                XCTAssertFalse(model.interpretation?.filters.anyGenres.isEmpty ?? true,
                               "Array2[\(entry.label)]: expected anyGenres disjunction to be populated")
                XCTAssertEqual(model.interpretation?.unapplied, [], "Array2[\(entry.label)]: OR-genre phrase must be applied")
                XCTAssertFalse(combined.isEmpty, "Array2[\(entry.label)]: expected results")
                for item in combined {
                    if !item.genres.isEmpty {
                        XCTAssertTrue(item.genres.contains { genre in
                            labels.contains { genre.localizedCaseInsensitiveContains($0) }
                        }, "Array2[\(entry.label)]: \"\(item.title)\" genres \(item.genres) outside \(labels)")
                    } else if let record = await ctx.pacer.record(for: item) {
                        let ids = Set(record.genre_ids ?? [])
                        XCTAssertFalse(ids.isDisjoint(with: tmdbIDs),
                                       "Array2[\(entry.label)]: TMDb item \"\(item.title)\" genre IDs \(ids) outside \(tmdbIDs)")
                    }
                }

            case let .writerCredits(expectedTitles):
                XCTAssertNotNil(model.interpretation, "Array2[\(entry.label)]: must parse as filtered request")
                XCTAssertTrue(model.interpretation?.filters.people.contains(where: { $0.role == .writer }) ?? false,
                              "Array2[\(entry.label)]: expected writer role filter")
                XCTAssertEqual(model.interpretation?.unapplied, [], "Array2[\(entry.label)]: writer credit must be applied")
                let returnedTitles = Set(combined.map(\.title))
                XCTAssertFalse(returnedTitles.isDisjoint(with: expectedTitles),
                               "Array2[\(entry.label)]: expected one of \(expectedTitles), got \(combined.prefix(8).map(\.title))")

            case let .similarTo(excluded, expectedAny):
                XCTAssertFalse(combined.isEmpty, "Array2[\(entry.label)]: expected similar movies")
                XCTAssertFalse(combined.contains { $0.title.caseInsensitiveCompare(excluded) == .orderedSame },
                               "Array2[\(entry.label)]: must exclude the seed title itself")
                XCTAssertFalse(Set(combined.map(\.title)).isDisjoint(with: expectedAny),
                               "Array2[\(entry.label)]: expected known related film, got \(combined.prefix(10).map(\.title))")

            case .fourKOwnedOnly:
                XCTAssertEqual(model.interpretation?.filters.is4K, true,
                               "Array2[\(entry.label)]: expected 4K filter")
                XCTAssertTrue(outside.isEmpty, "Array2[\(entry.label)]: 4K results must not include unowned outside items")
                if !sample.fourKMovies.isEmpty {
                    XCTAssertFalse(ownedReturned.isEmpty, "Array2[\(entry.label)]: household has 4K movies; expected results")
                }
                for item in ownedReturned {
                    XCTAssertTrue(item.locallyValidatedPlayableSource, "Array2[\(entry.label)]: must be owned playable")
                    XCTAssertTrue(owned4KIDs.contains(item.id),
                                  "Array2[\(entry.label)]: \"\(item.title)\" is not in the live Jellyfin 4K set")
                }

            case .ownershipOwnedOnly:
                XCTAssertEqual(model.interpretation?.filters.ownership, .owned,
                               "Array2[\(entry.label)]: expected owned-only scope")
                XCTAssertTrue(outside.isEmpty, "Array2[\(entry.label)]: Not in Your Library must be empty")
                XCTAssertFalse(ownedReturned.isEmpty, "Array2[\(entry.label)]: expected owned comedies")
                for item in top {
                    XCTAssertTrue(item.locallyValidatedPlayableSource,
                                  "Array2[\(entry.label)]: \"\(item.title)\" must be locally validated playable")
                }

            case .ownershipNotOwnedOnly:
                XCTAssertEqual(model.interpretation?.filters.ownership, .notOwned,
                               "Array2[\(entry.label)]: expected not-owned-only scope")
                XCTAssertFalse(outside.isEmpty, "Array2[\(entry.label)]: expected outside comedies")
                for item in outside {
                    XCTAssertFalse(item.locallyValidatedPlayableSource,
                                   "Array2[\(entry.label)]: \"\(item.title)\" must not be owned")
                    XCTAssertFalse(ownedMovieIDs.contains(item.id),
                                   "Array2[\(entry.label)]: owned movie ID leaked into Not in Your Library")
                    if item.kind == .movie, let tmdb = item.providerID(.tmdb) {
                        XCTAssertFalse(ownedMovieTMDBIDs.contains(tmdb),
                                       "Array2[\(entry.label)]: owned TMDb movie \"\(item.title)\" leaked into Not in Your Library")
                    }
                }
            }

            print("LIVE-ATV A2 [\(entry.label)] top=\(top.count) outside=\(outside.count) unapplied=\(model.interpretation?.unapplied ?? [])")
        }
        print("LIVE-ATV A2 tmdbRequests=\(await ctx.pacer.count)")
    }

    // MARK: - Array 3: Live TV episode lookup against ATV shows

    func testArray3_LiveTVEpisodeLookupAgainstATVShows() async throws {
        let env = try Self.loadEnvironment()
        let ctx = try await Self.makeContext(env: env)
        let sample = try await Self.sampleHousehold(ctx: ctx)

        func isQuoteless(_ title: String) -> Bool {
            !title.contains("\"") && !title.contains("\u{201C}")
        }
        let eligibleMultiSeason = sample.multiSeasonSeries.filter { isQuoteless($0.item.title) }
        let eligibleSeries = sample.series.filter { isQuoteless($0.title) }
        let ownedShow = try XCTUnwrap(eligibleMultiSeason.first ?? eligibleSeries.first.map { ($0, Set([1])) },
                                      "Household Jellyfin library must contain at least one quoteless TV series")
        let ownedSeasonNumber = ownedShow.ownedSeasons.filter { $0 > 0 }.min() ?? 1
        let ownedChildren = try await ctx.jellyfin.children(of: ownedShow.item.id)
        let seasonNode = ownedChildren.first { $0.kind == .season && $0.seasonNumber == ownedSeasonNumber }
        let ownedSeasonEpisodes: [MediaItem]
        if let seasonNode {
            ownedSeasonEpisodes = try await ctx.jellyfin.episodes(inSeason: seasonNode.id, ofSeries: ownedShow.item.id)
        } else {
            ownedSeasonEpisodes = []
        }
        // Find an owned episode with a distinct title (excluding generic "Episode 1" / "Part 1" placeholders
        // that repeat across seasons, such as in Call the Midwife).
        func isDistinctEpisodeTitle(_ title: String) -> Bool {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 4, isQuoteless(trimmed) else { return false }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("episode ") || lower.hasPrefix("chapter ") || lower.hasPrefix("part ") {
                return false
            }
            return true
        }
        var namedOwnedCandidate: (showTitle: String, season: Int, episode: Int, title: String)?
        if let ep = ownedSeasonEpisodes.first(where: { ($0.episodeNumber ?? 0) > 0 && isDistinctEpisodeTitle($0.title) }),
           let epNum = ep.episodeNumber {
            namedOwnedCandidate = (ownedShow.item.title, ownedSeasonNumber, epNum, ep.title)
        } else {
            for show in eligibleSeries where show.id != ownedShow.item.id {
                let children = (try? await ctx.jellyfin.children(of: show.id)) ?? []
                guard let firstSeason = children.filter({ $0.kind == .season && ($0.seasonNumber ?? 0) > 0 })
                    .sorted(by: { ($0.seasonNumber ?? 0) < ($1.seasonNumber ?? 0) }).first,
                      let sNum = firstSeason.seasonNumber else { continue }
                let eps = (try? await ctx.jellyfin.episodes(inSeason: firstSeason.id, ofSeries: show.id)) ?? []
                if let ep = eps.first(where: { ($0.episodeNumber ?? 0) > 0 && isDistinctEpisodeTitle($0.title) }),
                   let epNum = ep.episodeNumber {
                    namedOwnedCandidate = (show.title, sNum, epNum, ep.title)
                    break
                }
            }
        }
        let secondEpisode = ownedSeasonEpisodes.first { $0.episodeNumber == 2 }

        var queries: [(label: String, query: String, season: Int?, episode: Int?, titleFragment: String?, expectOwned: Bool)] = [
            ("owned-s1e1", "\(ownedShow.item.title) season \(ownedSeasonNumber) episode 1",
             ownedSeasonNumber, 1, nil, ownedSeasonEpisodes.contains { $0.episodeNumber == 1 }),
            ("owned-last-episode", "the last episode of \(ownedShow.item.title)",
             nil, nil, nil, false),
            ("catalog-s2e6-discovery", "s2e6 star trek discovery",
             2, 6, "Thunder", false),
            ("catalog-ozymandias-bb", "the ozymandias episode of breaking bad",
             5, 14, "Ozymandias", false)
        ]
        if secondEpisode != nil {
            queries.append(("owned-short-code", "s\(ownedSeasonNumber)e2 \(ownedShow.item.title)",
                            ownedSeasonNumber, 2, nil, true))
        }
        if let named = namedOwnedCandidate {
            queries.append(("owned-named-episode", "the episode of \(named.showTitle) called \(named.title)",
                            named.season, named.episode, named.title, true))
        }
        if queries.count < 6 {
            queries.append(("catalog-bb-fly", "breaking bad season 3 episode 10", 3, 10, "Fly", false))
        }
        if queries.count < 6 {
            queries.append(("catalog-office-dundies", "the office season 2 episode 1", 2, 1, "Dundies", false))
        }
        XCTAssertGreaterThanOrEqual(queries.count, 6, "Array 3 must run at least 6 live episode queries")

        let model = SearchViewModel(
            accounts: [ctx.account],
            limit: 20,
            debounceMilliseconds: 0,
            identitySources: ctx.index.identitySourcesProvider,
            catalog: ctx.catalog
        )

        for entry in queries {
            if await ctx.pacer.wasRefused { return XCTFail("TMDb rate limit/allowance reached before \"\(entry.label)\"") }
            XCTAssertNotNil(MediaSearchEpisodePhrase(entry.query),
                            "Array3[\(entry.label)]: phrase failed to parse")
            model.query = entry.query
            await model.search()
            let answer = try XCTUnwrap(model.episodes, "Array3[\(entry.label)]: expected EpisodeSearchAnswer")
            let requested = try XCTUnwrap(answer.requested, "Array3[\(entry.label)]: expected requested episode")
            if let expectedSeason = entry.season {
                XCTAssertEqual(requested.seasonNumber, expectedSeason, "Array3[\(entry.label)]: wrong season")
            }
            if let expectedEpisode = entry.episode {
                XCTAssertEqual(requested.episodeNumber, expectedEpisode, "Array3[\(entry.label)]: wrong episode")
            }
            if let fragment = entry.titleFragment {
                XCTAssertTrue(requested.title.localizedCaseInsensitiveContains(fragment),
                              "Array3[\(entry.label)]: title \"\(requested.title)\" missing \"\(fragment)\"")
            }
            if entry.expectOwned {
                XCTAssertTrue(requested.locallyValidatedPlayableSource,
                              "Array3[\(entry.label)]: owned Jellyfin episode must carry locallyValidatedPlayableSource == true")
                XCTAssertEqual(requested.sourceAccountID, ctx.account.account.id,
                               "Array3[\(entry.label)]: owned episode must keep live Jellyfin account identity")
            }
            print("LIVE-ATV A3 [\(entry.label)] -> \(answer.show.title) S\(requested.seasonNumber ?? 0)E\(requested.episodeNumber ?? 0) \"\(requested.title)\" owned=\(requested.locallyValidatedPlayableSource)")
        }
        print("LIVE-ATV A3 tmdbRequests=\(await ctx.pacer.count)")
    }

    // MARK: - Array 4: Live missing seasons reconciliation (Jellyfin + TMDb + Seerr)

    func testArray4_LiveMissingSeasonsAgainstATVJellyfinAndSeerr() async throws {
        let env = try Self.loadEnvironment()
        let ctx = try await Self.makeContext(env: env)
        let sample = try await Self.sampleHousehold(ctx: ctx)
        guard !sample.series.isEmpty else {
            throw XCTSkip("No TV series found in live Jellyfin library.")
        }

        // Iterate household series (preferring multi-season ones) until up to 4 TMDb-resolved shows are collected.
        let candidates = (sample.multiSeasonSeries + sample.series
            .filter { item in !sample.multiSeasonSeries.contains(where: { $0.item.id == item.id }) }
            .map { ($0, Set<Int>()) })
            .filter { !$0.0.title.contains("\"") && !$0.0.title.contains("\u{201C}") }
        let unownedTitle = "Severance"
        let unownedAlreadyOwned = sample.series.contains { $0.title.caseInsensitiveCompare(unownedTitle) == .orderedSame }

        struct ReconciledShow {
            let label: String
            let title: String
            let query: String
            let ownedSeasons: Set<Int>
            let airedSeasons: Set<Int>
            let missingSeasons: Set<Int>
            let seerrRequestableSeasons: Set<Int>?
        }

        var reports: [ReconciledShow] = []
        let today = Date()

        for (index, candidate) in candidates.enumerated() {
            if reports.count >= 4 { break }
            if await ctx.pacer.wasRefused { return XCTFail("TMDb rate limit/allowance reached during Array 4") }
            var ownedSeasons = candidate.ownedSeasons
            if ownedSeasons.isEmpty {
                ownedSeasons = await Self.nonEmptyOwnedSeasons(of: candidate.item.id, jellyfin: ctx.jellyfin)
            }
            let reference: MediaSearchShow.Reference = candidate.item.providerID(.tmdb).flatMap(Int.init)
                .map(MediaSearchShow.Reference.tmdbID) ?? .name(candidate.item.title)
            guard let tmdbShow = try await ctx.tmdb.show(reference, wanting: .latest, language: "en") else { continue }
            let airedSeasons = Set(tmdbShow.seasons.compactMap { season -> Int? in
                guard season.number > 0 else { return nil }
                if let airDate = season.airDate, airDate > today { return nil }
                return season.number
            })
            let missing = airedSeasons.subtracting(ownedSeasons)
            var seerrRequestable: Set<Int>?
            if let seer = ctx.seer {
                if let availability = await seer.requestAvailability(for: tmdbShow.item) {
                    let reconciled = availability.markingAvailable(Array(ownedSeasons))
                    seerrRequestable = Set(reconciled.requestableMissingSeasonNumbers)
                }
            }
            let query = "which seasons of \(candidate.item.title) are we missing"
            reports.append(.init(
                label: "household-\(index + 1)",
                title: candidate.item.title,
                query: query,
                ownedSeasons: ownedSeasons,
                airedSeasons: airedSeasons,
                missingSeasons: missing,
                seerrRequestableSeasons: seerrRequestable
            ))
        }

        // Also reconcile an unowned (or separate) multi-season catalog show.
        if let catalogShow = try await ctx.tmdb.show(.name(unownedAlreadyOwned ? "Better Call Saul" : unownedTitle),
                                                     wanting: .latest, language: "en") {
            let isOwned = sample.series.contains { $0.providerID(.tmdb) == String(catalogShow.tmdbID) }
            let ownedSet: Set<Int>
            if isOwned, let match = sample.series.first(where: { $0.providerID(.tmdb) == String(catalogShow.tmdbID) }) {
                ownedSet = await Self.nonEmptyOwnedSeasons(of: match.id, jellyfin: ctx.jellyfin)
            } else {
                ownedSet = []
            }
            let airedSeasons = Set(catalogShow.seasons.compactMap { season -> Int? in
                guard season.number > 0 else { return nil }
                if let airDate = season.airDate, airDate > today { return nil }
                return season.number
            })
            let seerrRequestable = await ctx.seer?.requestAvailability(for: catalogShow.item)
                .map { Set($0.markingAvailable(Array(ownedSet)).requestableMissingSeasonNumbers) }
            reports.append(.init(
                label: isOwned ? "catalog-owned-check" : "catalog-unowned",
                title: catalogShow.item.title,
                query: "which seasons of \(catalogShow.item.title) are we missing",
                ownedSeasons: ownedSet,
                airedSeasons: airedSeasons,
                missingSeasons: airedSeasons.subtracting(ownedSet),
                seerrRequestableSeasons: seerrRequestable
            ))
        }

        XCTAssertGreaterThanOrEqual(reports.count, min(5, max(1, sample.series.count)), "Array 4 must verify available live shows")

        let seerAvailability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? = ctx.seer.map { seer in
            { await seer.requestAvailability(for: $0) }
        }
        let missingSearch = MissingSeasonsSearch(
            accounts: [ctx.account],
            catalog: ctx.catalog,
            scope: ctx.scope,
            requestAvailability: seerAvailability,
            isCurrent: { true }
        )

        for report in reports {
            if await ctx.pacer.wasRefused { return XCTFail("TMDb rate limit/allowance reached during Array 4") }
            XCTAssertFalse(report.airedSeasons.isEmpty, "Array4[\(report.label)]: TMDb returned no aired seasons")
            // Reconciliation invariant: missing and owned must be disjoint and union back to aired+extra owned.
            XCTAssertTrue(report.missingSeasons.isDisjoint(with: report.ownedSeasons),
                          "Array4[\(report.label)]: owned and missing seasons must be disjoint")
            if let requestable = report.seerrRequestableSeasons {
                XCTAssertTrue(requestable.isDisjoint(with: report.ownedSeasons),
                              "Array4[\(report.label)]: Seerr requestable seasons must exclude already-owned Jellyfin seasons")
            }
            let phrase = try XCTUnwrap(
                MediaSearchMissingSeasonsPhrase("which seasons of \(report.title) are we missing"),
                "Array4[\(report.label)]: phrase failed to parse"
            )
            let rawAnswer = try await missingSearch.answer(phrase)
            let answer = try XCTUnwrap(
                rawAnswer,
                "Array4[\(report.label)]: MissingSeasonsSearch returned nil"
            )
            let answerMissingOrPartial = Set(answer.seasons.filter(\.isMissingOrPartial).map(\.number))
            let answerFullOwned = Set(answer.seasons.compactMap { entry -> Int? in
                if case .owned = entry.status { return entry.number }
                return nil
            })
            let answerRequestable = Set(answer.requestableSeasonNumbers)

            for number in report.missingSeasons {
                if let entry = answer.seasons.first(where: { $0.number == number }), entry.status == .unaired {
                    continue
                }
                XCTAssertTrue(answerMissingOrPartial.contains(number),
                              "Array4[\(report.label)]: missing season \(number) absent from answer missing/partial \(answerMissingOrPartial.sorted())")
            }
            XCTAssertTrue(
                answerMissingOrPartial.subtracting(report.missingSeasons).isSubset(of: report.ownedSeasons),
                "Array4[\(report.label)]: unexpected missing/partial seasons \(answerMissingOrPartial.subtracting(report.missingSeasons).sorted())"
            )
            for ownedSeason in report.ownedSeasons {
                guard let entry = answer.seasons.first(where: { $0.number == ownedSeason }) else { continue }
                switch entry.status {
                case .owned, .partial: break
                case .missing, .unaired:
                    XCTFail("Array4[\(report.label)]: owned season \(ownedSeason) reported as \(entry.status)")
                }
            }
            XCTAssertTrue(answerRequestable.isDisjoint(with: answerFullOwned),
                          "Array4[\(report.label)]: requestable seasons must exclude fully owned seasons")
            print("LIVE-ATV A4 [\(report.label)] \"\(report.title)\" owned=\(report.ownedSeasons.sorted()) aired=\(report.airedSeasons.sorted()) missing=\(report.missingSeasons.sorted()) answerMissingOrPartial=\(answerMissingOrPartial.sorted()) seerrMissing=\(report.seerrRequestableSeasons.map { $0.sorted().description } ?? "n/a") requestable=\(answerRequestable.sorted())")
        }
        print("LIVE-ATV A4 tmdbRequests=\(await ctx.pacer.count)")
    }

    // MARK: - Array 5: Describe-an-episode clues against ATV shows (+ optional live AI)

    func testArray5_LiveDescribeAnEpisodeAgainstATVShows() async throws {
        let env = try Self.loadEnvironment()
        let ctx = try await Self.makeContext(env: env)
        let sample = try await Self.sampleHousehold(ctx: ctx)

        struct EpisodeClue {
            let label: String
            let showTitle: String
            let clueQuery: String
            let expectedSeason: Int
            let expectedEpisode: Int
            let expectedTitle: String
            let tmdbID: Int?
        }

        var clues: [EpisodeClue] = [
            .init(label: "discovery-saru-home",
                  showTitle: "Star Trek: Discovery",
                  clueQuery: "the star trek discovery episode where saru goes back to his home planet",
                  expectedSeason: 2, expectedEpisode: 6, expectedTitle: "The Sound of Thunder", tmdbID: 67198),
            .init(label: "breaking-bad-fly",
                  showTitle: "Breaking Bad",
                  clueQuery: "the breaking bad episode where walter chases a fly in the lab",
                  expectedSeason: 3, expectedEpisode: 10, expectedTitle: "Fly", tmdbID: 1396),
            .init(label: "the-office-fire-drill",
                  showTitle: "The Office",
                  clueQuery: "the office episode where dwight starts a fire drill",
                  expectedSeason: 5, expectedEpisode: 13, expectedTitle: "Stress Relief", tmdbID: 2316)
        ]

        // Derive real plot-clue cases from owned household Jellyfin TV episodes (1...8 seasons)
        // so fetching `.all` stays well within the 160-request TMDb pacer allowance.
        for show in sample.series where !show.title.contains("\"") && !show.title.contains("\u{201C}") {
            if clues.count >= 5 { break }
            let children = try await ctx.jellyfin.children(of: show.id)
            let numberedSeasons = children.filter { $0.kind == .season && ($0.seasonNumber ?? 0) > 0 }
            guard (1...8).contains(numberedSeasons.count),
                  let seasonNode = numberedSeasons.first,
                  let seasonNumber = seasonNode.seasonNumber else { continue }
            let episodes = try await ctx.jellyfin.episodes(inSeason: seasonNode.id, ofSeries: show.id)
            guard let richEpisode = episodes.first(where: {
                ($0.episodeNumber ?? 0) > 0 && ($0.overview?.count ?? 0) >= 60
            }), let episodeNumber = richEpisode.episodeNumber, let overview = richEpisode.overview else { continue }
            let snippet = (overview.split(separator: ".").first.map(String.init) ?? overview)
                .replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "\u{201C}", with: "")
                .replacingOccurrences(of: "\u{201D}", with: "")
            let trimmed = String(snippet.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            clues.append(.init(
                label: "household-owned-\(clues.count + 1)",
                showTitle: show.title,
                clueQuery: "the \(show.title) episode where \(trimmed)",
                expectedSeason: seasonNumber,
                expectedEpisode: episodeNumber,
                expectedTitle: richEpisode.title,
                tmdbID: show.providerID(.tmdb).flatMap(Int.init)
            ))
        }
        XCTAssertGreaterThanOrEqual(clues.count, 5, "Array 5 must test at least 5 live episode clues")

        let liveAIAnswer: EpisodeDescriptionSearch.Answer?
        if let ai = ctx.aiEndpoint {
            let client = OpenAIChatClient()
            liveAIAnswer = { messages in
                do {
                    return try await client.answer(messages, from: ai)
                } catch {
                    throw SanitizedLiveError(stage: "AI answer", wrapping: error)
                }
            }
        } else {
            liveAIAnswer = nil
        }
        let descriptionSearch = EpisodeDescriptionSearch(
            accounts: [ctx.account],
            catalog: ctx.catalog,
            scope: ctx.scope,
            answer: liveAIAnswer,
            isCurrent: { true }
        )

        // Verify live TMDb episode rosters carry the ground-truth episodes and overviews for every clue,
        // and run EpisodeDescriptionSearch end-to-end.
        for clue in clues {
            if await ctx.pacer.wasRefused { return XCTFail("TMDb rate limit/allowance reached before \"\(clue.label)\"") }
            let ref: MediaSearchShow.Reference = clue.tmdbID.map(MediaSearchShow.Reference.tmdbID) ?? .name(clue.showTitle)
            let show = try await ctx.tmdb.show(ref, wanting: .season(clue.expectedSeason), language: "en")
            let loadedShow = try XCTUnwrap(show, "Array5[\(clue.label)]: show not found in TMDb")
            let episode = loadedShow.episodes[clue.expectedSeason]?.first { $0.episodeNumber == clue.expectedEpisode }
            let matched = try XCTUnwrap(episode, "Array5[\(clue.label)]: expected S\(clue.expectedSeason)E\(clue.expectedEpisode)")
            XCTAssertTrue(matched.title.localizedCaseInsensitiveContains(clue.expectedTitle)
                          || clue.expectedTitle.localizedCaseInsensitiveContains(matched.title),
                          "Array5[\(clue.label)]: expected \"\(clue.expectedTitle)\", got \"\(matched.title)\"")
            XCTAssertFalse((matched.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "Array5[\(clue.label)]: episode overview must be present for description matching")

            let phrase = try XCTUnwrap(
                MediaSearchEpisodeDescriptionPhrase(clue.clueQuery),
                "Array5[\(clue.label)]: phrase failed to parse"
            )
            let rawAnswer = try await descriptionSearch.search(phrase)
            let answer = try XCTUnwrap(
                rawAnswer,
                "Array5[\(clue.label)]: EpisodeDescriptionSearch returned nil"
            )
            let topMatches = Array(answer.matches.prefix(3))
            let expectedMatch = topMatches.first {
                $0.seasonNumber == clue.expectedSeason && $0.episodeNumber == clue.expectedEpisode
            }
            XCTAssertNotNil(
                expectedMatch,
                "Array5[\(clue.label)]: expected S\(clue.expectedSeason)E\(clue.expectedEpisode) in top 3 matches, got \(topMatches.map { "S\($0.seasonNumber ?? 0)E\($0.episodeNumber ?? 0) \($0.title)" })"
            )
            if clue.label.hasPrefix("household-owned-"), let expectedMatch {
                XCTAssertTrue(
                    expectedMatch.locallyValidatedPlayableSource,
                    "Array5[\(clue.label)]: household-owned match must carry locallyValidatedPlayableSource == true"
                )
            }
            print("LIVE-ATV A5 [\(clue.label)] verified \(loadedShow.item.title) S\(clue.expectedSeason)E\(clue.expectedEpisode) \"\(matched.title)\" matches=\(topMatches.count) usedAI=\(answer.usedAI) owned=\(expectedMatch?.locallyValidatedPlayableSource ?? false)")
        }

        // Optional live AI endpoint verification when PLOZZ_LIVE_AI_URL + PLOZZ_LIVE_AI_MODEL are configured.
        if let ai = ctx.aiEndpoint {
            let client = OpenAIChatClient()
            let sampleClue = clues[1] // Breaking Bad fly episode
            let reply: String
            do {
                reply = try await client.answer([
                    .init(.system, "Reply with ONLY a JSON object {\"season\": number, \"episode\": number} identifying the TV episode described by the user."),
                    .init(.user, sampleClue.clueQuery)
                ], from: ai)
            } catch {
                throw SanitizedLiveError(stage: "Live AI check", wrapping: error)
            }
            XCTAssertTrue(reply.contains("\(sampleClue.expectedSeason)") && reply.contains("\(sampleClue.expectedEpisode)"),
                          "Array5[live-ai]: AI reply did not identify S\(sampleClue.expectedSeason)E\(sampleClue.expectedEpisode)")
            print("LIVE-ATV A5 [live-ai] verified response matched target episode")
        } else {
            print("LIVE-ATV A5 [live-ai] skipped (PLOZZ_LIVE_AI_URL / PLOZZ_LIVE_AI_MODEL not set)")
        }
        print("LIVE-ATV A5 tmdbRequests=\(await ctx.pacer.count)")
    }

    // MARK: - Array 6: Siri "Play [title] on Plozz" opens Top Hits for confirmation

    func testArray6_LiveSiriPlayOnPlozzOpensTopHitsForConfirmation() async throws {
        let env = try Self.loadEnvironment()
        let ctx = try await Self.makeContext(env: env)
        let sample = try await Self.sampleHousehold(ctx: ctx)

        let movie = try XCTUnwrap(sample.movies.first(where: { !$0.title.isEmpty && $0.title.count >= 3 }),
                                  "Household Jellyfin library must contain at least one movie")
        let show = try XCTUnwrap(sample.series.first(where: { !$0.title.isEmpty && $0.title.count >= 3 }),
                                 "Household Jellyfin library must contain at least one series")

        let prefixMovie = sample.movies.first { item in
            let words = item.title.split(whereSeparator: \.isWhitespace)
            return words.count >= 2 && words.first.map { $0.count >= 3 } == true
        } ?? movie
        let prefixTerm: String = {
            if let colon = prefixMovie.title.firstIndex(of: ":") {
                let stem = String(prefixMovie.title[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
                if stem.count >= 3 { return stem }
            }
            let words = prefixMovie.title.split(whereSeparator: \.isWhitespace)
            if words.count >= 2 { return words.dropLast().joined(separator: " ") }
            return String(prefixMovie.title.prefix(max(3, prefixMovie.title.count - 1)))
        }()

        let siri = SiriVideoCatalog()
        let source = LiveSiriSource(session: .init(
            profile: "live-atv-profile",
            authorization: "live-atv-auth",
            accounts: [ctx.account],
            disabledLibraries: [],
            index: ctx.index,
            searchCatalog: ctx.catalog
        ))
        siri.source = source
        defer { withExtendedLifetime(source) { siri.source = nil } }

        let searchModel = SearchViewModel(
            accounts: [ctx.account],
            limit: 20,
            debounceMilliseconds: 0,
            identitySources: ctx.index.identitySourcesProvider,
            seerSearch: ctx.seer.map { seer in { try await seer.searchWithPeople($0) } },
            seerRequestAvailability: ctx.seer.map { seer in { await seer.requestAvailability(for: $0) } },
            catalog: ctx.catalog
        )

        enum ConfirmationExpectation {
            case ownedTitle(title: String, kind: MediaItemKind)
            case filteredOwned(genreHint: String?, require4K: Bool)
        }

        let cases: [(label: String, siriQuery: String, playTerm: String, requireSchemaHit: Bool, expectation: ConfirmationExpectation)] = [
            ("exact-movie", movie.title, movie.title, true, .ownedTitle(title: movie.title, kind: .movie)),
            ("play-command-movie", "play \(movie.title)", "Plozz \(movie.title)", true, .ownedTitle(title: movie.title, kind: .movie)),
            ("exact-show", show.title, show.title, true, .ownedTitle(title: show.title, kind: .series)),
            ("prefix-title", prefixTerm, "Plozz for \(prefixTerm)", false, .ownedTitle(title: prefixMovie.title, kind: .movie)),
            ("comedies", "comedies", "comedies", true, .filteredOwned(genreHint: "Comedy", require4K: false)),
            ("4k-movies", "4k movies", "4k movies", !sample.fourKMovies.isEmpty, .filteredOwned(genreHint: nil, require4K: true))
        ]
        XCTAssertGreaterThanOrEqual(cases.count, 6, "Array 6 must test at least 6 realistic Siri play queries")

        let owned4KIDs = Set(sample.fourKMovies.map(\.id))

        for testCase in cases {
            if await ctx.pacer.wasRefused { return XCTFail("TMDb rate limit/allowance reached before \"\(testCase.label)\"") }

            // 1. 27.3 schema flow: find -> searchQueryForPlayConfirmation (never VideoActionInbox .play)
            let found = try await siri.find(testCase.siriQuery, limit: 12)
            var schemaTopHitsCount = 0
            if testCase.requireSchemaHit {
                let first = try XCTUnwrap(found.first, "Array6[\(testCase.label)]: expected Siri match for confirmation flow")
                let confirmQuery = try await siri.searchQueryForPlayConfirmation(id: first.id, kind: first.item.kind)
                XCTAssertFalse(confirmQuery.isEmpty, "Array6[\(testCase.label)]: confirmation query must not be empty")
                XCTAssertNil(VideoActionInbox.shared.pendingID, "Array6[\(testCase.label)]: confirmation flow must never enqueue .play")

                searchModel.query = confirmQuery
                await searchModel.search()
                let sections = try XCTUnwrap(searchModel.state.value, "Array6[\(testCase.label)]: confirmation Search must load Top Hits")
                let topHits = SearchSection.results(in: sections, scope: .topResults)
                schemaTopHitsCount = topHits.count
                XCTAssertFalse(topHits.isEmpty, "Array6[\(testCase.label)]: confirmation Search Top Hits must be non-empty")

                switch testCase.expectation {
                case let .ownedTitle(expectedTitle, expectedKind):
                    XCTAssertTrue(
                        topHits.contains {
                            $0.locallyValidatedPlayableSource
                                && $0.kind == expectedKind
                                && $0.title.caseInsensitiveCompare(expectedTitle) == .orderedSame
                        },
                        "Array6[\(testCase.label)]: Top Hits missing owned \(expectedKind.rawValue) \"\(expectedTitle)\""
                    )
                case let .filteredOwned(genreHint, require4K):
                    XCTAssertEqual(confirmQuery.lowercased(), testCase.siriQuery.lowercased(),
                                   "Array6[\(testCase.label)]: natural-language confirmation must keep the full request phrase")
                    let ownedHits = topHits.filter(\.locallyValidatedPlayableSource)
                    XCTAssertFalse(ownedHits.isEmpty, "Array6[\(testCase.label)]: Top Hits must include owned matches")
                    if require4K && !owned4KIDs.isEmpty {
                        XCTAssertTrue(ownedHits.allSatisfy { owned4KIDs.contains($0.id) },
                                      "Array6[\(testCase.label)]: 4K confirmation Top Hits must stay within live 4K set")
                    }
                    if let genreHint {
                        let labeled = ownedHits.filter { !$0.genres.isEmpty }
                        if !labeled.isEmpty {
                            XCTAssertTrue(labeled.allSatisfy { item in
                                item.genres.contains { $0.localizedCaseInsensitiveContains(genreHint) }
                            }, "Array6[\(testCase.label)]: Top Hits genre mismatch for \(genreHint)")
                        }
                    }
                }
            }

            // 2. PlayVideoIntent term-to-Search flow: clean spoken term -> Search Top Hits (never .play)
            let cleanedTerm = SiriVideoCatalog.searchTermForSpokenPlay(testCase.playTerm)
            XCTAssertFalse(cleanedTerm.isEmpty, "Array6[\(testCase.label)]: cleaned play term must not be empty")
            XCTAssertNil(VideoActionInbox.shared.pendingID, "Array6[\(testCase.label)]: term flow must never enqueue .play")

            searchModel.query = cleanedTerm
            await searchModel.search()
            let termSections = try XCTUnwrap(searchModel.state.value, "Array6[\(testCase.label)]: term Search must load Top Hits")
            let termTopHits = SearchSection.results(in: termSections, scope: .topResults)
            if case .ownedTitle(let expectedTitle, let expectedKind) = testCase.expectation {
                XCTAssertTrue(
                    termTopHits.contains {
                        $0.locallyValidatedPlayableSource
                            && $0.kind == expectedKind
                            && $0.title.caseInsensitiveCompare(expectedTitle) == .orderedSame
                    },
                    "Array6[\(testCase.label)]: term Top Hits missing owned \(expectedKind.rawValue) \"\(expectedTitle)\""
                )
            } else if case .filteredOwned(_, let require4K) = testCase.expectation {
                if !require4K || !sample.fourKMovies.isEmpty {
                    XCTAssertTrue(termTopHits.contains(where: \.locallyValidatedPlayableSource),
                                  "Array6[\(testCase.label)]: term Top Hits must contain an owned playable match")
                }
            }

            print("LIVE-ATV A6 [\(testCase.label)] schemaHits=\(schemaTopHitsCount) termHits=\(termTopHits.count) pendingPlay=\(VideoActionInbox.shared.pendingID != nil)")
        }
        print("LIVE-ATV A6 tmdbRequests=\(await ctx.pacer.count)")
    }

    // MARK: - Array 7: Filtered search latency & HTTP request budget (warm vs cold index)

    func testArray7_LiveActorSearchLatencyAndRequestBudget() async throws {
        let env = try Self.loadEnvironment()
        let device = JellyfinDeviceProfile(deviceID: "plozz-live-atv-search-runner")
        let bootstrapClient = JellyfinClient(baseURL: env.jellyfinURL, deviceProfile: device, providerKind: .jellyfin)
        let serverInfo = try await bootstrapClient.publicSystemInfo()
        let auth = try await bootstrapClient.authenticate(username: env.jellyfinUser, password: env.jellyfinPassword)
        let sanitizedServer = MediaServer(
            id: auth.serverID ?? serverInfo.id,
            name: "Live Jellyfin",
            baseURL: env.jellyfinURL,
            provider: .jellyfin,
            version: serverInfo.version
        )
        let session = UserSession(
            server: sanitizedServer,
            userID: auth.userID,
            userName: auth.userName,
            deviceID: device.deviceID,
            accessToken: auth.token
        )
        let account = Account(id: "live-atv-jellyfin", from: session)
        let jfCounter = CountingJellyfinHTTP(inner: URLSessionHTTPClient())
        let jellyfin = JellyfinProvider(session: session, accountID: account.id, http: jfCounter)
        let resolved = ResolvedAccount(account: account, provider: jellyfin)

        let seer: SeerService? = if let seerrURL = env.seerrURL, let seerrKey = env.seerrKey {
            SeerService(connectionStore: InMemorySeerConnectionStore(
                connection: SeerConnection(baseURL: seerrURL, apiKey: seerrKey)
            ))
        } else {
            nil
        }

        let pacer = PacedTMDbRequests()
        let http = MetadataDiscoveryHTTPClient(send: { try await pacer.send($0) })
        let visibility = HomeLibraryVisibility()

        // Warm a real IdentityIndexModel against the household Jellyfin server once.
        let warmIndex = IdentityIndexModel(
            activeAccounts: { [resolved] },
            namespace: { nil },
            onPublish: {},
            persistenceStore: InMemoryIdentityIndexStore()
        )
        let warmStart = ContinuousClock.now
        warmIndex.warmIdentityIndex(force: true)
        let warmDeadline = ContinuousClock.now + .seconds(45)
        while !warmIndex.identitySnapshot.indexedAccountIDs.contains(account.id), ContinuousClock.now < warmDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        // Allow any trailing library chunk publish to settle.
        try await Task.sleep(for: .milliseconds(500))
        let warmElapsed = Self.milliseconds(since: warmStart)
        let warmIdentities = warmIndex.identitySnapshot.identityCount
        print("LIVE-ATV A7 warmIndex identities=\(warmIdentities) accounts=\(warmIndex.identitySnapshot.indexedAccountIDs.count) warm_ms=\(warmElapsed)")
        XCTAssertTrue(warmIndex.identitySnapshot.indexedAccountIDs.contains(account.id),
                      "Warm IdentityIndex should contain the live Jellyfin account")

        let coldIndex = IdentityIndexModel(
            activeAccounts: { [resolved] },
            namespace: { nil },
            onPublish: {},
            persistenceStore: InMemoryIdentityIndexStore()
        )

        let queries = [
            "movies starring william shatner",
            "movies starring tom hanks",
            "comedies",
            "movies like Snatch"
        ]

        for (mode, indexModel) in [("warm", warmIndex), ("cold", coldIndex)] {
            let catalog = DiscoverRuntime.makeSearchCatalog(
                accounts: [resolved],
                identitySources: indexModel.identitySourcesProvider,
                indexedAccountIDs: indexModel.indexedAccountIDsProvider,
                visibility: visibility,
                includesDiscovery: true,
                language: "en",
                pendingWatchMutations: { [] },
                configurationLoader: { MetadataProviderConfig(tmdb: .directToken(env.tmdbToken)) },
                http: http,
                isCurrent: { true }
            )
            let seerrCounter = SimpleCallCounter()
            let seerSearch: (@Sendable (String) async throws -> MediaSearchPage)? = seer.map { service in
                { query in
                    await seerrCounter.increment()
                    return try await service.searchWithPeople(query)
                }
            }
            let vm = SearchViewModel(
                accounts: [resolved],
                debounceMilliseconds: 0,
                identitySources: indexModel.identitySourcesProvider,
                titleIndex: indexModel.identitySnapshotStore,
                seerSearch: seerSearch,
                catalog: catalog
            )

            for query in queries {
                if await pacer.wasRefused { return XCTFail("TMDb rate limit reached before \(mode)/\(query)") }
                await jfCounter.reset()
                await seerrCounter.reset()
                let tmdbBefore = await pacer.count

                let start = ContinuousClock.now
                vm.query = query
                await vm.search()
                let elapsedMs = Self.milliseconds(since: start)

                let jf = await jfCounter.snapshot()
                let seerrCalls = await seerrCounter.value
                let tmdbCalls = (await pacer.count) - tmdbBefore
                let sections = vm.state.value ?? []
                let top = SearchSection.results(in: sections, scope: .topResults)
                let ownedCount = top.filter(\.locallyValidatedPlayableSource).count
                let outsideCount = top.filter { !$0.locallyValidatedPlayableSource }.count

                print(
                    "LIVE-ATV A7 [\(mode)] [\(query)] elapsed_ms=\(elapsedMs) "
                    + "jf_total=\(jf.total) jf_searchTerm=\(jf.searchTerm) jf_personFilter=\(jf.personFilter) "
                    + "jf_ids=\(jf.ids) jf_persons=\(jf.persons) jf_studios=\(jf.studios) jf_views=\(jf.views) "
                    + "jf_other=\(jf.other) seerr=\(seerrCalls) tmdb=\(tmdbCalls) "
                    + "owned=\(ownedCount) outside=\(outsideCount)"
                )
                XCTAssertFalse(top.isEmpty, "A7[\(mode)/\(query)]: expected non-empty results")
                if query == "movies starring william shatner" {
                    XCTAssertEqual(vm.interpretation?.filters.people.first?.name, "William Shatner")
                    XCTAssertEqual(vm.interpretation?.filters.people.first?.role, .cast)
                }
            }
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let d = start.duration(to: .now)
        return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    }

    // MARK: - Setup & household discovery (strictly read-only)

    private static func loadEnvironment() throws -> LiveEnvironment {
        let env = ProcessInfo.processInfo.environment
        guard env["PLOZZ_LIVE_ATV_SEARCH"] == "1" else {
            throw XCTSkip("Live ATV search tests skipped. Run tools/live-atv-search-tests.sh.")
        }
        guard let jfURLString = env["PLOZZ_LIVE_JELLYFIN_URL"], let jfURL = URL(string: jfURLString),
              let jfUser = env["PLOZZ_LIVE_JELLYFIN_USER"], !jfUser.isEmpty,
              let jfPassword = env["PLOZZ_LIVE_JELLYFIN_PASSWORD"], !jfPassword.isEmpty,
              let tmdbToken = env["PLOZZ_LIVE_TMDB_TOKEN"], !tmdbToken.isEmpty else {
            throw XCTSkip("Missing live Jellyfin or TMDb environment variables. Run tools/live-atv-search-tests.sh.")
        }
        let seerrURL = env["PLOZZ_LIVE_SEERR_URL"].flatMap(URL.init(string:))
        let seerrKey = env["PLOZZ_LIVE_SEERR_KEY"].flatMap { $0.isEmpty ? nil : $0 }
        let aiURL = env["PLOZZ_LIVE_AI_URL"].flatMap(AIEndpoint.baseURL(from:))
        let aiKey = env["PLOZZ_LIVE_AI_KEY"].flatMap { $0.isEmpty ? nil : $0 }
        let aiModel = env["PLOZZ_LIVE_AI_MODEL"].flatMap { $0.isEmpty ? nil : $0 }
        return LiveEnvironment(
            jellyfinURL: jfURL, jellyfinUser: jfUser, jellyfinPassword: jfPassword,
            tmdbToken: tmdbToken,
            seerrURL: seerrURL, seerrKey: seerrKey,
            aiURL: aiURL, aiKey: aiKey, aiModel: aiModel
        )
    }

    private static func makeContext(env: LiveEnvironment) async throws -> LiveContext {
        let device = JellyfinDeviceProfile(deviceID: "plozz-live-atv-search-runner")
        let bootstrapClient = JellyfinClient(baseURL: env.jellyfinURL, deviceProfile: device, providerKind: .jellyfin)
        let serverInfo: MediaServer
        let auth: (token: String, userID: String, userName: String, serverID: String?)
        do {
            serverInfo = try await bootstrapClient.publicSystemInfo()
            auth = try await bootstrapClient.authenticate(username: env.jellyfinUser, password: env.jellyfinPassword)
        } catch {
            throw SanitizedLiveError(stage: "Jellyfin auth", wrapping: error)
        }
        // Use a static display name so household server identity is never printed in logs or assertions.
        let sanitizedServer = MediaServer(
            id: auth.serverID ?? serverInfo.id,
            name: "Live Jellyfin",
            baseURL: env.jellyfinURL,
            provider: .jellyfin,
            version: serverInfo.version
        )
        let session = UserSession(
            server: sanitizedServer,
            userID: auth.userID,
            userName: auth.userName,
            deviceID: device.deviceID,
            accessToken: auth.token
        )
        let account = Account(id: "live-atv-jellyfin", from: session)
        let jellyfin = JellyfinProvider(session: session, accountID: account.id)
        let resolved = ResolvedAccount(account: account, provider: jellyfin)

        let libraries: [MediaLibrary]
        do {
            libraries = try await jellyfin.libraries().filter { !$0.isMusic && !$0.isServerCollectionDirectory }
        } catch {
            throw SanitizedLiveError(stage: "Jellyfin libraries", wrapping: error)
        }
        let movieLibs = libraries.filter { $0.kind == .movie || $0.kind == .mixedLibrary || $0.kind == .folder }.map(\.id)
        let seriesLibs = libraries.filter { $0.kind == .series || $0.kind == .mixedLibrary || $0.kind == .folder }.map(\.id)

        let seer: SeerService?
        if let seerrURL = env.seerrURL, let seerrKey = env.seerrKey {
            seer = SeerService(connectionStore: InMemorySeerConnectionStore(
                connection: SeerConnection(baseURL: seerrURL, apiKey: seerrKey)
            ))
        } else {
            seer = nil
        }

        let pacer = PacedTMDbRequests()
        let http = MetadataDiscoveryHTTPClient(send: { try await pacer.send($0) })
        let tmdb = TMDbDiscoveryProvider(access: .directToken(env.tmdbToken), http: http)
        let visibility = HomeLibraryVisibility()
        let scope = LibraryMatchScope(accountIDs: [account.id], disabledKeys: [])
        let index = IdentityIndexModel(
            activeAccounts: { [resolved] },
            namespace: { nil },
            onPublish: {},
            persistenceStore: InMemoryIdentityIndexStore()
        )
        let catalog = DiscoverRuntime.makeSearchCatalog(
            accounts: [resolved],
            identitySources: index.identitySourcesProvider,
            indexedAccountIDs: index.indexedAccountIDsProvider,
            visibility: visibility,
            includesDiscovery: true,
            language: "en",
            pendingWatchMutations: { [] },
            configurationLoader: { MetadataProviderConfig(tmdb: .directToken(env.tmdbToken)) },
            http: http,
            isCurrent: { true }
        )

        let aiEndpoint: AIEndpoint?
        if let aiURL = env.aiURL, let aiModel = env.aiModel {
            aiEndpoint = AIEndpoint(baseURL: aiURL, key: env.aiKey, model: aiModel)
        } else {
            aiEndpoint = nil
        }

        return LiveContext(
            account: resolved, jellyfin: jellyfin,
            moviesLibraryIDs: movieLibs, seriesLibraryIDs: seriesLibs,
            seer: seer, tmdb: tmdb, catalog: catalog, pacer: pacer,
            scope: scope, index: index, visibility: visibility,
            aiEndpoint: aiEndpoint
        )
    }

    private static func sampleHousehold(ctx: LiveContext) async throws -> HouseholdSample {
        var movies: [MediaItem] = []
        var fourKMovies: [MediaItem] = []
        var seenMovieIDs = Set<String>()
        var seen4KIDs = Set<String>()

        for libID in ctx.moviesLibraryIDs {
            let pageItems: [MediaItem]
            do {
                pageItems = try await ctx.jellyfin.items(
                    in: libID, kind: .movie, page: PageRequest(startIndex: 0, limit: 150)
                ).items
            } catch {
                throw SanitizedLiveError(stage: "Jellyfin movie sample", wrapping: error)
            }
            for item in pageItems where item.kind == .movie && seenMovieIDs.insert(item.id).inserted {
                movies.append(item)
            }
            var startIndex = 0
            let pageSize = 150
            let max4KItems = 2_000
            while fourKMovies.count < max4KItems {
                guard let page4K = try? await ctx.jellyfin.libraryItems(
                    matching: MediaSearchFilters(is4K: true), in: libID, kind: .movie,
                    page: PageRequest(startIndex: startIndex, limit: pageSize)
                ), !page4K.items.isEmpty else { break }
                for item in page4K.items where item.kind == .movie && seen4KIDs.insert(item.id).inserted {
                    fourKMovies.append(item)
                }
                if page4K.items.count < pageSize { break }
                startIndex += page4K.items.count
            }
        }

        var series: [MediaItem] = []
        var seenSeriesIDs = Set<String>()
        for libID in ctx.seriesLibraryIDs {
            let pageItems: [MediaItem]
            do {
                pageItems = try await ctx.jellyfin.items(
                    in: libID, kind: .series, page: PageRequest(startIndex: 0, limit: 60)
                ).items
            } catch {
                throw SanitizedLiveError(stage: "Jellyfin series sample", wrapping: error)
            }
            for item in pageItems where item.kind == .series && seenSeriesIDs.insert(item.id).inserted {
                series.append(item)
            }
        }

        var multiSeason: [(item: MediaItem, ownedSeasons: Set<Int>)] = []
        for show in series.prefix(12) {
            let seasons = await nonEmptyOwnedSeasons(of: show.id, jellyfin: ctx.jellyfin)
            if seasons.count >= 2 { multiSeason.append((show, seasons)) }
            if multiSeason.count >= 5 { break }
        }

        let watchedMovies = movies.filter { $0.isPlayed || $0.hasBeenPlayed }
        let unwatchedMovies = movies.filter { !$0.isPlayed && !$0.hasBeenPlayed }
        let inProgressMovies = movies.filter { ($0.resumePosition ?? 0) > 0 || ($0.playedPercentage ?? 0) > 0 }
        let inProgressSeries = series.filter { ($0.resumePosition ?? 0) > 0 || ($0.playedPercentage ?? 0) > 0 }

        print("LIVE-ATV sample movies=\(movies.count) 4k=\(fourKMovies.count) watched=\(watchedMovies.count) unwatched=\(unwatchedMovies.count) inProgressMovies=\(inProgressMovies.count) series=\(series.count) multiSeason=\(multiSeason.count) inProgressSeries=\(inProgressSeries.count)")
        return HouseholdSample(
            movies: movies, fourKMovies: fourKMovies,
            watchedMovies: watchedMovies, unwatchedMovies: unwatchedMovies,
            inProgressMovies: inProgressMovies, inProgressSeries: inProgressSeries,
            series: series, multiSeasonSeries: multiSeason
        )
    }

    /// Returns season numbers (`> 0`) whose Jellyfin season folder actually contains at least one
    /// episode file (ignoring empty Sonarr-created season directories with 0 episodes).
    private static func nonEmptyOwnedSeasons(of seriesID: String, jellyfin: JellyfinProvider) async -> Set<Int> {
        guard let children = try? await jellyfin.children(of: seriesID) else { return [] }
        var result = Set<Int>()
        for child in children where child.kind == .season {
            guard let number = child.seasonNumber, number > 0 else { continue }
            if let episodes = try? await jellyfin.episodes(inSeason: child.id, ofSeries: seriesID),
               !episodes.isEmpty {
                result.insert(number)
            }
        }
        return result
    }
}

/// Serializes and paces TMDb requests so live verification stays well below rate limits
/// and stops immediately on the first HTTP 429 refusal. Never logs URLs or headers.
private actor PacedTMDbRequests {
    struct Record: Decodable, Sendable {
        let id: Int?
        let genre_ids: [Int]?
        let vote_average: Double?
    }
    private struct Page: Decodable { let results: [Record]?; let cast: [Record]? }
    private enum Refusal: Error { case allowanceSpent, rateLimited }

    private static let allowance = 160
    private static let pause = Duration.milliseconds(350)
    private(set) var count = 0
    private(set) var wasRefused = false
    private var next = ContinuousClock.now
    private var records: [String: Record] = [:]

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard !wasRefused else { throw Refusal.rateLimited }
        guard count < Self.allowance else {
            wasRefused = true
            throw Refusal.allowanceSpent
        }
        count += 1
        let turn = max(next, .now)
        next = turn + Self.pause
        try await Task.sleep(until: turn)
        guard !wasRefused else { throw Refusal.rateLimited }
        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 429 { wasRefused = true }
        let kind = request.url?.path.contains("/tv") == true ? "series" : "movie"
        if let page = try? JSONDecoder().decode(Page.self, from: data) {
            for record in (page.results ?? []) + (page.cast ?? []) {
                if let id = record.id { records["\(kind):\(id)"] = record }
            }
        }
        return (data, response)
    }

    func record(for item: MediaItem) -> Record? {
        item.providerID(.tmdb).flatMap { records["\(item.kind.rawValue):\($0)"] }
    }
}

private actor SimpleCallCounter {
    private(set) var value = 0
    func increment() { value += 1 }
    func reset() { value = 0 }
}

private actor CountingJellyfinHTTP: HTTPClient {
    struct Counts: Sendable {
        var total = 0
        var searchTerm = 0
        var personFilter = 0
        var ids = 0
        var persons = 0
        var studios = 0
        var views = 0
        var other = 0
    }

    private let inner: HTTPClient
    private var counts = Counts()

    init(inner: HTTPClient) { self.inner = inner }

    func reset() { counts = Counts() }
    func snapshot() -> Counts { counts }

    nonisolated func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        await record(endpoint)
        return try await inner.send(endpoint, baseURL: baseURL)
    }

    private func record(_ endpoint: Endpoint) {
        counts.total += 1
        let path = endpoint.path
        let names = Set(endpoint.queryItems.map(\.name))
        if path.contains("/Persons") {
            counts.persons += 1
        } else if path.contains("/Studios") {
            counts.studios += 1
        } else if path.contains("/Views") {
            counts.views += 1
        } else if names.contains("searchTerm") {
            counts.searchTerm += 1
        } else if names.contains("Person") {
            counts.personFilter += 1
        } else if names.contains("Ids") {
            counts.ids += 1
        } else {
            counts.other += 1
        }
    }
}

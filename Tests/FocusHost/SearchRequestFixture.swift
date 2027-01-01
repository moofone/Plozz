import CoreModels
import CoreUI
import FeatureHome
import FeatureSearch
import FeatureSearchCore
import MetadataKit
import SwiftUI
import UIKit

/// Plain-English search with a library of three titles and a catalog around it.
/// `PLOZZ_FIXTURE_QUERY` is the search; with `--spoken` it arrives as if said to the remote.
/// With `--ask` there is an AI service whose answers are scripted by what was asked.
/// With `--many` there are 200 results, the owned half first and the rest once
/// `PLOZZ_FIXTURE_WAVE_AFTER` posters have had focus. `--outlined` uses the Outline focus style.
///
/// Titles to compare to: "snatch" and "lock stock" have a scene where the `pool` folder beside
/// the posters has one; "heat" has none, and shows its poster.
/// "discovery" is a show of five seasons, the first two owned, whose pictures are in the
/// `episodes` folder there.
struct SearchRequestFixture: View {
    @State private var model: SearchViewModel
    @State private var submittedTerm: String?
    @State private var waves: SearchFixtureWaves
    @State private var path: [MediaItem] = []
    /// Prints `PLZPERF` lines when launched with `PLZPERF_STDOUT=1`.
    @State private var sampler = HomePerfSampler()

    init() {
        let environment = ProcessInfo.processInfo.environment
        let query = environment["PLOZZ_FIXTURE_QUERY"] ?? "movies with robert dinero"
        let art = SearchFixtureCatalog.items[0].posterURL!
        let posters = environment["PLOZZ_FIXTURE_POSTERS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let isMany = ProcessInfo.processInfo.arguments.contains("--many")
        let waves = SearchFixtureWaves(releaseAfter: environment["PLOZZ_FIXTURE_WAVE_AFTER"].flatMap(Int.init) ?? 6)
        _waves = State(initialValue: waves)
        let titles = isMany ? Self.manyTitles() : [
            ("Heat", 1995, "heat-1995"), ("Casino", 1995, "casino-1995"), ("Joker", 2019, "joker-2019"),
            ("Taxi Driver", 1976, "taxi-driver-1976"), ("Limitless", 2011, "limitless-2011"), ("Raging Bull", 1980, "raging-bull-1980"),
            ("The Intern", 2015, "the-intern-2015"), ("Cape Fear", 1991, "cape-fear-1991"), ("The Irishman", 2019, "the-irishman-2019")
        ].enumerated().map { index, title in
            MediaItem(
                id: "tmdb:\(index + 1)", title: title.0, kind: .movie, productionYear: title.1,
                posterURL: posters?.appendingPathComponent(title.2 + ".jpg") ?? art, providerIDs: ["Tmdb": String(index + 1)],
                allowsTitleBasedMetadataMatching: false,
                availability: title.0 == "Raging Bull" ? .pending : .unknown, locallyValidatedPlayableSource: false
            )
        }
        let owned: Set<String> = isMany ? Set(titles.prefix(titles.count / 2).map(\.title)) : ["Heat", "Casino", "Taxi Driver"]
        let watched: Set<String> = isMany
            ? Set(titles.enumerated().filter { $0.offset % 5 == 0 }.map(\.element.title)) : ["Casino"]
        let person = MediaSearchFilters.Person(tmdbID: 380, name: "Robert De Niro")
        let portrait = posters?.appendingPathComponent("person-robert-de-niro.jpg")
        let names = TMDbDiscoveryProvider(access: .disabled)
        let snatch = MediaSearchFilters.Title(tmdbID: 107, name: "Snatch", year: 2000, kind: .movie)
        let snatchShow = MediaSearchFilters.Title(tmdbID: 69, name: "Snatch", year: 2017, kind: .series)
        let lockStock = MediaSearchFilters.Title(
            tmdbID: 100, name: "Lock, Stock and Two Smoking Barrels", year: 1998, kind: .movie
        )
        let heat = MediaSearchFilters.Title(tmdbID: 949, name: "Heat", year: 1995, kind: .movie)
        let details = Self.details(
            [(snatch, 103, 7.8, "snatch-2000"), (snatchShow, nil, 6.6, "snatch-2017"),
             (lockStock, 105, 8.1, "lock-stock-1998"), (heat, 170, 7.9, "heat-1995")],
            scenes: [snatch.tmdbID, lockStock.tmdbID], posters: posters, fallback: art
        )
        let shows = ["Peaky Blinders", "Lock Stock", "McMafia"].enumerated().map { index, name in
            MediaItem(
                id: "tmdb:show:\(index + 1)", title: name, kind: .series, productionYear: 2013 + index, posterURL: art,
                providerIDs: ["Tmdb": String(500 + index)], allowsTitleBasedMetadataMatching: false,
                availability: .unknown, locallyValidatedPlayableSource: false
            )
        }
        let fixtureShow = Self.show(.all, posters: posters)
        let fixtureAccount = DiscoveryLibraryFixture(show: fixtureShow).account
        let model = SearchViewModel(accounts: [fixtureAccount], limit: isMany ? titles.count : 40, seerSearch: { words in
            .init(items: titles.filter { $0.title.localizedCaseInsensitiveContains(words) }, people: [])
        }, seerRequestAvailability: { item in
            guard item.providerID(.tmdb) == "67198" else { return nil }
            return MediaRequestAvailability(
                status: .partiallyAvailable,
                seasons: Self.discoverySeasonCounts.enumerated().map { offset, _ in
                    let number = offset + 1
                    let isOwned = number < 3
                    return MediaSeasonRequestState(
                        number: number,
                        title: "Season \(number)",
                        status: isOwned ? .available : .unknown,
                        isPresentInLibrary: isOwned
                    )
                }
            )
        }, seerRequestSeasons: { _, _ in
            .success(.pending)
        }, catalog: MediaSearchCatalog(
            resolve: { mentions, filters in
                var result = MediaSearchResolution(filters: filters)
                for mention in mentions {
                    if mention.role == .similar,
                       let title = ["snatch": snatch, "lock stock": lockStock, "heat": heat][mention.text.lowercased()] {
                        result.filters.similarTo = title
                        result.filters.order = .closest
                    } else if mention.text.localizedCaseInsensitiveContains("robert") {
                        result.filters.people = [person]
                        result.filters.order = .bestKnown
                        result.heard[person.name] = mention.text
                    } else if mention.text.caseInsensitiveCompare("taxi") == .orderedSame {
                        result.filters.topicKeywordIDs = [1]
                        result.topic = mention.text
                    } else { result.unresolved.append(mention.text) }
                }
                return result
            },
            discover: { filters, kind, _ in
                if filters.similarTo?.kind == .series { return .init(items: kind == .series ? shows : [], next: nil) }
                if isMany { return .init(items: kind == .movie ? await waves.results(titles) : [], next: nil) }
                return .init(items: kind != .movie ? [] : titles.filter { item in
                    var matched = item
                    matched.isPlayed = watched.contains(item.title)
                    guard filters.acceptsWatchState(matched) else { return false }
                    guard let released = filters.released, let year = item.productionYear,
                          let dates = MediaSearchFilters.years(year...year) else { return filters.released == nil }
                    return released.overlaps(dates)
                }, next: nil)
            },
            matchLibrary: { items in
                items.map { item in
                    if item.kind == .series, item.providerID(.tmdb) == "67198" {
                        return MediaItem(
                            id: "local-discovery", title: item.title, kind: .series, productionYear: item.productionYear,
                            posterURL: item.posterURL, heroBackdropURL: item.heroBackdropURL, ratings: item.ratings,
                            providerIDs: item.providerIDs, allowsTitleBasedMetadataMatching: false,
                            locallyValidatedPlayableSource: true, sourceAccountID: "home"
                        )
                    }
                    guard owned.contains(item.title) else { return item }
                    var copy = MediaItem(id: "local-\(item.title)", title: item.title, kind: item.kind, productionYear: item.productionYear,
                                         posterURL: item.posterURL, providerIDs: item.providerIDs,
                                         allowsTitleBasedMetadataMatching: false, locallyValidatedPlayableSource: true, sourceAccountID: "home")
                    copy.isPlayed = watched.contains(item.title)
                    return copy
                }
            },
            portrait: { person in person.tmdbID == 380 ? portrait : nil },
            names: { request in
                guard request.kind == .title else { return await names.names(request) }
                if request.text.isEmpty { return .init(choices: [.similar(lockStock), .similar(heat)]) }
                return .init(choices: !request.includesOnline ? [] : [.similar(snatch), .similar(snatchShow)])
            },
            title: { title in details[title.tmdbID] },
            show: { reference, wanted in
                guard case let .name(name) = reference else { return Self.show(wanted, posters: posters) }
                return name.caseInsensitiveCompare("discovery") == .orderedSame ? Self.show(wanted, posters: posters) : nil
            }
        ), assistant: {
            ProcessInfo.processInfo.arguments.contains("--ask") ? Self.assistant : nil
        })
        let isSpoken = ProcessInfo.processInfo.arguments.contains("--spoken")
        if !isSpoken { model.query = query }
        _model = State(initialValue: model)
        _submittedTerm = State(initialValue: isSpoken ? query : nil)
    }

    private static let discoverySeasonCounts = [15, 14, 13, 13, 10]
    private static let discoverySeasonYears = [2017, 2019, 2020, 2021, 2024]

    private static func show(_ wanted: MediaSearchShow.Wanted, posters: URL?) -> MediaSearchShow {
        let folder = posters?.deletingLastPathComponent().appendingPathComponent("episodes", isDirectory: true)
        let names = [6: "The Sound of Thunder", 7: "Light and Shadows", 8: "If Memory Serves", 9: "Project Daedalus", 10: "The Red Angel"]
        let overviews: [Int: String] = [
            6: "When a new signal appears over Saru's home planet Kaminar, Burnham, Saru and the crew embark on a perilous mission.",
            7: "After investigating the sphere's data, Burnham and Spock travel back to Talos IV while the crew faces a temporal anomaly.",
            8: "Spock and Burnham head to Talos IV where healing Spock requires confronting painful memories of the past.",
            9: "Discovery infiltrates Section 31 headquarters and uncovers a deadly threat linked to Control.",
            10: "Burnham learns her ties to Section 31 and the identity of the Red Angel time suit."
        ]
        let seasonNumbers: [Int] = switch wanted {
        case .all, .overall: Array(1...discoverySeasonCounts.count)
        case .latest: [discoverySeasonCounts.count]
        case let .season(number): [number]
        }
        let item = MediaItem(
            id: "tmdb:series:67198", title: "Star Trek: Discovery", kind: .series, productionYear: 2017,
            posterURL: folder?.appendingPathComponent("discovery.jpg"),
            heroBackdropURL: folder?.appendingPathComponent("discovery-back.jpg"),
            ratings: [ExternalRating(source: .tmdb, value: 6.9, scale: .outOfTen)],
            providerIDs: ["Tmdb": "67198"], allowsTitleBasedMetadataMatching: false,
            availability: .unknown, locallyValidatedPlayableSource: false
        )
        let episodes = Dictionary(uniqueKeysWithValues: seasonNumbers.map { season in
            let count = (1...discoverySeasonCounts.count).contains(season) ? discoverySeasonCounts[season - 1] : 14
            let list = (1...count).map { number in
                let picture = folder?.appendingPathComponent("discovery-\(season)x\(number).jpg")
                return MediaItem(
                    id: "tmdb:episode:\(season * 100 + number)", title: (season == 2 ? names[number] : nil) ?? "Episode \(number)",
                    kind: .episode, overview: season == 2 ? overviews[number] : "The crew of Discovery faces a new challenge.",
                    parentTitle: item.title, seasonNumber: season, episodeNumber: number,
                    releaseDate: Date(timeIntervalSince1970: 1_547_683_200 + Double(number - 1) * 604_800), runtime: 55 * 60,
                    backdropURL: picture.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? item.heroBackdropURL,
                    providerIDs: ["Tmdb": String(season * 100 + number), "SeriesTmdb": "67198"],
                    allowsTitleBasedMetadataMatching: false,
                    availability: season < 3 ? nil : .unknown, locallyValidatedPlayableSource: season < 3
                )
            }
            return (season, list)
        })
        return MediaSearchShow(
            tmdbID: 67198, item: item,
            seasons: discoverySeasonCounts.enumerated().map { offset, count in
                .init(
                    number: offset + 1,
                    episodeCount: count,
                    airDate: MediaItem.calendarDayReleaseDate(from: "\(discoverySeasonYears[offset])-01-15")
                )
            },
            episodes: episodes,
            latest: (5, 10)
        )
    }

    /// Slow enough to see it thinking; "slowly" leaves time to cancel on a busy Mac.
    private static let assistant = MediaSearchAssistant(host: "ai.example.com") { messages in
        let asked = messages.last?.content.components(separatedBy: "Viewer: ").last ?? ""
        try await Task.sleep(for: .seconds(asked.contains("slowly") ? 8 : 3))
        if asked.contains("offline") { throw URLError(.cannotConnectToHost) }
        if asked.contains("1995") { return #"{"change":{"years":[1995,1995]}}"# }
        return #"{"cannot":"No such filter."}"#
    }

    /// What TMDb would say about each title: its length in minutes and score, and a scene from
    /// those listed in `scenes`, when the fixture's pictures are there.
    private static func details(
        _ titles: [(MediaSearchFilters.Title, Int?, Double, String)], scenes: Set<Int>, posters: URL?, fallback: URL
    ) -> [Int: MediaItem] {
        func picture(_ url: URL?) -> URL? {
            url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
        let pool = posters?.deletingLastPathComponent().appendingPathComponent("pool", isDirectory: true)
        return Dictionary(uniqueKeysWithValues: titles.map { title, minutes, score, poster in
            let scene = scenes.contains(title.tmdbID)
                ? picture(pool?.appendingPathComponent("back-movie\(title.tmdbID).jpg")) : nil
            return (title.tmdbID, MediaItem(
                id: "tmdb:\(title.tmdbID)", title: title.name, kind: title.kind, productionYear: title.year,
                runtime: minutes.map { TimeInterval($0 * 60) },
                posterURL: picture(posters?.appendingPathComponent(poster + ".jpg")) ?? fallback, heroBackdropURL: scene,
                ratings: [ExternalRating(source: .tmdb, value: score, scale: .outOfTen)],
                providerIDs: ["Tmdb": String(title.tmdbID)], allowsTitleBasedMetadataMatching: false,
                availability: .unknown, locallyValidatedPlayableSource: false
            ))
        })
    }

    /// Distinct artwork for each, and every fifth of the rest already requested.
    private static func manyTitles() -> [MediaItem] {
        let directory = URL.temporaryDirectory.appending(path: "search-many-posters-2", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 600), format: format)
        return (1...200).map { number in
            let url = directory.appending(path: "\(number).jpg")
            if !FileManager.default.fileExists(atPath: url.path) {
                let data = renderer.jpegData(withCompressionQuality: 0.9) { context in
                    UIColor(hue: CGFloat(number % 29) / 29, saturation: 0.65, brightness: 0.8, alpha: 1).setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 400, height: 600))
                    UIColor.white.withAlphaComponent(0.8).setFill()
                    // Detail under the badge, so its blur can be seen.
                    for stripe in 0..<8 {
                        context.fill(CGRect(x: 250 + stripe * 20, y: 0, width: 8, height: 150))
                    }
                    ("\(number)" as NSString).draw(at: CGPoint(x: 40, y: 220), withAttributes: [
                        .font: UIFont.systemFont(ofSize: 150, weight: .heavy), .foregroundColor: UIColor.white
                    ])
                }
                do { try data.write(to: url) } catch { preconditionFailure("Fixture poster could not be written: \(error)") }
            }
            return MediaItem(
                id: "tmdb:\(1_000 + number)", title: String(format: "Result %03d", number), kind: .movie,
                productionYear: 1_900 + number % 100, posterURL: url, providerIDs: ["Tmdb": String(1_000 + number)],
                allowsTitleBasedMetadataMatching: false, availability: number % 5 == 0 ? .pending : .unknown,
                locallyValidatedPlayableSource: false
            )
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            SearchView(viewModel: model, isActive: path.isEmpty, hasBrowse: false, submittedTerm: $submittedTerm, onSelectPerson: { _ in },
                       browse: { _ in EmptyView() }, onSelect: { path.append($0) })
                .navigationDestination(for: MediaItem.self) { item in
                    Button("Opened \(item.title)") {}
                }
        }
        // The room the app leaves for "Home › Search" when the sidebar is pinned.
        .safeAreaPadding(.top, ProcessInfo.processInfo.arguments.contains("--breadcrumb") ? 18 : 0)
        .padding(.top, ProcessInfo.processInfo.arguments.contains("--breadcrumb") ? 62 : 0)
        .overlay(alignment: .topLeading) {
            if ProcessInfo.processInfo.arguments.contains("--breadcrumb") {
                Text(verbatim: "Home  ›  Search").font(.system(size: 26, weight: .semibold)).offset(x: -26, y: 24)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if waves.isSecondShown {
                Text(verbatim: "Second wave").font(.caption2).opacity(0.05).accessibilityIdentifier("search-second-wave")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            if context?.nextFocusedView is NativeTVLibraryCell { waves.posterFocused() }
        }
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("--many") { sampler.start() }
        }
        .environment(\.plozzCardFocusStyle, ProcessInfo.processInfo.arguments.contains("--outlined") ? .outlined : .system)
        .environment(\.plozzMetrics, PlozzMetrics(
            density: ProcessInfo.processInfo.environment["PLOZZ_FIXTURE_DENSITY"].flatMap(UIDensity.init) ?? .standard
        ))
        // Only the fixture's own pictures: no lookup for art without lettering.
        .environment(\.plozzArtworkSettings, ArtworkSettings(preference: .library))
        .background { AppBackground(palette: .pureBlack).ignoresSafeArea() }
        .environment(\.themePalette, .pureBlack)
        .preferredColorScheme(.dark)
        .environment(\.locale, Locale(identifier: "en_US"))
    }
}

/// Holds back the second half of the results, as a slower source would.
@MainActor @Observable
private final class SearchFixtureWaves {
    private(set) var isSecondShown = false
    private let releaseAfter: Int
    private var posterFocuses = 0
    private var isReleased = false

    init(releaseAfter: Int) { self.releaseAfter = releaseAfter }

    func results(_ all: [MediaItem]) async -> [MediaItem] {
        guard isReleased else { return Array(all.prefix(all.count / 2)) }
        // Long enough for a test to note where focus is.
        try? await Task.sleep(for: .seconds(4))
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            isSecondShown = true
        }
        return all
    }

    func posterFocused() {
        posterFocuses += 1
        guard posterFocuses == releaseAfter else { return }
        isReleased = true
        // A change that names no title makes Search read its sources again.
        NotificationCenter.default.post(name: .mediaItemDidMutate, object: nil)
    }
}

/// Minimal read-only library provider owning Seasons 1–2 of Star Trek: Discovery so
/// Missing Seasons and Episode Description fixtures show realistic owned vs. missing state.
private final class DiscoveryLibraryFixture: MediaProvider, @unchecked Sendable {
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(
            id: "fixture-server",
            name: "Fixture Home",
            baseURL: URL(string: "http://fixture.invalid:8096")!,
            provider: .jellyfin
        ),
        userID: "viewer",
        userName: "Viewer",
        deviceID: "fixture-device",
        accessToken: "fixture-token"
    )
    private let show: MediaSearchShow
    private let ownedSeasons = [1, 2]
    private let seriesID = "local-discovery"
    private let accountID = "home"
    private let libraryID = "shows"

    init(show: MediaSearchShow) {
        self.show = show
    }

    var account: ResolvedAccount {
        ResolvedAccount(account: Account(id: accountID, from: session), provider: self)
    }

    func libraries() async throws -> [MediaLibrary] { [.init(id: libraryID, title: "Shows", kind: .series)] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func children(of itemID: String) async throws -> [MediaItem] {
        guard itemID == seriesID else { return [] }
        return ownedSeasons.map { number in
            MediaItem(
                id: "home-discovery-s\(number)",
                title: "Season \(number)",
                kind: .season,
                parentTitle: show.item.title,
                seasonNumber: number,
                seriesID: seriesID,
                posterURL: show.item.posterURL,
                providerIDs: ["SeriesTmdb": String(show.tmdbID)],
                allowsTitleBasedMetadataMatching: false,
                availability: .available,
                locallyValidatedPlayableSource: true,
                sourceAccountID: accountID,
                libraryID: libraryID
            )
        }
    }
    func episodes(inSeason seasonID: String, ofSeries seriesID: String) async throws -> [MediaItem] {
        let prefix = "home-discovery-s"
        guard seriesID == self.seriesID,
              seasonID.hasPrefix(prefix),
              let number = Int(seasonID.dropFirst(prefix.count)),
              ownedSeasons.contains(number)
        else { return [] }
        return (show.episodes[number] ?? []).map { episode in
            MediaItem(
                id: "home-discovery-\(number)x\(episode.episodeNumber ?? 0)",
                title: episode.title,
                kind: .episode,
                overview: episode.overview,
                parentTitle: show.item.title,
                seasonNumber: number,
                episodeNumber: episode.episodeNumber,
                releaseDate: episode.releaseDate,
                seriesID: seriesID,
                seasonID: seasonID,
                runtime: episode.runtime,
                backdropURL: episode.backdropURL,
                providerIDs: episode.providerIDs,
                allowsTitleBasedMetadataMatching: false,
                availability: .available,
                locallyValidatedPlayableSource: true,
                sourceAccountID: accountID,
                libraryID: libraryID
            )
        }
    }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

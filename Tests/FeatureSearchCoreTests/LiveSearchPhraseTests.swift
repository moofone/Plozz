import CoreModels
import MetadataKit
import XCTest
@testable import FeatureSearchCore

/// Asks TMDb the questions a viewer would. Never part of a normal run: `tools/live-search-phrases.sh`
/// supplies the token. Requests go out one at a time with a pause between them, a run has a fixed
/// allowance, and the first refusal ends it.
final class LiveSearchPhraseTests: XCTestCase {
    private struct Phrase {
        var text: String
        var kinds: Set<MediaItemKind> = [.movie]
        /// At least one of these belongs in the first page, whatever is popular this week.
        var expected: [String] = []
        var never: [String] = []
        var years: ClosedRange<Int>?
        var genre: Int?
        var withoutGenre: Int?
        var score: ClosedRange<Double>?

        init(
            _ text: String, _ kinds: Set<MediaItemKind> = [.movie], expected: [String] = [], never: [String] = [],
            years: ClosedRange<Int>? = nil, genre: Int? = nil, withoutGenre: Int? = nil, score: ClosedRange<Double>? = nil
        ) {
            (self.text, self.kinds, self.expected, self.never) = (text, kinds, expected, never)
            (self.years, self.genre, self.withoutGenre, self.score) = (years, genre, withoutGenre, score)
        }
    }

    private static let movies: [Phrase] = [
        .init("top rated nature documentaries from 2025", [.movie, .series], years: 2025...2025, genre: 99),
        .init("movies with robert deniro", expected: ["Taxi Driver", "Goodfellas", "Heat", "Casino", "The Godfather Part II"]),
        .init("movies directed by christopher nolan", expected: ["Inception", "Interstellar", "The Dark Knight"]),
        .init("movies similar to snatch", expected: ["Lock, Stock and Two Smoking Barrels", "RocknRolla", "The Gentlemen", "Pulp Fiction"],
              never: ["Snatch"]),
        .init("pixar movies", expected: ["Toy Story", "Coco", "Up", "Inside Out", "WALL·E", "Finding Nemo", "Ratatouille"]),
        .init("family christmas movies", expected: ["Home Alone", "The Polar Express", "Elf", "How the Grinch Stole Christmas"]),
        .init("4 star sci fi movies", genre: 878, score: 7...10),
        .init("comedies under 3 stars", [.movie, .series], genre: 35, score: 0.1...6),
        .init("movies better than 4 stars from the 90s", years: 1990...1999, score: 8...10),
        .init("action movies not from marvel", never: ["Deadpool & Wolverine", "The Avengers", "Avengers: Endgame", "Iron Man"], genre: 28),
        .init("action movies without tom cruise", never: ["Top Gun: Maverick", "Edge of Tomorrow", "Mission: Impossible - Fallout"], genre: 28),
        .init("movies not about war", withoutGenre: 10752),
        .init("horror movies without zombies", never: ["World War Z", "28 Days Later", "Train to Busan", "Dawn of the Dead"], genre: 27),
        .init("classic westerns movies", years: 1900...1989, genre: 37),
        .init("oldest horror movies", expected: ["Nosferatu", "The Cabinet of Dr. Caligari"], genre: 27),
        .init("short animated movies", genre: 16),
        .init("r rated comedies movies", genre: 35),
        .init("sony movies"),
        .init("movies with a twist ending", expected: ["Fight Club", "The Sixth Sense", "Shutter Island", "Oldboy", "The Usual Suspects", "The Prestige"])
    ]

    private static let shows: [Phrase] = [
        .init("top rated crime shows", [.series], expected: ["Breaking Bad", "The Sopranos", "The Wire"], genre: 80),
        .init("sci fi shows from the 90s", [.series], years: 1990...1999, genre: 10765),
        .init("hbo dramas", [.series], expected: ["Game of Thrones", "The Sopranos", "Succession", "Westworld", "Euphoria", "The Last of Us", "House of the Dragon"],
              genre: 18),
        .init("fox shows", [.series], expected: ["The Simpsons", "Family Guy", "Bob's Burgers", "House", "Prison Break"]),
        .init("shows like breaking bad", [.series], expected: ["Better Call Saul", "Ozark", "Narcos", "The Sopranos", "Dexter", "Fargo"], never: ["Breaking Bad"]),
        .init("shows with bryan cranston", [.series], expected: ["Breaking Bad", "Malcolm in the Middle"]),
        .init("korean shows", [.series], expected: ["Squid Game", "Crash Landing on You", "All of Us Are Dead"]),
        .init("crime miniseries", [.series], genre: 80),
        .init("kids shows not on netflix", [.series]),
        .init("animated shows without anime", [.series], genre: 16)
    ]

    func testMoviePhrases() async throws { try await ask(Self.movies) }
    func testShowPhrases() async throws { try await ask(Self.shows) }

    /// Words, then the season and number they mean and part of its title.
    private static let episodes: [(String, Int, Int, String)] = [
        ("breaking bad season 3 episode 10", 3, 10, "Fly"),
        ("s2e6 star trek discovery", 2, 6, "Thunder"),
        ("the office season 2 episode 1", 2, 1, "Dundies"),
        ("game of thrones season three episode nine", 3, 9, "Castamere"),
        ("breaking bad episode 9", 2, 2, "Grilled"),
        ("the last episode of breaking bad", 5, 16, "Felina"),
        ("the ozymandias episode of breaking bad", 5, 14, "Ozymandias")
    ]

    func testEpisodePhrases() async throws {
        guard let token = ProcessInfo.processInfo.environment["PLOZZ_LIVE_SEARCH_TMDB_TOKEN"], !token.isEmpty else {
            throw XCTSkip("Sends real requests to TMDb. Run tools/live-search-phrases.sh.")
        }
        let line = PacedRequests()
        let provider = TMDbDiscoveryProvider(access: .directToken(token), http: .init(send: { try await line.send($0) }))
        let catalog = MediaSearchCatalog(
            resolve: { _, filters in .init(filters: filters) }, discover: { _, _, _ in .init(items: [], next: nil) },
            show: { try await provider.show($0, wanting: $1, language: "en") }
        )
        let search = EpisodeSearch(accounts: [], catalog: catalog, scope: .init(accountIDs: [], disabledKeys: []), isCurrent: { true })
        for (text, season, number, name) in Self.episodes {
            let phrase = try XCTUnwrap(MediaSearchEpisodePhrase(text), text)
            do {
                let found = try await search.answer(phrase)
                XCTAssertEqual(found?.requested?.seasonNumber, season, text)
                XCTAssertEqual(found?.requested?.episodeNumber, number, text)
                XCTAssertTrue(found?.requested?.title.contains(name) == true, "\(text): \(found?.requested?.title ?? "nothing")")
                print("LIVE \(text) -> \(found?.show.title ?? "nothing") \(found?.requested?.title ?? "")")
            } catch {
                if await line.wasRefused { return XCTFail("Stopped at \"\(text)\": \(error)") }
                XCTFail("\(text): \(error)")
            }
        }
        print("LIVE requests sent: \(await line.count)")
    }

    private func ask(_ phrases: [Phrase]) async throws {
        guard let token = ProcessInfo.processInfo.environment["PLOZZ_LIVE_SEARCH_TMDB_TOKEN"], !token.isEmpty else {
            throw XCTSkip("Sends real requests to TMDb. Run tools/live-search-phrases.sh.")
        }
        let line = PacedRequests()
        let provider = TMDbDiscoveryProvider(access: .directToken(token), http: .init(send: { try await line.send($0) }))
        for phrase in phrases {
            let parsed = MediaSearchPhrase(phrase.text)
            XCTAssertTrue(parsed.isRequest, "\(phrase.text): taken for a title")
            var titles: [String] = []
            do {
                let resolution = try await provider.resolve(parsed.mentions, into: parsed.filters)
                XCTAssertEqual(resolution.unresolved, [], phrase.text)
                let kinds = parsed.kinds.isEmpty ? [.movie, .series] : parsed.kinds
                XCTAssertEqual(kinds, phrase.kinds, phrase.text)
                for kind in kinds {
                    let items = try await provider.search(resolution.filters, kind: kind).items
                    for item in items { check(item, phrase, await line.record(item, kind: kind)) }
                    titles += items.map(\.title)
                }
            } catch {
                // Asking again would only make it worse.
                if await line.wasRefused { return XCTFail("Stopped at \"\(phrase.text)\": \(error)") }
                XCTFail("\(phrase.text): \(error)")
                continue
            }
            XCTAssertFalse(titles.isEmpty, "\(phrase.text): nothing found")
            if !phrase.expected.isEmpty {
                XCTAssertFalse(Set(titles).isDisjoint(with: phrase.expected), "\(phrase.text): \(titles.prefix(12))")
            }
            XCTAssertTrue(Set(titles).isDisjoint(with: phrase.never), "\(phrase.text): \(Set(titles).intersection(phrase.never))")
            let skipped = parsed.ignored.isEmpty ? "" : "  (not used: \(parsed.ignored.joined(separator: ", ")))"
            print("LIVE \(phrase.text)\(skipped) -> \(titles.count): \(titles.prefix(6).joined(separator: " | "))")
        }
        print("LIVE requests sent: \(await line.count)")
    }

    private func check(_ item: MediaItem, _ phrase: Phrase, _ record: PacedRequests.Record?) {
        let name = "\(phrase.text): \(item.title)"
        if let years = phrase.years { XCTAssertTrue(item.productionYear.map(years.contains) == true, "\(name) \(item.productionYear ?? 0)") }
        guard let record else { return }
        if let genre = phrase.genre { XCTAssertTrue(record.genre_ids?.contains(genre) == true, name) }
        if let genre = phrase.withoutGenre { XCTAssertFalse(record.genre_ids?.contains(genre) == true, name) }
        if let score = phrase.score { XCTAssertTrue(record.vote_average.map(score.contains) == true, "\(name) \(record.vote_average ?? 0)") }
    }
}

/// One request at a time, about three a second at most.
private actor PacedRequests {
    struct Record: Decodable, Sendable {
        var id: Int?
        var genre_ids: [Int]?
        var vote_average: Double?
    }
    private struct Page: Decodable { var results: [Record]?; var cast: [Record]? }
    private enum Refusal: Error { case allowanceSpent, rateLimited }

    private static let allowance = 90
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
        // Taken before waiting, so requests made together still leave one by one.
        let turn = max(next, .now)
        next = turn + Self.pause
        try await Task.sleep(until: turn)
        guard !wasRefused else { throw Refusal.rateLimited }
        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 429 { wasRefused = true }
        let kind = request.url?.path.contains("/tv") == true ? "series" : "movie"
        if let page = try? JSONDecoder().decode(Page.self, from: data) {
            for record in (page.results ?? []) + (page.cast ?? []) { if let id = record.id { records["\(kind):\(id)"] = record } }
        }
        return (data, response)
    }

    func record(_ item: MediaItem, kind: MediaItemKind) -> Record? {
        item.providerIDs["Tmdb"].flatMap { records["\(kind.rawValue):\($0)"] }
    }
}

import CoreModels
import Foundation
import XCTest
@testable import FeatureSearchCore

final class MediaSearchPhraseTests: XCTestCase {
    private typealias Filters = MediaSearchFilters
    private typealias Mention = MediaSearchPhrase.Mention
    /// 1 July 2026.
    private let now = Date(timeIntervalSince1970: 1_782_864_000)
    private let nature: Set<Int> = [18330, 9902, 221355, 324404, 270, 18165]

    private func check(
        _ text: String, _ kinds: Set<MediaItemKind> = [], _ filters: MediaSearchFilters, mentions: [MediaSearchPhrase.Mention] = [],
        ignored: [String] = [], line: UInt = #line
    ) {
        let phrase = MediaSearchPhrase(text, now: now)
        XCTAssertTrue(phrase.isRequest, "\(text) is a request", line: line)
        XCTAssertEqual(phrase.kinds, kinds, text, line: line)
        XCTAssertEqual(phrase.filters, filters, text, line: line)
        XCTAssertEqual(phrase.mentions, mentions, text, line: line)
        XCTAssertEqual(phrase.ignored, ignored, text, line: line)
        XCTAssertEqual(phrase.titles.first, text, "The words as said stay the first title", line: line)
    }

    func testTheRequestsThisWasBuiltFor() {
        check("find new kids movies in 4k we havent watched yet", [.movie],
              Filters(newWithinDays: 30, isForKids: true, isUnwatched: true, is4K: true))
        check("find top rated nature documentaries from 2025", [],
              Filters(genres: [.documentary], released: Filters.years(2025...2025), topicKeywordIDs: nature, order: .topRated))
        check("find movies with robert deniro", [.movie], Filters(order: .bestKnown), mentions: [Mention("robert deniro", .cast)])
        check("animated", [], Filters(genres: [.animation]))
        check("sci fi", [], Filters(genres: [.scienceFiction]))
        check("pixar", [], Filters(studio: .init(tmdbIDs: [3], name: "Pixar")))
    }

    func testDictationSpellings() {
        let kids4K = Filters(isForKids: true, isUnwatched: true, is4K: true)
        check("Find kids movies in four K that we haven\u{2019}t seen.", [.movie], kids4K)
        check("find kid's movies in 4 K we have not watched yet", [.movie], kids4K)
        check("um show me unwatched children's films in ultra HD please", [.movie], kids4K)
        for spelling in ["Sci-Fi", "scifi", "syfy", "sigh fi", "science fiction"] {
            check("\(spelling) movies", [.movie], Filters(genres: [.scienceFiction]))
        }
        check("movies staring Tom Hanks", [.movie], Filters(order: .bestKnown), mentions: [Mention("Tom Hanks", .cast)])
        check("comedies from the nineteen nineties", [], Filters(genres: [.comedy], released: Filters.years(1990...1999)))
        check("horror films from twenty twenty five", [.movie], Filters(genres: [.horror], released: Filters.years(2025...2025)))
        check("dramas from two thousand and ten", [], Filters(genres: [.drama], released: Filters.years(2010...2010)))
        check("westerns from nineteen sixty nine", [], Filters(genres: [.western], released: Filters.years(1969...1969)))
    }

    func testDates() {
        let cases: [(String, ClosedRange<Int>)] = [
            ("the 90s", 1990...1999), ("the 90's", 1990...1999), ("the 1980s", 1980...1989), ("the 2010s", 2010...2019),
            ("the 20s", 2020...2029), ("the eighties", 1980...1989), ("the early 2000s", 2000...2003), ("the late 80s", 1987...1989),
            ("1990 to 1995", 1990...1995), ("1990-1995", 1990...1995), ("the last five years", 2021...2026),
            ("the past decade", 2016...2026), ("last year", 2025...2025), ("this year", 2026...2026)
        ]
        for (text, years) in cases {
            check("comedies from \(text)", [], Filters(genres: [.comedy], released: Filters.years(years)))
        }
        for (text, years) in [("before 1980", 1900...1979), ("after 2020", 2021...2026), ("since 2020", 2020...2026),
                              ("between 1990 and 1995", 1990...1995), ("between the 70s and the 80s", 1970...1989)] {
            check("movies \(text)", [.movie], Filters(released: Filters.years(years)))
        }
        check("movies released in the last two weeks", [.movie], Filters(newWithinDays: 14))
        check("movies from 1984", [.movie], Filters(released: Filters.years(1984...1984)))
    }

    func testRuntime() {
        check("kids movies under 90 minutes", [.movie], Filters(isForKids: true, maximumRuntimeMinutes: 90))
        check("comedies under two hours long", [], Filters(genres: [.comedy], maximumRuntimeMinutes: 120))
        check("movies less than an hour and a half", [.movie], Filters(maximumRuntimeMinutes: 90))
        check("movies over two and a half hours", [.movie], Filters(minimumRuntimeMinutes: 150))
        check("movies shorter than 1 hour 45 minutes", [.movie], Filters(maximumRuntimeMinutes: 105))
    }

    func testOwnership() {
        for text in ["horror movies we own", "horror movies in our library", "do we have any horror movies",
                     "what horror movies do we have", "horror movies I've got"] {
            check(text, [.movie], Filters(genres: [.horror], ownership: .owned))
        }
        for text in ["horror movies we don't have", "horror movies not in my library", "horror movies I don't own"] {
            check(text, [.movie], Filters(genres: [.horror], ownership: .notOwned))
        }
        check("movies we have that we haven't watched", [.movie], Filters(ownership: .owned, isUnwatched: true))
        check("horror movies", [.movie], Filters(genres: [.horror]))
    }

    func testPeople() {
        check("movies with tom hanks and meg ryan", [.movie], Filters(order: .bestKnown),
              mentions: [Mention("tom hanks", .cast), Mention("meg ryan", .cast)])
        check("sci fi movies directed by christopher nolan", [.movie], Filters(genres: [.scienceFiction], order: .bestKnown),
              mentions: [Mention("christopher nolan", .director)])
        check("top rated movies with denzel washington from the 90s", [.movie],
              Filters(released: Filters.years(1990...1999), order: .topRated), mentions: [Mention("denzel washington", .cast)])
        check("shows with dawn french", [.series], Filters(order: .bestKnown), mentions: [Mention("dawn french", .cast)])
        check("movies with the rock", [.movie], Filters(order: .bestKnown), mentions: [Mention("the rock", .cast)])
        check("a movie with Penélope Cruz", [.movie], Filters(order: .bestKnown), mentions: [Mention("Penélope Cruz", .cast)])
        check("robert deniro movies", [.movie], Filters(), mentions: [Mention("robert deniro", .unspecified)])
    }

    func testTopicsStudiosNetworksAndLanguages() {
        check("documentaries about sharks", [], Filters(genres: [.documentary], topicKeywordIDs: [15097]))
        check("movies about the end of the world", [.movie], Filters(), mentions: [Mention("end of the world", .topic)])
        check("documentaries on volcanoes", [], Filters(genres: [.documentary]), mentions: [Mention("volcanoes", .topic)])
        check("christmas movies", [.movie], Filters(topicKeywordIDs: [207317]))
        check("new shows on netflix", [.series], Filters(newWithinDays: 30, networkIDs: [213]))
        check("disney+ shows", [.series], Filters(networkIDs: [2739]))
        check("korean thrillers", [], Filters(genres: [.thriller], originalLanguage: "ko"))
        check("movies in french", [.movie], Filters(originalLanguage: "fr"))
        check("romantic comedies", [], Filters(genres: [.romance, .comedy]))
        check("movies and tv shows from pixar", [.movie, .series], Filters(studio: .init(tmdbIDs: [3], name: "Pixar")))
        check("best sitcoms", [.series], Filters(genres: [.comedy], order: .topRated))
    }

    func testExcludedGenres() {
        check("kids movies that are not animated", [.movie], Filters(excludedGenres: [.animation], isForKids: true))
        check("top rated movies without horror", [.movie], Filters(excludedGenres: [.horror], order: .topRated))
        check("comedies but not romance", [], Filters(genres: [.comedy], excludedGenres: [.romance]))
        check("comedies that are not funny", [], Filters(genres: [.comedy]), ignored: ["not funny"])
    }

    func testExclusionsNeverReverse() {
        func without(_ text: String, _ role: Mention.Role = .unspecified) -> Mention { Mention(text, role, isExcluded: true) }
        let marvel = Filters.Exclusion.studio(.init(tmdbIDs: [420], name: "Marvel"))
        for text in ["movies not from marvel", "movies that are not marvel", "movies without marvel", "movies but not by marvel"] {
            check(text, [.movie], Filters(exclusions: [marvel]))
        }
        for text in ["movies not about war", "movies that aren't about war", "no war movies"] {
            check(text, [.movie], Filters(excludedGenres: [.war]))
        }
        check("movies without zombies", [.movie], Filters(exclusions: [.topic(.init(keywordIDs: [12377], name: "zombies"))]))
        check("action movies without tom cruise", [.movie], Filters(genres: [.action]), mentions: [without("tom cruise")])
        check("movies not starring tom cruise", [.movie], Filters(), mentions: [without("tom cruise", .cast)])
        check("movies not directed by michael bay", [.movie], Filters(), mentions: [without("michael bay", .director)])
        check("action movies without tom cruise or brad pitt from the 90s", [.movie],
              Filters(genres: [.action], released: Filters.years(1990...1999)), mentions: [without("tom cruise"), without("brad pitt")])
        check("movies without tom cruise that we own", [.movie], Filters(ownership: .owned), mentions: [without("tom cruise")])
        check("movies with meg ryan but not tom hanks", [.movie], Filters(order: .bestKnown),
              mentions: [Mention("meg ryan", .cast), without("tom hanks")])
        check("movies without the rock", [.movie], Filters(), mentions: [without("the rock")])
        check("movies with no horror or comedy", [.movie], Filters(excludedGenres: [.horror, .comedy]))
        check("comedies without horror and unwatched", [], Filters(genres: [.comedy], excludedGenres: [.horror], isUnwatched: true))
        check("comedies that are not r rated", [.movie], Filters(genres: [.comedy], ageRatings: .g ... .pg13))
        // Nothing can leave these out, so they are named rather than turned around.
        for words in ["not from the 90s", "not in french", "not on netflix", "not like snatch", "not rated 4 stars", "not over two hours"] {
            check("comedies \(words)", [], Filters(genres: [.comedy]), ignored: [words])
        }
    }

    func testStarRatings() {
        let cases: [(String, ClosedRange<Double>)] = [
            ("rated 4 or better", 4...5), ("with at least 4 stars", 4...5), ("with 4 stars or more", 4...5), ("with 4+ stars", 4...5),
            ("rated 4", 4...5), ("with a rating of 4", 4...5), ("with a 4 star rating", 4...5), ("rated 4 out of 5", 4...5), ("rated 4/5", 4...5),
            ("better than 4 stars", 5...5), ("better then 4 stars", 5...5), ("over 3 stars", 4...5), ("rated 3.5 or higher", 3.5...5),
            ("under 3 stars", 1...2), ("with 2 stars or less", 1...2), ("with at most 2 stars", 1...2), ("rated 1", 1...1),
            ("between 2 and 4 stars", 2...4), ("rated 3 to 4 stars", 3...4), ("with 3-4 stars", 3...4)
        ]
        for (text, stars) in cases { check("movies \(text)", [.movie], Filters(stars: stars)) }
        for text in ["4 star movies", "four star movies", "find 4 star movies"] { check(text, [.movie], Filters(stars: 4...5)) }
        check("five star movies", [.movie], Filters(stars: 5...5))
        check("one star movies", [.movie], Filters(stars: 1...1))
        check("worst movies", [.movie], Filters(stars: 1...2))
        check("documentaries rated 4 or higher from 2025", [],
              Filters(genres: [.documentary], stars: 4...5, released: Filters.years(2025...2025)))
        // Any other scale is named, never guessed at.
        for words in ["rated 8", "rated over 8", "rated 7.5 or higher", "8 or higher", "rated 4 out of 10", "rated 8/10", "imdb rating over 4",
                      "over 90% on rotten tomatoes", "better than 5 stars", "under 1 star"] {
            let phrase = MediaSearchPhrase("movies \(words)", now: now)
            XCTAssertNil(phrase.filters.stars, words)
            XCTAssertEqual(phrase.mentions, [], words)
            XCTAssertEqual(phrase.ignored.count, 1, words)
        }
        for text in ["kids movies 8 and up", "shows with 4 or more seasons", "top rated movies"] {
            XCTAssertNil(MediaSearchPhrase(text, now: now).filters.stars, text)
        }
    }

    func testStarsMatchHowScoresFall() {
        XCTAssertEqual([1.2, 4.9, 5, 5.9, 6, 7.8, 8, 9.4].map(MediaSearchFilters.stars(forScore:)), [1, 1, 2, 2, 3, 4, 5, 5])
        for (stars, accepted, refused) in [(4.0...5, [7, 8.9], [6.9, 0]), (1...2, [3, 5.9], [6, 0]), (3...3, [6, 6.9], [5.9, 7]), (3.5...5, [6.5], [6.4])] {
            for score in accepted { XCTAssertTrue(Filters(stars: stars).acceptsScore(score), "\(stars) \(score)") }
            for score in refused { XCTAssertFalse(Filters(stars: stars).acceptsScore(score), "\(stars) \(score)") }
            XCTAssertFalse(Filters(stars: stars).acceptsScore(nil))
        }
        XCTAssertTrue(Filters().acceptsScore(nil))
    }

    func testEverydayFilters() {
        let old = Filters.years(1900...1989)
        check("short movies", [.movie], Filters(maximumRuntimeMinutes: 90))
        check("long movies", [.movie], Filters(minimumRuntimeMinutes: 150))
        check("short shows", [.series], Filters(maximumRuntimeMinutes: 30))
        check("short films", [.movie], Filters(maximumRuntimeMinutes: 40))
        check("90 minute movies", [.movie], Filters(minimumRuntimeMinutes: 75, maximumRuntimeMinutes: 105))
        check("movies around 90 minutes", [.movie], Filters(minimumRuntimeMinutes: 75, maximumRuntimeMinutes: 105))
        check("movies between 90 and 120 minutes", [.movie], Filters(minimumRuntimeMinutes: 90, maximumRuntimeMinutes: 120))
        check("movies between one and two hours", [.movie], Filters(minimumRuntimeMinutes: 60, maximumRuntimeMinutes: 120))
        check("movies two hours or less", [.movie], Filters(maximumRuntimeMinutes: 120))
        check("old westerns", [], Filters(genres: [.western], released: old))
        check("classic movies", [.movie], Filters(released: old, order: .topRated))
        check("classic movies from the 90s", [.movie], Filters(released: Filters.years(1990...1999), order: .topRated))
        check("christmas classics", [], Filters(released: old, topicKeywordIDs: [207317], order: .topRated))
        check("oldest movies", [.movie], Filters(order: .oldest))
        check("comedies sorted by rating", [], Filters(genres: [.comedy], order: .topRated))
        check("comedies newest first", [], Filters(genres: [.comedy], order: .newest))
        check("sony movies", [.movie], Filters(studio: .init(tmdbIDs: [34, 5, 559], name: "Sony")))
        check("focus features movies", [.movie], Filters(studio: .init(tmdbIDs: [10146], name: "Focus Features")))
        check("new line cinema movies", [.movie], Filters(studio: .init(tmdbIDs: [12], name: "New Line")))
        check("shows on fox", [.series], Filters(networkIDs: [19]))
        check("fox shows", [.series], Filters(networkIDs: [19]))
        check("crunchyroll shows", [.series], Filters(networkIDs: [1112]))
        check("pg-13 movies", [.movie], Filters(ageRatings: .pg13 ... .pg13))
        check("rated r comedies", [.movie], Filters(genres: [.comedy], ageRatings: .r ... .r))
        check("movies pg 13 and under", [.movie], Filters(ageRatings: .g ... .pg13))
        check("rated r shows", [.series], Filters(), ignored: ["rated r"])
        check("movies for a 5 year old", [.movie], Filters(isForKids: true))
        check("movies for my 15-year-old", [.movie], Filters(ageRatings: .g ... .pg13))
        check("movies with a twist ending", [.movie], Filters(topicKeywordIDs: [275311, 326438, 373440]))
        check("shows with 30 minute episodes", [.series], Filters(minimumRuntimeMinutes: 20, maximumRuntimeMinutes: 40))
        check("movies i can request", [.movie], Filters(ownership: .notOwned))
        check("movies written by aaron sorkin", [.movie], Filters(order: .bestKnown), mentions: [Mention("aaron sorkin", .writer)])
        for text in ["shows on fox", "fox shows", "fox network"] { XCTAssertEqual(MediaSearchPhrase(text, now: now).network, "fox", text) }
        // Part of a name rather than a filter.
        check("movies about old people", [.movie], Filters(), mentions: [Mention("old people", .topic)])
        check("movies about a fox", [.movie], Filters(), mentions: [Mention("fox", .topic)])
    }

    func testWhatCannotBeAppliedIsReported() {
        check("comedy or horror movies", [.movie], Filters(anyGenres: [.comedy, .horror]))
        check("action movies in dolby atmos", [.movie], Filters(genres: [.action]), ignored: ["dolby atmos"])
        check("netflix movies", [.movie], Filters(), ignored: ["netflix"])
        check("movies we've already watched", [.movie], Filters(watchState: .watched))
    }

    func testWatchedAndInProgressWording() {
        for text in ["watched movies", "movies already watched", "movies already seen", "movies we've watched",
                     "movies weve watched", "movies ive watched", "movies ive seen", "movies we have watched",
                     "movies we have seen", "ones we've watched", "ones ive seen", "watched only movies", "movies to rewatch"] {
            let phrase = MediaSearchPhrase(text, now: now)
            XCTAssertEqual(phrase.filters.watchState, .watched, text)
            XCTAssertEqual(phrase.ignored, [], text)
        }
        for text in ["movies we haven't watched", "movies not watched", "movies we haven't already watched",
                     "movies we have not already seen", "movies we have not yet watched", "movies haven't already watched",
                     "movies haven't yet seen", "movies not already watched", "movies not already seen", "unwatched movies"] {
            let phrase = MediaSearchPhrase(text, now: now)
            XCTAssertEqual(phrase.filters.watchState, .unwatched, text)
            XCTAssertEqual(phrase.ignored, [], text)
        }
        for text in ["movies watched or not", "include watched movies", "including watched movies"] {
            let phrase = MediaSearchPhrase(text, now: now)
            XCTAssertEqual(phrase.filters.watchState, .any, text)
            XCTAssertTrue(phrase.isRequest, text)
        }
        for text in ["movies in progress", "movies we're halfway through", "movies I'm halfway through",
                     "shows I'm halfway through", "movies I started watching",
                     "movies started", "started movies", "shows started", "started comedies",
                     "movies I started", "movies we started", "movies I've started", "movies we've started",
                     "movies I have started", "movies we have started", "movies you started", "movies you've started",
                     "movies that were started", "movies that have been started", "shows that were started",
                     "movies that I started", "movies that we've started", "movies I already started",
                     "shows we just started", "movies I haven't finished", "shows we didn't finish",
                     "partially watched movies", "shows I'm watching", "shows we're watching",
                     "unfinished movies", "continue watching movies"] {
            let phrase = MediaSearchPhrase(text, now: now)
            XCTAssertTrue(phrase.isRequest, text)
            XCTAssertEqual(phrase.filters.watchState, .inProgress, text)
            XCTAssertEqual(phrase.filters.ownership, .any, text)
            XCTAssertEqual(phrase.ignored, [], text)
            XCTAssertTrue(phrase.mentions.isEmpty, text)
        }
        for text in ["movies I haven't started", "movies we haven't started", "movies not started", "shows we never started"] {
            let phrase = MediaSearchPhrase(text, now: now)
            XCTAssertTrue(phrase.isRequest, text)
            XCTAssertEqual(phrase.filters.watchState, .unwatched, text)
            XCTAssertEqual(phrase.ignored, [], text)
            XCTAssertTrue(phrase.mentions.isEmpty, text)
        }
        for title in ["How It Started", "Started"] {
            XCTAssertFalse(MediaSearchPhrase(title, now: now).isRequest, title)
        }
    }

    func testGenreDisjunctions() {
        check("comedies or dramas", [], Filters(anyGenres: [.comedy, .drama]))
        check("comedy, action or thriller movies", [.movie], Filters(anyGenres: [.comedy, .action, .thriller]))
        check("comedy, action, or thriller movies", [.movie], Filters(anyGenres: [.comedy, .action, .thriller]))
        check("action and comedy or drama", [], Filters(genres: [.action], anyGenres: [.comedy, .drama]))
        check("comedies or horror", [], Filters(anyGenres: [.comedy, .horror]))
    }

    func testWriterCredits() {
        check("screenplay by charlie kaufman", [], Filters(order: .bestKnown), mentions: [Mention("charlie kaufman", .writer)])
        check("movies script by quentin tarantino", [.movie], Filters(order: .bestKnown), mentions: [Mention("quentin tarantino", .writer)])
        check("movies written by aaron sorkin and quentin tarantino", [.movie], Filters(order: .bestKnown),
              mentions: [Mention("aaron sorkin", .writer), Mention("quentin tarantino", .writer)])
        check("movies not written by aaron sorkin", [.movie], Filters(),
              mentions: [Mention("aaron sorkin", .writer, isExcluded: true)])
        check("movies screenwriter aaron sorkin", [.movie], Filters(order: .bestKnown),
              mentions: [Mention("aaron sorkin", .writer)])
        check("movies by writer aaron sorkin", [.movie], Filters(order: .bestKnown),
              mentions: [Mention("aaron sorkin", .writer)])
    }

    func testLiteralTitlesExcludeLooseMentions() {
        XCTAssertEqual(MediaSearchPhrase("play scary movie", now: now).literalTitles, ["play scary movie", "scary movie"])
        XCTAssertEqual(MediaSearchPhrase("watch dune: part two", now: now).literalTitles, ["watch dune: part two", "dune: part two"])
        XCTAssertEqual(MediaSearchPhrase("play Law & Order", now: now).literalTitles, ["play Law & Order", "Law & Order"])
        let comedies = MediaSearchPhrase("play comedies with bill murray", now: now)
        XCTAssertEqual(comedies.literalTitles, ["play comedies with bill murray", "comedies with bill murray"])
        XCTAssertFalse(comedies.literalTitles.contains { $0.caseInsensitiveCompare("bill murray") == .orderedSame })
    }

    func testEverydayWording() {
        check("best horror movies of all time", [.movie], Filters(genres: [.horror], order: .topRated))
        check("top 10 comedies", [], Filters(genres: [.comedy], order: .topRated))
        check("top ten movies of 2025", [.movie], Filters(released: Filters.years(2025...2025), order: .topRated))
        check("find all the marvel movies in order", [.movie], Filters(studio: .init(tmdbIDs: [420], name: "Marvel")))
        check("show me everything with meryl streep", [], Filters(order: .bestKnown), mentions: [Mention("meryl streep", .cast)])
        check("find anything with zendaya in it", [], Filters(order: .bestKnown), mentions: [Mention("zendaya", .cast)])
        check("kids movies PG and under", [.movie], Filters(isForKids: true))
        check("comedies with good ratings", [], Filters(genres: [.comedy], order: .topRated))
        check("something funny for the kids", [], Filters(genres: [.comedy], isForKids: true))
        check("movies set in New York", [.movie], Filters(), mentions: [Mention("New York", .topic)])
        check("movies directed by greta gerwig or sofia coppola", [.movie], Filters(order: .bestKnown),
              mentions: [Mention("greta gerwig", .director)], ignored: ["or sofia coppola"])
        check("top rated shows with less than ten episodes", [.series], Filters(order: .topRated), ignored: ["less than ten episodes"])
        check("movies my wife hasn't seen", [.movie], Filters(), ignored: ["my wife hasn't seen"])
        check("movies with subtitles", [.movie], Filters(), ignored: ["subtitles"])
        let avatar = MediaSearchPhrase("avatar in 4k", now: now)
        XCTAssertEqual(avatar.titles, ["avatar in 4k", "avatar"])
        XCTAssertTrue(avatar.filters.is4K)
    }

    func testTitlesLikeAnother() {
        func like(_ text: String, _ kinds: Set<MediaItemKind> = [.movie]) -> [Mention] { [Mention(text, .similar, kinds: kinds)] }
        for text in ["movies similar to snatch", "movies like snatch", "similar movies to snatch", "find me movies similar to snatch",
                     "films like snatch", "show me a movie like snatch", "Movies similar too snatch"] {
            check(text, [.movie], Filters(), mentions: like("snatch"))
        }
        for text in ["similar to snatch", "something like snatch", "find something similar to snatch", "find me stuff like snatch"] {
            check(text, [], Filters(), mentions: like("snatch", []))
        }
        check("shows like breaking bad", [.series], Filters(), mentions: like("breaking bad", [.series]))
        check("funny movies like snatch we havent seen", [.movie], Filters(genres: [.comedy], isUnwatched: true), mentions: like("snatch"))
        check("movies like snatch that we own", [.movie], Filters(ownership: .owned), mentions: like("snatch"))
        check("movies like snatch but not animated", [.movie], Filters(excludedGenres: [.animation]), mentions: like("snatch"))
        check("movies like snatch from the 90s", [.movie], Filters(released: Filters.years(1990...1999)), mentions: like("snatch"))
        check("top rated movies like heat", [.movie], Filters(order: .topRated), mentions: like("heat"))
        // Any word can be part of the title.
        for title in ["scary movie", "escape from new york", "gone in 60 seconds", "the family stone", "once upon a time in hollywood",
                      "christmas vacation", "friends with kids", "murder on the orient express", "a quiet place", "fast and furious"] {
            check("movies like \(title)", [.movie], Filters(), mentions: like(title))
        }
        for title in ["Like Mike", "Some Like It Hot", "Like Water for Chocolate", "Nothing Like the Holidays", "I Like Movies"] {
            XCTAssertFalse(MediaSearchPhrase(title, now: now).isRequest, title)
        }
    }

    func testPixarInAnyWordingAndOrder() {
        let pixar = MediaSearchFilters.Studio(tmdbIDs: [3], name: "Pixar")
        for text in ["pixar movies", "Pixar films", "find pixar movies", "all the pixar movies in order", "movies by pixar", "movies from Pixar",
                     "pixar's movies", "disney pixar movies", "Disney-Pixar movies", "pixar animation studios movies", "picsar movies", "pix are movies"] {
            check(text, [.movie], Filters(studio: pixar))
        }
        for text in ["family pixar movies", "pixar family movies", "pixar movies for the whole family"] {
            check(text, [.movie], Filters(genres: [.family], studio: pixar))
        }
        check("new pixar movies we havent seen", [.movie], Filters(newWithinDays: 30, studio: pixar, isUnwatched: true))
        check("pixar christmas movies", [.movie], Filters(topicKeywordIDs: [207317], studio: pixar))
        check("disney movies", [.movie], Filters(studio: .init(tmdbIDs: [2, 6125], name: "Walt Disney")))
        XCTAssertFalse(MediaSearchPhrase("pixar shorts", now: now).isRequest)
    }

    func testChristmasInAnyWordingAndOrder() {
        let christmas: Set<Int> = [207317], family = Filters(genres: [.family], topicKeywordIDs: christmas)
        for text in [
            "family christmas movies", "christmas family movies", "movies family christmas", "find family movies for christmas",
            "family movies about christmas", "christmas movies for the family", "christmas movies for the whole family",
            "movies about christmas for families", "find a christmas movie to watch with the family", "family Xmas movies",
            "christmas themed family movies", "family movies set at christmas"
        ] { check(text, [.movie], family) }
        for text in ["christmas movies", "xmas movies", "Chrismas movies", "christmassy movies", "christmas time movies", "christmas-themed movies",
                     "movies set during christmas", "a christmas movie", "movies to watch at christmas"] {
            check(text, [.movie], Filters(topicKeywordIDs: christmas))
            XCTAssertEqual(MediaSearchPhrase(text, now: now).topic, "christmas", text)
        }
        for text in ["kids christmas movies", "christmas kids movies", "christmas movies for kids", "family friendly christmas movies"] {
            check(text, [.movie], Filters(topicKeywordIDs: christmas, isForKids: true))
        }
        check("christmas animated family movies", [.movie], Filters(genres: [.animation, .family], topicKeywordIDs: christmas))
        check("funny christmas movies from the 90s that we havent seen", [.movie],
              Filters(genres: [.comedy], released: Filters.years(1990...1999), topicKeywordIDs: christmas, isUnwatched: true))
        check("christmas specials", [], Filters(topicKeywordIDs: christmas))
    }

    func testHolidayIsTheSeasonOnlyWhenListingTitles() {
        let season: Set<Int> = [207317, 7328]
        check("holiday movies", [.movie], Filters(topicKeywordIDs: season))
        for text in ["family holiday movies", "holiday family movies", "holiday movies for the whole family", "find a family holiday movie"] {
            check(text, [.movie], Filters(genres: [.family], topicKeywordIDs: season))
        }
        for title in ["The Holiday", "Holiday", "Roman Holiday", "Holiday Inn", "Mr. Bean's Holiday", "find the holiday"] {
            XCTAssertFalse(MediaSearchPhrase(title, now: now).isRequest, title)
        }
    }

    func testTitlesStayTitles() {
        for title in [
            "1917", "2012", "1984", "Top Gun", "Blade Runner 2049", "2001: A Space Odyssey", "Wonder Woman 1984", "The Lego Movie",
            "Movie 43", "War of the Worlds", "War Horse", "Friends with Benefits", "Gone with the Wind", "American Horror Story",
            "The Kids Are All Right", "Kids in the Hall", "Best Man Holiday", "The French Dispatch", "Family Guy", "The New Pope",
            "No Country for Old Men", "Without Remorse", "A Series of Unfortunate Events", "There's Something About Mary",
            "Things to Do in Denver When You're Dead", "Not Another Teen Movie", "Get Out", "Watchmen", "Show Boat", "Play Misty for Me",
            "From Russia with Love", "Before Sunrise", "Under the Skin", "Four Weddings and a Funeral", "robert deniro", "Spy Kids",
            "Dog Day Afternoon", "The Last of Us", "Ghost in the Shell", "Alien vs. Predator", "Western Front", "28 Days Later", "Synecdoche, New York", "My Wife Is a Gangster", "Under 30", "The Old Man and the Sea", "The Big Short", "The Longest Yard",
            "The Long Goodbye", "Fantastic Mr Fox", "Grumpy Old Men", "Old School", "Short Circuit", "60 Minutes", "Five Star Final",
            "The Worst Person in the World", "No Hard Feelings", "Long Shot", "Old", "Oldboy", "The Short Game", "Stand by Me"
        ] {
            let phrase = MediaSearchPhrase(title, now: now)
            if ["Spy Kids"].contains(title) {
                // Only known words, so it can also be a request. The exact title wins over it.
                XCTAssertEqual(phrase.titles, [title])
                continue
            }
            XCTAssertFalse(phrase.isRequest, "\(title): \(phrase)")
            XCTAssertEqual(phrase.titles.first, title)
        }
    }

    func testTitleTextWithoutTheRequestWording() {
        XCTAssertEqual(MediaSearchPhrase("find the matrix", now: now).titles, ["find the matrix", "the matrix"])
        XCTAssertFalse(MediaSearchPhrase("find the matrix", now: now).isRequest)
        XCTAssertEqual(MediaSearchPhrase("find the lego movie", now: now).titles, ["find the lego movie", "the lego movie", "lego"])
        XCTAssertEqual(MediaSearchPhrase("batman movies", now: now).titles, ["batman movies", "batman"])
        XCTAssertEqual(MediaSearchPhrase("find \"kids movies\"", now: now).titles, ["kids movies"])
        XCTAssertFalse(MediaSearchPhrase("find \"kids movies\"", now: now).isRequest)
    }

    func testBlankAndSymbolsAreHarmless() {
        XCTAssertEqual(MediaSearchPhrase("   ", now: now).titles, [])
        for text in ["???", ",", "and", "not", "with", "the", "find", "90s", "under", "between 1990 and", String(repeating: "a ", count: 400)] {
            _ = MediaSearchPhrase(text, now: now)
        }
        XCTAssertFalse(MediaSearchPhrase("???", now: now).isRequest)
        XCTAssertFalse(MediaSearchPhrase("find", now: now).isRequest)
    }

    func testReadingIsInstant() {
        _ = MediaSearchPhrase("warm up", now: now)
        let elapsed = ContinuousClock().measure {
            for _ in 0..<100 { _ = MediaSearchPhrase("find new kids movies in 4k we havent watched yet", now: now) }
        }
        print("MediaSearchPhrase: \(elapsed / 100) each")
        XCTAssertLessThan(elapsed / 100, .milliseconds(10))
    }
}

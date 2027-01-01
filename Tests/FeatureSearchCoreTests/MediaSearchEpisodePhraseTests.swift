import FeatureSearchCore
import XCTest

final class MediaSearchEpisodePhraseTests: XCTestCase {
    private typealias Phrase = MediaSearchEpisodePhrase

    func testANumberedEpisodeIsReadHoweverItIsSaid() {
        for text in [
            "discovery season 2 episode 6", "discovery s2e6", "Discovery S02E06", "discovery 2x06", "s2e6 of discovery",
            "season 2 episode 6 of discovery", "episode 6 of season 2 of discovery", "discovery season two episode six",
            "play discovery season 2, episode 6", "the sixth episode of the second season of discovery",
            "find me discovery, 2nd season, 6th episode", "show me episode six from season two of Discovery",
        ] {
            let phrase = Phrase(text)
            XCTAssertEqual(phrase?.show.lowercased(), "discovery", text)
            XCTAssertEqual(phrase?.season, 2, text)
            XCTAssertEqual(phrase?.episode, .number(6), text)
        }
    }

    func testAShowKeepsItsOwnSmallWordsAndNumbers() {
        XCTAssertEqual(Phrase("the office season 3 episode 10"), .init(show: "the office", season: 3, episode: .number(10)))
        XCTAssertEqual(Phrase("season 3 of the office"), .init(show: "the office", season: 3))
        XCTAssertEqual(Phrase("game of thrones season 1 episode 9"), .init(show: "game of thrones", season: 1, episode: .number(9)))
        XCTAssertEqual(Phrase("beverly hills 90210 season 4"), .init(show: "beverly hills 90210", season: 4))
        XCTAssertEqual(Phrase("24 season 2 episode 3"), .init(show: "24", season: 2, episode: .number(3)))
        XCTAssertEqual(Phrase("the last of us s1e3"), .init(show: "the last of us", season: 1, episode: .number(3)))
        XCTAssertEqual(Phrase("friends season five episode twenty three"), .init(show: "friends", season: 5, episode: .number(23)))
    }

    func testTheNewestEpisodeAndSeason() {
        XCTAssertEqual(Phrase("the last episode of lost"), .init(show: "lost", isLastSeason: true, episode: .last))
        XCTAssertEqual(Phrase("latest episode of severance"), .init(show: "severance", isLastSeason: true, episode: .last))
        XCTAssertEqual(Phrase("the last episode of season 2 of lost"), .init(show: "lost", season: 2, episode: .last))
        XCTAssertEqual(Phrase("lost season 3 finale")?.season, 3)
        XCTAssertEqual(Phrase("latest season of the bear"), .init(show: "the bear", isLastSeason: true))
    }

    func testAnEpisodeByItsName() {
        XCTAssertEqual(Phrase("the red angel episode of discovery"), .init(show: "discovery", episode: .named("red angel")))
        XCTAssertEqual(Phrase("the episode of breaking bad called ozymandias"), .init(show: "breaking bad", episode: .named("ozymandias")))
        XCTAssertEqual(Phrase("breaking bad episode called ozymandias"), .init(show: "breaking bad", episode: .named("ozymandias")))
        XCTAssertEqual(Phrase("the episode called ozymandias of breaking bad"), .init(show: "breaking bad", episode: .named("ozymandias")))
    }

    func testOtherSearchesAreLeftAlone() {
        for text in [
            "", "discovery", "season 2", "episode 6", "the last of us", "last season", "star wars episode 4", "top rated nature documentaries",
            "\"discovery season 2 episode 6\"", "shows with 3 seasons", "the holiday season", "open season", "miniseries from 2019",
            "the discovery episode where saru goes back to his home planet", "the one where ross says rachel",
            "which episode of the office has the fire drill",
            "what episode of breaking bad is about a fly",
            "the season 2 episode of discovery where saru goes home",
            "breaking bad season 3 episode featuring a fly",
        ] {
            XCTAssertNil(Phrase(text), text)
        }
    }
}

import XCTest
@testable import FeatureLiveTVCore

final class LiveTVChannelSearchIndexTests: XCTestCase {
    private typealias Index = LiveTVChannelSearchIndex
    private typealias Tag = LiveTVChannelTag

    private let lineup: [Index.Entry] = [
        .init(name: "UK: CBBC 4K ◉", category: "UK| KIDS"),                       // 0
        .init(name: "UK: Discovery Kids ᴴᴰ", category: "UK| DOCUMENTARY"),        // 1
        .init(name: "UK: Sky Sports Main Event", category: "UK| SPORTS"),         // 2
        .init(name: "US: MLB Network ᴿᴬᵂ", category: "US| SPORTS"),               // 3
        .init(name: "US: Cartoon Network", category: "US| ENTERTAINMENT"),        // 4
        .init(name: "UFC 1 | Jones vs Miocic Sat 16 Nov 22:00", category: "US| UFC PPV"), // 5
        .init(name: "NEXT | Boxing 2: Canelo vs Mbilli", category: "US| PPV"),    // 6
        .init(name: "US: Cooking Channel", category: "US| LIFESTYLE"),            // 7
        .init(name: "FR: Télétoon+", category: "FR| ENFANTS")                     // 8
    ]

    private func tags(_ suggestions: [Index.Suggestion]) -> [String] {
        suggestions.map { "\($0.tag.facet.rawValue):\($0.tag.value)=\($0.count)" }
    }

    func testAChannelCarriesEveryTagItsNameAndCategorySupport() {
        let index = Index(entries: lineup)
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "kids")]), [0, 1, 4, 8])
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "kids"), Tag(.genre, "documentary")]), [1])
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "kids"), Tag(.country, "gb")]), [0, 1])
        XCTAssertEqual(index.matches(tags: [Tag(.quality, "4k")]), [0])
        // A league is its sport, and every sport is the sport genre.
        XCTAssertEqual(index.matches(tags: [Tag(.league, "mlb")]), [3])
        XCTAssertEqual(index.matches(tags: [Tag(.sport, "baseball")]), [3])
        XCTAssertEqual(index.matches(tags: [Tag(.sport, "fight")]), [5, 6])
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "sport")]), [2, 3, 5, 6])
        XCTAssertEqual(index.matches(tags: [Tag(.kind, "ppv"), Tag(.league, "ufc")]), [5])
        XCTAssertEqual(index.matches(tags: [Tag(.kind, "upcoming")]), [6])
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "cooking")]), [7])
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "opera")]), [])
        XCTAssertEqual(index.matches(), Array(0..<9))
    }

    func testTypedTermsNarrowByWordPrefixAndByATagsOwnWords() {
        let index = Index(entries: lineup)
        XCTAssertEqual(index.matches(text: "sky sp"), [2])
        XCTAssertEqual(index.matches(text: "SKY  main"), [2])
        XCTAssertEqual(index.matches(text: "net"), [3, 4])
        // `kids` also finds channels tagged kids that never say so.
        XCTAssertEqual(index.matches(text: "kids"), [0, 1, 4, 8])
        XCTAssertEqual(index.matches(text: "cartoon"), [0, 1, 4, 8])
        XCTAssertEqual(index.matches(text: "teletoon"), [8])
        XCTAssertEqual(index.matches(text: "kids", tags: [Tag(.country, "us")]), [4])
        // Tags the name only decorates are not words of the channel.
        XCTAssertEqual(index.matches(text: "raw"), [])
        XCTAssertEqual(index.matches(text: "zzz"), [])
        XCTAssertEqual(index.matches(text: "  "), Array(0..<9))
    }

    func testSuggestionsAreCountedWithinTheCurrentFiltersMostUsedFirst() {
        let index = Index(entries: lineup)
        XCTAssertEqual(tags(index.suggestions(limit: 4)), [
            "country:us=5", "genre:kids=4", "genre:sport=4", "country:gb=3"
        ])
        XCTAssertEqual(tags(index.suggestions(tags: [Tag(.genre, "kids")])), [
            "country:gb=2", "quality:4k=1", "genre:documentary=1", "genre:entertainment=1", "country:fr=1", "country:us=1"
        ])
        // What is being typed completes to tags; a tag every match already has is not offered.
        XCTAssertEqual(tags(index.suggestions(text: "k")), ["genre:kids=4"])
        // Another word for a tag offers it once enough is typed: `ki` is not `KINO`, movies.
        XCTAssertEqual(tags(index.suggestions(text: "car")), [])
        XCTAssertEqual(tags(index.suggestions(text: "cart")), ["genre:kids=4"])
        XCTAssertEqual(tags(index.suggestions(text: "sky m")), [])
        XCTAssertEqual(tags(index.suggestions(text: "us ", limit: 2)), ["genre:sport=3", "kind:event=2"])
    }

    func testALineupsOwnWordsAreSuggestedOnlyWhenTypedAndOnlyFromChannels() {
        var entries = lineup
        for number in 0..<25 {
            entries.append(.init(name: "UK: Sky Cinema \(number)", category: "UK| MOVIES"))
            entries.append(.init(name: "NEXT | Sky Bet Sat 16 Nov \(number)", category: "UK| PPV"))
        }
        let index = Index(entries: entries)
        XCTAssertFalse(index.suggestions(limit: 100).contains { $0.tag.facet == .word })
        XCTAssertEqual(tags(index.suggestions(text: "sk")), ["word:sky=51"])
        XCTAssertEqual(index.matches(tags: [Tag(.word, "sky")]).count, 51)
        // Event slots are searched but their words are not offered.
        XCTAssertEqual(index.matches(text: "nov").count, 26)
        XCTAssertEqual(tags(index.suggestions(text: "no")), [])
        XCTAssertEqual(tags(index.suggestions(text: "be")), [])
    }

    func testAdultChannelsAreNeverKidsOrFamilyAndStayOutUnlessAskedFor() {
        let adult = LiveTVChannelTagVocabulary.adult
        let index = Index(entries: [
            .init(name: "US: Disney Junior", category: "US| KIDS"),                         // 0
            .init(name: "US: HBO Family HD", category: "US| MOVIES"),                       // 1
            .init(name: "US: Cartoon Network & Adult Swim", category: "US| ENTERTAINMENT"), // 2
            .init(name: "US: Sex and the City 4K", category: "US| 24/7"),                   // 3
            .init(name: "XX: Kids Next Door", category: "XX| LATE", isAdult: true),         // 4
            .init(name: "XX: Family Fun", category: "XX| XXX"),                             // 5
            .init(name: "XX: Hustler TV", category: "XX| LATE")                             // 6
        ])
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "kids")]), [0, 2])
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "family")]), [1])
        XCTAssertEqual(index.matches(text: "kids"), [0, 2])
        XCTAssertEqual(index.matches(), [0, 1, 2, 3])
        XCTAssertEqual(index.matches(text: "hustler"), [])
        XCTAssertEqual(index.matches(tags: [adult]), [])
        XCTAssertFalse(index.suggestions(limit: 100).contains { $0.tag == adult })

        XCTAssertEqual(index.matches(tags: [adult], includingAdult: true), [4, 5, 6])
        XCTAssertEqual(index.matches(includingAdult: true), Array(0..<7))
        // Asking for adult channels still never makes one a kids' or family channel.
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "kids")], includingAdult: true), [0, 2])
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "family")], includingAdult: true), [1])
        XCTAssertEqual(index.matches(text: "kids", includingAdult: true), [0, 2, 4])
    }

    func testALargeLineupAnswersEachKeystrokeQuickly() {
        let genres = ["KIDS", "SPORTS", "NEWS", "MOVIES", "DOCUMENTARY", "MUSIC"]
        let entries = (0..<60_000).map {
            Index.Entry(name: "UK: Station \($0 % 1_499) Sky \($0)", category: "UK| \(genres[$0 % genres.count])")
        }
        let index = Index(entries: entries)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for text in ["s", "sk", "sky", "sky 1", "sky 12", "station 7 k", "kids"] {
                _ = index.matches(text: text, tags: [Tag(.country, "gb")])
                _ = index.suggestions(text: text, tags: [Tag(.country, "gb")])
            }
        }
        XCTAssertEqual(index.matches(tags: [Tag(.genre, "kids")]).count, 10_000)
        // Seven keystrokes in an unoptimised build; a release build answers each in well under a millisecond.
        XCTAssertLessThan(elapsed, .milliseconds(700))
        try? "\(elapsed)".write(toFile: "/tmp/plozz-search-60k.txt", atomically: true, encoding: .utf8)
    }
}

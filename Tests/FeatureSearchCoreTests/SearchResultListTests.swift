import CoreModels
import FeatureSearchCore
import XCTest

final class SearchResultListTests: XCTestCase {
    private let english = Locale(identifier: "en_US")

    func testARepeatedResultKeepsItsFirstPlace() {
        let list = list(.init(kind: .topResults, items: [movie("a"), movie("b"), movie("a", title: "Again")]))
        XCTAssertEqual(list.titleIDs, ["a", "b"])
        XCTAssertEqual(list.groups.map(\.tiles), [[.title("a"), .title("b")]])
        XCTAssertEqual(list.titles["a"]?.title, "a")
    }

    func testKnownTitlesHoldTheirPlaceWhileFocusedAndNewOnesFollow() {
        var order = SearchFocusOrder()
        order.update(["a", "b"], isFocused: false)
        XCTAssertEqual(order.ids, [])
        order.update(["a", "b"], isFocused: true)
        order.update(["c", "b", "a", "d"], isFocused: true)
        XCTAssertEqual(order.ids, ["a", "b", "c", "d"])

        let section = SearchSection(kind: .topResults, items: [movie("c"), movie("b"), movie("e")])
        XCTAssertEqual(list(section, heldOrder: order.ids).titleIDs, ["b", "c", "e"], "A title that went away is dropped")
        order.update(["a"], isFocused: false)
        XCTAssertEqual(list(section, heldOrder: order.ids).titleIDs, ["c", "b", "e"])
    }

    func testSectionsFollowTheResultGroups() {
        let music = [MusicSearchHit.artist(.init(id: "artist", name: "Artist"))]
        let section = SearchSection(kind: .topResults, items: [movie("a"), movie("b"), movie("c")], music: music)
        let list = list(section, columns: 2)
        XCTAssertEqual(list.groups.map(\.id), [.video, .music, .more])
        XCTAssertEqual(list.groups.map(\.tiles), [
            [.title("a"), .title("b")], [.music(music[0].id)], [.title("c")]
        ])
        XCTAssertEqual(list.groups.map { $0.title != nil }, [true, true, true])
        let withoutMusic = SearchResultList(section: section, columns: 2, showsMusic: false, showsPeople: true) { _ in nil }
        XCTAssertEqual(withoutMusic.groups.map(\.id), [.video, .more])
        XCTAssertEqual(SearchResultList(section: nil, columns: 2, showsMusic: true, showsPeople: true) { _ in nil }.groups, [])
    }

    func testCaptions() {
        var film = movie("a")
        film.productionYear = 2024
        XCTAssertEqual(caption(film), "Movie · 2024")
        film.isPlayed = true
        XCTAssertEqual(caption(film), "Movie · 2024", "The corner mark says so, if the viewer wants it")

        let episode = MediaItem(id: "e", title: "Pilot", kind: .episode)
        XCTAssertEqual(caption(episode, detail: "S1, E1 · Pilot"), "S1, E1 · Pilot")
        XCTAssertEqual(caption(episode), "Episode")

        var series = MediaItem(id: "s", title: "Show", kind: .series, productionYear: 2019)
        series.availability = .partiallyAvailable
        XCTAssertEqual(caption(series), "Series · 2019 · More Seasons")

        XCTAssertNil(caption(MediaItem(id: "f", title: "Folder", kind: .folder)))
    }

    private func movie(_ id: String, title: String? = nil) -> MediaItem {
        MediaItem(id: id, title: title ?? id, kind: .movie)
    }

    private func caption(_ item: MediaItem, detail: String? = nil) -> String? {
        SearchResultList.caption(for: item, episodeDetail: detail, locale: english)
    }

    private func list(_ section: SearchSection, columns: Int = 6, heldOrder: [String] = []) -> SearchResultList {
        SearchResultList(section: section, columns: columns, heldOrder: heldOrder, showsMusic: true, showsPeople: true) { _ in nil }
    }
}

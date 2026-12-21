#if os(iOS)
@testable import FeatureLiveTV
import FeatureLiveTVCore
import XCTest

/// iOS Live TV search carries the tvOS search guide's controls: the time the search covers (chosen, or said in the words) is part
/// of what a programme search answers, so another time starts a new search, and the subject names what was said.
@MainActor
final class LiveTVSearchControlsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testTimeSaidInTheWordsIsTheSearchWindow() {
        XCTAssertEqual(LiveTVSearchPhrase("smurfs now").window, .now)
        XCTAssertEqual(LiveTVSearchPhrase("smurfs tonight").window, .tonight)
        XCTAssertNil(LiveTVSearchPhrase("smurfs").window)
        XCTAssertEqual(LiveTVSearchPhrase.subject(of: "Smurfs now"), "Smurfs")
    }

    func testStandardWindowCoversNowAndTheNextThreeHours() {
        XCTAssertEqual(LiveTVSearchWindow.standard, .hours(3))
        let span = LiveTVSearchWindow.standard.interval(at: now)
        XCTAssertEqual(span.start, now)
        XCTAssertGreaterThan(span.duration, 2.5 * 3_600)
        XCTAssertLessThanOrEqual(span.duration, 3 * 3_600)
    }

    func testAnotherWindowIsANewProgrammeSearch() {
        let channel = LiveTVPrototypeChannel(
            id: "c", number: 1, name: "C", category: "Test", symbol: "tv", accent: 0, source: .plozz, tagline: "")
        let model = LiveTVPrototypeModel(now: now, channels: [channel])
        let imports = LiveTVPrototypeImportModel(loader: NoLoader())
        let tonight = LiveTVProgramSearchView.request(query: "news", model: model, imports: imports, window: .tonight)
        XCTAssertFalse(tonight.answers(
            LiveTVProgramSearchView.request(query: "news", model: model, imports: imports, window: .now)))
        XCTAssertTrue(tonight.answers(
            LiveTVProgramSearchView.request(query: "news", model: model, imports: imports, window: .tonight)))
        XCTAssertFalse(tonight.answers(LiveTVProgramSearchView.request(query: "news", model: model, imports: imports)))
    }

    func testSearchScopesAreDistinct() {
        XCTAssertEqual(Set([PrototypeSearchScope.all, .channels, .programs]).count, 3)
    }

    func testHide247RemovesLoopChannelsFromActiveSearchGuide() {
        let linear = LiveTVPrototypeChannel(
            id: "linear", number: 1, name: "Comedy HD", category: "Comedy", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            configuredSourceID: "s")
        let loop = LiveTVPrototypeChannel(
            id: "loop", number: 2, name: "24/7: Seinfeld", category: "24/7", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            configuredSourceID: "s", loopTitle: "Seinfeld")
        let model = LiveTVPrototypeModel(now: now, channels: [linear, loop])
        let interval = LiveTVSearchWindow.standard.interval(at: now)
        let airing = LiveTVPrototypeProgram(
            id: "p1", channelID: "linear", title: "Seinfeld", subtitle: "",
            start: now.addingTimeInterval(-60), end: now.addingTimeInterval(1_740))

        model.query = "seinfeld"
        var guide = LiveTVSearchGuide(programs: [airing], query: "seinfeld", window: .standard, interval: interval, now: now)
        guide.includesNamedChannels = true
        guide.namedChannelIDs = model.visibleChannels.map(\.id)
        model.setSearchGuide(guide)

        XCTAssertEqual(model.guideRowIDs.map(\.channelID), ["linear", "loop"])
        XCTAssertEqual(model.searchGuideAiringCount, 2)

        model.searchIncludesLoopChannels = false
        XCTAssertEqual(model.guideRowIDs.map(\.channelID), ["linear"])
        XCTAssertEqual(model.searchGuideAiringCount, 1)
    }

    private struct NoLoader: LiveTVSourceLoading {
        func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport { throw LiveTVSourceImportError.downloadFailed }
        func loadGuide(from url: URL, channels: [LiveTVPrototypeChannel], now: Date) async throws -> LiveTVGuideImport {
            throw LiveTVSourceImportError.downloadFailed
        }
    }
}
#endif

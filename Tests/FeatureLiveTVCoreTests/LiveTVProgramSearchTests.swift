#if DEBUG
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVProgramSearchTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_767_225_600)

    func testGeneratedSearchLoadsRequestedRangeRatherThanPublishedWindow() async throws {
        let imports = LiveTVPrototypeImportModel(loader: ProgramSearchNoNetworkLoader())
        let model = LiveTVPrototypeModel(now: now, channels: [])
        let channels = [channel("library", source: .plozz), channel("hidden", source: .plozz)]
        try imports.setGeneratedCatalog(
            channels: channels,
            programs: [program("cached", channelID: "library", title: "Stale Needle")], into: model
        )
        model.setScanHiddenChannelIDs(["hidden"])
        let requestedRange = DateInterval(start: now.addingTimeInterval(2 * 86_400), duration: 3_600)
        let expected = program("future", channelID: "library", title: "Future Needle", offset: 2 * 86_400)
        var calls = 0
        imports.generatedProgramLoader = { ids, range in
            calls += 1
            XCTAssertEqual(ids, ["library"])
            XCTAssertEqual(range, requestedRange)
            return [expected]
        }
        let found = try await imports.searchPrograms(
            query: "Needle", range: requestedRange, allowedChannelIDs: Set(channels.map(\.id)), catalog: model
        )
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(found, [expected])
        XCTAssertEqual(model.currentProgram(for: "library")?.title, "Stale Needle",
                       "Searching must not replace the visible guide window.")
    }

    func testGeneratedLoaderFailureIsNotReportedAsAnEmptySuccessfulSearch() async throws {
        let imports = LiveTVPrototypeImportModel(loader: ProgramSearchNoNetworkLoader())
        let model = LiveTVPrototypeModel(now: now, channels: [])
        try imports.setGeneratedCatalog(channels: [channel("library", source: .plozz)], programs: [], into: model)
        imports.generatedProgramLoader = { _, _ in throw LiveTVCacheError.unavailable }
        do {
            _ = try await imports.searchPrograms(
                query: "Needle", range: .init(start: now, duration: 3_600), catalog: model
            )
            XCTFail("Schedule errors must surface to the search UI.")
        } catch {
            XCTAssertEqual(error as? LiveTVCacheError, .unavailable)
        }
    }

    func testExplicitSearchIDsCannotReintroduceManuallyOrScanHiddenChannels() async throws {
        let channels = [channel("manual", source: .plex), channel("scan", source: .plozz), channel("shown", source: .emby)]
        let model = LiveTVPrototypeModel(now: now, channels: channels)
        try model.replacePrograms(channels.map { program($0.id, channelID: $0.id, title: "Needle") })
        XCTAssertTrue(model.hideChannel(channels[0]))
        model.setScanHiddenChannelIDs(["scan"])
        let imports = LiveTVPrototypeImportModel(loader: ProgramSearchNoNetworkLoader())
        let results = try await imports.searchPrograms(
            query: "Needle", range: .init(start: now, duration: 3_600),
            allowedChannelIDs: Set(channels.map(\.id)), catalog: model
        )
        XCTAssertEqual(results.map(\.channelID), ["shown"])
    }

    func testPublishedCachedServerAndLibraryProgrammesAreSearchableWithoutIPTVOrNetworking() async throws {
        let kinds: [LiveTVPrototypeSource] = [.jellyfin, .plex, .emby, .plozz, .iptv]
        let channels = kinds.map { channel($0.rawValue, source: $0) }
        let model = LiveTVPrototypeModel(now: now, channels: channels)
        try model.replacePrograms(channels.map { program($0.id, channelID: $0.id, title: "Morning Report") })
        let loader = ProgramSearchNoNetworkLoader()
        let imports = LiveTVPrototypeImportModel(loader: loader)
        let found = try await imports.searchPrograms(
            query: "mor rep", range: .init(start: now, duration: 3_600),
            allowedChannelIDs: model.programmeSearchChannelIDs, catalog: model
        )
        XCTAssertEqual(Set(found.map(\.channelID)), ["jellyfin", "plex", "emby", "plozz"])
        let requests = await loader.requests
        XCTAssertEqual(requests, 0)
    }

    func testNativeAllowedIDsAreAppliedBeforeTheResultLimit() async throws {
        let model = LiveTVPrototypeModel(now: now, channels: [
            channel("denied", source: .plex), channel("allowed", source: .plozz)
        ])
        let early = (0..<600).map {
            program("early-\($0)", channelID: "denied", title: "Needle", offset: Double($0))
        }
        try model.replacePrograms(early + [program("wanted", channelID: "allowed", title: "Needle", offset: 1_000)])
        let imports = LiveTVPrototypeImportModel(loader: ProgramSearchNoNetworkLoader())
        let found = try await imports.searchPrograms(
            query: "Needle", range: .init(start: now, duration: 7_200), limit: 1,
            allowedChannelIDs: ["allowed"], catalog: model
        )
        XCTAssertEqual(found.map(\.id), ["wanted"])
    }

    func testGeneratedSchedulePublicationAdvancesSearchRevisionAndReplacesTitles() async throws {
        let imports = LiveTVPrototypeImportModel(loader: ProgramSearchNoNetworkLoader())
        let model = LiveTVPrototypeModel(now: now, channels: [])
        let channel = channel("library", source: .plozz)
        let initial = program("slot", channelID: channel.id, title: "Old title")
        try imports.setGeneratedCatalog(channels: [channel], programs: [initial], into: model)
        let revision = imports.catalogRevision
        let modelRevision = model.catalogRevision
        let first = try await imports.searchPrograms(
            query: "Old", range: .init(start: now, duration: 3_600), catalog: model
        )
        XCTAssertEqual(first.map(\.id), ["slot"], "Published/native duplicates must be coalesced.")
        try imports.setGeneratedCatalog(
            channels: [channel], programs: [program("slot", channelID: channel.id, title: "Replacement")], into: model
        )
        XCTAssertGreaterThan(imports.catalogRevision, revision)
        XCTAssertGreaterThan(model.catalogRevision, modelRevision)
        let obsolete = try await imports.searchPrograms(
            query: "Old", range: .init(start: now, duration: 3_600), catalog: model
        )
        let current = try await imports.searchPrograms(
            query: "Replacement", range: .init(start: now, duration: 3_600), catalog: model
        )
        XCTAssertTrue(obsolete.isEmpty)
        XCTAssertEqual(current.map(\.title), ["Replacement"])
    }

    func testUnchangedProgrammePublicationDoesNotAdvanceModelRevision() throws {
        let model = LiveTVPrototypeModel(now: now, channels: [channel("native", source: .emby)])
        let programs = [program("slot", channelID: "native", title: "Title")]
        try model.replacePrograms(programs)
        let revision = model.catalogRevision
        try model.replacePrograms(programs)
        XCTAssertEqual(model.catalogRevision, revision)
    }

    func testBoundedMergeKeepsEarliestDistinctResultsInStableOrder() {
        let programs = (0..<1_000).map {
            program("slot-\($0)", channelID: "native", title: "Title", offset: Double($0 % 37))
        }
        var result = LiveTVProgramSearchResults(limit: 17)
        for program in programs.reversed() { result.insert(program); result.insert(program) }
        let expected = programs.sorted { ($0.start, $0.id) < ($1.start, $1.id) }.prefix(17)
        XCTAssertEqual(result.sorted, Array(expected))
        var empty = LiveTVProgramSearchResults(limit: 0)
        empty.insert(programs[0])
        XCTAssertTrue(empty.sorted.isEmpty)
    }

    func testSearchMatcherUsesBoundedCaseInsensitiveWordPrefixes() {
        XCTAssertTrue(LiveTVProgramSearchMatcher("morn réport").matches("MORNING regional report"))
        XCTAssertFalse(LiveTVProgramSearchMatcher("missing").matches("Morning report"))
        XCTAssertFalse(LiveTVProgramSearchMatcher(" ... ").matches("Anything"))
        XCTAssertEqual(LiveTVProgramSearchMatcher(String(repeating: "word ", count: 1_000)).tokens.count, 12)
    }

    func testSubmittedProgrammeTextKeepsTitleWordsAndAppliesTonight() async throws {
        let model = LiveTVPrototypeModel(now: now, channels: [channel("native", source: .plex)])
        try model.replacePrograms([
            program("afternoon", channelID: "native", title: "Sunday Night Football", offset: 14 * 3_600),
            program("evening", channelID: "native", title: "Sunday Night Football", offset: 20 * 3_600),
            program("literal", channelID: "native", title: "The Tonight Show", offset: 13 * 3_600)
        ])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let imports = LiveTVPrototypeImportModel(loader: ProgramSearchNoNetworkLoader())
        let tonight = try await imports.searchGuideProgrammes(
            "Sunday Night Football tonight", now: now, calendar: calendar, catalog: model
        )
        XCTAssertEqual(tonight.reading?.text, "Sunday Night Football")
        XCTAssertEqual(tonight.programmes.map(\.id), ["evening"])
        let literal = try await imports.searchGuideProgrammes(
            "When is The Tonight Show on?", now: now, calendar: calendar, catalog: model
        )
        XCTAssertEqual(literal.programmes.map(\.id), ["literal"])
        XCTAssertNil(literal.reading?.time)
    }

    func testNextGameQuestionsUseFutureStartsAndBothCommonWordOrders() async throws {
        let model = LiveTVPrototypeModel(now: now, channels: [channel("native", source: .plex)])
        try model.replacePrograms([
            program("live", channelID: "native", title: "Toronto Blue Jays at Boston"),
            program("next", channelID: "native", title: "Toronto Blue Jays at Boston", offset: 3_600),
            program("later", channelID: "native", title: "Toronto Blue Jays at New York", offset: 7_200)
        ])
        let imports = LiveTVPrototypeImportModel(loader: ProgramSearchNoNetworkLoader())
        for question in ["When do the Jay’s play next?", "When is the next Blue Jays game?"] {
            let match = try await imports.searchGuideProgrammes(
                question, now: now, calendar: .current, limit: 1, catalog: model
            )
            XCTAssertEqual(match.reading?.time, .future(after: now, leadsWithNext: true))
            XCTAssertEqual(match.programmes.map(\.id), ["next"], question)
        }
    }

    func testLoadedTimeConstraintsApplyBeforeLimit() async throws {
        let model = LiveTVPrototypeModel(now: now, channels: [channel("native", source: .plex)])
        try model.replacePrograms([
            program("before", channelID: "native", title: "Report", offset: -3_600),
            program("starts-now", channelID: "native", title: "Report"),
            program("next", channelID: "native", title: "Report", offset: 0.5)
        ])
        let imports = LiveTVPrototypeImportModel(loader: ProgramSearchNoNetworkLoader())
        let range = DateInterval(start: now, duration: 3_600)
        let onNow = try await imports.searchPrograms(
            query: "report", range: range, limit: 1, catalog: model, time: .instant(now)
        )
        let next = try await imports.searchPrograms(
            query: "report", range: range, limit: 1, catalog: model, time: .future(after: now, leadsWithNext: true)
        )
        XCTAssertEqual(onNow.map(\.id), ["starts-now"])
        XCTAssertEqual(next.map(\.id), ["next"])
    }

    func testCachedMetadataSearchHonoursTheTimeWindowAndChannelScopeBeforeLimit() async throws {
        let visible = channel("visible", source: .plex)
        let hidden = channel("hidden", source: .plex)
        let model = LiveTVPrototypeModel(now: now, channels: [visible, hidden])
        func listing(_ id: String, _ channelID: String, start: TimeInterval, end: TimeInterval)
            -> LiveTVPrototypeProgram {
            .init(
                id: id, channelID: channelID, title: "The voyage", subtitle: "Final Frontier",
                start: now.addingTimeInterval(start), end: now.addingTimeInterval(end),
                details: .init(description: "Featuring William Shatner")
            )
        }
        try model.replacePrograms([
            listing("ends-at-boundary", visible.id, start: -3_600, end: 0),
            listing("hidden", hidden.id, start: -60, end: 60),
            listing("overlaps-window", visible.id, start: -30, end: 30),
            listing("later", visible.id, start: 60, end: 120),
            listing("starts-at-boundary", visible.id, start: 120, end: 180)
        ])
        XCTAssertTrue(model.hideChannel(hidden))
        let loader = ProgramSearchNoNetworkLoader()
        let imports = LiveTVPrototypeImportModel(loader: loader)

        let first = try await imports.searchPrograms(
            query: "front shat", range: .init(start: now, duration: 120), limit: 1,
            allowedChannelIDs: [visible.id, hidden.id], catalog: model
        )
        XCTAssertEqual(first.map(\.id), ["overlaps-window"])

        let found = try await imports.searchPrograms(
            query: "shatner", range: .init(start: now, duration: 120), catalog: model
        )
        XCTAssertEqual(found.map(\.id), ["overlaps-window", "later"])
        let requests = await loader.requests
        XCTAssertEqual(requests, 0)
    }

    func testProgrammeMetadataSupportsPrefixesAcrossAllSearchableFields() {
        let listing = LiveTVPrototypeProgram(
            id: "slot", channelID: "native", title: "Star Trek", subtitle: "Final Frontier",
            start: now, end: now.addingTimeInterval(3_600),
            details: .init(
                description: "Featuring William Shatner", episode: "Voyage 42",
                categories: ["Science Fiction", "Adventure"], languages: ["English", "Français"], rating: "PG"
            )
        )

        XCTAssertTrue(LiveTVProgramSearchMatcher("Trek").matches(listing))
        XCTAssertTrue(LiveTVProgramSearchMatcher("front voy adv franc pg shat").matches(listing))
        XCTAssertTrue(LiveTVProgramSearchMatcher("science English").matches(listing))
        XCTAssertTrue(LiveTVProgramSearchMatcher("trek fron shat voy sci fran pg").matches(listing))
        XCTAssertFalse(LiveTVProgramSearchMatcher("trek shatner missing").matches(listing))
        XCTAssertFalse(LiveTVProgramSearchMatcher(" ... ").matches(listing))
    }

    private func channel(_ id: String, source: LiveTVPrototypeSource) -> LiveTVPrototypeChannel {
        .init(id: id, number: 1, name: id, category: "Test", symbol: "tv", accent: 0, source: source, tagline: "Test")
    }

    private func program(
        _ id: String, channelID: String, title: String, offset: TimeInterval = 0
    ) -> LiveTVPrototypeProgram {
        .init(
            id: id, channelID: channelID, title: title, subtitle: "",
            start: now.addingTimeInterval(offset), end: now.addingTimeInterval(offset + 3_600)
        )
    }
}

private actor ProgramSearchNoNetworkLoader: LiveTVSourceLoading {
    private(set) var requests = 0
    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        requests += 1
        throw LiveTVSourceImportError.downloadFailed
    }
    func loadGuide(from url: URL, channels: [LiveTVPrototypeChannel], now: Date) async throws -> LiveTVGuideImport {
        requests += 1
        throw LiveTVSourceImportError.downloadFailed
    }
}
#endif

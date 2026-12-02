#if DEBUG && canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import MetadataKit
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import CoreUI
@testable import FeatureLiveTV
@testable import FeatureLiveTVCore

/// The real IPTV guide mark read path: rows read the identity the sync writer committed and the prepared pair it built, offline.
/// These are functional assertions and operation counts, not guide-open timings.
@MainActor
final class LiveTVGuideStationMarkReadPathTests: XCTestCase {
    private var directory: URL!
    private var savedPreparedDirectory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("StationMark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        savedPreparedDirectory = PreparedChannelLogoStore.directory
        PreparedChannelLogoStore.directory = directory.appendingPathComponent("prepared")
    }

    override func tearDownWithError() throws {
        PreparedChannelLogoStore.directory = savedPreparedDirectory
        try? FileManager.default.removeItem(at: directory)
    }

    private struct SavedLineupProvider: ServerLiveTVProviding {
        let channels: [ServerLiveTVChannel]
        func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? {
            ServerLiveTVCatalogSnapshot(channels: channels, supportsGuide: true)
        }
        func liveTVAvailability() async throws -> ServerLiveTVAvailability { .init(status: .available, channelCount: channels.count) }
        func liveTVChannels() async throws -> [ServerLiveTVChannel] { XCTFail("must not fetch"); return [] }
        func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] { [] }
        func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease { throw CancellationError() }
    }

    private final class Loads: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func record() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private func pngData() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 160, height: 80)).pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 20, y: 10, width: 120, height: 60))
            UIColor.white.setFill()
            context.fill(CGRect(x: 50, y: 30, width: 60, height: 20))
        }
    }

    private func render(_ channel: LiveTVPrototypeChannel, marks: LiveTVGuideStationMarks, theme: ThemePalette) throws -> Data {
        let mark = PrototypeStationMark(
            channel: channel, plateSize: CGSize(width: 252, height: 82), cornerRadius: PrototypeLayout.rowRadius,
            usesBareLogo: true, usesSyncedMarks: true)
            .environment(\.liveTVGuideStationMarks, marks)
            .environment(\.themePalette, theme)
            .frame(width: 252, height: 82)
            .background(Color.black)
        let renderer = ImageRenderer(content: mark)
        renderer.scale = 1
        return try XCTUnwrap(renderer.uiImage?.pngData())
    }

    func testSyncedRowHitMissAndThemeSwitchReadOnlyMemory() async throws {
        let store = LiveTVChannelLogoStore(fileURL: directory.appendingPathComponent("logos.json"))
        let service = LiveTVChannelLogoService(
            store: store, directory: TMDbNetworkDirectory(fileURL: directory.appendingPathComponent("networks.json")),
            wikidata: WikidataLogoDirectory(fileURL: directory.appendingPathComponent("wikidata.json")),
            accessProvider: { .disabled })
        let source = LiveTVServerSource(id: "source-1", name: "Sync", accountID: "account-1")
        let iconURL = URL(string: "https://example.test/\(UUID().uuidString)/channel.png")!
        let missURL = URL(string: "https://example.test/\(UUID().uuidString)/unprepared.png")!
        let hitID = LiveTVServerCatalog.channelID(source: source, nativeID: "7")
        let missID = LiveTVServerCatalog.channelID(source: source, nativeID: "8")
        XCTAssertTrue(store.setOverride(.url(iconURL), for: LiveTVChannelLogoKey(sourceID: source.id, channelID: hitID)))
        XCTAssertTrue(store.setOverride(.url(missURL), for: LiveTVChannelLogoKey(sourceID: source.id, channelID: missID)))
        let provider = SavedLineupProvider(channels: [
            ServerLiveTVChannel(id: "7", name: "Sync Channel"), ServerLiveTVChannel(id: "8", name: "Missing Logo")])
        let scope = LiveTVSyncArtworkWriter.Scope(
            accountIDs: [source.accountID],
            resolver: { _ in LiveTVAuthorizedServerProvider(accountID: "account-1", authorizationID: "auth", kind: .iptv, provider: provider) },
            sources: { [source] }, isCurrent: { true })

        let cache = ThemedChannelLogoArtworkCache(capacity: 10)
        let index = LiveTVGuideStationMarkIndex()
        let data = pngData()
        let downloads = Loads()
        let writer = LiveTVSyncArtworkWriter(cache: cache, logoService: service, logoData: { url in
            downloads.record()
            // Only the first logo is downloadable: the second stays unprepared (a miss).
            return url == iconURL ? data : nil
        }, stationMarks: index)
        let summary = await writer.publish(
            LiveTVGuideRefreshResult(committedInputs: [
                "account-1": SavedGuideCommittedInputs(lineupRevision: "r", changedLineupChannelIDs: ["7", "8"])]),
            scope: scope)
        XCTAssertEqual(summary.built, 1)
        XCTAssertEqual(summary.unavailable, 1)
        XCTAssertTrue(index.covers(sourceID: source.id))

        func channel(_ id: String, _ name: String) -> LiveTVPrototypeChannel {
            LiveTVPrototypeChannel(
                id: id, number: 1, name: name, category: "Live TV", symbol: "tv", accent: 0, source: .iptv, tagline: "",
                configuredSourceID: source.id)
        }
        let hit = channel(hitID, "Sync Channel"), miss = channel(missID, "Missing Logo")
        let marks = LiveTVGuideStationMarks(index: index, cache: cache)
        XCTAssertEqual(marks.read(hit), .logo(ThemedChannelLogoIdentity(url: iconURL, providerRequestsDarkBackground: false), regionLabel: nil))
        XCTAssertEqual(marks.read(miss), .name)

        let downloadsBeforeRender = downloads.value
        let hitDark = try render(hit, marks: marks, theme: .dark)
        let hitLight = try render(hit, marks: marks, theme: .light)
        let missDark = try render(miss, marks: marks, theme: .dark)
        XCTAssertNotEqual(hitDark, missDark, "a prepared logo and the safe name text draw differently")
        XCTAssertNotEqual(hitLight, missDark, "the light variant of the same pair draws from the same lookup")
        XCTAssertEqual(downloads.value, downloadsBeforeRender, "rendering never downloads")
        for theme in [ChannelLogoExtraction.Theme.dark, .light] {
            XCTAssertNotNil(cache.prepared(for: ThemedChannelLogoIdentity(url: iconURL, providerRequestsDarkBackground: false), theme: theme))
            XCTAssertNil(
                ChannelLogoExtractionLoader.cached(url: iconURL, providerRequestsDarkBackground: false, theme: theme),
                "the row never went through the async loader")
        }

        // A channel of another provider keeps its own path; revocation drops everything the writer committed.
        let playlist = LiveTVPrototypeChannel(
            id: "playlist-1", number: 2, name: "Playlist", category: "Live TV", symbol: "tv", accent: 0, source: .iptv,
            tagline: "", configuredSourceID: "playlist-source")
        XCTAssertEqual(marks.read(playlist), .unsynced)
        index.revoke()
        XCTAssertEqual(marks.read(hit), .unsynced)
        XCTAssertFalse(index.hasCommitted(accountID: "account-1"))
    }

    private enum CTVCase: String {
        case valid, absent, unusablePath, monochrome, bothAbsent, undecodable
    }

    private static let ctvName = "CTV News Channel"
    // Gzip JSONL: {"id":673,"name":"CTV News Channel"}. No stored match is seeded.
    private static let ctvExport = Data(base64Encoded: "H4sIAAAAAAAC/6tWykxRsjIzN9ZRykvMTVWyUnIOCVPwSy0vVnDOSMzLS81RquUCAHQ6wB8lAAAA")!

    private func fixtureInk(_ colours: [UIColor]) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 256, height: 120), format: format).pngData { context in
            for (offset, colour) in colours.enumerated() {
                colour.setFill()
                context.fill(CGRect(x: 20 + offset * 160, y: 20, width: offset == 0 ? 124 : 56, height: 80))
            }
        }
    }

    func testImportArtworkClassifiesDarkLightColourAndUnknown() throws {
        let black = fixtureInk([.black]), white = fixtureInk([.white]), colour = fixtureInk([.black, .systemRed])
        let dark = try XCTUnwrap(ChannelLogoExtraction.analyze(data: black))
        let light = try XCTUnwrap(ChannelLogoExtraction.analyze(data: white))
        let mixed = try XCTUnwrap(ChannelLogoExtraction.analyze(data: colour))
        XCTAssertEqual(ChannelLogoExtraction.treatment(for: dark.darkShare), .whole)
        XCTAssertEqual(ChannelLogoExtraction.treatment(for: dark.lightShare), .unchanged)
        XCTAssertEqual(ChannelLogoExtraction.treatment(for: light.darkShare), .unchanged)
        XCTAssertEqual(ChannelLogoExtraction.treatment(for: light.lightShare), .whole)
        XCTAssertEqual(ChannelLogoExtraction.treatment(for: mixed.darkShare), .inkOnly)
        XCTAssertEqual(LiveTVLogoColourMeasurer.isMonochrome(data: black), true)
        XCTAssertEqual(LiveTVLogoColourMeasurer.isMonochrome(data: white), true)
        XCTAssertEqual(LiveTVLogoColourMeasurer.isMonochrome(data: colour), false)
        XCTAssertNil(LiveTVLogoColourMeasurer.isMonochrome(data: Data([0])))
        XCTAssertNil(ChannelLogoExtraction.analyze(data: Data([0])))
    }

    func testCTVValidTMDBAndWarmPreparedPair() async throws { try await traceCTV(.valid) }
    func testCTVAbsentTMDBFallsThroughToCommons() async throws { try await traceCTV(.absent) }
    func testCTVUnusableTMDBPathFallsThroughToCommons() async throws { try await traceCTV(.unusablePath) }
    func testCTVMonochromeTMDBGivesWayToColourCommons() async throws { try await traceCTV(.monochrome) }
    func testCTVBothAbsentDrawsName() async throws { try await traceCTV(.bothAbsent) }
    func testCTVUndecodableTMDBIsNotPrepared() async throws { try await traceCTV(.undecodable) }

    private func traceCTV(_ fixture: CTVCase) async throws {
        let colour = fixtureInk([.black, .systemRed]), mono = fixtureInk([.black])
        let token = UUID().uuidString
        let path = "/ctv-\(token).png"
        let file = "CTV News Channel \(token).svg"
        let tmdbURL = try XCTUnwrap(TMDbNetworkLogoClient.imageURL(filePath: path))
        let commonsURL = try XCTUnwrap(WikidataLogoDirectory.imageURL(file: file))
        let payloads = [tmdbURL: fixture == .monochrome ? mono : fixture == .undecodable ? Data([0]) : colour,
                        commonsURL: colour]
        let imagePath = fixture == .unusablePath ? "not-an-image-path" : path
        let logos = fixture == .absent || fixture == .bothAbsent ? "[]" : """
            [{"file_path":"\(imagePath)","width":2000,"height":700,"file_type":".png"}]
            """
        let bindings = fixture == .bothAbsent ? "[]" : """
            [{"item":{"value":"http://www.wikidata.org/entity/Q1"},"itemLabel":{"value":"CTV News Channel"},
              "logoFile":{"value":"\(commonsURL.absoluteString.components(separatedBy: "?")[0])"},"alts":{"value":""}}]
            """
        let calls = Loads(), access = Loads(), downloads = Loads(), colourReads = Loads()
        let service = LiveTVChannelLogoService(
            store: .init(fileURL: directory.appendingPathComponent("choices.json")),
            directory: .init(fileURL: directory.appendingPathComponent("tmdb.json"), fetch: { _ in
                calls.record(); return Self.ctvExport
            }),
            wikidata: .init(fileURL: directory.appendingPathComponent("wikidata.json"), fetch: { request in
                calls.record()
                if request.url?.host == "query.wikidata.org" {
                    return (Data("{\"results\":{\"bindings\":\(bindings)}}".utf8), 200)
                }
                return (Data(#"{"query":{"pages":{"1":{"imageinfo":[{"extmetadata":{"LicenseShortName":{"value":"Public domain"}}}]}}}}"#.utf8), 200)
            }, sleep: { _ in }),
            accessProvider: { access.record(); return .directToken("synthetic-fixture") },
            http: .init(send: { request in
                calls.record()
                let url = request.url!
                let body: String
                switch url.path {
                case "/3/network/673": body = #"{"id":673,"name":"CTV News Channel","origin_country":"CA"}"#
                case "/3/network/673/images": body = "{\"logos\":\(logos)}"
                default: throw URLError(.unsupportedURL)
                }
                return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }),
            measureGuideIcon: { _ in XCTFail("no XMLTV icon fixture"); return nil },
            measureLogoColour: { url in
                colourReads.record()
                return payloads[url].flatMap { LiveTVLogoColourMeasurer.isMonochrome(data: $0) }
            })
        defer { service.store.flush() }
        let source = LiveTVServerSource(id: "ctv-source", name: "Fixture", accountID: "fixture-account")
        let provider = SavedLineupProvider(channels: (0..<64).map {
            ServerLiveTVChannel(id: "\($0)", name: Self.ctvName, imageURL: URL(string: "https://provider.test/flag.png"),
                                groups: ["News"], guideID: "CTVNC.ca", guideName: Self.ctvName, guideCountry: "CA")
        })
        let context = LiveTVAuthorizedServerProvider(accountID: source.accountID, authorizationID: "fixture", kind: .iptv, provider: provider)
        let rows = try LiveTVServerCatalog(source: source, context: context, channels: provider.channels).channels
        let ctv = try XCTUnwrap(rows.first)
        XCTAssertEqual(ctv.country, "CA")
        XCTAssertEqual(ctv.guideID, "CTVNC.ca")
        XCTAssertNil(ctv.logoURL, "the provider's flag never enters the display catalogue")
        XCTAssertFalse(ctv.logoNeedsDarkBackground, "IPTV server import has no provider ink classification")
        let requests = rows.map(LiveTVLogoRequest.init(channel:))
        XCTAssertEqual(service.pendingRequests(requests).count, rows.count)
        await service.resolve(requests) { _ in }
        await service.preferColourLogos(requests) { _ in }
        let selected = service.displayedLogoURL(for: ctv)
        switch fixture {
        case .valid, .undecodable: XCTAssertEqual(selected, tmdbURL)
        case .absent, .unusablePath: XCTAssertEqual(selected, commonsURL)
        case .bothAbsent: XCTAssertNil(selected)
        case .monochrome:
            XCTAssertEqual(service.store.isMonochrome(tmdbURL) ?? nil, true)
            XCTAssertEqual(service.store.isMonochrome(commonsURL) ?? nil, false)
            XCTAssertEqual(selected, commonsURL, "same-quality colour Commons should replace monochrome TMDB")
        }
        let chosen = selected.map { ThemedChannelLogoIdentity(url: $0, providerRequestsDarkBackground: false) }
        let scope = LiveTVSyncArtworkWriter.Scope(
            accountIDs: [source.accountID], resolver: { _ in context }, sources: { [source] }, isCurrent: { true })
        let cache = ThemedChannelLogoArtworkCache(capacity: 10), index = LiveTVGuideStationMarkIndex()
        let writer = LiveTVSyncArtworkWriter(cache: cache, logoService: service, logoData: { url in
            downloads.record()
            if payloads[url] == nil { XCTFail("unexpected artwork request: \(url.host ?? "")") }
            return payloads[url]
        }, stationMarks: index)
        let cold = await writer.publish(.init(), scope: scope)
        let hasArt = fixture != .bothAbsent && fixture != .undecodable
        XCTAssertEqual(cold.built, hasArt ? 1 : 0)
        XCTAssertEqual(cold.restored, 0)
        XCTAssertEqual(cold.unavailable, fixture == .undecodable ? 1 : 0)
        XCTAssertEqual(cache.preparedStoreProbeCount, chosen == nil ? 0 : 1)
        XCTAssertEqual(cache.count, hasArt ? 1 : 0)
        let marks = LiveTVGuideStationMarks(index: index, cache: cache)
        let before = [calls.value, access.value, colourReads.value, downloads.value, cache.preparedStoreProbeCount,
                      PreparedChannelLogoStore.loadCount, PreparedChannelLogoStore.saveCount, PreparedChannelLogoStore.directoryScanCount,
                      ChannelLogoExtractionLoader.decodeCount, ChannelLogoExtractionLoader.preparedCount]
        var logoHits = 0, nameFallbacks = 0, themeHits = 0, themeMisses = 0
        for row in rows {
            switch marks.read(row) {
            case .logo(let id, let label):
                XCTAssertEqual(id, chosen)
                XCTAssertNil(label)
                logoHits += 1
            case .name: nameFallbacks += 1
            default: XCTFail("committed CTV row should draw a logo or name")
            }
            if let chosen {
                for theme in [ChannelLogoExtraction.Theme.dark, .light] {
                    if cache.prepared(for: chosen, theme: theme) != nil { themeHits += 1 } else { themeMisses += 1 }
                }
            }
        }
        XCTAssertEqual(logoHits, hasArt ? rows.count : 0)
        XCTAssertEqual(nameFallbacks, hasArt ? 0 : rows.count)
        XCTAssertEqual(themeHits, hasArt ? rows.count * 2 : 0)
        XCTAssertEqual(themeMisses, fixture == .undecodable ? rows.count * 2 : 0)
        if hasArt, let chosen {
            let dark = try XCTUnwrap(cache.prepared(for: chosen, theme: .dark))
            let light = try XCTUnwrap(cache.prepared(for: chosen, theme: .light))
            XCTAssertFalse(dark.needsTextFallback)
            XCTAssertFalse(light.needsTextFallback)
            XCTAssertEqual(dark.aspect, light.aspect, accuracy: 0.005)
            XCTAssertNotEqual(try render(ctv, marks: marks, theme: .dark), try render(ctv, marks: marks, theme: .light))
            if selected == tmdbURL && fixture == .monochrome {
                XCTAssertTrue(dark.isDark, "dark monochrome is drawn as a light template")
                XCTAssertFalse(light.isDark, "light theme draws the original dark ink")
            } else {
                let pixels = try XCTUnwrap(ChannelLogoExtraction.rgbaPixels(try XCTUnwrap(dark.image.cgImage)))
                XCTAssertEqual(ChannelLogoExtraction.colourProfile(pixels)?.isMonochrome, false, "preparation preserves brand colour")
            }
        }
        XCTAssertEqual([calls.value, access.value, colourReads.value, downloads.value, cache.preparedStoreProbeCount,
                        PreparedChannelLogoStore.loadCount, PreparedChannelLogoStore.saveCount, PreparedChannelLogoStore.directoryScanCount,
                        ChannelLogoExtractionLoader.decodeCount, ChannelLogoExtractionLoader.preparedCount], before)
        print("CTV fixture=\(fixture.rawValue) source=\(selected?.host ?? "name") built=\(cold.built) unavailable=\(cold.unavailable) "
              + "rows=\(rows.count) logoHits=\(logoHits) nameFallbacks=\(nameFallbacks) themeHits=\(themeHits) themeMisses=\(themeMisses) "
              + "coldProbes=\(before[4]) fixtureMetadataRequests=\(before[0]) colourReads=\(before[2]) artworkDownloads=\(before[3])")

        if fixture == .valid, let chosen {
            XCTAssertTrue(service.pendingRequests(requests).isEmpty)
            let freshCache = ThemedChannelLogoArtworkCache(capacity: 10), freshIndex = LiveTVGuideStationMarkIndex()
            let freshWriter = LiveTVSyncArtworkWriter(cache: freshCache, logoService: service, logoData: { _ in
                XCTFail("warm prepared pair must not download"); return nil
            }, stationMarks: freshIndex)
            let loadsBefore = PreparedChannelLogoStore.loadCount, savesBefore = PreparedChannelLogoStore.saveCount
            let warm = await freshWriter.publish(.init(), scope: scope)
            XCTAssertEqual(warm.restored, 1)
            XCTAssertEqual(warm.built, 0)
            XCTAssertEqual(warm.unavailable, 0)
            XCTAssertEqual(freshCache.preparedStoreProbeCount, 1)
            XCTAssertEqual(PreparedChannelLogoStore.loadCount - loadsBefore, 2)
            XCTAssertEqual(PreparedChannelLogoStore.saveCount, savesBefore)
            XCTAssertEqual(calls.value, before[0])
            XCTAssertEqual(colourReads.value, before[2])
            XCTAssertEqual(LiveTVGuideStationMarks(index: freshIndex, cache: freshCache).read(ctv), .logo(chosen, regionLabel: nil))
            for theme in [ChannelLogoExtraction.Theme.dark, .light] {
                XCTAssertNotNil(freshCache.prepared(for: chosen, theme: theme))
            }
            print("CTV warm restored=\(warm.restored) built=\(warm.built) diskHits=\(PreparedChannelLogoStore.loadCount - loadsBefore)")
        }
    }

    func testCommitNotifiesRowsThatReadBeforeIt() {
        let index = LiveTVGuideStationMarkIndex()
        let revision = index.currentRevision
        let notified = expectation(description: "a row that drew a name before the commit is invalidated")
        withObservationTracking {
            _ = index.presentation(forChannelID: "c1")
        } onChange: {
            notified.fulfill()
        }
        index.commit(
            accountID: "a", sourceIDs: ["s"],
            presentations: ["c1": LiveTVGuideStationMarkPresentation(identity: nil, regionLabel: nil, sportsGlyphSymbol: nil)],
            revision: revision)
        wait(for: [notified], timeout: 1)
    }

    func testStaleCommitDoesNotNotify() {
        let index = LiveTVGuideStationMarkIndex()
        let stale = index.currentRevision
        index.revoke()
        let generation = index.generation
        XCTAssertFalse(index.commit(accountID: "a", sourceIDs: ["s"], presentations: [:], revision: stale))
        XCTAssertEqual(index.generation, generation)
    }
}
#endif

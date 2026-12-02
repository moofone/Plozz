import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

/// Logo Sources: the default order resolves exactly what the app resolved before the setting existed; a changed order picks by order;
/// off sources are skipped; overrides always win.
@MainActor
final class LiveTVLogoSourceOrderTests: XCTestCase {
    private let tmp = FileManager.default.temporaryDirectory

    private func makeService() -> LiveTVChannelLogoService {
        LiveTVChannelLogoService(
            store: LiveTVChannelLogoStore(fileURL: tmp.appendingPathComponent("lso-\(UUID().uuidString).json")),
            directory: .init(fileURL: tmp.appendingPathComponent("n-\(UUID().uuidString).json"), fetch: { _ in Data() }),
            wikidata: .init(fileURL: tmp.appendingPathComponent("w-\(UUID().uuidString).json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .directToken("test") },
            measureGuideIcon: { url in url.lastPathComponent == "soft.png" ? .raster(width: 40, height: 16) : .raster(width: 1_000, height: 400) },
            measureLogoColour: { url in url.host == "image.tmdb.org" })
    }

    private func channel(_ id: String, icon: URL? = nil) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: id, number: 1, name: id.uppercased(), category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            playlistSourceID: "server-1", guideLogoURL: icon)
    }

    private let icon = URL(string: "https://example.test/icon.png")!

    /// Fixtures: TMDB only, Wikidata only, both (monochrome TMDB), an override, a guide icon only, nothing.
    private func fixtures(_ service: LiveTVChannelLogoService) -> [LiveTVPrototypeChannel] {
        let tmdbOnly = channel("tmdbonly"), wikiOnly = channel("wikionly"), both = channel("both"), overridden = channel("over")
        let iconOnly = channel("icononly", icon: icon), bare = channel("bare"), bothIcon = channel("bothicon", icon: icon)
        service.store.recordNetwork(TMDbNetworkLogo(networkID: 1, name: "T", originCountry: "US", filePath: "/t.png", pixelWidth: 2_000, pixelHeight: 700))
        func id(_ c: LiveTVPrototypeChannel) -> LiveTVChannelLogoIdentity { LiveTVChannelLogoIdentity(channel: c) }
        service.store.recordMatches([
            id(tmdbOnly): .network(id: 1, filePath: "/t.png"), id(both): .network(id: 1, filePath: "/t.png"),
            id(bothIcon): .network(id: 1, filePath: "/t.png"), id(overridden): .network(id: 1, filePath: "/t.png")])
        service.store.recordWikidataMatches([
            id(wikiOnly): .logo(qid: "Q1", file: "W.svg"), id(both): .logo(qid: "Q2", file: "B.svg"),
            id(bothIcon): .logo(qid: "Q3", file: "C.svg")])
        service.store.setOverride(.url(URL(string: "https://example.test/mine.png")!), for: LiveTVChannelLogoKey(channel: overridden))
        return [tmdbOnly, wikiOnly, both, overridden, iconOnly, bare, bothIcon]
    }

    func testTheStandardOrderResolvesExactlyWhatTodaysResolutionDoes() async {
        let service = makeService()
        var channels = fixtures(service)
        // The branches where the general resolver could diverge: a package-prefix row, curated art on a Plozz channel, a guide
        // icon that is not drawable (soft or never measured), a guide icon with a stored match, and a source off.
        let soft = URL(string: "https://example.test/soft.png")!
        let unmeasured = URL(string: "https://example.test/unmeasured.png")!
        let packaged = LiveTVPrototypeChannel(
            id: "pkg", number: 1, name: "US| CBS", category: "US| NETWORKS", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            playlistSourceID: "server-1", guideLogoURL: icon)
        let plozz = LiveTVPrototypeChannel(
            id: "plozz", number: 1, name: "Plozz Movies", category: "Plozz", symbol: "tv", accent: 0, source: .plozz, tagline: "",
            logoURL: URL(string: "https://example.test/curated.png"), guideLogoURL: icon)
        let softIcon = channel("softicon", icon: soft), unmeasuredIcon = channel("unmeasuredicon", icon: unmeasured)
        service.store.recordMatches([LiveTVChannelLogoIdentity(channel: packaged): .network(id: 1, filePath: "/t.png")])
        channels += [packaged, plozz, softIcon, unmeasuredIcon]
        _ = await service.guideIconSizes(for: [icon, soft])
        let allOn: Set<LiveTVLogoSource> = [.tmdb, .wikidata, .xmltv]
        let someOff = [allOn.subtracting([.tmdb]), allOn.subtracting([.wikidata]), allOn.subtracting([.xmltv]), []]
        for tmdbEnabled in [true, false] {
            for channel in channels {
                XCTAssertEqual(
                    service.orderedDisplayedLogo(for: channel, tmdbEnabled: tmdbEnabled, order: .standard),
                    service.standardDisplayedLogo(for: channel, tmdbEnabled: tmdbEnabled),
                    "\(channel.id) tmdb=\(tmdbEnabled)")
                XCTAssertEqual(
                    service.displayedLogo(for: channel, tmdbEnabled: tmdbEnabled, order: .standard),
                    service.standardDisplayedLogo(for: channel, tmdbEnabled: tmdbEnabled), "\(channel.id) through the public entry")
            }
        }
        XCTAssertEqual(service.standardDisplayedLogo(for: plozz, tmdbEnabled: true)?.source, .curated, "Plozz art is kept")
        XCTAssertNil(service.standardDisplayedLogo(for: softIcon, tmdbEnabled: true), "a soft guide icon is not drawn")
        XCTAssertNil(service.standardDisplayedLogo(for: unmeasuredIcon, tmdbEnabled: true), "an unmeasured guide icon is not drawn")
        // Today's order with a source off: the unchanged rules among the sources that are on (never a source that is off).
        for enabled in someOff {
            let order = LiveTVLogoSourceOrder(order: LiveTVLogoSourceOrder.standardOrder, enabled: enabled)
            XCTAssertTrue(order.keepsStandardOrder && !order.isStandard || enabled == allOn)
            for channel in channels where channel.source != .plozz {
                let chosen = service.displayedLogo(for: channel, tmdbEnabled: true, order: order)
                if let chosen, chosen.source != .override {
                    XCTAssertTrue(enabled.contains(chosen.source), "\(channel.id): \(chosen.source) is off")
                }
                if enabled == allOn.subtracting([.xmltv]) || enabled == allOn.subtracting([.wikidata]) {
                    let standard = service.standardDisplayedLogo(for: channel, tmdbEnabled: true)
                    if let standard, enabled.contains(standard.source) || standard.source == .override {
                        XCTAssertEqual(chosen, standard, "\(channel.id): an unaffected channel resolves as today")
                    }
                }
            }
        }
    }

    func testAChangedOrderPicksTheFirstSourceThatHasALogoAndOffSourcesAreSkipped() async {
        let service = makeService()
        let channels = fixtures(service)
        _ = await service.guideIconSizes(for: [icon])
        let bothIcon = channels[6]
        let iconFirst = LiveTVLogoSourceOrder(order: [.xmltv, .tmdb, .wikidata], enabled: [.tmdb, .wikidata, .xmltv])
        XCTAssertEqual(service.displayedLogo(for: bothIcon, tmdbEnabled: true, order: iconFirst)?.source, .xmltv)
        XCTAssertNotEqual(service.displayedLogo(for: bothIcon, tmdbEnabled: true, order: .standard)?.source, .xmltv)
        let both = channels[2]
        let wikiFirst = LiveTVLogoSourceOrder(order: [.wikidata, .tmdb, .xmltv], enabled: [.tmdb, .wikidata, .xmltv])
        XCTAssertEqual(service.displayedLogo(for: both, tmdbEnabled: true, order: wikiFirst)?.source, .wikidata)
        let noWiki = LiveTVLogoSourceOrder(order: [.wikidata, .tmdb, .xmltv], enabled: [.tmdb, .xmltv])
        XCTAssertEqual(service.displayedLogo(for: both, tmdbEnabled: true, order: noWiki)?.source, .tmdb)
        let allOff = LiveTVLogoSourceOrder(order: [.tmdb, .wikidata, .xmltv], enabled: [])
        XCTAssertNil(service.displayedLogo(for: both, tmdbEnabled: true, order: allOff), "every source off: the channel's name")
    }

    func testAnOverrideAlwaysWins() {
        let service = makeService()
        let channels = fixtures(service)
        let none = LiveTVLogoSourceOrder(order: [.xmltv, .wikidata, .tmdb], enabled: [])
        XCTAssertEqual(service.displayedLogo(for: channels[3], tmdbEnabled: true, order: none)?.source, .override)
    }

    func testTheModelStopsAtTheStandardPathUntilTheOrderChanges() {
        let service = makeService()
        XCTAssertFalse(service.hasCustomSourceOrder)
        service.setSourceOrder(LiveTVLogoSourceOrder(order: [.wikidata, .tmdb, .xmltv], enabled: [.tmdb, .wikidata, .xmltv]))
        XCTAssertTrue(service.hasCustomSourceOrder)
        service.setSourceOrder(.standard)
        XCTAssertFalse(service.hasCustomSourceOrder)
    }
}

/// Logo Sources and Guide Sources in force at launch and on a profile switch, and the per-source counts.
@MainActor
final class LiveTVSavedSourceOrderTests: XCTestCase {
    private let tmp = FileManager.default.temporaryDirectory

    private func makeService() -> LiveTVChannelLogoService {
        LiveTVChannelLogoService(
            store: LiveTVChannelLogoStore(fileURL: tmp.appendingPathComponent("sso-\(UUID().uuidString).json")),
            directory: .init(fileURL: tmp.appendingPathComponent("n-\(UUID().uuidString).json"), fetch: { _ in Data() }),
            wikidata: .init(fileURL: tmp.appendingPathComponent("w-\(UUID().uuidString).json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .directToken("test") },
            measureGuideIcon: { _ in .raster(width: 1_000, height: 400) },
            measureLogoColour: { _ in true })
    }

    private final class Store: LiveTVLineupStoring, @unchecked Sendable {
        var preferences: LiveTVLineupPreferences?
        func load() throws -> (lineup: LiveTVLineup, inventory: LiveTVLineupInventory)? { nil }
        func save(lineup: LiveTVLineup) throws {}
        func save(inventory: LiveTVLineupInventory) throws {}
        func loadPreferences() throws -> LiveTVLineupPreferences? { preferences }
        func save(preferences: LiveTVLineupPreferences) throws { self.preferences = preferences }
    }

    func testASavedLogoOrderIsInForceInAFreshModelAndEachProfileGetsItsOwn() {
        let service = makeService()
        let profileA = Store()
        let first = LiveTVLineupState(store: profileA, guideSettings: LiveTVGuideSourceSettings(defaults: nil))
        first.moveSource(.logo, id: "guideIcons", by: -1)
        first.moveSource(.logo, id: "guideIcons", by: -1)
        first.toggleSource(.logo, id: "tmdb")
        first.apply()
        let saved = LiveTVLogoSourceOrder(order: [.xmltv, .tmdb, .wikidata], enabled: [.xmltv, .wikidata])

        // Relaunch: nothing opens My Channels, the model is created from the saved preferences.
        let relaunched = LiveTVLineupState(store: profileA, guideSettings: LiveTVGuideSourceSettings(defaults: nil))
        XCTAssertEqual(relaunched.appliedLogoSourceOrder, saved)
        XCTAssertFalse(service.hasCustomSourceOrder)
        let modelA = LiveTVPrototypeModel(channels: [], logoService: service, logoSourceOrder: relaunched.appliedLogoSourceOrder)
        XCTAssertEqual(service.sourceOrder, saved, "the saved order is in force before My Channels is opened")
        XCTAssertTrue(service.hasCustomSourceOrder)

        // Profile switch: a profile that never saved an order puts the standard order back on the shared service.
        let profileB = LiveTVLineupState(store: Store(), guideSettings: LiveTVGuideSourceSettings(defaults: nil))
        let modelB = LiveTVPrototypeModel(channels: [], logoService: service, logoSourceOrder: profileB.appliedLogoSourceOrder)
        XCTAssertEqual(service.sourceOrder, .standard)
        XCTAssertFalse(service.hasCustomSourceOrder)
        // ... and switching back restores the first profile's order.
        _ = LiveTVPrototypeModel(channels: [], logoService: service, logoSourceOrder: relaunched.appliedLogoSourceOrder)
        XCTAssertEqual(service.sourceOrder, saved)
        _ = (modelA, modelB)
    }

    func testAModelWithoutAProfileOrderLeavesTheServiceAlone() {
        let service = makeService()
        let order = LiveTVLogoSourceOrder(order: [.wikidata, .tmdb, .xmltv], enabled: [.wikidata])
        service.setSourceOrder(order)
        _ = LiveTVPrototypeModel(channels: [], logoService: service)
        XCTAssertEqual(service.sourceOrder, order)
    }

    func testSourceCountsComeFromTheStoredMatchesAndGuideIconsAndAreCachedUntilSomethingChanges() async {
        let service = makeService()
        let icon = URL(string: "https://example.test/icon.png")!
        func channel(_ id: String, icon: URL? = nil) -> LiveTVPrototypeChannel {
            LiveTVPrototypeChannel(
                id: id, number: 1, name: id.uppercased(), category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "",
                playlistSourceID: "server-1", guideLogoURL: icon)
        }
        let tmdb = channel("tmdb"), wiki = channel("wiki"), both = channel("both", icon: icon), bare = channel("bare")
        service.store.recordNetwork(TMDbNetworkLogo(networkID: 1, name: "T", originCountry: "US", filePath: "/t.png", pixelWidth: 2_000, pixelHeight: 700))
        func id(_ c: LiveTVPrototypeChannel) -> LiveTVChannelLogoIdentity { LiveTVChannelLogoIdentity(channel: c) }
        service.store.recordMatches([id(tmdb): .network(id: 1, filePath: "/t.png"), id(both): .network(id: 1, filePath: "/t.png")])
        service.store.recordWikidataMatches([id(wiki): .logo(qid: "Q1", file: "W.svg"), id(both): .logo(qid: "Q2", file: "B.svg")])
        _ = await service.guideIconSizes(for: [icon])
        let counts = service.logoCountsBySource(for: [tmdb, wiki, both, bare], tmdbEnabled: true)
        XCTAssertEqual(counts[.tmdb], 2)
        XCTAssertEqual(counts[.wikidata], 2)
        XCTAssertEqual(counts[.xmltv], 1)
        XCTAssertNil(service.logoCountsBySource(for: [tmdb], tmdbEnabled: false)[.tmdb], "TMDB off: no TMDB logos")

        let model = LiveTVPrototypeModel(channels: [], logoService: service)
        let none = await model.sourceCounts(extraGuideChannels: nil)
        XCTAssertEqual(none.count(.logo, id: "tmdb"), 0)
        XCTAssertEqual(none.count(.guide, id: "providerGuides"), 0)
        XCTAssertNil(none.count(.guide, id: "extraGuides"), "no extra guide: no count")
        let withExtra = await model.sourceCounts(extraGuideChannels: 40)
        XCTAssertEqual(withExtra.count(.guide, id: "extraGuides"), 40)
        XCTAssertEqual(withExtra.count(.guide, id: "providerGuides"), 0, "never negative")
        let again = await model.sourceCounts(extraGuideChannels: 40)
        XCTAssertEqual(again, withExtra)
    }
}

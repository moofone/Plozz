import CoreModels
import Foundation
import XCTest

final class ArtworkSourceSettingsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "ArtworkSourceSettingsTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testDefaultIsTMDBThenOtherMetadataProvidersThenTheProvider() {
        let settings = ArtworkSourceSettingsStore(defaults: defaults).load()
        XCTAssertEqual(settings, .default)
        XCTAssertEqual(settings.enabledSources, [.tmdb, .metadataProviders, .provider])
        XCTAssertEqual(settings.sections.disabled, [])
    }

    func testDisablingTheProviderPersists() {
        let store = ArtworkSourceSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.setSections(.init(enabled: [.tmdb, .metadataProviders], disabled: [.provider]))
        store.save(settings)

        let reloaded = ArtworkSourceSettingsStore(defaults: defaults).load()
        XCTAssertEqual(reloaded.enabledSources, [.tmdb, .metadataProviders])
        XCTAssertFalse(reloaded.isEnabled(.provider))
        XCTAssertEqual(reloaded.sections.disabled, [.provider])
    }

    func testReorderingPersists() {
        let store = ArtworkSourceSettingsStore(defaults: defaults)
        store.save(ArtworkSourceSettings(enabled: [.provider, .metadataProviders, .tmdb]))
        XCTAssertEqual(store.load().enabledSources, [.provider, .metadataProviders, .tmdb])
    }

    func testEachProfileKeepsItsOwnChoice() {
        ArtworkSourceSettingsStore(defaults: defaults, namespace: "kids")
            .save(ArtworkSourceSettings(enabled: [.tmdb], disabled: [.metadataProviders, .provider]))
        XCTAssertEqual(ArtworkSourceSettingsStore(defaults: defaults, namespace: "kids").load().enabledSources, [.tmdb])
        XCTAssertEqual(
            ArtworkSourceSettingsStore(defaults: defaults, namespace: "adults").load().enabledSources,
            ArtworkSourceSettings.defaultOrder
        )
        XCTAssertEqual(ArtworkSourceSettingsStore(defaults: defaults).load(), .default)
    }

    /// A record from a build that knows another source, or one that names a source twice, still yields every known
    /// source exactly once; a source the record never mentions stays on.
    func testUnknownDuplicateAndMissingSourcesNormalise() throws {
        let json = #"{"enabledOrder":["fanart","provider","provider"],"disabledOrder":["provider"]}"#
        let settings = try JSONDecoder().decode(ArtworkSourceSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.sections.enabled, [.tmdb, .metadataProviders])
        XCTAssertEqual(settings.sections.disabled, [.provider], "Disabled wins over a stale enabled entry.")
        XCTAssertEqual(try JSONDecoder().decode(ArtworkSourceSettings.self, from: Data("{}".utf8)), .default)
    }

    /// A record saved before "Other Metadata Providers" existed gains it just after TMDB, wherever TMDB was.
    func testARecordFromBeforeOtherMetadataProvidersGainsItAfterTMDB() throws {
        func enabled(_ json: String) throws -> [ArtworkSource] {
            try JSONDecoder().decode(ArtworkSourceSettings.self, from: Data(json.utf8)).enabledSources
        }
        XCTAssertEqual(try enabled(#"{"enabledOrder":["tmdb","provider"]}"#), [.tmdb, .metadataProviders, .provider])
        XCTAssertEqual(try enabled(#"{"enabledOrder":["provider","tmdb"]}"#), [.provider, .tmdb, .metadataProviders])
        XCTAssertEqual(
            try enabled(#"{"enabledOrder":["provider"],"disabledOrder":["tmdb"]}"#), [.metadataProviders, .provider],
            "With TMDB off it leads, as in the default order."
        )
    }

    func testUnreadableRecordFallsBackToTheDefault() {
        defaults.set(Data("not json".utf8), forKey: "com.plozz.artworkSourceSettings")
        XCTAssertEqual(ArtworkSourceSettingsStore(defaults: defaults).load(), .default)
    }

    func testSavingPostsAChangeNotification() {
        let posted = expectation(forNotification: ArtworkSourceSettingsStore.didChange, object: nil)
        ArtworkSourceSettingsStore(defaults: defaults).save(.init(enabled: [.provider], disabled: [.tmdb]))
        wait(for: [posted], timeout: 1)
    }

    @MainActor
    func testModelSavesEveryChangeAndResets() {
        let store = ArtworkSourceSettingsStore(defaults: defaults)
        let model = ArtworkSourceSettingsModel(store: store)
        model.settings.setSections(.init(enabled: [.tmdb], disabled: [.metadataProviders, .provider]))
        XCTAssertEqual(store.load().enabledSources, [.tmdb])
        model.resetToDefaults()
        XCTAssertEqual(store.load().enabledSources, ArtworkSourceSettings.defaultOrder)
    }
}

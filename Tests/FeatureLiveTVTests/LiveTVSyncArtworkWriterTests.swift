#if canImport(UIKit)
import CoreModels
import CoreUI
import MetadataKit
import UIKit
import XCTest
@testable import FeatureLiveTV
@testable import FeatureLiveTVCore

/// The production sync-time writer: a refresh that committed a changed channel icon prepares both themes; replaying an
/// unchanged refresh submits nothing; a restart restores from the persisted store without any download.
final class LiveTVSyncArtworkWriterTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SyncArtwork-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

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

    private final class Downloads: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func record(_ url: URL) { lock.withLock { urls.append(url) } }
        var count: Int { lock.withLock { urls.count } }
    }

    private func pngData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 80))
        return renderer.pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 20, y: 10, width: 120, height: 60))
            UIColor.white.setFill()
            context.fill(CGRect(x: 50, y: 30, width: 60, height: 20))
        }
    }

    private struct Fixture {
        let service: LiveTVChannelLogoService
        let source: LiveTVServerSource
        let iconURL: URL
        let scope: LiveTVSyncArtworkWriter.Scope
    }

    private func fixture(isCurrent: @escaping @MainActor @Sendable () -> Bool = { true }) throws -> Fixture {
        let store = LiveTVChannelLogoStore(fileURL: directory.appendingPathComponent("logos.json"))
        let service = LiveTVChannelLogoService(
            store: store, directory: TMDbNetworkDirectory(fileURL: directory.appendingPathComponent("networks.json")),
            wikidata: WikidataLogoDirectory(fileURL: directory.appendingPathComponent("wikidata.json")),
            accessProvider: { .disabled })
        let source = LiveTVServerSource(id: "source-1", name: "Sync", accountID: "account-1")
        let iconURL = URL(string: "https://example.test/\(UUID().uuidString)/channel.png")!
        let nativeID = "7"
        let key = LiveTVChannelLogoKey(
            sourceID: source.id, channelID: LiveTVServerCatalog.channelID(source: source, nativeID: nativeID))
        XCTAssertTrue(store.setOverride(.url(iconURL), for: key))
        let provider = SavedLineupProvider(channels: [ServerLiveTVChannel(id: nativeID, name: "Sync Channel")])
        let scope = LiveTVSyncArtworkWriter.Scope(
            accountIDs: [source.accountID],
            resolver: { _ in LiveTVAuthorizedServerProvider(accountID: "account-1", authorizationID: "auth", kind: .iptv, provider: provider) },
            sources: { [source] }, isCurrent: isCurrent)
        return Fixture(service: service, source: source, iconURL: iconURL, scope: scope)
    }

    private func committed(_ ids: [String]) -> LiveTVGuideRefreshResult {
        LiveTVGuideRefreshResult(committedInputs: [
            "account-1": SavedGuideCommittedInputs(lineupRevision: "r", changedLineupChannelIDs: ids)
        ])
    }

    func testAcceptedChangedIconBuildsBothThemesAndUnchangedReplaySubmitsNothing() async throws {
        let fixture = try fixture()
        let cache = ThemedChannelLogoArtworkCache(capacity: 10)
        let downloads = Downloads()
        let data = pngData()
        let writer = LiveTVSyncArtworkWriter(cache: cache, logoService: fixture.service, logoData: { url in
            downloads.record(url)
            return data
        })
        let identity = ThemedChannelLogoIdentity(url: fixture.iconURL, providerRequestsDarkBackground: false)

        // First run after launch: bootstrap restores only (nothing persisted yet), then the committed change builds.
        let first = await writer.publish(committed(["7"]), scope: fixture.scope)
        XCTAssertEqual(first.built, 1)
        XCTAssertEqual(downloads.count, 1)
        XCTAssertTrue(cache.contains(identity), "the pair holds both themes")

        // Unchanged validation: a refresh that committed nothing submits no preparations.
        let replay = await writer.publish(LiveTVGuideRefreshResult(), scope: fixture.scope)
        XCTAssertEqual(replay.submitted, 0)
        XCTAssertEqual(downloads.count, 1)
        // The same change reported again does not rebuild a logo that is already cached.
        let again = await writer.publish(committed(["7"]), scope: fixture.scope)
        XCTAssertEqual(again.submitted, 0)
        XCTAssertEqual(downloads.count, 1)
    }

    func testRestartBootstrapRestoresPersistedPairWithoutDownloadAndIgnoresTransferOnly() async throws {
        let fixture = try fixture()
        let data = pngData()
        let seeding = LiveTVSyncArtworkWriter(
            cache: ThemedChannelLogoArtworkCache(capacity: 10), logoService: fixture.service, logoData: { _ in data })
        let seeded = await seeding.publish(committed(["7"]), scope: fixture.scope)
        XCTAssertEqual(seeded.built, 1)

        let downloads = Downloads()
        let cache = ThemedChannelLogoArtworkCache(capacity: 10)
        let restarted = LiveTVSyncArtworkWriter(cache: cache, logoService: fixture.service, logoData: { url in
            downloads.record(url)
            return nil
        })
        // A run that only transferred (nothing committed) still bootstraps the persisted pair, restore-only.
        var transferOnly = LiveTVGuideRefreshResult()
        transferOnly.transferredAccountIDs = ["account-1"]
        let summary = await restarted.publish(transferOnly, scope: fixture.scope)
        XCTAssertEqual(summary.restored, 1)
        XCTAssertEqual(summary.built, 0)
        XCTAssertEqual(downloads.count, 0)
        XCTAssertTrue(cache.contains(ThemedChannelLogoIdentity(url: fixture.iconURL, providerRequestsDarkBackground: false)))
        let second = await restarted.publish(transferOnly, scope: fixture.scope)
        XCTAssertEqual(second.submitted, 0)
    }

    func testRetiredScopePublishesNothing() async throws {
        let fixture = try fixture(isCurrent: { false })
        let cache = ThemedChannelLogoArtworkCache(capacity: 10)
        let downloads = Downloads()
        let data = pngData()
        let writer = LiveTVSyncArtworkWriter(cache: cache, logoService: fixture.service, logoData: { url in
            downloads.record(url)
            return data
        })
        let summary = await writer.publish(committed(["7"]), scope: fixture.scope)
        XCTAssertEqual(summary.submitted, 0)
        XCTAssertEqual(downloads.count, 0)
        XCTAssertEqual(cache.count, 0)
    }
}
#endif

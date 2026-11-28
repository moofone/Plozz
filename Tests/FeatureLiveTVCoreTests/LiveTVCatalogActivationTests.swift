import CoreModels
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVCatalogActivationTests: XCTestCase {
    func testOpeningJoinsHiddenPreload() {
        let hidden = activation(active: false)
        let open = activation(active: true, visited: true)
        XCTAssertTrue(hidden.loadsCatalog)
        XCTAssertEqual(hidden.taskID(reloadRequest: 7), 7)
        XCTAssertEqual(open.taskID(reloadRequest: 7), 7)
    }

    func testPreloadDoesNotRestartAfterFirstVisitAndReentryLoads() {
        let hidden = activation(active: false, visited: true)
        XCTAssertFalse(hidden.loadsCatalog)
        XCTAssertEqual(hidden.taskID(reloadRequest: 7), -1)
        XCTAssertEqual(activation(active: true, visited: true).taskID(reloadRequest: 7), 7)
    }

    func testAuthorizationLossCancelsCatalogTask() {
        XCTAssertEqual(activation(active: false, authorized: false).taskID(reloadRequest: 7), -1)
        XCTAssertEqual(activation(active: true, authorized: false).taskID(reloadRequest: 7), -1)
    }

    func testNonPreloadingShellsIncludingIOSOnlyLoadWhileVisible() {
        XCTAssertFalse(activation(active: false, preloads: false).loadsCatalog)
        XCTAssertTrue(activation(active: true, preloads: false).loadsCatalog)
    }

    func testRetainedDestinationMountsForVisitOrCompletedPreload() {
        XCTAssertFalse(LiveTVCatalogActivation.mountsDestination(isActive: false, hasAppeared: false))
        XCTAssertTrue(LiveTVCatalogActivation.mountsDestination(isActive: true, hasAppeared: false))
        XCTAssertTrue(LiveTVCatalogActivation.mountsDestination(isActive: false, hasAppeared: true))
        XCTAssertTrue(LiveTVCatalogActivation.shouldPreload(preloads: true, hasAppeared: false))
        XCTAssertFalse(LiveTVCatalogActivation.shouldPreload(preloads: false, hasAppeared: false))
        XCTAssertFalse(LiveTVCatalogActivation.shouldPreload(preloads: true, hasAppeared: true))
    }

    func testConnectionWarmupRespectsActivationLifecyclePlaybackPolicyAndSourceLoad() {
        // Hidden preload before first visit warms once sources are loaded and playback is allowed.
        XCTAssertTrue(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: false, visited: false, preloads: true),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: true, sourceApplicationFailed: false
        ))
        // Leaving Live TV on tvOS (visited == true, active == false, preloads == true) must NOT re-warm.
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: false, visited: true, preloads: true),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: true, sourceApplicationFailed: false
        ))
        // iOS Wi-Fi-only cellular restriction (allowsPlayback == false) must block warmup.
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: true, preloads: false),
            allowsPlayback: false, isBackground: false,
            hasLoadedSources: true, sourceApplicationFailed: false
        ))
        // Background scenePhase must block warmup.
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: true, preloads: true),
            allowsPlayback: true, isBackground: true,
            hasLoadedSources: true, sourceApplicationFailed: false
        ))
        // Unloaded or failed source configuration must fail closed (never warm before disabled/suppressed sources are known).
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: false, preloads: false),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: false, sourceApplicationFailed: false
        ))
        XCTAssertFalse(LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: activation(active: true, visited: false, preloads: false),
            allowsPlayback: true, isBackground: false,
            hasLoadedSources: true, sourceApplicationFailed: true
        ))
    }

    func testConnectionWarmupExcludesDisabledSuppressedAndUnreadableSuppressionSources() {
        let choices = [
            LiveTVServerChoice(id: "enabled", name: "Enabled", userName: "u", kind: .iptv),
            LiveTVServerChoice(id: "disabled", name: "Disabled", userName: "u", kind: .iptv),
            LiveTVServerChoice(id: "suppressed", name: "Removed", userName: "u", kind: .iptv),
            LiveTVServerChoice(id: "fresh", name: "Fresh", userName: "u", kind: .iptv)
        ]
        let configuration = LiveTVSourcesConfiguration(
            playlists: [],
            servers: [
                LiveTVServerSource(id: "s1", name: "Enabled", accountID: "enabled", isEnabled: true),
                LiveTVServerSource(id: "s2", name: "Disabled", accountID: "disabled", isEnabled: false)
            ]
        )

        XCTAssertEqual(
            LiveTVConnectionWarmupPolicy.eligibleAccountIDs(
                choices: choices, configuration: configuration, suppressedAccountIDs: ["suppressed"]
            ),
            ["enabled", "fresh"]
        )
        // If suppression storage could not be read (nil), fail closed for unenrolled accounts and warm only explicitly enabled servers.
        XCTAssertEqual(
            LiveTVConnectionWarmupPolicy.eligibleAccountIDs(
                choices: choices, configuration: configuration, suppressedAccountIDs: nil
            ),
            ["enabled"]
        )
    }

    private func activation(
        active: Bool, visited: Bool = false, preloads: Bool = true, authorized: Bool = true
    ) -> LiveTVCatalogActivation {
        .init(isActive: active, hasBeenActive: visited, preloadsCatalog: preloads, isAuthorized: authorized)
    }
}

@testable import AppRuntime
import CoreModels
import FeaturePlayback
import Foundation
import Observation
import XCTest

@MainActor
final class BetterVersionDiscoveryCoordinatorTests: XCTestCase {
    private enum Constants {
        static let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        static let defaultSearchTimeoutSeconds = 10
        static let shortCountdownSeconds = 5

        static let iptvAccountID = "iptv-live"
        static let plexAccountID = "plex-home"
        static let nasAccountID = "nas-main"
        static let radarrManagerID = "radarr-main"

        static let movieTMDBID = 693_134
        static let iptvBitrateBps = 3_500_000
        static let marginalBitrateBps = 4_500_000
        static let nasBitrateBps = 24_000_000
        static let uhdBitrateBps = 60_000_000

        static let savedSeerPosition: TimeInterval = 600
        static let savedArrPosition: TimeInterval = 900
        static let movieDuration: TimeInterval = 5_400
    }

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var coordinator: BetterVersionDiscoveryCoordinator!

    override func setUp() async throws {
        suiteName = "better-version-coordinator-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        coordinator = BetterVersionDiscoveryCoordinator()
    }

    override func tearDown() async throws {
        coordinator.cancel()
        coordinator = nil
        if let suiteName {
            defaults.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
    }

    // MARK: - Discovery lifecycle

    func testFastCompletionPublishesImmediatelyWithCountdownAndDoesNotTimeOut() async throws {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let plexInput = makeFourKPlayableInput(accountID: Constants.plexAccountID, accountName: "Plex Home")

        let preferences = BetterVersionPreferences(
            promptMode: .automatic,
            searchTimeoutSeconds: Constants.defaultSearchTimeoutSeconds,
            promptCountdownSeconds: Constants.shortCountdownSeconds
        )
        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in [plexInput] },
            discoverRequests: { _, _ in [] }
        )

        coordinator.start(for: item, preferences: preferences, model: model, dependencies: dependencies)

        await waitForModelCondition { model.phase == .ready }
        let result = try XCTUnwrap(model.result)
        XCTAssertFalse(result.timedOut)
        XCTAssertTrue(result.hasBetterOptions)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertTrue(model.isPromptVisible)
        XCTAssertEqual(model.totalCountdownSeconds, Constants.shortCountdownSeconds)
        XCTAssertEqual(model.remainingCountdownSeconds, Constants.shortCountdownSeconds)
        XCTAssertFalse(model.wasDismissed)
    }

    func testDiscoveryWaitsForPlaybackToStartBeforeQueryingServers() async throws {
        // The title searches and item fetches must not compete with the playback
        // start for the server or the link.
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let started = AsyncGate()
        let queried = QueryLog()
        let preferences = BetterVersionPreferences(
            promptMode: .automatic,
            searchTimeoutSeconds: Constants.defaultSearchTimeoutSeconds,
            promptCountdownSeconds: Constants.shortCountdownSeconds
        )
        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        var dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in await queried.record("playable"); return [] },
            discoverRequests: { _, _ in await queried.record("requests"); return [] }
        )
        dependencies.awaitPlaybackStarted = { await started.waitRespectingCancellation() }

        coordinator.start(for: item, preferences: preferences, model: model, dependencies: dependencies)
        for _ in 0..<200 { await Task.yield() }
        let before = await queried.names
        XCTAssertEqual(before, [], "Nothing is queried before playback starts")

        await started.open()
        await waitForModelCondition { model.phase == .ready }
        let after = await queried.names
        XCTAssertEqual(Set(after), ["playable", "requests"])
    }

    func testGenerousTenSecondTimeoutRetainsCompletedResultsAndMarksTimedOut() async throws {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let plexInput = makeFourKPlayableInput(accountID: Constants.plexAccountID, accountName: "Plex Home")
        let stalledGate = AsyncGate()

        let preferences = BetterVersionPreferences(
            promptMode: .automatic,
            searchTimeoutSeconds: Constants.defaultSearchTimeoutSeconds,
            promptCountdownSeconds: Constants.shortCountdownSeconds
        )
        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in [plexInput] },
            discoverRequests: { _, _ in
                await stalledGate.waitRespectingCancellation()
                return []
            }
        )

        coordinator.start(for: item, preferences: preferences, model: model, dependencies: dependencies)

        // Wait until the 10-second deadline sleeper is armed, then advance to 9s (still searching).
        await clock.waitUntilWaiterCount(atLeast: 1)
        await clock.advance(by: .seconds(Constants.defaultSearchTimeoutSeconds - 1))
        XCTAssertEqual(model.phase, .searching)
        XCTAssertNil(model.result)

        // Crossing 10s fires the deadline, retaining the Plex copy and marking timedOut == true.
        await clock.advance(by: .seconds(1))
        await waitForModelCondition { model.phase == .ready }

        let result = try XCTUnwrap(model.result)
        XCTAssertTrue(result.timedOut)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.sourceDisplayName, "Plex Home")
        XCTAssertTrue(model.isPromptVisible)

        await stalledGate.open()
    }

    func testIPTVLiveMetadataEvolutionComparesAgainstProbedQuality() async throws {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-raw", accountID: Constants.iptvAccountID)

        let sampleCount = MainActorBox(0)
        let sampleClosure: @MainActor @Sendable () -> PlaybackQualitySnapshot = {
            sampleCount.value += 1
            if sampleCount.value == 1 {
                // Initial sample before demuxer probes the IPTV stream.
                return PlaybackQualitySnapshot(
                    sourceAccountID: Constants.iptvAccountID,
                    itemID: item.id
                )
            }
            // Subsequent sample reports 1080p 5.1 @ 3.5 Mbps.
            return PlaybackQualitySnapshot(
                sourceAccountID: Constants.iptvAccountID,
                itemID: item.id,
                width: 1920,
                height: 1080,
                videoRange: "SDR",
                audioCodec: "eac3",
                audioChannels: 6,
                bitrateBps: Constants.iptvBitrateBps
            )
        }

        let nasHighBitrate = make1080pPlayableInput(
            accountID: Constants.nasAccountID,
            accountName: "NAS",
            itemID: "nas-24m",
            bitrateBps: Constants.nasBitrateBps
        )
        let marginalCopy = make1080pPlayableInput(
            accountID: Constants.plexAccountID,
            accountName: "Plex",
            itemID: "plex-4.5m",
            bitrateBps: Constants.marginalBitrateBps
        )

        let preferences = BetterVersionPreferences(
            promptMode: .automatic,
            searchTimeoutSeconds: Constants.defaultSearchTimeoutSeconds,
            promptCountdownSeconds: Constants.shortCountdownSeconds,
            movieTarget: BetterVersionQualityTarget(
                video: .fullHD1080p,
                audio: .bestAvailable,
                preferHDR: false,
                excludeDiscImages: true
            )
        )
        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: sampleClosure,
            discoverPlayable: { _ in [nasHighBitrate, marginalCopy] },
            discoverRequests: { _, _ in [] }
        )

        coordinator.start(for: item, preferences: preferences, model: model, dependencies: dependencies)

        // Both P1 (500ms poll) and P3 (10s deadline) register sleepers.
        await clock.waitUntilWaiterCount(atLeast: 2)
        await clock.advance(by: .milliseconds(500))
        await waitForModelCondition { model.phase == .ready }

        let result = try XCTUnwrap(model.result)
        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(result.currentQuality.height, 1080)
        XCTAssertEqual(result.currentQuality.audioChannels, 6)
        XCTAssertEqual(result.currentQuality.bitrateBps, Constants.iptvBitrateBps)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.sourceDisplayName, "NAS")
        XCTAssertEqual(
            String(localized: try XCTUnwrap(result.candidates.first?.detailReason)),
            "Higher bitrate available"
        )
    }

    // MARK: - Countdown, pause & Info reopen

    func testCountdownExpirationDismissesPromptWithoutAffectingPlayback() async throws {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let plexInput = makeFourKPlayableInput(accountID: Constants.plexAccountID, accountName: "Plex Home")
        let selectedPlayableCount = MainActorBox(0)
        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)

        let preferences = BetterVersionPreferences(
            promptMode: .automatic,
            searchTimeoutSeconds: Constants.defaultSearchTimeoutSeconds,
            promptCountdownSeconds: Constants.shortCountdownSeconds
        )
        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in [plexInput] },
            discoverRequests: { _, _ in [] },
            onSelectPlayable: { _, _, _, _ in selectedPlayableCount.value += 1 }
        )

        coordinator.start(for: item, preferences: preferences, model: model, dependencies: dependencies)
        await waitForModelCondition { model.isPromptVisible }

        for tick in 1...Constants.shortCountdownSeconds {
            await clock.waitUntilWaiterCount(atLeast: 1)
            await clock.advance(by: .seconds(1))
            let expectedRemaining = Constants.shortCountdownSeconds - tick
            if expectedRemaining > 0 {
                await waitForModelCondition { model.remainingCountdownSeconds == expectedRemaining }
                XCTAssertTrue(model.isPromptVisible)
            } else {
                await waitForModelCondition { !model.isPromptVisible }
            }
        }

        XCTAssertFalse(model.isPromptVisible)
        XCTAssertTrue(model.wasDismissed)
        XCTAssertNil(model.remainingCountdownSeconds)
        XCTAssertEqual(selectedPlayableCount.value, 0)
    }

    func testCountdownPausePreventsDismissAndInfoReopenPreservesOptions() async throws {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let plexInput = makeFourKPlayableInput(accountID: Constants.plexAccountID, accountName: "Plex Home")
        let searchCounter = CounterActor()

        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        let preferences = BetterVersionPreferences(
            promptMode: .automatic,
            searchTimeoutSeconds: Constants.defaultSearchTimeoutSeconds,
            promptCountdownSeconds: Constants.shortCountdownSeconds
        )
        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in
                await searchCounter.increment()
                return [plexInput]
            },
            discoverRequests: { _, _ in [] }
        )

        coordinator.start(for: item, preferences: preferences, model: model, dependencies: dependencies)
        await waitForModelCondition { model.isPromptVisible }
        await clock.waitUntilWaiterCount(atLeast: 1)

        // Pausing countdown stops auto-dismiss even as virtual time advances well past countdown.
        model.pauseCountdown()
        XCTAssertNil(model.remainingCountdownSeconds)
        await clock.advance(by: .seconds(Constants.shortCountdownSeconds * 3))
        XCTAssertTrue(model.isPromptVisible)
        XCTAssertFalse(model.wasDismissed)

        let initialResult = try XCTUnwrap(model.result)

        // Dismissing initial prompt retains discovered options for later reopening from Info.
        model.dismissAutomaticPrompt()
        XCTAssertFalse(model.isPromptVisible)
        XCTAssertTrue(model.wasDismissed)
        XCTAssertEqual(model.result, initialResult)

        // Opening the dialog later shows the exact same options without resetting them.
        model.openDialog()
        XCTAssertTrue(model.isDialogPresented)
        XCTAssertFalse(model.isPromptVisible)
        XCTAssertEqual(model.result, initialResult)
        let totalSearches = await searchCounter.value
        XCTAssertEqual(totalSearches, 1)
    }

    // MARK: - Modes (.manualOnly and .off)

    func testManualOnlyModeSkipsAutoPromptAndSearchesOnDemandWhenDialogOpens() async throws {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let plexInput = makeFourKPlayableInput(accountID: Constants.plexAccountID, accountName: "Plex Home")
        let searchCounter = CounterActor()

        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        let preferences = BetterVersionPreferences(promptMode: .manualOnly)
        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in
                await searchCounter.increment()
                return [plexInput]
            },
            discoverRequests: { _, _ in [] }
        )

        coordinator.start(for: item, preferences: preferences, model: model, dependencies: dependencies)

        XCTAssertTrue(model.isAvailable)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertFalse(model.isPromptVisible)
        let beforeDialogSearches = await searchCounter.value
        XCTAssertEqual(beforeDialogSearches, 0)

        model.openDialog()
        XCTAssertTrue(model.isDialogPresented)
        await waitForModelCondition { model.phase == .ready }

        let afterDialogSearches = await searchCounter.value
        XCTAssertEqual(afterDialogSearches, 1)
        XCTAssertEqual(model.result?.candidates.count, 1)
        XCTAssertFalse(model.isPromptVisible, "Manual dialog search must not show the automatic banner.")
    }

    func testOffModeMarksUnavailableAndRunsNoDiscovery() async {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let searchCounter = CounterActor()

        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        let preferences = BetterVersionPreferences(promptMode: .off)
        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in
                await searchCounter.increment()
                return []
            },
            discoverRequests: { _, _ in
                await searchCounter.increment()
                return []
            }
        )

        coordinator.start(for: item, preferences: preferences, model: model, dependencies: dependencies)

        XCTAssertFalse(model.isAvailable)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertFalse(model.isPromptVisible)
        XCTAssertNil(model.onSelectCandidate)
        XCTAssertNil(model.onRequestManualSearch)

        coordinator.triggerManualSearch()
        let searches = await searchCounter.value
        XCTAssertEqual(searches, 0)
    }

    // MARK: - Selection actions (playCopy, requestSeer, triggerArrUpgrade)

    func testSelectPlayCopyInvokesCallbackAndDismissesUI() async throws {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let plexInput = makeFourKPlayableInput(accountID: Constants.plexAccountID, accountName: "Plex Home")

        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        let selectedCall = MainActorBox<(candidateID: String, itemID: String, accountID: String, versionID: String?)?>(nil)
        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in [plexInput] },
            discoverRequests: { _, _ in [] },
            onSelectPlayable: { candidate, targetItem, accountID, versionID in
                selectedCall.value = (candidate.id, targetItem.id, accountID, versionID)
            }
        )

        coordinator.start(for: item, preferences: .default, model: model, dependencies: dependencies)
        await waitForModelCondition { model.isPromptVisible }

        let candidate = try XCTUnwrap(model.result?.candidates.first)
        model.onSelectCandidate?(candidate)

        XCTAssertEqual(selectedCall.value?.candidateID, candidate.id)
        XCTAssertEqual(selectedCall.value?.itemID, plexInput.item.id)
        XCTAssertEqual(selectedCall.value?.accountID, Constants.plexAccountID)
        XCTAssertEqual(selectedCall.value?.versionID, plexInput.version?.id)
        XCTAssertFalse(model.isPromptVisible)
        XCTAssertFalse(model.isDialogPresented)
        XCTAssertTrue(model.wasDismissed)
    }

    func testSelectSeerAndArrRequestsSaveResumePositionAndPublishStatus() async throws {
        let clock = FakeClock(baseDate: Constants.baseDate)
        let resumeStore = BetterVersionResumeStore(defaults: defaults, namespace: "profile-coord")
        let model = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)

        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        let currentPosition = MainActorBox(Constants.savedSeerPosition)
        let seerInput = BetterVersionRequestInput(
            channel: .seer(
                tmdbID: Constants.movieTMDBID,
                mediaType: "movie",
                serverName: "Seerr",
                availability: .unknown
            ),
            video: .uhd4K,
            audio: .bestAvailable,
            replacesExisting: true
        )
        let arrInput = BetterVersionRequestInput(
            channel: .arrUpgrade(
                managerID: Constants.radarrManagerID,
                managerName: "Radarr",
                item: item
            ),
            video: .uhd4K,
            audio: .bestAvailable,
            replacesExisting: true
        )

        let dependencies = makeDependencies(
            clock: clock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in [] },
            discoverRequests: { _, _ in [seerInput, arrInput] },
            onSubmitSeerRequest: { tmdbID, mediaType, video, _, replaces in
                XCTAssertEqual(tmdbID, Constants.movieTMDBID)
                XCTAssertEqual(mediaType, "movie")
                XCTAssertEqual(video, .uhd4K)
                XCTAssertTrue(replaces)
                return "Requested 4K replacement via Seerr."
            },
            onSubmitArrUpgrade: { targetItem in
                XCTAssertEqual(targetItem.id, item.id)
                return "Radarr upgrade search queued."
            },
            currentPlaybackPosition: { (currentPosition.value, Constants.movieDuration) },
            resumeStore: resumeStore
        )

        coordinator.start(for: item, preferences: .default, model: model, dependencies: dependencies)
        await waitForModelCondition { model.isPromptVisible }

        let seerCandidate = try XCTUnwrap(model.result?.candidates.first {
            if case .requestSeer = $0.action { return true }
            return false
        })
        model.onSelectCandidate?(seerCandidate)
        await waitForModelCondition { model.statusMessage != nil && model.submittingCandidateID == nil }

        XCTAssertEqual(
            resumeStore.pendingPosition(for: item, now: Constants.baseDate),
            Constants.savedSeerPosition
        )
        XCTAssertEqual(
            String(localized: try XCTUnwrap(model.statusMessage)),
            "Requested 4K replacement via Seerr."
        )

        // Now trigger Arr upgrade at a newer position.
        currentPosition.value = Constants.savedArrPosition
        let arrCandidate = try XCTUnwrap(model.result?.candidates.first {
            if case .triggerArrUpgrade = $0.action { return true }
            return false
        })
        model.onSelectCandidate?(arrCandidate)
        await waitForModelCondition {
            model.submittingCandidateID == nil
                && model.statusMessage.map { String(localized: $0) } == "Radarr upgrade search queued."
        }

        XCTAssertEqual(
            resumeStore.pendingPosition(for: item, now: Constants.baseDate),
            Constants.savedArrPosition
        )
    }

    // MARK: - Session & profile fencing

    func testStaleSessionFencesLateDiscoveryAndLateSubmissionResults() async throws {
        // 1. Late discovery discarded when session becomes non-current.
        let discoveryClock = FakeClock(baseDate: Constants.baseDate)
        let discoveryModel = PlayerBetterVersionModel()
        let item = makeMovie(id: "iptv-movie", accountID: Constants.iptvAccountID)
        let snapshot = makeStabilized1080pSnapshot(itemID: item.id, accountID: Constants.iptvAccountID)
        let plexInput = makeFourKPlayableInput(accountID: Constants.plexAccountID, accountName: "Plex Home")
        let discoveryGate = AsyncGate()
        let sessionCurrent = MainActorBox(true)

        let discoveryDeps = makeDependencies(
            clock: discoveryClock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in
                await discoveryGate.wait()
                return [plexInput]
            },
            discoverRequests: { _, _ in [] },
            isSessionCurrent: { sessionCurrent.value }
        )

        coordinator.start(for: item, preferences: .default, model: discoveryModel, dependencies: discoveryDeps)
        await discoveryGate.waitUntilEntered()
        sessionCurrent.value = false
        await discoveryGate.open()
        await Task.yield()
        await Task.yield()

        XCTAssertNil(discoveryModel.result)
        XCTAssertFalse(discoveryModel.isPromptVisible)

        // 2. Late submission result discarded when session becomes non-current mid-flight.
        let submitClock = FakeClock(baseDate: Constants.baseDate)
        let submitModel = PlayerBetterVersionModel()
        let submitGate = AsyncGate()
        let submitSessionCurrent = MainActorBox(true)

        let seerInput = BetterVersionRequestInput(
            channel: .seer(
                tmdbID: Constants.movieTMDBID,
                mediaType: "movie",
                serverName: "Seerr",
                availability: .unknown
            ),
            video: .uhd4K,
            audio: .bestAvailable,
            replacesExisting: false
        )
        let submitDeps = makeDependencies(
            clock: submitClock.makeClock(),
            sampleCurrentQuality: { snapshot },
            discoverPlayable: { _ in [] },
            discoverRequests: { _, _ in [seerInput] },
            isSessionCurrent: { submitSessionCurrent.value },
            onSubmitSeerRequest: { _, _, _, _, _ in
                await submitGate.wait()
                return "Late status that must be discarded"
            }
        )

        coordinator.start(for: item, preferences: .default, model: submitModel, dependencies: submitDeps)
        await waitForModelCondition { submitModel.isPromptVisible }

        let seerCandidate = try XCTUnwrap(submitModel.result?.candidates.first)
        submitModel.onSelectCandidate?(seerCandidate)
        await submitGate.waitUntilEntered()

        submitSessionCurrent.value = false
        await submitGate.open()
        await Task.yield()
        await Task.yield()

        XCTAssertNil(submitModel.statusMessage)
    }

    // MARK: - Fixtures & helpers

    private func makeMovie(id: String, accountID: String) -> MediaItem {
        MediaItem(
            id: id,
            title: "Dune: Part Two",
            kind: .movie,
            productionYear: 2024,
            providerIDs: ["Tmdb": String(Constants.movieTMDBID)],
            sourceAccountID: accountID
        )
    }

    private func makeStabilized1080pSnapshot(itemID: String, accountID: String) -> PlaybackQualitySnapshot {
        PlaybackQualitySnapshot(
            sourceAccountID: accountID,
            itemID: itemID,
            versionID: "v-1080",
            width: 1920,
            height: 1080,
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            bitrateBps: Constants.iptvBitrateBps
        )
    }

    private func makeFourKPlayableInput(accountID: String, accountName: String) -> BetterVersionPlayableInput {
        let item = makeMovie(id: "\(accountID)-movie-4k", accountID: accountID)
        let version = MediaVersion(
            id: "\(accountID)-v-4k",
            width: 3840,
            height: 2160,
            bitrate: Constants.uhdBitrateBps,
            videoCodec: "hevc",
            videoRange: "DOVI",
            audioCodec: "truehd",
            audioChannels: 8,
            audioProfile: "Dolby Atmos",
            container: "mkv",
            sourceItemID: item.id,
            sourceAccountID: accountID
        )
        return BetterVersionPlayableInput(
            accountID: accountID,
            accountName: accountName,
            providerKind: .plex,
            item: item,
            version: version
        )
    }

    private func make1080pPlayableInput(
        accountID: String,
        accountName: String,
        itemID: String,
        bitrateBps: Int
    ) -> BetterVersionPlayableInput {
        let item = makeMovie(id: itemID, accountID: accountID)
        let version = MediaVersion(
            id: "\(itemID)-v",
            width: 1920,
            height: 1080,
            bitrate: bitrateBps,
            videoCodec: "h264",
            videoRange: "SDR",
            audioCodec: "eac3",
            audioChannels: 6,
            container: "mkv",
            sourceItemID: item.id,
            sourceAccountID: accountID
        )
        return BetterVersionPlayableInput(
            accountID: accountID,
            accountName: accountName,
            providerKind: .mediaShare,
            item: item,
            version: version
        )
    }

    private func makeDependencies(
        clock: BetterVersionDiscoveryCoordinator.Clock,
        sampleCurrentQuality: @escaping @MainActor @Sendable () -> PlaybackQualitySnapshot,
        discoverPlayable: @escaping @Sendable (MediaItem) async -> [BetterVersionPlayableInput],
        discoverRequests: @escaping @Sendable (MediaItem, BetterVersionQualityTarget) async -> [BetterVersionRequestInput],
        isSessionCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
        onSelectPlayable: @escaping @MainActor @Sendable (BetterVersionCandidate, MediaItem, String, String?) -> Void = { _, _, _, _ in },
        onSubmitSeerRequest: @escaping @MainActor @Sendable (Int, String, MediaRequestVideo, MediaRequestAudio, Bool) async -> LocalizedStringResource = { _, _, _, _, _ in "Requested." },
        onSubmitArrUpgrade: @escaping @MainActor @Sendable (MediaItem) async -> LocalizedStringResource = { _ in "Upgrade queued." },
        currentPlaybackPosition: @escaping @MainActor @Sendable () -> (position: TimeInterval, duration: TimeInterval?) = { (0, nil) },
        resumeStore: (any BetterVersionResumeStoring)? = nil
    ) -> BetterVersionDiscoveryCoordinator.Dependencies {
        BetterVersionDiscoveryCoordinator.Dependencies(
            sampleCurrentQuality: sampleCurrentQuality,
            discoverPlayable: discoverPlayable,
            discoverRequests: discoverRequests,
            isSessionCurrent: isSessionCurrent,
            capabilities: {
                MediaCapabilities(
                    supportsHEVC: true,
                    supportsHDR10: true,
                    supportsHLG: true,
                    supportsDolbyVision: true,
                    maxOutputChannels: 8,
                    supportsAtmos: true
                )
            },
            onSelectPlayable: onSelectPlayable,
            onSubmitSeerRequest: onSubmitSeerRequest,
            onSubmitArrUpgrade: onSubmitArrUpgrade,
            currentPlaybackPosition: currentPlaybackPosition,
            resumeStore: resumeStore,
            clock: clock
        )
    }

    /// Waits deterministically on `@Observable` `PlayerBetterVersionModel` changes without wall-clock sleep.
    private func waitForModelCondition(_ condition: @escaping @MainActor () -> Bool) async {
        while !condition() {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = condition()
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}

// MARK: - Deterministic test doubles

@MainActor
private final class MainActorBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private final class LockedDateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ initial: Date) {
        self.value = initial
    }

    var current: Date {
        lock.withLock { value }
    }

    func set(_ date: Date) {
        lock.withLock { value = date }
    }
}

private actor FakeClock {
    private struct Waiter {
        let id: UUID
        let wakeAt: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private let baseDate: Date
    private let dateBox: LockedDateBox
    private var elapsed: Duration = .zero
    private var waiters: [Waiter] = []
    private var cancelledIDs: Set<UUID> = []
    private var countObservers: [(minimum: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(baseDate: Date) {
        self.baseDate = baseDate
        self.dateBox = LockedDateBox(baseDate)
    }

    nonisolated func makeClock() -> BetterVersionDiscoveryCoordinator.Clock {
        let box = dateBox
        return BetterVersionDiscoveryCoordinator.Clock(
            now: { box.current },
            sleep: { duration in
                try await self.sleep(for: duration)
            }
        )
    }

    func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if cancelledIDs.remove(id) != nil || Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let wakeAt = elapsed + duration
                waiters.append(Waiter(id: id, wakeAt: wakeAt, continuation: continuation))
                notifyObservers()
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    func waitUntilWaiterCount(atLeast minimum: Int) async {
        if waiters.count >= minimum { return }
        await withCheckedContinuation { continuation in
            countObservers.append((minimum, continuation))
        }
    }

    func advance(by delta: Duration) {
        elapsed += delta
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        dateBox.set(baseDate.addingTimeInterval(seconds))

        let ready = waiters
            .filter { $0.wakeAt <= elapsed }
            .sorted { $0.wakeAt < $1.wakeAt }
        waiters.removeAll { $0.wakeAt <= elapsed }
        for waiter in ready {
            waiter.continuation.resume()
        }
    }

    private func cancelWaiter(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
        } else {
            cancelledIDs.insert(id)
        }
    }

    private func notifyObservers() {
        var remaining: [(minimum: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for observer in countObservers {
            if waiters.count >= observer.minimum {
                observer.continuation.resume()
            } else {
                remaining.append(observer)
            }
        }
        countObservers = remaining
    }
}

private actor QueryLog {
    private(set) var names: [String] = []
    func record(_ name: String) { names.append(name) }
}

private actor AsyncGate {
    private var isOpen = false
    private var entered = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    private var cancelledIDs: Set<UUID> = []

    func wait() async {
        entered = true
        let notify = enteredWaiters
        enteredWaiters.removeAll()
        notify.forEach { $0.resume() }
        guard !isOpen else { return }
        let id = UUID()
        await withCheckedContinuation { continuation in
            waiters.append((id, continuation))
        }
    }

    func waitRespectingCancellation() async {
        entered = true
        let notify = enteredWaiters
        enteredWaiters.removeAll()
        notify.forEach { $0.resume() }
        guard !isOpen, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if isOpen || cancelledIDs.remove(id) != nil || Task.isCancelled {
                    continuation.resume()
                    return
                }
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.continuation.resume() }
    }

    private func cancel(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume()
        } else {
            cancelledIDs.insert(id)
        }
    }
}

private actor CounterActor {
    private(set) var value = 0
    func increment() { value += 1 }
}

import CoreModels
import FeaturePlayback
import Foundation

/// Orchestrates concurrent post-play and on-demand better-version discovery while
/// playback runs uninterrupted.
///
/// Coordinates three concurrent legs bounded by a configurable deadline:
/// - **P1 (Live stream probe):** Samples live quality immediately and polls every
///   500 ms up to `min(searchTimeoutSeconds, 4)` s until resolution and audio/bitrate
///   stabilize, merging the richest observed snapshot.
/// - **P2 (Cross-source + request/upgrade discovery):** Concurrently discovers playable
///   alternatives across active accounts and request/upgrade options via Seerr and
///   configured Radarr/Sonarr managers.
/// - **P3 (Bounded deadline race):** Races completion of P1 + P2 against
///   `preferences.searchTimeoutSeconds` via an `AsyncStream` so a stalled provider
///   cannot delay publication past the deadline.
@MainActor
public final class BetterVersionDiscoveryCoordinator {
    /// Injectable clock so discovery stabilization, deadlines, countdowns, and
    /// resume-handoff timestamps are deterministic in unit tests.
    public struct Clock: Sendable {
        public let now: @Sendable () -> Date
        public let sleep: @Sendable (Duration) async throws -> Void

        public init(
            now: @escaping @Sendable () -> Date,
            sleep: @escaping @Sendable (Duration) async throws -> Void
        ) {
            self.now = now
            self.sleep = sleep
        }

        public static let live = Clock(
            now: Date.init,
            sleep: { try await Task.sleep(for: $0) }
        )
    }

    public struct Dependencies: Sendable {
        public var sampleCurrentQuality: @MainActor @Sendable () -> PlaybackQualitySnapshot
        public var discoverPlayable: @Sendable (MediaItem) async -> [BetterVersionPlayableInput]
        public var discoverRequests: @Sendable (MediaItem, BetterVersionQualityTarget) async -> [BetterVersionRequestInput]
        public var isSessionCurrent: @MainActor @Sendable () -> Bool
        public var capabilities: @MainActor @Sendable () -> MediaCapabilities
        public var onSelectPlayable: @MainActor @Sendable (BetterVersionCandidate, MediaItem, String, String?) -> Void
        public var onSubmitSeerRequest: @MainActor @Sendable (Int, String, MediaRequestVideo, MediaRequestAudio, Bool) async -> LocalizedStringResource
        public var onSubmitArrUpgrade: @MainActor @Sendable (MediaItem) async -> LocalizedStringResource
        public var currentPlaybackPosition: @MainActor @Sendable () -> (position: TimeInterval, duration: TimeInterval?)
        public var resumeStore: (any BetterVersionResumeStoring)?
        public var clock: Clock
        /// Returns once the player shows its first frame, so discovery stays off the startup path.
        public var awaitPlaybackStarted: @MainActor @Sendable () async -> Void = {}

        public init(
            sampleCurrentQuality: @escaping @MainActor @Sendable () -> PlaybackQualitySnapshot,
            discoverPlayable: @escaping @Sendable (MediaItem) async -> [BetterVersionPlayableInput],
            discoverRequests: @escaping @Sendable (MediaItem, BetterVersionQualityTarget) async -> [BetterVersionRequestInput],
            isSessionCurrent: @escaping @MainActor @Sendable () -> Bool,
            capabilities: @escaping @MainActor @Sendable () -> MediaCapabilities = { .detected() },
            onSelectPlayable: @escaping @MainActor @Sendable (BetterVersionCandidate, MediaItem, String, String?) -> Void,
            onSubmitSeerRequest: @escaping @MainActor @Sendable (Int, String, MediaRequestVideo, MediaRequestAudio, Bool) async -> LocalizedStringResource,
            onSubmitArrUpgrade: @escaping @MainActor @Sendable (MediaItem) async -> LocalizedStringResource,
            currentPlaybackPosition: @escaping @MainActor @Sendable () -> (position: TimeInterval, duration: TimeInterval?),
            resumeStore: (any BetterVersionResumeStoring)? = nil,
            clock: Clock = .live
        ) {
            self.sampleCurrentQuality = sampleCurrentQuality
            self.discoverPlayable = discoverPlayable
            self.discoverRequests = discoverRequests
            self.isSessionCurrent = isSessionCurrent
            self.capabilities = capabilities
            self.onSelectPlayable = onSelectPlayable
            self.onSubmitSeerRequest = onSubmitSeerRequest
            self.onSubmitArrUpgrade = onSubmitArrUpgrade
            self.currentPlaybackPosition = currentPlaybackPosition
            self.resumeStore = resumeStore
            self.clock = clock
        }
    }

    private enum DiscoveryEvent: Sendable {
        case qualitySample(PlaybackQualitySnapshot)
        case qualityFinished(PlaybackQualitySnapshot)
        case playableFinished([BetterVersionPlayableInput])
        case requestsFinished([BetterVersionRequestInput])
        case deadlineExpired
    }

    private var sessionID: UInt64 = 0
    private var searchID: UInt64 = 0

    private var currentItem: MediaItem?
    private var currentPreferences: BetterVersionPreferences?
    private weak var model: PlayerBetterVersionModel?
    private var dependencies: Dependencies?

    private var discoveryTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var submissionTask: Task<Void, Never>?

    public init() {}

    /// Starts better-version coordination for a playback session.
    ///
    /// - In `.off` mode, marks the feature unavailable and exits without running discovery.
    /// - In `.manualOnly` mode, wires the Info panel / manual search callbacks without
    ///   running automatic discovery.
    /// - In `.automatic` mode, starts background discovery immediately and surfaces a
    ///   timed countdown prompt when better options are found.
    public func start(
        for item: MediaItem,
        preferences: BetterVersionPreferences,
        model: PlayerBetterVersionModel,
        dependencies: Dependencies
    ) {
        cancel()
        sessionID &+= 1
        currentItem = item
        currentPreferences = preferences
        self.model = model
        self.dependencies = dependencies

        model.reset()
        guard preferences.promptMode != .off else {
            model.isAvailable = false
            clearCallbacks(on: model)
            return
        }

        model.isAvailable = true
        model.onSelectCandidate = { [weak self] candidate in
            self?.handleSelect(candidate)
        }
        model.onRequestManualSearch = { [weak self] in
            self?.triggerManualSearch()
        }
        model.onDismissPrompt = { [weak self] in
            self?.handleDismissPrompt()
        }
        model.onPauseCountdown = { [weak self] in
            self?.handlePauseCountdown()
        }

        if preferences.promptMode == .automatic {
            runDiscovery(showAutomaticPrompt: true)
        }
    }

    /// Re-runs discovery on demand (from the Info panel or "Search Again") without
    /// presenting the automatic countdown banner.
    public func triggerManualSearch() {
        guard let preferences = currentPreferences,
              preferences.promptMode != .off,
              let dependencies,
              dependencies.isSessionCurrent()
        else { return }
        runDiscovery(showAutomaticPrompt: false)
    }

    /// Cancels all in-flight discovery, countdown, and submission tasks cleanly.
    public func cancel() {
        sessionID &+= 1
        searchID &+= 1
        discoveryTask?.cancel()
        discoveryTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        submissionTask?.cancel()
        submissionTask = nil
    }

    // MARK: - Discovery pipeline (P1 + P2 + P3)

    private func runDiscovery(showAutomaticPrompt: Bool) {
        guard let item = currentItem,
              let preferences = currentPreferences,
              let model,
              let dependencies
        else { return }

        discoveryTask?.cancel()
        discoveryTask = nil
        countdownTask?.cancel()
        countdownTask = nil

        searchID &+= 1
        let expectedSessionID = sessionID
        let expectedSearchID = searchID

        model.phase = .searching
        model.statusMessage = nil

        let target = preferences.target(for: item.kind)
        let deadlineSeconds = preferences.searchTimeoutSeconds
        let stabilizeMaxSeconds = min(deadlineSeconds, 4)

        discoveryTask = Task { @MainActor [weak self] in
            await dependencies.awaitPlaybackStarted()
            guard let self,
                  self.sessionID == expectedSessionID,
                  self.searchID == expectedSearchID,
                  !Task.isCancelled,
                  dependencies.isSessionCurrent()
            else { return }

            let initialSnapshot = dependencies.sampleCurrentQuality()
            let initialStabilized = Self.isFullyStabilized(initialSnapshot)

            var bestSnapshot = initialSnapshot
            var playableInputs: [BetterVersionPlayableInput] = []
            var requestInputs: [BetterVersionRequestInput] = []
            var p1Done = initialStabilized
            var playableDone = false
            var requestsDone = false
            var timedOut = false

            let (stream, continuation) = AsyncStream<DiscoveryEvent>.makeStream()

            let p1Task: Task<Void, Never>?
            if initialStabilized {
                p1Task = nil
            } else {
                let maxPolls = max(1, stabilizeMaxSeconds * 2)
                let clock = dependencies.clock
                let sampleQuality = dependencies.sampleCurrentQuality
                let isCurrent = dependencies.isSessionCurrent
                p1Task = Task { @MainActor in
                    var snapshot = initialSnapshot
                    for _ in 0..<maxPolls {
                        do {
                            try await clock.sleep(.milliseconds(500))
                        } catch {
                            break
                        }
                        guard !Task.isCancelled, isCurrent() else { break }
                        let sampled = sampleQuality()
                        let merged = Self.mergeSnapshots(snapshot, with: sampled)
                        let unchanged = (merged == snapshot)
                        snapshot = merged
                        continuation.yield(.qualitySample(snapshot))
                        if Self.isFullyStabilized(snapshot) || (unchanged && Self.hasResolutionAndSecondaryMetric(snapshot)) {
                            break
                        }
                    }
                    continuation.yield(.qualityFinished(snapshot))
                }
            }

            let discoverPlayable = dependencies.discoverPlayable
            let playableTask = Task {
                let inputs = await discoverPlayable(item)
                continuation.yield(.playableFinished(inputs))
            }

            let discoverRequests = dependencies.discoverRequests
            let requestsTask = Task {
                let inputs = await discoverRequests(item, target)
                continuation.yield(.requestsFinished(inputs))
            }

            let clock = dependencies.clock
            let timerTask = Task {
                do {
                    try await clock.sleep(.seconds(deadlineSeconds))
                    guard !Task.isCancelled else { return }
                    continuation.yield(.deadlineExpired)
                } catch {
                    // Cancelled when P1 + P2 complete ahead of deadline or session ends.
                }
            }

            defer {
                p1Task?.cancel()
                playableTask.cancel()
                requestsTask.cancel()
                timerTask.cancel()
                continuation.finish()
            }

            await withTaskCancellationHandler {
                for await event in stream {
                    guard !Task.isCancelled else { break }
                    switch event {
                    case let .qualitySample(snapshot):
                        bestSnapshot = Self.mergeSnapshots(bestSnapshot, with: snapshot)
                    case let .qualityFinished(snapshot):
                        bestSnapshot = Self.mergeSnapshots(bestSnapshot, with: snapshot)
                        p1Done = true
                    case let .playableFinished(inputs):
                        playableInputs = inputs
                        playableDone = true
                    case let .requestsFinished(inputs):
                        requestInputs = inputs
                        requestsDone = true
                    case .deadlineExpired:
                        if !(p1Done && playableDone && requestsDone) {
                            timedOut = true
                        }
                    }

                    if (p1Done && playableDone && requestsDone) || timedOut {
                        break
                    }
                }
            } onCancel: {
                p1Task?.cancel()
                playableTask.cancel()
                requestsTask.cancel()
                timerTask.cancel()
                continuation.finish()
            }

            guard self.sessionID == expectedSessionID,
                  self.searchID == expectedSearchID,
                  !Task.isCancelled,
                  dependencies.isSessionCurrent()
            else { return }

            let searchedSourceCount = Self.searchedSourceCount(
                current: bestSnapshot,
                item: item,
                playable: playableInputs,
                requests: requestInputs
            )
            let result = BetterVersionRanker.evaluate(
                current: bestSnapshot,
                playable: playableInputs,
                requests: requestInputs,
                target: target,
                capabilities: dependencies.capabilities(),
                maxOptionsPerSource: preferences.maxOptionsPerSource,
                timedOut: timedOut,
                searchedSourceCount: searchedSourceCount
            )

            model.result = result
            model.phase = .ready
            self.discoveryTask = nil

            if showAutomaticPrompt,
               result.hasBetterOptions,
               !model.isDialogPresented,
               !model.wasDismissed {
                self.startAutomaticPromptCountdown(
                    seconds: preferences.promptCountdownSeconds,
                    expectedSessionID: expectedSessionID,
                    expectedSearchID: expectedSearchID,
                    model: model,
                    dependencies: dependencies
                )
            }
        }
    }

    // MARK: - Countdown & prompt lifecycle

    private func startAutomaticPromptCountdown(
        seconds: Int,
        expectedSessionID: UInt64,
        expectedSearchID: UInt64,
        model: PlayerBetterVersionModel,
        dependencies: Dependencies
    ) {
        countdownTask?.cancel()
        let total = max(1, seconds)
        model.totalCountdownSeconds = total
        model.remainingCountdownSeconds = total
        model.isPromptVisible = true

        countdownTask = Task { @MainActor [weak self] in
            var remaining = total
            while remaining > 0 {
                do {
                    try await dependencies.clock.sleep(.seconds(1))
                } catch {
                    return
                }
                guard let self,
                      self.sessionID == expectedSessionID,
                      self.searchID == expectedSearchID,
                      !Task.isCancelled,
                      dependencies.isSessionCurrent(),
                      model.isPromptVisible,
                      !model.isDialogPresented,
                      !model.wasDismissed,
                      model.remainingCountdownSeconds != nil
                else { return }

                remaining -= 1
                if remaining <= 0 {
                    model.remainingCountdownSeconds = nil
                    model.isPromptVisible = false
                    model.wasDismissed = true
                    self.countdownTask = nil
                    return
                }
                model.remainingCountdownSeconds = remaining
            }
        }
    }

    private func handleDismissPrompt() {
        countdownTask?.cancel()
        countdownTask = nil
        guard let model else { return }
        model.isPromptVisible = false
        model.remainingCountdownSeconds = nil
        model.wasDismissed = true
    }

    private func handlePauseCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        model?.remainingCountdownSeconds = nil
    }

    // MARK: - Candidate selection

    private func handleSelect(_ candidate: BetterVersionCandidate) {
        guard let item = currentItem,
              let model,
              let dependencies,
              dependencies.isSessionCurrent()
        else { return }

        switch candidate.action {
        case let .playCopy(accountID, _, targetItem, versionID):
            model.isPromptVisible = false
            model.remainingCountdownSeconds = nil
            model.wasDismissed = true
            model.closeDialog()
            cancel()
            dependencies.onSelectPlayable(candidate, targetItem, accountID, versionID)

        case let .requestSeer(tmdbID, mediaType, video, audio, replacesExisting):
            guard model.submittingCandidateID == nil else { return }
            handlePauseCountdown()
            saveResumeHandoffIfEligible(for: item, dependencies: dependencies)
            model.submittingCandidateID = candidate.id
            model.statusMessage = nil

            let expectedSessionID = sessionID
            submissionTask?.cancel()
            submissionTask = Task { @MainActor [weak self] in
                let message = await dependencies.onSubmitSeerRequest(
                    tmdbID, mediaType, video, audio, replacesExisting
                )
                guard let self,
                      self.sessionID == expectedSessionID,
                      !Task.isCancelled,
                      dependencies.isSessionCurrent()
                else { return }
                model.submittingCandidateID = nil
                model.statusMessage = message
                self.submissionTask = nil
            }

        case let .triggerArrUpgrade(_, targetItem, _):
            guard model.submittingCandidateID == nil else { return }
            handlePauseCountdown()
            saveResumeHandoffIfEligible(for: item, dependencies: dependencies)
            model.submittingCandidateID = candidate.id
            model.statusMessage = nil

            let expectedSessionID = sessionID
            submissionTask?.cancel()
            submissionTask = Task { @MainActor [weak self] in
                let message = await dependencies.onSubmitArrUpgrade(targetItem)
                guard let self,
                      self.sessionID == expectedSessionID,
                      !Task.isCancelled,
                      dependencies.isSessionCurrent()
                else { return }
                model.submittingCandidateID = nil
                model.statusMessage = message
                self.submissionTask = nil
            }
        }
    }

    private func saveResumeHandoffIfEligible(for item: MediaItem, dependencies: Dependencies) {
        let playback = dependencies.currentPlaybackPosition()
        guard playback.position.isFinite,
              playback.position >= BetterVersionResumeStore.minimumPositionSeconds
        else { return }
        dependencies.resumeStore?.save(
            for: item,
            position: playback.position,
            duration: playback.duration,
            now: dependencies.clock.now()
        )
    }

    private func clearCallbacks(on model: PlayerBetterVersionModel) {
        model.onSelectCandidate = nil
        model.onRequestManualSearch = nil
        model.onDismissPrompt = nil
        model.onPauseCountdown = nil
    }

    // MARK: - Snapshot stabilization helpers

    private static func isFullyStabilized(_ snapshot: PlaybackQualitySnapshot) -> Bool {
        snapshot.effectiveResolutionLines != nil
            && (snapshot.audioCodec != nil || snapshot.audioChannels != nil)
            && (snapshot.bitrateBps ?? 0) > 0
    }

    private static func hasResolutionAndSecondaryMetric(_ snapshot: PlaybackQualitySnapshot) -> Bool {
        snapshot.effectiveResolutionLines != nil
            && (snapshot.audioCodec != nil || snapshot.audioChannels != nil || (snapshot.bitrateBps ?? 0) > 0)
    }

    private static func mergeSnapshots(
        _ base: PlaybackQualitySnapshot,
        with newer: PlaybackQualitySnapshot
    ) -> PlaybackQualitySnapshot {
        var merged = base
        if let accountID = newer.sourceAccountID, !accountID.isEmpty {
            merged.sourceAccountID = accountID
        }
        if !newer.itemID.isEmpty {
            merged.itemID = newer.itemID
        }
        if let versionID = newer.versionID, !versionID.isEmpty {
            merged.versionID = versionID
        }
        if let width = newer.width, width > 0 {
            merged.width = width
        }
        if let height = newer.height, height > 0 {
            merged.height = height
        }
        if let range = newer.videoRange, !range.isEmpty {
            let currentIsRicher = (merged.isDolbyVision && !newer.isDolbyVision)
                || (merged.isHDR && !newer.isHDR)
            if !currentIsRicher {
                merged.videoRange = range
            }
        }
        merged.isHDR = merged.isHDR || newer.isHDR
        merged.isDolbyVision = merged.isDolbyVision || newer.isDolbyVision
        if merged.isDolbyVision {
            merged.isHDR = true
        }
        if let codec = newer.audioCodec, !codec.isEmpty {
            merged.audioCodec = codec
        }
        if let profile = newer.audioProfile, !profile.isEmpty {
            merged.audioProfile = profile
        }
        if let channels = newer.audioChannels, channels > 0 {
            merged.audioChannels = max(merged.audioChannels ?? 0, channels)
        }
        merged.isAtmos = merged.isAtmos || newer.isAtmos
        if let bitrate = newer.bitrateBps, bitrate > 0 {
            merged.bitrateBps = bitrate
        }
        if let size = newer.sizeBytes, size > 0 {
            merged.sizeBytes = size
        }
        merged.isDiscImage = merged.isDiscImage || newer.isDiscImage
        return merged
    }

    private static func searchedSourceCount(
        current: PlaybackQualitySnapshot,
        item: MediaItem,
        playable: [BetterVersionPlayableInput],
        requests: [BetterVersionRequestInput]
    ) -> Int {
        var sourceIDs = Set(playable.map { "account:\($0.accountID)" })
        if let originAccountID = current.sourceAccountID ?? item.sourceAccountID {
            sourceIDs.insert("account:\(originAccountID)")
        }
        for request in requests {
            switch request.channel {
            case .seer:
                sourceIDs.insert("seer")
            case let .arrUpgrade(managerID, _, _):
                sourceIDs.insert("arr:\(managerID)")
            }
        }
        return sourceIDs.count
    }
}

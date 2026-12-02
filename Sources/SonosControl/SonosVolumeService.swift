import Foundation
import Observation

/// App-wide owner of the opt-in Sonos connection.
///
/// While the app is active and the user has opted in, it reads the speaker's
/// volume, mute and input format about once a second, and raises an `Announcement`
/// when one of them changes so an overlay can show the speaker's real values.
/// It reads only; volume is still changed by the TV remote over HDMI-CEC/IR.
@MainActor
@Observable
public final class SonosVolumeService {
    public struct Announcement: Equatable, Sendable {
        public enum Reason: Equatable, Sendable { case volume, format, stacking }
        public let id: Int
        public let reason: Reason
    }

    public static let shared = SonosVolumeService()

    public static let pollInterval: Duration = .seconds(1)
    /// Consecutive failed reads before looking the speaker up again (its
    /// address may have changed).
    static let failuresBeforeRediscovery = 5
    static let rediscoveryCooldown: Duration = .seconds(30)

    public private(set) var settings: SonosVolumeSettings
    public let controller: SonosVolumeController
    public private(set) var announcement: Announcement?
    /// What Plozz's player is sending, while a Plozz video is playing.
    public private(set) var playbackAudio: SonosPlaybackAudio?
    /// Player settings doubling up with what the profile set on the speaker.
    public private(set) var stacking: Set<SonosPlaybackAudio.Stacking> = []

    @ObservationIgnored private let store: SonosVolumeSettingsStore
    @ObservationIgnored private let makeClient: (SonosSpeaker) -> SonosSpeakerClient
    @ObservationIgnored private let discover: @MainActor () async -> [SonosDiscoveredSpeaker]
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var isAppActive = false
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var lastRediscovery: ContinuousClock.Instant?
    @ObservationIgnored private var announcementCount = 0
    @ObservationIgnored let soundSession: SonosSoundSession

    public init(
        store: SonosVolumeSettingsStore = SonosVolumeSettingsStore(),
        restoreStore: SonosSoundRestoreStore = SonosSoundRestoreStore(),
        makeClient: @escaping (SonosSpeaker) -> SonosSpeakerClient = { SonosSpeakerClient(speaker: $0) },
        discover: @escaping @MainActor () async -> [SonosDiscoveredSpeaker] = { await SonosDiscovery().discover() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        let settings = store.load()
        self.settings = settings
        self.controller = SonosVolumeController(settings: settings, makeClient: makeClient)
        self.makeClient = makeClient
        self.discover = discover
        self.sleep = sleep
        self.soundSession = SonosSoundSession(
            settings: settings, store: restoreStore, makeClient: makeClient, now: now, sleep: sleep
        )
    }

    public var isActive: Bool { settings.activeSpeaker != nil }

    public func update(_ newSettings: SonosVolumeSettings) {
        guard newSettings != settings else { return }
        settings = newSettings
        store.save(newSettings)
        controller.update(settings: newSettings)
        soundSession.update(settings: newSettings)
        consecutiveFailures = 0
        restartPolling()
    }

    /// Call with the scene's foreground state. Nothing runs in the background.
    public func setAppActive(_ active: Bool) {
        guard active != isAppActive else { return }
        isAppActive = active
        restartPolling()
        if active { soundSession.appDidResume() }
    }

    // MARK: Playback sound settings
    //
    // Fire-and-forget: these return immediately and never delay playback.

    public func playbackStarted(_ category: SonosContentCategory) {
        soundSession.playbackStarted(category)
    }

    public var pendingRestore: SonosSoundRestoreRecord? { soundSession.pendingRestore }

    public func restoreSpeakerNow() {
        soundSession.restoreNow()
    }

    /// Reads which controls the chosen speaker has (and their current values)
    /// and remembers the set for its profiles page. Read-only.
    @discardableResult
    public func probeSpeaker() async -> [SonosSoundControl: Int] {
        guard let speaker = settings.speaker else { return [:] }
        let values = await makeClient(speaker).probeControls()
        guard settings.speaker?.uuid == speaker.uuid, !values.isEmpty else { return values }
        var updated = settings
        updated.activeProfiles.supportedControls = Set(values.keys)
        update(updated)
        return values
    }

    /// The app shell reports what the player is sending. Display-only.
    public func playbackAudioChanged(_ audio: SonosPlaybackAudio?) {
        guard audio != playbackAudio else { return }
        playbackAudio = audio
        refreshStacking()
    }

    private func refreshStacking() {
        let next = isActive ? (playbackAudio?.stacking(with: soundSession.pendingRestore) ?? []) : []
        guard next != stacking else { return }
        let isNew = !next.subtracting(stacking).isEmpty
        stacking = next
        if isNew { announce(.stacking) }
    }

    public func playbackEnded() {
        playbackAudio = nil
        stacking = []
        soundSession.playbackEnded()
    }

    /// Restores the speaker before suspension. Await the returned task inside
    /// a background-task assertion so the request completes.
    @discardableResult
    public func appWillSuspend() -> Task<Void, Never> {
        soundSession.appWillSuspend()
    }

    /// One read, for a settings screen's "check connection".
    public func refreshNow() async {
        await poll()
    }

    // MARK: Polling

    private func restartPolling() {
        pollTask?.cancel()
        pollTask = nil
        guard isAppActive, isActive else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                try? await self.sleep(Self.pollInterval)
            }
        }
    }

    func poll() async {
        let before = controller.state
        await controller.refresh()
        guard !Task.isCancelled else { return }
        let after = controller.state
        soundSession.clockTick()
        refreshStacking()
        if let volume = after.volume { soundSession.enforceLimit(observedVolume: volume) }
        if after.lastError == nil {
            consecutiveFailures = 0
        } else {
            consecutiveFailures += 1
            if consecutiveFailures >= Self.failuresBeforeRediscovery { await rediscoverIfDue() }
        }
        // Announce real changes only — not the first read after launch.
        if before.volume != nil, after.volume != nil,
           before.volume != after.volume || before.isMuted != after.isMuted {
            announce(.volume)
        } else if let old = before.inputFormat, let new = after.inputFormat, old != new {
            announce(.format)
        }
    }

    private func announce(_ reason: Announcement.Reason) {
        announcementCount &+= 1
        announcement = Announcement(id: announcementCount, reason: reason)
    }

    private func rediscoverIfDue() async {
        guard let current = settings.speaker else { return }
        let now = ContinuousClock.now
        if let last = lastRediscovery, now - last < Self.rediscoveryCooldown { return }
        lastRediscovery = now
        let found = await discover()
        // Same physical speaker (stable UUID), possibly at a new address.
        guard let match = found.first(where: { $0.speaker.uuid == current.uuid }),
              match.speaker.host != current.host else { return }
        var updated = settings
        updated.speaker?.host = match.speaker.host
        updated.speaker?.port = match.speaker.port
        settings = updated
        store.save(updated)
        controller.update(settings: updated)
        soundSession.update(settings: updated)
        consecutiveFailures = 0
    }
}

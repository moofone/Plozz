import CoreModels
import CoreNetworking
import Foundation
import Observation

/// Reads the home-theater speaker once a second while the player is open, shows the volume
/// toast when it moves, and applies the sound profile for what is playing, including the
/// Night switch on the transport. All writes go through `SonosControlling` and are undone by
/// `finish()`.
@MainActor
@Observable
public final class SonosPlaybackSession {
    /// The last reading from the speaker; nil until the first poll succeeds.
    public private(set) var live: SonosLiveState?
    public private(set) var isNightOn = false
    /// The toast on screen now, if any.
    public private(set) var toast: SonosToast?
    /// False after a failed poll, true again after the next good one.
    public private(set) var isReachable = true
    var speakerScale: Int?
    var speakerClient: SonosClient? { controller as? SonosClient }

    @ObservationIgnored public let player: SonosPlayer
    @ObservationIgnored public var showsVolume: Bool
    @ObservationIgnored public var showsFormat: Bool
    @ObservationIgnored var contentBadges: [MediaBadge] = []
    /// Clock time Night lasts until, as shown ("07:00").
    @ObservationIgnored public var nightEnds: String
    @ObservationIgnored public var nightChanges: [SonosPlaybackChange]

    @ObservationIgnored private let controller: any SonosControlling
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let toastDuration: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var base = SonosProfileLayer()
    @ObservationIgnored private var night = SonosProfileLayer()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var toastGeneration = 0
    @ObservationIgnored private var readsSinceFullState = 0
    /// True while the speaker pushes its volume changes (`SonosVolumeEventHub`); polling then only backs it up.
    @ObservationIgnored var hasEvents = false
    /// The app-wide session stays quiet while a player shows its own toast.
    @ObservationIgnored var isAppWide = false
    /// Changes Plozz itself just wrote are not announced as volume changes.
    @ObservationIgnored private var quietUntil = ContinuousClock.now
    @ObservationIgnored private var eventsTask: Task<Void, Never>?

    public init(
        player: SonosPlayer,
        controller: any SonosControlling,
        nightChanges: [SonosPlaybackChange] = [],
        nightEnds: String = "07:00",
        showsVolume: Bool = true,
        showsFormat: Bool = true,
        interval: Duration = .seconds(1),
        toastDuration: Duration = .milliseconds(1600),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.player = player
        self.controller = controller
        self.nightChanges = nightChanges
        self.nightEnds = nightEnds
        self.showsVolume = showsVolume
        self.showsFormat = showsFormat
        self.interval = interval
        self.toastDuration = toastDuration
        self.sleep = sleep
    }

    // MARK: Polling

    /// Starts reading the speaker: once a second until its events arrive, then a slow check every 15 s. Call when the player appears; idempotent.
    public func beginPolling() {
        guard pollTask == nil else { return }
        attachEvents()
        pollTask = Task { [weak self, interval, sleep] in
            while !Task.isCancelled {
                await self?.poll(announce: true)
                guard self != nil else { return }
                let wait = self?.hasEvents == true ? Duration.seconds(15) : interval
                try? await sleep(wait)
            }
        }
    }

    public func endPolling() {
        pollTask?.cancel()
        pollTask = nil
        detachEvents()
    }

    // MARK: Events

    /// Subscribes to the speaker's volume events so the toast follows a change at once.
    func attachEvents() {
        guard eventsTask == nil else { return }
        eventsTask = Task { [weak self] in
            guard let self else { return }
            // Events count as working once the first one arrives (`receive`); until then polling stays quick.
            _ = await SonosVolumeEventHub.shared.attach(self)
        }
    }

    func detachEvents() {
        eventsTask?.cancel()
        eventsTask = nil
        hasEvents = false
        SonosVolumeEventHub.shared.detach(self)
    }

    /// A pushed volume or mute change.
    func receive(_ event: SonosVolumeEvent) {
        if eventsTask != nil { hasEvents = true }
        guard var updated = live else { return }
        let volume = event.volume ?? updated.volume
        let muted = event.isMuted ?? updated.isMuted
        guard volume != updated.volume || muted != updated.isMuted else { return }
        updated.volume = volume
        updated.isMuted = muted
        live = updated
        let announce = isAppWide ? SonosPlaybackActivity.runningSessions == 0 : true
        if announce, showsVolume, ContinuousClock.now >= quietUntil { showVolumeToast() }
    }

    /// One read. A change of volume or mute shows the toast when `announce` is set.
    public func refresh(announce: Bool) async {
        do {
            let fresh = try await controller.state(of: player)
            let previous = live
            live = fresh
            isReachable = true
            if announce, showsVolume, let previous,
               previous.volume != fresh.volume || previous.isMuted != fresh.isMuted {
                SonosEventTrace.note("full read caught volume=\(fresh.volume) (events \(hasEvents ? "on" : "off"))")
                showVolumeToast()
            }
        } catch {
            if isReachable { PlozzLog.playback.debug("Sonos speaker did not answer a state read.") }
            isReachable = false
        }
    }

    /// One poll: the volume and mute only, with the full state (the format line, Night) read every 20th time or when
    /// nothing is known yet. The full read is many requests and waits for the slowest, which made the toast lag.
    public func poll(announce: Bool) async {
        // With pushed events the poll is only a slow check of the rest of the state (the format line, Night).
        guard live != nil, !hasEvents, readsSinceFullState < 20 else {
            readsSinceFullState = 0
            await refresh(announce: announce)
            return
        }
        readsSinceFullState += 1
        do {
            let reading = try await controller.volume(of: player)
            isReachable = true
            guard var updated = live, updated.volume != reading.volume || updated.isMuted != reading.isMuted else { return }
            SonosEventTrace.note("poll caught volume=\(reading.volume) (events \(hasEvents ? "on" : "off"))")
            updated.volume = reading.volume
            updated.isMuted = reading.isMuted
            live = updated
            if announce, showsVolume { showVolumeToast() }
        } catch {
            if isReachable { PlozzLog.playback.debug("Sonos speaker did not answer a volume read.") }
            isReachable = false
        }
    }

    // MARK: Profiles

    /// Applies the profile for what is starting. Night's own profile is the Night switch.
    public func apply(kind: SonosProfileKind, changes: [SonosPlaybackChange]) async {
        if kind == .night {
            nightChanges = changes
            await setNight(true)
        } else {
            await write(changes, into: \.base)
            await refresh(announce: false)
        }
    }

    /// The moon button / Night row. Turning it on lowers only what the profile says; turning it
    /// off puts back what it changed and leaves the profile for the title as it was.
    public func setNight(_ on: Bool) async {
        guard on != isNightOn else { return }
        if on {
            await write(nightChanges, into: \.night)
            isNightOn = true
            await refresh(announce: false)
            if showsVolume { present(nightToast()) }
        } else {
            await restore(\.night)
            isNightOn = false
            await refresh(announce: false)
            if showsVolume { showVolumeToast() }
        }
    }

    public func toggleNight() async { await setNight(!isNightOn) }

    /// Puts the speaker back to how it was before the session and stops polling.
    public func finish() async {
        endPolling()
        toastTask?.cancel()
        toast = nil
        await restore(\.night)
        await restore(\.base)
        isNightOn = false
    }

    // MARK: Toast

    private func showVolumeToast() {
        guard let live else { return }
        present(.volume(
            room: player.roomName, level: live.volume, isMuted: live.isMuted,
            badges: showsFormat ? contentBadges : [],
            nightLimit: isNightOn ? nightChanges.first { $0.setting == .volume }?.value : nil,
            nightUntil: isNightOn ? nightEnds : nil
        ))
    }

    private func nightToast() -> SonosToast {
        func value(_ setting: SonosSetting) -> Int? { nightChanges.first { $0.setting == setting }?.value }
        return .nightOn(
            until: nightEnds, nightSound: value(.nightMode) == 1,
            subLevel: value(.subLevel), volumeLimit: value(.volume)
        )
    }

    private func present(_ content: SonosToast) {
        toast = content
        toastGeneration += 1
        let generation = toastGeneration
        toastTask?.cancel()
        toastTask = Task { [weak self, toastDuration, sleep] in
            try? await sleep(toastDuration)
            guard !Task.isCancelled, let self, self.toastGeneration == generation else { return }
            self.toast = nil
        }
    }

    // MARK: Writing

    private func write(_ changes: [SonosPlaybackChange], into layer: ReferenceWritableKeyPath<SonosPlaybackSession, SonosProfileLayer>) async {
        guard !changes.isEmpty else { return }
        guard let state = await currentState() else { return }
        let writes = self[keyPath: layer].plan(changes, state: state)
        await send(writes)
    }

    private func restore(_ layer: ReferenceWritableKeyPath<SonosPlaybackSession, SonosProfileLayer>) async {
        let owned = self[keyPath: layer]
        guard !owned.isEmpty else { return }
        let writes = owned.restorePlan(state: await currentState())
        self[keyPath: layer] = SonosProfileLayer()
        await send(writes)
    }

    private func currentState() async -> SonosLiveState? {
        if let fresh = try? await controller.state(of: player) {
            live = fresh
            return fresh
        }
        return live
    }

    private func send(_ writes: [SonosPlaybackChange]) async {
        quietUntil = ContinuousClock.now + .milliseconds(1500)
        for change in writes {
            do {
                try await controller.set(change.setting, to: change.value, on: player)
            } catch {
                PlozzLog.playback.debug("Sonos setting write failed: \(change.setting.rawValue)")
            }
        }
    }
}

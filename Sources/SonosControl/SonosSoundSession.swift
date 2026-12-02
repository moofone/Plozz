import Foundation

/// Persisted before Plozz changes a speaker setting, so it can be put back
/// even if the app is suspended or killed before playback "ends".
public struct SonosSoundRestoreRecord: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        /// The speaker's own value before Plozz touched it.
        public var original: Int
        /// What Plozz set. A value is only put back while the speaker still
        /// reports exactly this, so a change the user made meanwhile wins.
        public var applied: Int
    }

    public var speaker: SonosSpeaker
    public var controls: [SonosSoundControl: Entry] = [:]
    public var volume: Entry?

    public var isEmpty: Bool { controls.isEmpty && volume == nil }

    public init(speaker: SonosSpeaker) { self.speaker = speaker }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        speaker = try container.decode(SonosSpeaker.self, forKey: .speaker)
        let raw = (try? container.decodeIfPresent([String: Entry].self, forKey: .controls)) ?? [:]
        for (key, entry) in raw { if let control = SonosSoundControl(rawValue: key) { controls[control] = entry } }
        volume = try? container.decodeIfPresent(Entry.self, forKey: .volume)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(speaker, forKey: .speaker)
        try container.encode(Dictionary(uniqueKeysWithValues: controls.map { ($0.key.rawValue, $0.value) }), forKey: .controls)
        try container.encodeIfPresent(volume, forKey: .volume)
    }

    private enum CodingKeys: String, CodingKey { case speaker, controls, volume }
}

/// Stored apart from settings, so a damaged settings value can't block a restore.
public struct SonosSoundRestoreStore {
    public static let storageKey = "com.plozz.sonosSoundRestore"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> SonosSoundRestoreRecord? {
        defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(SonosSoundRestoreRecord.self, from: $0) }
    }

    public func save(_ record: SonosSoundRestoreRecord?) {
        if let record, !record.isEmpty, let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: Self.storageKey)
        } else {
            defaults.removeObject(forKey: Self.storageKey)
        }
    }
}

/// Applies the sound profile for what's playing and puts the speaker back
/// afterwards. Every call returns immediately; speaker work runs on a serial
/// queue off the playback path, and each step re-reads the latest state, so
/// fast start/stop sequences converge on the right result.
@MainActor
final class SonosSoundSession {
    /// Raise volume in steps of this size, `rampInterval` apart.
    static let rampStep = 5
    static let rampInterval: Duration = .milliseconds(300)

    private let store: SonosSoundRestoreStore
    private let makeClient: (SonosSpeaker) -> SonosSpeakerClient
    private let now: () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private var tail: Task<Void, Never>?

    /// What is playing; `nil` when nothing is.
    private(set) var category: SonosContentCategory?
    private var isSuspended = false
    private var settings: SonosVolumeSettings
    /// Volume limit of the profile currently applied, if any.
    private(set) var activeVolumeLimit: Int?
    private(set) var lastAppliedNight: Bool?

    init(settings: SonosVolumeSettings, store: SonosSoundRestoreStore,
         makeClient: @escaping (SonosSpeaker) -> SonosSpeakerClient,
         now: @escaping () -> Date, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.settings = settings
        self.store = store
        self.makeClient = makeClient
        self.now = now
        self.sleep = sleep
    }

    var pendingRestore: SonosSoundRestoreRecord? { store.load() }

    // MARK: Events — each returns at once

    @discardableResult func playbackStarted(_ category: SonosContentCategory) -> Task<Void, Never> {
        self.category = category
        return reconcile()
    }

    @discardableResult func playbackEnded() -> Task<Void, Never> {
        category = nil
        return reconcile()
    }

    @discardableResult func update(settings: SonosVolumeSettings) -> Task<Void, Never> {
        self.settings = settings
        return reconcile()
    }

    /// The Apple TV is going to sleep or another app is taking over.
    @discardableResult func appWillSuspend() -> Task<Void, Never> {
        isSuspended = true
        return reconcile()
    }

    @discardableResult func appDidResume() -> Task<Void, Never> {
        isSuspended = false
        return reconcile()
    }

    /// Called periodically: re-applies when Night hours begin or end mid-playback.
    @discardableResult func clockTick() -> Task<Void, Never>? {
        guard category != nil, !isSuspended, lastAppliedNight != nil, lastAppliedNight != isNight else { return nil }
        return reconcile()
    }

    /// Restore immediately (the settings page's "Restore speaker now").
    @discardableResult func restoreNow() -> Task<Void, Never> {
        enqueue { [weak self] in await self?.restoreAll() }
    }

    /// While a profile with a volume limit is active, bring the volume back down.
    @discardableResult func enforceLimit(observedVolume: Int) -> Task<Void, Never>? {
        guard category != nil, !isSuspended, let limit = activeVolumeLimit, observedVolume > limit,
              let speaker = settings.activeSpeaker else { return nil }
        return enqueue { [weak self] in
            guard let self, self.activeVolumeLimit == limit else { return }
            await self.moveVolume(client: self.makeClient(speaker), to: limit, ceiling: limit)
        }
    }

    // MARK: Work

    private var isNight: Bool {
        settings.activeProfiles.night.contains(minute: Self.minuteOfDay(now()))
    }

    static func minuteOfDay(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        tail = task
        return task
    }

    private func reconcile() -> Task<Void, Never> {
        enqueue { [weak self] in
            guard let self else { return }
            if let category = self.category, !self.isSuspended, let speaker = self.settings.activeSpeaker {
                let night = self.isNight
                let targets = SonosSoundTargets.resolve(
                    self.settings.activeProfiles, category: category,
                    minuteOfDay: Self.minuteOfDay(self.now()), maximumVolume: self.settings.maximumVolume
                )
                await self.apply(targets, to: speaker)
                self.lastAppliedNight = night
            } else {
                self.activeVolumeLimit = nil
                self.lastAppliedNight = nil
                await self.restoreAll()
            }
        }
    }

    private func apply(_ targets: SonosSoundTargets, to speaker: SonosSpeaker) async {
        // A record for another speaker (the user switched) is restored first.
        if let old = store.load(), old.speaker.uuid != speaker.uuid { await restoreAll() }
        var record = store.load() ?? SonosSoundRestoreRecord(speaker: speaker)
        let client = makeClient(speaker)

        // Controls no longer targeted (content changed, Night ended) go back.
        for (control, entry) in record.controls where targets.controls[control] == nil {
            if await restore(control, entry, client: client) { record.controls[control] = nil }
        }
        store.save(record)

        for (control, target) in targets.controls.sorted(by: { ($0.key.writeOrder, $0.key) < ($1.key.writeOrder, $1.key) }) {
            guard let current = try? await client.read(control) else { continue }
            guard current != target else { continue }
            let previous = record.controls[control]
            let original = previous?.original ?? current
            record.controls[control] = .init(original: original, applied: target)
            store.save(record) // persisted before the write
            guard isStillApplying(speaker) else { return }
            if (try? await client.write(control, target)) == nil {
                // Not written: keep only an earlier, still-standing claim.
                record.controls[control] = previous
                store.save(record)
            }
        }

        activeVolumeLimit = targets.volumeLimit
        if let start = targets.startVolume, let current = try? await client.volume(), current != start {
            let original = record.volume?.original ?? current
            let ceiling = min(targets.volumeLimit ?? settings.maximumVolume, settings.maximumVolume)
            record.volume = .init(original: original, applied: min(start, ceiling))
            store.save(record)
            guard isStillApplying(speaker) else { return }
            let reached = await moveVolume(client: client, to: start, ceiling: ceiling)
            if let reached { record.volume?.applied = reached; store.save(record) }
        } else if let limit = targets.volumeLimit, let current = try? await client.volume(), current > limit {
            await moveVolume(client: client, to: limit, ceiling: limit)
        }
    }

    private func isStillApplying(_ speaker: SonosSpeaker) -> Bool {
        category != nil && !isSuspended && settings.activeSpeaker?.uuid == speaker.uuid
    }

    /// Lowers at once (in bounded steps); raises gradually; never above `ceiling`.
    @discardableResult
    private func moveVolume(client: SonosSpeakerClient, to target: Int, ceiling: Int) async -> Int? {
        let goal = min(target, ceiling)
        var current = try? await client.volume()
        var guardSteps = 0
        while let level = current, level != goal, guardSteps < 40 {
            guardSteps += 1
            let raising = goal > level
            if raising {
                guard isStillApplyingVolume else { return level }
                try? await sleep(Self.rampInterval)
            }
            let delta = raising ? min(Self.rampStep, goal - level) : max(-SonosSpeakerClient.maximumStep, goal - level)
            current = try? await client.adjustVolume(by: delta, maximumVolume: ceiling)
            if current == level { break } // speaker refused (e.g. at the cap)
        }
        return current
    }

    private var isStillApplyingVolume: Bool { category != nil && !isSuspended }

    private func restoreAll() async {
        guard var record = store.load() else { return }
        let client = makeClient(record.speaker)
        for (control, entry) in record.controls.sorted(by: { ($0.key.writeOrder, $0.key) < ($1.key.writeOrder, $1.key) }) {
            if await restore(control, entry, client: client) { record.controls[control] = nil }
        }
        if let volume = record.volume {
            if let current = try? await client.volume() {
                // Only ever downward, and only if nobody touched it since.
                if current == volume.applied, volume.original < current {
                    await moveVolume(client: client, to: volume.original, ceiling: current)
                }
                record.volume = nil
            }
        }
        store.save(record)
    }

    /// True when the entry is settled (restored, or the user changed it).
    private func restore(_ control: SonosSoundControl, _ entry: SonosSoundRestoreRecord.Entry,
                         client: SonosSpeakerClient) async -> Bool {
        guard let current = try? await client.read(control) else { return false }
        guard current == entry.applied else { return true }
        return (try? await client.write(control, entry.original)) != nil
    }
}

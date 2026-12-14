import Foundation

/// Persisted playback position captured when the viewer requests or triggers a replacement
/// for a lower-quality stream, so the upgraded copy can resume where they left off.
public struct BetterVersionResumeRecord: Codable, Equatable, Sendable {
    public let identityKey: String
    public let positionSeconds: TimeInterval
    public let durationSeconds: TimeInterval?
    public let originAccountID: String?
    public let originItemID: String
    public let recordedAt: Date
    public let expiresAt: Date

    public init(
        identityKey: String,
        positionSeconds: TimeInterval,
        durationSeconds: TimeInterval?,
        originAccountID: String?,
        originItemID: String,
        recordedAt: Date,
        expiresAt: Date
    ) {
        self.identityKey = identityKey
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.originAccountID = originAccountID
        self.originItemID = originItemID
        self.recordedAt = recordedAt
        self.expiresAt = expiresAt
    }
}

public protocol BetterVersionResumeStoring: Sendable {
    func save(for item: MediaItem, position: TimeInterval, duration: TimeInterval?, now: Date)
    func pendingPosition(for item: MediaItem, now: Date) -> TimeInterval?
    func consume(for item: MediaItem)
}

public extension BetterVersionResumeStoring {
    func save(for item: MediaItem, position: TimeInterval, duration: TimeInterval?) {
        save(for: item, position: position, duration: duration, now: Date())
    }

    func pendingPosition(for item: MediaItem) -> TimeInterval? {
        pendingPosition(for: item, now: Date())
    }
}

/// Profile-scoped `UserDefaults` store for deferred better-version resume handoffs.
public final class BetterVersionResumeStore: BetterVersionResumeStoring, @unchecked Sendable {
    /// Minimum watched offset worth saving (avoids saving accidental 2-second peeks).
    public static let minimumPositionSeconds: TimeInterval = 15
    /// Records expire after 14 days so stale handoffs never hijack a fresh rewatch.
    public static let retentionSeconds: TimeInterval = 14 * 24 * 60 * 60
    /// Maximum number of retained handoff entries per profile.
    public static let maxEntries = 64

    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.storageKey = SettingsKey.scoped("com.plozz.betterVersionResumeHandoff", namespace: namespace)
    }

    public func save(for item: MediaItem, position: TimeInterval, duration: TimeInterval?, now: Date = Date()) {
        guard position.isFinite, position >= Self.minimumPositionSeconds else { return }
        if let duration, duration.isFinite, duration > 0, position >= duration - 30 {
            return
        }
        let keys = Self.identityKeys(for: item)
        guard let primaryKey = keys.first else { return }

        lock.lock()
        defer { lock.unlock() }

        var records = loadRecordsLocked(now: now)
        let record = BetterVersionResumeRecord(
            identityKey: primaryKey,
            positionSeconds: position,
            durationSeconds: duration,
            originAccountID: item.sourceAccountID,
            originItemID: item.id,
            recordedAt: now,
            expiresAt: now.addingTimeInterval(Self.retentionSeconds)
        )
        for key in keys {
            records[key] = record
        }
        if records.count > Self.maxEntries {
            let trimmed = records
                .sorted { $0.value.recordedAt > $1.value.recordedAt }
                .prefix(Self.maxEntries)
            records = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        persistRecordsLocked(records)
    }

    public func pendingPosition(for item: MediaItem, now: Date = Date()) -> TimeInterval? {
        let keys = Self.identityKeys(for: item)
        guard !keys.isEmpty else { return nil }

        lock.lock()
        defer { lock.unlock() }

        let records = loadRecordsLocked(now: now)
        for key in keys {
            if let record = records[key], record.expiresAt > now, record.positionSeconds >= Self.minimumPositionSeconds {
                return record.positionSeconds
            }
        }
        return nil
    }

    public func consume(for item: MediaItem) {
        let keys = Self.identityKeys(for: item)
        guard !keys.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        var records = loadRecordsLocked(now: Date())
        var changed = false
        for key in keys {
            if records.removeValue(forKey: key) != nil {
                changed = true
            }
        }
        if changed {
            persistRecordsLocked(records)
        }
    }

    /// Derives deterministic, kind-scoped cross-source identity keys for `item`.
    public static func identityKeys(for item: MediaItem) -> [String] {
        var keys: [String] = []
        let kindToken = item.kind.rawValue
        for identity in MediaItemIdentity.identities(for: item) {
            switch identity {
            case let .external(source, value):
                keys.append("\(kindToken):ext:\(source):\(value)")
            case let .title(normalizedTitle, year, kind):
                let yearToken = year.map(String.init) ?? "none"
                keys.append("\(kind.rawValue):title:\(normalizedTitle):\(yearToken)")
            case .sameItemID:
                break
            }
        }
        if item.kind == .episode,
           let seriesTMDB = item.providerIDs["SeriesTmdb"] ?? item.providerIDs["seriesTmdb"],
           let season = item.seasonNumber,
           let episode = item.episodeNumber {
            keys.append("episode:series-tmdb:\(seriesTMDB):s\(season)e\(episode)")
        }
        return keys
    }

    private func loadRecordsLocked(now: Date) -> [String: BetterVersionResumeRecord] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: BetterVersionResumeRecord].self, from: data)
        else { return [:] }
        return decoded.filter { $0.value.expiresAt > now }
    }

    private func persistRecordsLocked(_ records: [String: BetterVersionResumeRecord]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

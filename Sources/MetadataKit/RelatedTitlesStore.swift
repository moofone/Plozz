import CoreModels
import Foundation

/// One cached answer to "what is related to this title".
public struct RelatedTitlesRecord: Codable, Sendable, Equatable {
    /// Bump when the shape or the provider chain changes meaningfully: a record
    /// written earlier still satisfies its TTL, so it would be served — stale —
    /// until that expired days later.
    ///
    /// v2: every provider is now merged rather than the chain stopping at the first
    /// to fill the row. A v1 record for an anime holds AniList-only results, which
    /// no Shoko/Jellyfin library can verify by id, and would have kept that row
    /// empty for a week after the fix.
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var seedKey: String
    public var titles: [RelatedTitle]
    public var refreshedAt: Date

    public init(
        seedKey: String,
        titles: [RelatedTitle],
        refreshedAt: Date,
        schemaVersion: Int = RelatedTitlesRecord.currentSchemaVersion
    ) {
        self.seedKey = seedKey
        self.titles = titles
        self.refreshedAt = refreshedAt
        self.schemaVersion = schemaVersion
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, seedKey, titles, refreshedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seedKey = try c.decode(String.self, forKey: .seedKey)
        titles = (try? c.decode([RelatedTitle].self, forKey: .titles)) ?? []
        refreshedAt = (try? c.decode(Date.self, forKey: .refreshedAt)) ?? .distantPast
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 0
    }

    /// Related titles barely move, so this is cached hard — a week for an answer,
    /// a day for an empty one (a title too obscure today may be covered later).
    ///
    /// An older schema is always due, so a chain change takes effect on the next
    /// open rather than a week later.
    public func isRefreshDue(now: Date) -> Bool {
        guard schemaVersion >= Self.currentSchemaVersion else { return true }
        let ttl: TimeInterval = titles.isEmpty ? 86_400 : 604_800
        return now.timeIntervalSince(refreshedAt) >= ttl
    }
}

/// Disk-backed cache of related titles, one record per seed.
///
/// Mirrors ``SeriesScheduleStore``: a small in-memory map persisted atomically.
/// Revisits skip public recommendation requests; native library verification
/// remains profile-scoped and is not stored here.
public actor RelatedTitlesStore {
    public static let shared = RelatedTitlesStore()

    private var records: [String: RelatedTitlesRecord] = [:]
    private let directory: URL?
    private let fileURL: URL?
    private let maxRecords: Int
    private var loaded = false
    private var loadTask: Task<Void, Never>?

    private static let fileName = "plozz-related-titles-v1.json"
    private static let filePrefix = "plozz-related-titles"

    public init(
        directory: URL? = RelatedTitlesStore.defaultDirectory(),
        maxRecords: Int = 2000
    ) {
        self.directory = directory
        self.fileURL = directory?.appendingPathComponent(Self.fileName)
        self.maxRecords = max(1, maxRecords)
    }

    private static let ioQueue = DispatchQueue(label: "com.plozz.metadata.related-titles.io", qos: .utility)

    public func record(for key: String) async -> RelatedTitlesRecord? {
        await loadIfNeeded()
        return records[key]
    }

    public func store(_ record: RelatedTitlesRecord) async {
        await loadIfNeeded()
        records[record.seedKey] = record
        evictIfNeeded()
        await persist()
    }

    public func clear() async {
        await loadIfNeeded()
        records = [:]
        await persist()
    }

    private func evictIfNeeded() {
        guard records.count > maxRecords else { return }
        let sorted = records.values.sorted { $0.refreshedAt < $1.refreshedAt }
        for record in sorted.prefix(records.count - maxRecords) {
            records[record.seedKey] = nil
        }
    }

    private func loadIfNeeded() async {
        if loaded { return }
        if let loadTask {
            await loadTask.value
            return
        }
        guard let directory, let fileURL else {
            loaded = true
            return
        }
        let fileName = Self.fileName
        let filePrefix = Self.filePrefix
        let task = Task<Void, Never> {
            let decoded: [String: RelatedTitlesRecord]? = await withCheckedContinuation { continuation in
                Self.ioQueue.async {
                    // A version bump orphans its predecessors; sweep them so they don't sit in
                    // Caches forever.
                    if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                        for file in files where file.lastPathComponent != fileName
                            && file.lastPathComponent.hasPrefix(filePrefix)
                            && file.pathExtension == "json" {
                            try? FileManager.default.removeItem(at: file)
                        }
                    }
                    guard let data = try? Data(contentsOf: fileURL),
                          let map = try? JSONDecoder().decode([String: RelatedTitlesRecord].self, from: data)
                    else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: map)
                }
            }
            self.finishLoad(decoded)
        }
        loadTask = task
        await task.value
    }

    private func finishLoad(_ decoded: [String: RelatedTitlesRecord]?) {
        if let decoded {
            for (key, value) in decoded where records[key] == nil {
                records[key] = value
            }
        }
        loaded = true
        loadTask = nil
    }

    private func persist() async {
        guard let fileURL else { return }
        let snapshot = records
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Self.ioQueue.async {
                if let data = try? JSONEncoder().encode(snapshot) {
                    try? data.write(to: fileURL, options: .atomic)
                }
                continuation.resume()
            }
        }
    }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}

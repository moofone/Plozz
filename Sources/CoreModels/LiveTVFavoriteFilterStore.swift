import Foundation

/// A saved Live TV favourite filter: an ordered list of tag identifiers that a channel must all carry.
/// Its name is derived from the tags, so it is not stored.
public struct LiveTVFavoriteFilter: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public var tagIDs: [String]

    public init(id: String = UUID().uuidString, tagIDs: [String]) {
        self.id = id
        self.tagIDs = tagIDs
    }

    /// Whether both filters require the same tags, in any order.
    public func hasSameTags(as other: [String]) -> Bool {
        tagIDs.count == other.count && Set(tagIDs) == Set(other)
    }
}

public protocol LiveTVFavoriteFilterStoring: Sendable {
    func load() throws -> [LiveTVFavoriteFilter]
    func save(_ filters: [LiveTVFavoriteFilter]) throws
}

public enum LiveTVFavoriteFilterStoreError: Error, Equatable, Sendable {
    case invalidStoredValue
    case decodingFailed
    case encodingFailed
}

/// Persists one profile's favourite filters in `UserDefaults`, under the profile's namespace like the other Live TV
/// preferences. It is device-local: it does not travel with the portable Live TV sync records.
///
/// As `LiveTVPreferencesStore` does, it reports an unreadable stored value instead of treating it as empty, and
/// `save(_:)` refuses to replace one.
public final class LiveTVFavoriteFilterStore: LiveTVFavoriteFilterStoring, @unchecked Sendable {
    static let baseKey = "com.plozz.liveTV.favoriteFilters"

    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        key = SettingsKey.scoped(Self.baseKey, namespace: namespace)
    }

    public func load() throws -> [LiveTVFavoriteFilter] {
        lock.lock()
        defer { lock.unlock() }
        return try loadLocked()
    }

    public func save(_ filters: [LiveTVFavoriteFilter]) throws {
        let encoded: Data
        do { encoded = try JSONEncoder().encode(filters) } catch { throw LiveTVFavoriteFilterStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        if defaults.object(forKey: key) != nil { _ = try loadLocked() }
        defaults.set(encoded, forKey: key)
    }

    private func loadLocked() throws -> [LiveTVFavoriteFilter] {
        guard let stored = defaults.object(forKey: key) else { return [] }
        guard let data = stored as? Data else { throw LiveTVFavoriteFilterStoreError.invalidStoredValue }
        do { return try JSONDecoder().decode([LiveTVFavoriteFilter].self, from: data) } catch { throw LiveTVFavoriteFilterStoreError.decodingFailed }
    }
}

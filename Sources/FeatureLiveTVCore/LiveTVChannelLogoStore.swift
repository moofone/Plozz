import Foundation
import MetadataKit

/// Identifies a channel for logo purposes: the playlist or server source it came from
/// plus its channel ID. Shared by every profile on the device.
public struct LiveTVChannelLogoKey: Hashable, Codable, Sendable {
    public let sourceID: String
    public let channelID: String

    public init(sourceID: String, channelID: String) {
        self.sourceID = sourceID
        self.channelID = channelID
    }

    public init(channel: LiveTVPrototypeChannel) {
        self.init(sourceID: channel.playlistSourceID ?? channel.source.rawValue, channelID: channel.id)
    }
}

/// A channel and the name it was matched under. A stored match applies only while the name
/// is unchanged, so a provider that renumbers or renames channels cannot hand one channel
/// another's logo.
public struct LiveTVChannelLogoIdentity: Hashable, Codable, Sendable {
    public let key: LiveTVChannelLogoKey
    public let nameKey: String

    public init(key: LiveTVChannelLogoKey, nameKey: String) {
        self.key = key
        self.nameKey = nameKey
    }

    public init(channel: LiveTVPrototypeChannel) {
        self.init(key: LiveTVChannelLogoKey(channel: channel), nameKey: Self.nameKey(for: channel))
    }

    /// What a stored match is valid for. A provider rewrites an event channel's title for every event ("US ESPN+ 056 Western
    /// Carolina vs Cincinnati Nov 18 5:00pm ET"), but its logo is its league's or its broadcaster's, so an event channel is
    /// identified by that (`event:nba`, `event:espn+`). Its stored match then survives the next event instead of being
    /// matched, written and synced again for each one.
    static func nameKey(for channel: LiveTVPrototypeChannel) -> String {
        let groups = channel.groups ?? []
        if LiveTVChannelKind.isEvent(name: channel.name, groups: groups) {
            if let event = LiveTVSportsEventParser.parse(channel.name, groups: groups) { return "event:\(event.league.rawValue)" }
            if let broadcaster = LiveTVSportsBroadcaster.broadcaster(name: channel.name, groups: groups) {
                return "event:" + LiveTVTMDbLogoMatcher.normalized(broadcaster.displayName)
            }
        }
        return LiveTVTMDbLogoMatcher.normalized(LiveTVTMDbLogoMatcher.primaryKey(channel.name))
    }
}

/// A logo the user picked for a channel.
public enum LiveTVChannelLogoOverride: Codable, Equatable, Sendable {
    case tmdbNetwork(Int)
    case url(URL)
}

/// The stored outcome of automatic matching.
public enum LiveTVChannelLogoMatch: Codable, Equatable, Sendable {
    /// A TMDB network and its chosen logo path.
    case network(id: Int, filePath: String)
    /// A TMDB show's title logo, for a 24/7 single-show channel.
    case show(id: Int, filePath: String)
    /// Nothing matched; `directoryDate` is the network list the attempt used.
    case none(directoryDate: Date)
}

/// The stored outcome of matching a channel against Wikidata's keyless logos.
public enum LiveTVWikidataLogoMatch: Codable, Equatable, Sendable {
    /// A Wikidata item and the Commons file that is its logo.
    case logo(qid: String, file: String)
    /// Nothing matched; `directoryDate` is when the list the attempt used was downloaded.
    case none(directoryDate: Date)
}

/// Persistent logo choices, in Application Support.
///
/// Holds the user's overrides, the automatic matches (including "no match" results) and
/// the TMDB network details those matches came from, so nothing is looked up twice. The
/// file is versioned and written atomically. It is not profile-scoped.
public final class LiveTVChannelLogoStore: @unchecked Sendable {
    /// URLs longer than this are rejected.
    public static let maximumURLLength = 4_096
    static let version = 1

    private struct OverrideRecord: Codable {
        let key: LiveTVChannelLogoKey
        let value: LiveTVChannelLogoOverride
    }

    private struct MatchRecord: Codable {
        let key: LiveTVChannelLogoKey
        let nameKey: String
        let value: LiveTVChannelLogoMatch
    }

    private struct StoredMatch: Equatable {
        let nameKey: String
        let value: LiveTVChannelLogoMatch
    }

    private struct WikidataMatchRecord: Codable {
        let key: LiveTVChannelLogoKey
        let nameKey: String
        let value: LiveTVWikidataLogoMatch
    }

    private struct StoredWikidataMatch: Equatable {
        let nameKey: String
        let value: LiveTVWikidataLogoMatch
    }

    private struct ModifiedRecord: Codable {
        let key: LiveTVChannelLogoKey
        let at: Int64
    }

    private struct Document: Codable {
        var version = LiveTVChannelLogoStore.version
        var overrides: [OverrideRecord] = []
        var matches: [MatchRecord] = []
        var networks: [TMDbNetworkLogo] = []
        var accessWasEnabled = false
        /// When each channel's choice last changed, in milliseconds. Decides which device wins in iCloud.
        var modified: [ModifiedRecord]? = nil
        var wikidataMatches: [WikidataMatchRecord]? = nil
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var overrides: [LiveTVChannelLogoKey: LiveTVChannelLogoOverride] = [:]
    private var matches: [LiveTVChannelLogoKey: StoredMatch] = [:]
    private var networks: [Int: TMDbNetworkLogo] = [:]
    private var accessWasEnabled = false
    private var modified: [LiveTVChannelLogoKey: Int64] = [:]
    private var wikidataMatches: [LiveTVChannelLogoKey: StoredWikidataMatch] = [:]
    private let now: @Sendable () -> Date
    private let writeDelay: TimeInterval
    private let writeQueue = DispatchQueue(label: "com.plozz.livetv.logo-store", qos: .utility)
    private var dirty = false
    private var writeScheduled = false
    private var writes = 0
    private var wroteOnMain = false
    /// Files written so far; changes within one settle period share a write.
    var writeCount: Int { lock.withLock { writes } }
    /// Whether the latest write ran on the main thread. It never should.
    var lastWriteWasOnMainThread: Bool { lock.withLock { wroteOnMain } }
    /// `false` when a file exists but could not be read, so an empty store is not mistaken
    /// for "the user removed everything" and published to iCloud.
    public private(set) var isLoaded = true
    /// Called after a local change, so iCloud sync can publish it.
    public var onLocalChange: (@Sendable () -> Void)? {
        get { lock.withLock { changeHandler } }
        set { lock.withLock { changeHandler = newValue } }
    }
    private var changeHandler: (@Sendable () -> Void)?

    /// Posted on the main thread after changes from another device are applied.
    public static let didApplyRemoteChangesNotification = Notification.Name("LiveTVChannelLogoStoreDidApplyRemoteChanges")

    /// Changes are saved `writeDelay` seconds after the first unsaved one, on a background queue.
    public init(fileURL: URL, writeDelay: TimeInterval = 3, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.writeDelay = writeDelay
        self.now = now
        if FileManager.default.fileExists(atPath: fileURL.path) { isLoaded = false }
        if let data = try? Data(contentsOf: fileURL),
           let document = try? JSONDecoder().decode(Document.self, from: data),
           document.version == Self.version {
            isLoaded = true
            modified = Dictionary((document.modified ?? []).map { ($0.key, $0.at) }, uniquingKeysWith: { $1 })
            wikidataMatches = Dictionary(
                (document.wikidataMatches ?? []).map { ($0.key, StoredWikidataMatch(nameKey: $0.nameKey, value: $0.value)) },
                uniquingKeysWith: { $1 })
            overrides = Dictionary(document.overrides.map { ($0.key, $0.value) }, uniquingKeysWith: { $1 })
            matches = Dictionary(document.matches.map { ($0.key, StoredMatch(nameKey: $0.nameKey, value: $0.value)) }, uniquingKeysWith: { $1 })
            networks = Dictionary(document.networks.map { ($0.networkID, $0) }, uniquingKeysWith: { $1 })
            accessWasEnabled = document.accessWasEnabled
        }
    }

    /// `Application Support/Plozz/LiveTVLogos/channel-logos.json`.
    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Plozz", isDirectory: true)
            .appendingPathComponent("LiveTVLogos", isDirectory: true)
            .appendingPathComponent("channel-logos.json")
    }

    /// A user-entered URL if it is http or https, has no credentials and is not too long.
    public static func validatedURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumURLLength,
              let url = URL(string: trimmed), isValid(url) else { return nil }
        return url
    }

    public static func isValid(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.absoluteString.count <= maximumURLLength,
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return false }
        return true
    }

    // MARK: Reads

    public func override(for key: LiveTVChannelLogoKey) -> LiveTVChannelLogoOverride? {
        lock.withLock { overrides[key] }
    }

    /// The stored automatic result for a channel, if it was made under the same name.
    /// With no `nameKey` the name is not checked, for a channel already on screen.
    public func match(for key: LiveTVChannelLogoKey, nameKey: String?) -> LiveTVChannelLogoMatch? {
        lock.withLock {
            guard let stored = matches[key], nameKey == nil || stored.nameKey == nameKey else { return nil }
            return stored.value
        }
    }

    public func match(for identity: LiveTVChannelLogoIdentity) -> LiveTVChannelLogoMatch? {
        match(for: identity.key, nameKey: identity.nameKey)
    }

    /// The stored Wikidata result for a channel, if it was made under the same name.
    public func wikidataMatch(for key: LiveTVChannelLogoKey, nameKey: String?) -> LiveTVWikidataLogoMatch? {
        lock.withLock {
            guard let stored = wikidataMatches[key], nameKey == nil || stored.nameKey == nameKey else { return nil }
            return stored.value
        }
    }

    public func wikidataMatch(for identity: LiveTVChannelLogoIdentity) -> LiveTVWikidataLogoMatch? {
        wikidataMatch(for: identity.key, nameKey: identity.nameKey)
    }

    public func network(id: Int) -> TMDbNetworkLogo? {
        lock.withLock { networks[id] }
    }

    /// Whether `key` has a choice that automatic matching must not replace.
    public func hasOverride(_ key: LiveTVChannelLogoKey) -> Bool {
        lock.withLock { overrides[key] != nil }
    }

    // MARK: Writes

    /// Returns `false` when the URL is not acceptable. The file is written later, off the calling thread (see ``flush()``).
    @discardableResult
    public func setOverride(_ value: LiveTVChannelLogoOverride?, for key: LiveTVChannelLogoKey) -> Bool {
        if case .url(let url)? = value, !Self.isValid(url) { return false }
        commit {
            guard overrides[key] != value else { return [] }
            overrides[key] = value
            return [key]
        }
        return true
    }

    @discardableResult
    public func recordMatches(_ updates: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch]) -> Bool {
        guard !updates.isEmpty else { return true }
        commit {
            var changed = Set<LiveTVChannelLogoKey>()
            for (identity, value) in updates {
                let stored = StoredMatch(nameKey: identity.nameKey, value: value)
                guard matches[identity.key] != stored else { continue }
                matches[identity.key] = stored
                changed.insert(identity.key)
            }
            return changed
        }
        return true
    }

    @discardableResult
    public func recordWikidataMatches(_ updates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch]) -> Bool {
        guard !updates.isEmpty else { return true }
        commit {
            var changed = Set<LiveTVChannelLogoKey>()
            for (identity, value) in updates {
                let stored = StoredWikidataMatch(nameKey: identity.nameKey, value: value)
                guard wikidataMatches[identity.key] != stored else { continue }
                wikidataMatches[identity.key] = stored
                changed.insert(identity.key)
            }
            return changed
        }
        return true
    }

    @discardableResult
    public func recordNetwork(_ logo: TMDbNetworkLogo) -> Bool {
        commit {
            guard networks[logo.networkID] != logo else { return [] }
            networks[logo.networkID] = logo
            return nil
        }
        return true
    }

    /// Forgets "no match" results so those channels are tried again. Called when the
    /// network list refreshes. Returns how many were cleared.
    @discardableResult
    public func clearNegativeMatches() -> Int {
        var cleared = 0
        commit {
            let stale = matches.filter { if case .none = $0.value.value { true } else { false } }.keys
            cleared = stale.count
            for key in stale { matches[key] = nil }
            return Set(stale)
        }
        return cleared
    }

    /// Records the TMDB access state and reports whether it just changed from disabled to
    /// enabled, in which case "no match" results are cleared as well.
    @discardableResult
    public func noteAccess(enabled: Bool) -> Bool {
        var becameEnabled = false
        commit {
            guard accessWasEnabled != enabled else { return [] }
            becameEnabled = enabled
            accessWasEnabled = enabled
            guard enabled else { return nil }
            let stale = matches.filter { if case .none = $0.value.value { true } else { false } }.keys
            for key in stale { matches[key] = nil }
            return stale.isEmpty ? nil : Set(stale)
        }
        return becameEnabled
    }

    /// Removes every choice stored for a source that no longer exists.
    @discardableResult
    public func removeSource(_ sourceID: String) -> Bool {
        commit {
            var changed = Set<LiveTVChannelLogoKey>()
            for key in overrides.keys where key.sourceID == sourceID { overrides[key] = nil; changed.insert(key) }
            for key in matches.keys where key.sourceID == sourceID { matches[key] = nil; changed.insert(key) }
            for key in wikidataMatches.keys where key.sourceID == sourceID { wikidataMatches[key] = nil; changed.insert(key) }
            return changed
        }
        return true
    }

    /// Drops the automatic matches of channels that are no longer in their source's lineup, so the file follows the lineup
    /// instead of growing with every channel a provider ever listed. Only sources named in `channelIDsBySource` are pruned, and
    /// the user's overrides are always kept. Not a user change: nothing is stamped or published, and the other devices
    /// keep their own records. Returns how many channels lost their records.
    @discardableResult
    public func prune(keepingChannelIDs channelIDsBySource: [String: Set<String>]) -> Int {
        let snapshot = lock.withLock { (matches, wikidataMatches) }
        var stale = Set<LiveTVChannelLogoKey>()
        for key in snapshot.0.keys where channelIDsBySource[key.sourceID]?.contains(key.channelID) == false { stale.insert(key) }
        for key in snapshot.1.keys where channelIDsBySource[key.sourceID]?.contains(key.channelID) == false { stale.insert(key) }
        guard !stale.isEmpty else { return 0 }
        lock.withLock {
            for key in stale {
                matches[key] = nil
                wikidataMatches[key] = nil
                if overrides[key] == nil { modified[key] = nil }
            }
            markDirty()
        }
        return stale.count
    }

    /// Applies `change`, which returns the channels whose choices changed (they are stamped and published), `[]` when nothing
    /// changed, or `nil` for a change that is saved but concerns no channel (network details, access state).
    private func commit(_ change: () -> Set<LiveTVChannelLogoKey>?) {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            guard let changedKeys = change() else {
                markDirty()
                return nil
            }
            guard !changedKeys.isEmpty else { return nil }
            let stamp = Int64(now().timeIntervalSince1970 * 1_000)
            for key in changedKeys {
                modified[key] = overrides[key] != nil || matches[key] != nil || wikidataMatches[key] != nil ? stamp : nil
            }
            markDirty()
            return changeHandler
        }
        handler?()
    }

    // MARK: Background writing

    /// Changes made within `writeDelay` of the first one share a single write. Must be called with `lock` held.
    private func markDirty() {
        dirty = true
        guard !writeScheduled else { return }
        writeScheduled = true
        writeQueue.asyncAfter(deadline: .now() + writeDelay) { [self] in performWrite() }
    }

    /// Writes any unsaved change now and returns when it is on disk. For leaving the foreground, terminating, and tests;
    /// never call it on the main thread during interaction.
    public func flush() {
        writeQueue.sync { performWrite() }
    }

    /// Runs on `writeQueue` only.
    private func performWrite() {
        let snapshot: Document? = lock.withLock {
            writeScheduled = false
            guard dirty else { return nil }
            dirty = false
            return Document(
                overrides: overrides.map { OverrideRecord(key: $0.key, value: $0.value) },
                matches: matches.map { MatchRecord(key: $0.key, nameKey: $0.value.nameKey, value: $0.value.value) },
                networks: Array(networks.values),
                accessWasEnabled: accessWasEnabled,
                modified: modified.map { ModifiedRecord(key: $0.key, at: $0.value) },
                wikidataMatches: wikidataMatches.map {
                    WikidataMatchRecord(key: $0.key, nameKey: $0.value.nameKey, value: $0.value.value)
                })
        }
        guard var document = snapshot else { return }
        document.overrides.sort { ($0.key.sourceID, $0.key.channelID) < ($1.key.sourceID, $1.key.channelID) }
        document.matches.sort { ($0.key.sourceID, $0.key.channelID) < ($1.key.sourceID, $1.key.channelID) }
        document.networks.sort { $0.networkID < $1.networkID }
        document.modified?.sort { ($0.key.sourceID, $0.key.channelID) < ($1.key.sourceID, $1.key.channelID) }
        document.wikidataMatches?.sort { ($0.key.sourceID, $0.key.channelID) < ($1.key.sourceID, $1.key.channelID) }
        var written = false
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode(document).write(to: fileURL, options: .atomic)
            written = true
        } catch {
            // The change stays in memory; the next change schedules another attempt.
            lock.withLock { dirty = true }
        }
        if written {
            lock.withLock {
                writes += 1
                wroteOnMain = Thread.isMainThread
            }
        }
    }

    // MARK: iCloud

    /// Keys and values of every synced record, for the sync layer.
    struct SyncItem {
        let key: LiveTVChannelLogoKey
        let override: LiveTVChannelLogoOverride?
        let match: (nameKey: String, value: LiveTVChannelLogoMatch)?
        let wikidata: (nameKey: String, value: LiveTVWikidataLogoMatch)?
        let modified: Int64
        let networkPath: String?
    }

    func syncSnapshot() -> [SyncItem] {
        lock.withLock {
            Set(overrides.keys).union(matches.keys).union(wikidataMatches.keys).map { key in
                var path: String?
                if case .tmdbNetwork(let id)? = overrides[key] { path = networks[id]?.filePath }
                return SyncItem(
                    key: key, override: overrides[key], match: matches[key].map { ($0.nameKey, $0.value) },
                    wikidata: wikidataMatches[key].map { ($0.nameKey, $0.value) },
                    modified: modified[key] ?? 0, networkPath: path
                )
            }
        }
    }

    /// Adopts a record from another device. The newer change wins; an equal timestamp takes the remote one.
    /// An empty record removes the channel's choices. Returns whether anything changed.
    @discardableResult
    func applySynced(
        key: LiveTVChannelLogoKey, override: LiveTVChannelLogoOverride?, networkPath: String?,
        match: (nameKey: String, value: LiveTVChannelLogoMatch)?,
        wikidata: (nameKey: String, value: LiveTVWikidataLogoMatch)?, modifiedAt: Int64?
    ) -> Bool {
        lock.withLock {
            if let modifiedAt, let local = modified[key], local > modifiedAt,
               overrides[key] != nil || matches[key] != nil || wikidataMatches[key] != nil { return false }
            let newMatch = match.map { StoredMatch(nameKey: $0.nameKey, value: $0.value) }
            let newWikidata = wikidata.map { StoredWikidataMatch(nameKey: $0.nameKey, value: $0.value) }
            var changed = overrides[key] != override || matches[key] != newMatch || wikidataMatches[key] != newWikidata
            overrides[key] = override
            matches[key] = newMatch
            wikidataMatches[key] = newWikidata
            if case .tmdbNetwork(let id)? = override, let networkPath, networks[id]?.filePath == nil {
                networks[id] = TMDbNetworkLogo(networkID: id, name: "", originCountry: nil, filePath: networkPath)
                changed = true
            }
            modified[key] = override != nil || newMatch != nil || newWikidata != nil ? modifiedAt : nil
            if changed { markDirty() }
            return changed
        }
    }
}

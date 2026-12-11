import Foundation

/// Somewhere in Live TV that a deep link, Siri or a Shortcut can take the viewer: `plozz://livetv/<action>`.
///
/// Every outside request reaches the guide through this one shape, and is carried out by the Live TV screen through the
/// same paths as the remote, so the profile, parental and playback checks still apply.
public enum LiveTVLink: Equatable, Sendable {
    /// Open Live TV as it was.
    case open
    /// Search channels and programmes for what was typed or said (`LiveTVSearchPhrase` reads it).
    case search(String)
    /// Tune a channel by its identifier.
    case watch(channelID: String)
    /// Show a saved Smart Guide.
    case smartGuide(id: String)
    /// Show My Channels: the guide with no Smart Guide or provider group.
    case myChannels

    public static let scheme = "plozz"
    public static let host = "livetv"
    /// Longer text is cut: no one says more, and the search reads at most this much.
    static let maximumTextLength = 512

    /// Nil when the URL is not a Live TV link, or names nothing it could act on.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == Self.host,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let segments = components.path.split(separator: "/").map { $0.lowercased() }
        guard segments.count <= 1 else { return nil }
        func value(_ name: String) -> String? {
            let values = (components.queryItems ?? []).filter { $0.name == name }
            guard values.count == 1, let raw = values[0].value else { return nil }
            let text = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumTextLength))
            return text.isEmpty ? nil : text
        }
        switch segments.first ?? "open" {
        case "open": self = .open
        case "search":
            guard let query = value("q") else { return nil }
            self = .search(query)
        case "watch":
            guard let id = value("channel") else { return nil }
            self = .watch(channelID: id)
        case "smart-guide":
            guard let id = value("id") else { return nil }
            self = .smartGuide(id: id)
        case "my-channels": self = .myChannels
        default: return nil
        }
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        switch self {
        case .open: components.path = "/open"
        case let .search(query):
            components.path = "/search"
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        case let .watch(channelID):
            components.path = "/watch"
            components.queryItems = [URLQueryItem(name: "channel", value: channelID)]
        case let .smartGuide(id):
            components.path = "/smart-guide"
            components.queryItems = [URLQueryItem(name: "id", value: id)]
        case .myChannels: components.path = "/my-channels"
        }
        // Built only from a fixed scheme, host and path with encoded query items.
        return components.url ?? URL(string: "plozz://livetv/open")!
    }

    /// A short token for the log line: never the searched text or an identifier.
    public var logName: String {
        switch self {
        case .open: "open"
        case .search: "search"
        case .watch: "watch"
        case .smartGuide: "smart-guide"
        case .myChannels: "my-channels"
        }
    }
}

/// What Siri and Shortcuts can name in Live TV: the active profile's channels and Smart Guides, written by the Live TV
/// screen whenever they change. App Intents read it to offer and resolve channel and Smart Guide names without loading
/// the catalogue; acting on a name still goes through the screen, which checks it against the live lineup.
public struct LiveTVSiriSnapshot: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Hashable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// Favourites first, then guide order; at most `maximumChannels`.
    public var channels: [Item]
    public var smartGuides: [Item]

    /// Siri learns names from what the app suggests; a lineup of thousands is cut to the channels most likely asked for.
    public static let maximumChannels = 400

    public init(channels: [Item], smartGuides: [Item]) {
        self.channels = Array(channels.prefix(Self.maximumChannels))
        self.smartGuides = smartGuides
    }

    /// Builds the snapshot from a lineup: favourites first, each channel once, unnamed channels left out.
    public init(
        channels: [(id: String, name: String)], favoriteIDs: Set<String>, smartGuides: [(id: String, name: String)]
    ) {
        var seen = Set<String>()
        let ordered = channels.filter { favoriteIDs.contains($0.id) } + channels.filter { !favoriteIDs.contains($0.id) }
        let items = ordered.compactMap { channel -> Item? in
            let name = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(channel.id).inserted else { return nil }
            return Item(id: channel.id, name: name)
        }
        self.init(
            channels: items,
            smartGuides: smartGuides.compactMap { guide in
                let name = guide.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? nil : Item(id: guide.id, name: name)
            }
        )
    }

    public static let empty = LiveTVSiriSnapshot(channels: [], smartGuides: [])

    /// Items whose name matches what was said: an exact name first, then names starting with it, then names containing
    /// every word of it. "cbc halifax", "find the cbc halifax channel" and "CBC" all find "CBC Halifax".
    public static func matching(_ text: String, in items: [Item]) -> [Item] {
        for reading in LiveTVSearchPhrase(text).readings {
            let words = Self.words(reading)
            guard !words.isEmpty else { continue }
            let joined = words.joined(separator: " ")
            var exact: [Item] = []
            var prefix: [Item] = []
            var contains: [Item] = []
            for item in items {
                let name = Self.words(item.name)
                let nameJoined = name.joined(separator: " ")
                if nameJoined == joined { exact.append(item) }
                else if nameJoined.hasPrefix(joined) { prefix.append(item) }
                else if words.allSatisfy({ word in name.contains { $0.hasPrefix(word) } }) { contains.append(item) }
            }
            let found = exact + prefix + contains
            if !found.isEmpty { return found }
        }
        return []
    }

    /// The names Siri may hear for the app (the display name, `CFBundleSpokenName` and `INAlternativeAppNames`).
    public static let appNames: Set<String> = ["plozz", "plause", "plohz", "plahz"]
    /// Second words of a side-by-side build's name.
    static let buildNames: Set<String> = ["beta"]

    /// What a Siri search asked for, without the app's own name. On the Apple TV, "Search Plause for TSN" reaches the
    /// app as the system search's query, which can be just "plause": searching for the app's name would find nothing,
    /// so that, and a leading app name or "for" ("plozz for tsn"), is dropped. An empty result opens an empty search.
    public static func searchTerm(_ said: String) -> String {
        var words = said.split(whereSeparator: \.isWhitespace).map(String.init)
        func folded(_ word: String) -> String { Self.words(word).joined() }
        // A side-by-side build is named "Plozz <name>" ("Plozz Beta"), and Siri hands over both words.
        if let first = words.first, appNames.contains(folded(first)) {
            words.removeFirst()
            if let next = words.first, buildNames.contains(folded(next)) { words.removeFirst() }
            if let next = words.first, folded(next) == "for" { words.removeFirst() }
        }
        if words.count == 1, appNames.contains(folded(words[0])) { words.removeAll() }
        return words.joined(separator: " ")
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

/// Where the snapshot lives: a regenerable cache file, rewritten by the Live TV screen.
public enum LiveTVSiriSnapshotStore {
    /// Called on the main actor after a changed snapshot is saved; the app refreshes its Siri phrases here.
    @MainActor public static var didSave: (@MainActor () -> Void)?

    public static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LiveTVSiriSnapshot.json", isDirectory: false)
    }

    public static func load(from url: URL? = fileURL) -> LiveTVSiriSnapshot {
        guard let url, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(LiveTVSiriSnapshot.self, from: data) else { return .empty }
        return snapshot
    }

    /// Writes the snapshot when it differs from the saved one; true when it was written.
    @discardableResult
    public static func save(_ snapshot: LiveTVSiriSnapshot, to url: URL? = fileURL) throws -> Bool {
        guard let url else { return false }
        guard load(from: url) != snapshot else { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        return true
    }
}

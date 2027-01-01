import Foundation

public struct MediaSearchResolution: Equatable, Sendable {
    public var filters: MediaSearchFilters
    /// Names nobody recognised, to tell the viewer rather than ignore.
    public var unresolved: [String]
    /// The name that became the topic filter.
    public var topic: String?
    /// What was said, by the name it was taken for. Only where the two differ.
    public var heard: [String: String]

    public init(
        filters: MediaSearchFilters, unresolved: [String] = [], topic: String? = nil, heard: [String: String] = [:]
    ) {
        self.filters = filters
        self.unresolved = unresolved
        self.topic = topic
        self.heard = heard
    }
}

public struct MediaSearchDiscoveryPage: Sendable {
    /// Repeats the vote floor of the first page, so later pages continue the same list.
    public struct Cursor: Hashable, Sendable {
        package let page: Int
        package let minimumVotes: Int?

        package init(page: Int, minimumVotes: Int?) {
            self.page = page
            self.minimumVotes = minimumVotes
        }
    }

    public let items: [MediaItem]
    public let next: Cursor?

    public init(items: [MediaItem], next: Cursor?) {
        self.items = items
        self.next = next
    }
}

/// What answers a filtered search besides the signed-in servers.
public struct MediaSearchCatalog: Sendable {
    public typealias Discover = @Sendable (
        MediaSearchFilters, MediaItemKind, MediaSearchDiscoveryPage.Cursor?
    ) async throws -> MediaSearchDiscoveryPage

    /// Turns names into people and topics.
    public let resolve: @Sendable ([MediaSearchMention], MediaSearchFilters) async throws -> MediaSearchResolution
    /// Titles from outside the library. `nil` when this profile may only see its own.
    public let discover: Discover?
    /// Replaces the titles the viewer owns with their library copies. Same count and order.
    public let matchLibrary: @Sendable ([MediaItem]) async throws -> [MediaItem]
    /// Applies watched changes the servers haven't received yet.
    public let applyPendingWatches: @Sendable ([MediaItem]) async -> [MediaItem]
    /// A person's portrait, so a misheard name is easy to spot.
    public let portrait: @Sendable (MediaSearchFilters.Person) async -> URL?
    /// People and topics to pick from.
    public let names: @Sendable (MediaSearchNameRequest) async -> MediaSearchNameList
    /// The details of a title being compared to, as the library copy when owned. `nil` when
    /// unavailable or cancelled.
    public let title: @Sendable (MediaSearchFilters.Title) async -> MediaItem?
    /// A show with its seasons and the episodes wanted. `nil` when there is no such show, or
    /// when this profile may only see its own library.
    public let show: @Sendable (MediaSearchShow.Reference, MediaSearchShow.Wanted) async throws -> MediaSearchShow?

    public init(
        resolve: @escaping @Sendable ([MediaSearchMention], MediaSearchFilters) async throws -> MediaSearchResolution,
        discover: Discover?,
        matchLibrary: @escaping @Sendable ([MediaItem]) async throws -> [MediaItem] = { $0 },
        applyPendingWatches: @escaping @Sendable ([MediaItem]) async -> [MediaItem] = { $0 },
        portrait: @escaping @Sendable (MediaSearchFilters.Person) async -> URL? = { _ in nil },
        names: @escaping @Sendable (MediaSearchNameRequest) async -> MediaSearchNameList = { _ in .init() },
        title: @escaping @Sendable (MediaSearchFilters.Title) async -> MediaItem? = { _ in nil },
        show: @escaping @Sendable (MediaSearchShow.Reference, MediaSearchShow.Wanted) async throws -> MediaSearchShow? = { _, _ in nil }
    ) {
        self.resolve = resolve
        self.discover = discover
        self.matchLibrary = matchLibrary
        self.applyPendingWatches = applyPendingWatches
        self.portrait = portrait
        self.names = names
        self.title = title
        self.show = show
    }
}

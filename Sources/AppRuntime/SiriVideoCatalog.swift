import CoreModels
import FeatureLiveTVCore
import FeatureSearchCore
import Foundation

@MainActor
public protocol SiriVideoCatalogSource: AnyObject {
    var siriVideoSession: SiriVideoCatalog.Session? { get }
}

@MainActor
public final class SiriVideoCatalog {
    public static let shared = SiriVideoCatalog()
    public weak var source: (any SiriVideoCatalogSource)?

    public struct Session {
        public let profile: String
        public let authorization: String
        public let accounts: [ResolvedAccount]
        public let scope: LibraryMatchScope
        public let index: IdentityIndexModel
        /// What the search page looks names up in. Without it only exact titles are found.
        public let searchCatalog: MediaSearchCatalog?

        public init(profile: String, authorization: String, accounts: [ResolvedAccount],
                    disabledLibraries: Set<String>, index: IdentityIndexModel, searchCatalog: MediaSearchCatalog? = nil) {
            self.profile = profile
            self.authorization = authorization
            self.accounts = accounts
            scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: disabledLibraries)
            self.index = index
            self.searchCatalog = searchCatalog
        }

        fileprivate func owns(_ other: Self?) -> Bool {
            guard let other else { return false }
            return profile == other.profile && authorization == other.authorization && scope == other.scope
                && index === other.index
        }
    }

    public struct Entry {
        public let id: String
        public let item: MediaItem
        public let serverName: String
    }

    private struct RecentQuery {
        let profile: String
        let authorization: String
        let scope: LibraryMatchScope
        let words: String
        let at: ContinuousClock.Instant
    }

    private var recentQuery: RecentQuery?
    private static let recentQueryLifetime: Duration = .seconds(30)

    public init() {}

    /// Strips leading app-name pronunciations ("Plozz", "Plause for", etc.) from a spoken
    /// play request while preserving the title or natural-language search phrase.
    public static func searchTermForSpokenPlay(_ raw: String) -> String {
        LiveTVSiriSnapshot.searchTerm(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func matches(_ term: String, kind: MediaItemKind) async throws -> [Entry] {
        guard let session = source?.siriVideoSession else {
            recentQuery = nil
            throw AppError.accessRestricted
        }
        let entries = try await matches(term, kind: kind, in: session)
        if !entries.isEmpty { recordRecentQuery(term, in: session) }
        return entries
    }

    /// What the viewer has of what they asked Siri to play, read by the search page's own parser:
    /// "heat", or "comedies with bill murray". An exact title comes alone, and part of one finds
    /// nothing, since the first result may start playing. So does a request for one episode, which
    /// can't be handed over yet: its show would resume somewhere else.
    public func find(_ words: String, limit: Int = 12) async throws -> [Entry] {
        guard let session = source?.siriVideoSession else {
            recentQuery = nil
            throw AppError.accessRestricted
        }
        let phrase = MediaSearchPhrase(words)
        // "Play scary movie" checks both the whole phrase and "scary movie", without treating
        // loose names in a request ("comedies with bill murray") as movie titles.
        for title in phrase.literalTitles {
            var exact: [Entry] = []
            for kind in [MediaItemKind.movie, .series] { exact += try await matches(title, kind: kind, in: session) }
            guard exact.isEmpty else {
                recordRecentQuery(words, in: session)
                return exact
            }
        }
        guard let catalog = session.searchCatalog else { return [] }
        let owned = try await OwnedMediaSearch.items(
            for: words, accounts: session.accounts, scope: session.scope, catalog: catalog,
            identitySources: session.index.identitySourcesProvider, limit: limit,
            isCurrent: { [weak self] in session.owns(self?.source?.siriVideoSession) }
        )
        guard session.owns(source?.siriVideoSession) else {
            recentQuery = nil
            throw AppError.accessRestricted
        }
        let entries = owned.compactMap { entry(for: $0, in: session) }
        if !entries.isEmpty { recordRecentQuery(words, in: session) }
        return entries
    }

    /// Resolves a Siri play selection into the Search query to present in Top Results so the
    /// viewer always sees Top Hits and confirms before playback starts. Re-verifies current
    /// profile authorization and entity ownership; never triggers `VideoActionInbox` `.play`.
    public func searchQueryForPlayConfirmation(id: String, kind: MediaItemKind) async throws -> String {
        guard let session = source?.siriVideoSession else {
            recentQuery = nil
            throw AppError.accessRestricted
        }
        let recent = recentQuery
        let staleViewer = recent.map {
            $0.profile != session.profile || $0.authorization != session.authorization
        } ?? false
        if staleViewer, let separator = id.firstIndex(of: "|") {
            let prefix = id[..<separator]
            let matchesCurrentViewer = session.accounts.contains { prefix == viewerKey(session.profile, account: $0) }
            if !matchesCurrentViewer {
                recentQuery = nil
                throw AppError.accessRestricted
            }
        }
        guard let (entry, _) = try await resolve(id, kind: kind, in: session) else {
            if staleViewer { recentQuery = nil }
            throw AppError.notFound
        }
        guard session.owns(source?.siriVideoSession) else {
            recentQuery = nil
            throw AppError.accessRestricted
        }
        recentQuery = nil
        if let recent {
            let matchesSession = recent.profile == session.profile
                && recent.authorization == session.authorization
                && recent.scope == session.scope
            let isFresh = recent.at.duration(to: .now) <= Self.recentQueryLifetime
            if matchesSession && isFresh {
                let cleaned = Self.searchTermForSpokenPlay(recent.words)
                if !cleaned.isEmpty {
                    let phrase = MediaSearchPhrase(cleaned)
                    let matchedLiteralTitle = phrase.literalTitles.contains {
                        $0.caseInsensitiveCompare(entry.item.title) == .orderedSame
                    }
                    if phrase.isRequest && !matchedLiteralTitle {
                        return cleaned
                    }
                }
            }
        }
        return entry.item.title
    }

    public func resolve(_ identifiers: [String], kind: MediaItemKind) async throws -> [Entry] {
        guard let session = source?.siriVideoSession else { throw AppError.accessRestricted }
        var entries: [Entry] = []
        for id in identifiers {
            if let (entry, _) = try await resolve(id, kind: kind, in: session) { entries.append(entry) }
        }
        guard session.owns(source?.siriVideoSession) else { throw AppError.accessRestricted }
        return entries
    }

    public func perform(_ action: MediaDeepLink.VideoAction, id: String, kind: MediaItemKind,
                        inbox: VideoActionInbox = .shared) async throws {
        guard let session = source?.siriVideoSession else { throw AppError.accessRestricted }
        guard let (_, link) = try await resolve(id, kind: kind, in: session) else { throw AppError.notFound }
        guard session.owns(source?.siriVideoSession) else { throw AppError.accessRestricted }
        inbox.submit(try link.selectingVideoAction(action, kind: kind), for: session.profile) { [weak self] in
            session.owns(self?.source?.siriVideoSession)
        }
    }

    private func matches(_ term: String, kind: MediaItemKind, in session: Session) async throws -> [Entry] {
        let link = try MediaDeepLink.spokenTitle(term, action: .play)
        let items: [MediaItem]
        do {
            items = try await session.index.resolveMediaLink(link, accounts: session.accounts, scope: session.scope)
        } catch AppError.notFound {
            guard session.owns(source?.siriVideoSession) else {
                recentQuery = nil
                throw AppError.accessRestricted
            }
            return []
        }
        guard session.owns(source?.siriVideoSession) else {
            recentQuery = nil
            throw AppError.accessRestricted
        }
        return items.filter { $0.kind == kind }.compactMap { entry(for: $0, in: session) }
    }

    private func recordRecentQuery(_ words: String, in session: Session) {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentQuery = RecentQuery(
            profile: session.profile,
            authorization: session.authorization,
            scope: session.scope,
            words: trimmed,
            at: .now
        )
    }

    private func resolve(_ id: String, kind: MediaItemKind, in session: Session) async throws -> (Entry, MediaDeepLink)? {
        guard let separator = id.firstIndex(of: "|"), id.utf8.count <= 8250,
              let url = URL(string: String(id[id.index(after: separator)...])),
              let link = MediaDeepLink.parse(url), case let .exact(owner, _, nil) = link.target, !link.play,
              let account = session.accounts.first(where: { MediaDeepLink.fingerprint($0.account.mediaLinkSourceID) == owner }),
              id[..<separator] == viewerKey(session.profile, account: account)
        else { return nil }
        let items: [MediaItem]
        do {
            items = try await session.index.resolveMediaLink(link.selectingVideoAction(.play, kind: kind),
                                                            accounts: [account], scope: session.scope)
        } catch AppError.notFound {
            guard session.owns(source?.siriVideoSession) else { throw AppError.accessRestricted }
            return nil
        }
        guard session.owns(source?.siriVideoSession) else { throw AppError.accessRestricted }
        guard items.count == 1, let item = items.first, item.kind == kind, !item.isExtra, !item.isUpcomingUnaired,
              let current = entry(for: item, in: session), current.id == id else { return nil }
        return (current, link)
    }

    private func entry(for item: MediaItem, in session: Session) -> Entry? {
        guard let account = session.accounts.first(where: { $0.account.id == item.sourceAccountID }),
              let url = MediaDeepLink.itemURL(accountID: account.account.mediaLinkSourceID, itemID: item.id) else { return nil }
        return Entry(id: viewerKey(session.profile, account: account) + "|" + url.absoluteString,
                     item: item, serverName: account.account.server.name)
    }

    private func viewerKey(_ profile: String, account: ResolvedAccount) -> String {
        MediaDeepLink.fingerprint(profile + "\u{0}" + (account.plexHomeUserID ?? ""))
    }
}

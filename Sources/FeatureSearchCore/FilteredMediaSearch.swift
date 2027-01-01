import CoreModels
import Foundation

/// Answers a request such as "top rated nature documentaries from 2025" from the
/// servers and the catalog at once.
struct FilteredMediaSearch: Sendable {
    struct Answer: Sendable {
        var interpretation: MediaSearchInterpretation?
        var owned: [MediaItem] = []
        var outside: [MediaItem] = []
        /// The names turned out to be a topic or nobody known, so they may be a title.
        var namesMayBeTitle = false
        /// The viewer chose the kinds, so not even an exact title of another kind belongs.
        var isRefined = false
        var libraryFailures: [AppError] = []
        var discoveryFailed = false
        /// More may match than was read, so the number of titles is only a minimum.
        var hasMore = false
    }

    let accounts: [ResolvedAccount]
    let catalog: MediaSearchCatalog
    let scope: LibraryMatchScope
    let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    let limit: Int
    let isCurrent: @MainActor @Sendable () -> Bool

    /// Watched or owned titles are left out after a page arrives, so one page may not be enough.
    private static let wantedPerKind = 20
    private static let maximumPages = 3

    func answer(_ phrase: MediaSearchPhrase) async throws -> Answer {
        var answer = Answer()
        let resolution: MediaSearchResolution
        do {
            resolution = try await catalog.resolve(phrase.mentions, phrase.filters)
        } catch {
            try await check()
            // Without the name this would answer a different question.
            answer.discoveryFailed = true
            answer.namesMayBeTitle = true
            return answer
        }
        try await check()
        let filters = resolution.filters
        // Something to leave out that nobody knows leaves the rest of the question whole.
        let unknown = resolution.unresolved.first { name in phrase.mentions.contains { $0.text == name && !$0.isExcluded } }
        let isMissingName = unknown != nil && filters.people == phrase.filters.people
            && filters.topicKeywordIDs == phrase.filters.topicKeywordIDs && filters.similarTo == nil
        // Without the title, everything else asked for is only half the question.
        let missingTitle = filters.similarTo == nil ? phrase.mentions.first { $0.role == .similar }?.text : nil
        return try await self.answer(.init(
            kinds: phrase.kinds, filters: filters, topic: phrase.topic ?? resolution.topic, network: phrase.network,
            unapplied: phrase.ignored + resolution.unresolved, heard: resolution.heard,
            missingName: missingTitle ?? (isMissingName ? unknown : nil), isMissingTitle: missingTitle != nil,
            nameMayBeTitle: phrase.mentions.contains { $0.role == .unspecified && !$0.isExcluded } && filters.people.isEmpty
        ).keepingWhatSimilarTitlesAnswer())
    }

    func answer(_ interpretation: MediaSearchInterpretation, isRefined: Bool = false) async throws -> Answer {
        var answer = Answer(interpretation: interpretation, namesMayBeTitle: interpretation.nameMayBeTitle, isRefined: isRefined)
        guard interpretation.missingName == nil else { return answer }
        let filters = interpretation.filters
        let kinds = [MediaItemKind.movie, .series].filter { interpretation.kinds.isEmpty || interpretation.kinds.contains($0) }
        async let libraryRead = library(filters, kinds: kinds)
        async let discoveryRead = discovery(filters, kinds: kinds)
        let library = await libraryRead
        let discovery = await discoveryRead
        try await check()

        answer.libraryFailures = library.failures
        answer.discoveryFailed = discovery.failed
        let servers = accounts.sourceServerInfo()
        let owned = Self.inCatalogOrder(SearchDeduplicator.deduplicate(
            discovery.items.filter(\.locallyValidatedPlayableSource) + library.items.filter(\.locallyValidatedPlayableSource),
            identitySources: scope.scopedIndex(identitySources), serverInfo: { servers[$0] }
        ), discovery.items)
        if filters.ownership != .notOwned {
            answer.owned = Array(Self.byDate(owned, filters.order).prefix(limit))
            answer.hasMore = library.hasMore || !library.failures.isEmpty || owned.count > limit
        }
        if filters.ownership != .owned {
            let outside = SearchSection.notInLibrarySection(
                discoveryResults: discovery.items.filter { !$0.locallyValidatedPlayableSource }, libraryResults: owned
            )?.items ?? []
            answer.outside = Array(outside.prefix(limit))
            answer.hasMore = answer.hasMore || outside.count > limit
        }
        answer.hasMore = answer.hasMore || discovery.hasMore || discovery.failed
        return answer
    }

    private func check() async throws {
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
    }

    // MARK: Servers

    private func library(
        _ filters: MediaSearchFilters, kinds: [MediaItemKind]
    ) async -> (items: [MediaItem], failures: [AppError], hasMore: Bool) {
        // No server knows what TMDb relates to a title; the catalog marks what is owned.
        guard filters.ownership != .notOwned, filters.similarTo == nil else { return ([], [], false) }
        return await withTaskGroup(of: (Int, Result<(items: [MediaItem], hasMore: Bool), AppError>).self) { group in
            for (index, account) in accounts.enumerated() {
                guard let provider = account.provider as? any LibrarySearchFiltering else { continue }
                group.addTask {
                    do {
                        return (index, .success(try await items(filters, kinds: kinds, account: account.account.id, provider: provider)))
                    } catch {
                        return (index, .failure(error as? AppError ?? (error is CancellationError ? .cancelled : .unknown(""))))
                    }
                }
            }
            var byAccount: [Int: [MediaItem]] = [:]
            var failures: [AppError] = []
            var hasMore = false
            for await (index, result) in group {
                switch result {
                case .success(let found):
                    byAccount[index] = found.items
                    hasMore = hasMore || found.hasMore
                case .failure(let error): failures.append(error)
                }
            }
            let items = SearchViewModel.interleave(accounts.indices.compactMap { byAccount[$0] })
            return (items, failures, hasMore)
        }
    }

    /// A read that fails takes the account's other libraries with it, as in title search.
    private func items(
        _ filters: MediaSearchFilters, kinds: [MediaItemKind], account: String, provider: any LibrarySearchFiltering
    ) async throws -> (items: [MediaItem], hasMore: Bool) {
        let libraries = try await provider.libraries().filter { library in
            !library.isMusic && !library.isServerCollectionDirectory && scope.allows(accountID: account, libraryID: library.id)
        }
        try await check()
        return try await withThrowingTaskGroup(of: (Int, [MediaItem], Bool).self) { group in
            var count = 0
            for kind in kinds {
                // Jellyfin calls a mixed library a folder. On Plex a folder holds photos.
                for library in libraries where library.kind == kind || library.kind == .mixedLibrary
                    || (library.kind == .folder && provider.kind != .plex) {
                    let slot = count
                    count += 1
                    group.addTask {
                        var collected: [MediaItem] = []
                        var startIndex = 0
                        var hasMore = false
                        do {
                            for _ in 0..<Self.maximumPages {
                                let page = try await provider.libraryItems(
                                    matching: filters, in: library.id, kind: kind, page: PageRequest(startIndex: startIndex, limit: limit)
                                )
                                try await check()
                                let scoped = page.items.compactMap { item in
                                    var item = item.taggingSource(account)
                                    item.libraryID = item.libraryID ?? library.id
                                    return scope.allows(accountID: account, libraryID: item.libraryID) ? item : nil
                                }
                                collected += await checkingWatched(scoped, filters: filters)
                                if let next = page.nextStartIndex {
                                    hasMore = true
                                    startIndex = next
                                    if collected.count >= limit { break }
                                } else {
                                    hasMore = false
                                    break
                                }
                            }
                            return (slot, collected, hasMore)
                        } catch MediaSearchFilterError.unsupportedFilter {
                            return (slot, collected, false) // The catalog answers these and marks what is owned.
                        }
                    }
                }
            }
            var pages: [Int: [MediaItem]] = [:]
            var hasMore = false
            for try await (slot, items, isFull) in group {
                pages[slot] = items
                hasMore = hasMore || isFull
            }
            return (SearchViewModel.interleave((0..<count).compactMap { pages[$0] }), hasMore)
        }
    }

    // MARK: Catalog

    private func discovery(
        _ filters: MediaSearchFilters, kinds: [MediaItemKind]
    ) async -> (items: [MediaItem], failed: Bool, hasMore: Bool) {
        guard let discover = catalog.discover else { return ([], false, false) }
        return await withTaskGroup(of: (Int, [MediaItem], Bool, Bool).self) { group in
            for (index, kind) in kinds.enumerated() {
                group.addTask {
                    var found: [MediaItem] = []
                    do {
                        var cursor: MediaSearchDiscoveryPage.Cursor?
                        for _ in 0..<Self.maximumPages {
                            let page = try await discover(filters, kind, cursor)
                            try await check()
                            let matched = try await catalog.matchLibrary(page.items)
                            try await check()
                            guard matched.count == page.items.count else { throw AppError.invalidResponse }
                            found += await checkingWatched(matched, filters: filters).filter { item in
                                switch filters.ownership {
                                case .any: true
                                case .owned: item.locallyValidatedPlayableSource
                                case .notOwned: !item.locallyValidatedPlayableSource
                                }
                            }
                            cursor = page.next
                            let enough = filters.watchState == .any && filters.ownership == .any ? 12 : Self.wantedPerKind
                            if cursor == nil || found.count >= enough { break }
                        }
                        return (index, found, false, cursor != nil)
                    } catch MediaSearchFilterError.unsupportedFilter {
                        return (index, [], false, false)
                    } catch {
                        // Keep the pages that did arrive.
                        return (index, found, true, true)
                    }
                }
            }
            var byKind: [Int: [MediaItem]] = [:]
            var failed = false, hasMore = false
            for await (index, items, didFail, didStopEarly) in group {
                byKind[index] = items
                failed = failed || didFail
                hasMore = hasMore || didStopEarly
            }
            return (SearchViewModel.interleave(kinds.indices.compactMap { byKind[$0] }), failed, hasMore)
        }
    }

    // MARK: Results

    private func checkingWatched(_ items: [MediaItem], filters: MediaSearchFilters) async -> [MediaItem] {
        var items = await catalog.applyPendingWatches(items)
        if let history = accounts.lazy.compactMap(\.provider.trackerWatchHistory).first, history.enabled {
            items = items.map(history.project)
        }
        return filters.watchState == .any ? items : items.filter(filters.acceptsWatchState)
    }

    /// The catalog weighs votes, where a server ranks one perfect vote top. A server's copy takes
    /// its title's place even before the identity index has matched the two.
    private static func inCatalogOrder(_ items: [MediaItem], _ catalog: [MediaItem]) -> [MediaItem] {
        func title(_ item: MediaItem) -> String { item.providerID(.tmdb).map { "\(item.kind.rawValue):\($0)" } ?? item.id }
        let ranks = Dictionary(catalog.enumerated().map { (title($1), $0) }, uniquingKeysWith: min)
        return items.enumerated().map { (rank: ranks[title($1)] ?? .max, offset: $0, item: $1) }
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }.map(\.item)
    }

    private static func byDate(_ items: [MediaItem], _ order: MediaSearchFilters.Order) -> [MediaItem] {
        guard order == .newest || order == .oldest else { return items }
        let undated = order == .newest ? Date.distantPast : .distantFuture
        return items.enumerated().sorted { lhs, rhs in
            let left = lhs.element.releaseDate ?? undated, right = rhs.element.releaseDate ?? undated
            return left == right ? lhs.offset < rhs.offset : (order == .newest ? left > right : left < right)
        }.map(\.element)
    }
}

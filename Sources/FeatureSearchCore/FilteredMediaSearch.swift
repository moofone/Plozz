import CoreModels
import Foundation

/// Answers a request such as "top rated nature documentaries from 2025" from the
/// servers and the catalog at once.
struct FilteredMediaSearch: Sendable {
    struct Answer: Sendable {
        struct Continuation: Sendable {
            let interpretation: MediaSearchInterpretation
            let isRefined: Bool
            var libraryOffsets: [String: Int]
            var discoveryCursors: [MediaItemKind: MediaSearchDiscoveryPage.Cursor]
            var rawLibrary: [MediaItem]
            var rawDiscovery: [MediaItem]
            var libraryFailures: [AppError]
            var discoveryFailed: Bool
            var visibleLimit: Int

            var hasMorePages: Bool {
                !libraryOffsets.isEmpty || !discoveryCursors.isEmpty
            }
        }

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
        /// Cursor state for seamlessly fetching subsequent pages.
        var continuation: Continuation?
    }

    let accounts: [ResolvedAccount]
    let catalog: MediaSearchCatalog
    let scope: LibraryMatchScope
    let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    let limit: Int
    let isCurrent: @MainActor @Sendable () -> Bool

    /// Watched or owned titles are left out after a page arrives, so one page may not be enough.
    static let wantedPerKind = 20
    private static let maximumPages = 3
    private static let maximumDiscoveryPage = 500

    /// Concurrent TMDb pages to prefetch per lookahead refill, scaled to grid density.
    static func lookaheadPageCount(forColumns columns: Int) -> Int {
        let rowsToBuffer = 6
        let desiredItems = max(1, columns) * rowsToBuffer
        return min(maximumPages, max(2, Int(ceil(Double(desiredItems) / Double(wantedPerKind)))))
    }

    /// Item distance from the bottom of the grid at which the next background refill triggers.
    static func prefetchThreshold(forColumns columns: Int) -> Int {
        max(1, columns) * 4
    }

    /// Number of newly-arrived title tiles whose artwork should begin warming immediately
    /// when a search page lands (covering the initial viewport plus the next row).
    static func initialArtworkPreheatCount(forColumns columns: Int) -> Int {
        max(1, columns) * 3
    }

    /// Short deferral for the very first background lookahead fetch when the initial page
    /// itself is smaller than `prefetchThreshold`, so visible first-page posters download
    /// and decode uncontested before page 2+ starts. Returns `nil` once scrolled past page 1.
    static func initialPrefetchDeferralDelay(itemCount: Int, columns: Int) -> Duration? {
        guard itemCount > 0, itemCount <= prefetchThreshold(forColumns: columns) else { return nil }
        return .milliseconds(350)
    }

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
        async let libraryRead = library(filters, kinds: kinds, offsets: nil)
        async let discoveryRead = discovery(filters, kinds: kinds, cursors: nil)
        let library = await libraryRead
        let discovery = await discoveryRead
        try await check()

        let continuation = Answer.Continuation(
            interpretation: interpretation,
            isRefined: isRefined,
            libraryOffsets: library.nextOffsets,
            discoveryCursors: discovery.nextCursors,
            rawLibrary: library.items,
            rawDiscovery: discovery.items,
            libraryFailures: library.failures,
            discoveryFailed: discovery.failed,
            visibleLimit: limit
        )
        return buildAnswer(from: continuation)
    }

    func nextPage(after previous: Answer.Continuation, concurrentPages: Int = 1) async throws -> Answer {
        let batchPages = max(1, min(Self.maximumPages, concurrentPages))
        let nextVisibleLimit = previous.visibleLimit + max(limit, batchPages * Self.wantedPerKind)
        let filters = previous.interpretation.filters
        let kinds = [MediaItemKind.movie, .series].filter {
            previous.interpretation.kinds.isEmpty || previous.interpretation.kinds.contains($0)
        }
        async let libraryRead = previous.libraryOffsets.isEmpty
            ? (items: [MediaItem](), failures: [AppError](), nextOffsets: [String: Int]())
            : library(filters, kinds: kinds, offsets: previous.libraryOffsets)
        async let discoveryRead = previous.discoveryCursors.isEmpty
            ? (items: [MediaItem](), failed: false, nextCursors: [MediaItemKind: MediaSearchDiscoveryPage.Cursor]())
            : discovery(
                filters,
                kinds: kinds.filter { previous.discoveryCursors[$0] != nil },
                cursors: previous.discoveryCursors,
                concurrentPages: batchPages
            )
        let library = await libraryRead
        let discovery = await discoveryRead
        try await check()

        let updated = Answer.Continuation(
            interpretation: previous.interpretation,
            isRefined: previous.isRefined,
            libraryOffsets: library.nextOffsets,
            discoveryCursors: discovery.nextCursors,
            rawLibrary: previous.rawLibrary + library.items,
            rawDiscovery: previous.rawDiscovery + discovery.items,
            libraryFailures: previous.libraryFailures + library.failures,
            discoveryFailed: previous.discoveryFailed || discovery.failed,
            visibleLimit: nextVisibleLimit
        )
        return buildAnswer(from: updated)
    }

    private func buildAnswer(from state: Answer.Continuation) -> Answer {
        let interpretation = state.interpretation
        let filters = interpretation.filters
        var answer = Answer(
            interpretation: interpretation,
            namesMayBeTitle: interpretation.nameMayBeTitle,
            isRefined: state.isRefined
        )
        answer.libraryFailures = state.libraryFailures
        answer.discoveryFailed = state.discoveryFailed
        let servers = accounts.sourceServerInfo()
        let owned = Self.inCatalogOrder(SearchDeduplicator.deduplicate(
            state.rawDiscovery.filter(\.locallyValidatedPlayableSource) + state.rawLibrary.filter(\.locallyValidatedPlayableSource),
            identitySources: scope.scopedIndex(identitySources), serverInfo: { servers[$0] }
        ), state.rawDiscovery)
        var hasBuffered = false
        if filters.ownership != .notOwned {
            let orderedOwned = Self.byDate(owned, filters.order)
            answer.owned = Array(orderedOwned.prefix(state.visibleLimit))
            if orderedOwned.count > state.visibleLimit { hasBuffered = true }
        }
        if filters.ownership != .owned {
            let outside = SearchSection.notInLibrarySection(
                discoveryResults: state.rawDiscovery.filter { !$0.locallyValidatedPlayableSource },
                libraryResults: owned
            )?.items ?? []
            answer.outside = Array(outside.prefix(state.visibleLimit))
            if outside.count > state.visibleLimit { hasBuffered = true }
        }
        let hasMoreWork = state.hasMorePages || hasBuffered
        answer.hasMore = hasMoreWork || !state.libraryFailures.isEmpty || state.discoveryFailed
        answer.continuation = hasMoreWork ? state : nil
        return answer
    }

    private func check() async throws {
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
    }

    // MARK: Servers

    private static func libraryOffsetKey(account: String, libraryID: String, kind: MediaItemKind) -> String {
        "\(account)\u{1F}\(libraryID)\u{1F}\(kind.rawValue)"
    }

    private func library(
        _ filters: MediaSearchFilters, kinds: [MediaItemKind], offsets: [String: Int]?
    ) async -> (items: [MediaItem], failures: [AppError], nextOffsets: [String: Int]) {
        // No server knows what TMDb relates to a title; the catalog marks what is owned.
        guard filters.ownership != .notOwned, filters.similarTo == nil else { return ([], [], [:]) }
        return await withTaskGroup(of: (Int, Result<(items: [MediaItem], nextOffsets: [String: Int]), AppError>).self) { group in
            for (index, account) in accounts.enumerated() {
                guard let provider = account.provider as? any LibrarySearchFiltering else { continue }
                group.addTask {
                    do {
                        return (index, .success(try await items(
                            filters, kinds: kinds, account: account.account.id, provider: provider, offsets: offsets
                        )))
                    } catch {
                        return (index, .failure(error as? AppError ?? (error is CancellationError ? .cancelled : .unknown(""))))
                    }
                }
            }
            var byAccount: [Int: [MediaItem]] = [:]
            var failures: [AppError] = []
            var nextOffsets: [String: Int] = [:]
            for await (index, result) in group {
                switch result {
                case .success(let found):
                    byAccount[index] = found.items
                    for (key, value) in found.nextOffsets { nextOffsets[key] = value }
                case .failure(let error): failures.append(error)
                }
            }
            let items = SearchViewModel.interleave(accounts.indices.compactMap { byAccount[$0] })
            return (items, failures, nextOffsets)
        }
    }

    /// A read that fails takes the account's other libraries with it, as in title search.
    private func items(
        _ filters: MediaSearchFilters, kinds: [MediaItemKind], account: String,
        provider: any LibrarySearchFiltering, offsets: [String: Int]?
    ) async throws -> (items: [MediaItem], nextOffsets: [String: Int]) {
        let libraries = try await provider.libraries().filter { library in
            !library.isMusic && !library.isServerCollectionDirectory && scope.allows(accountID: account, libraryID: library.id)
        }
        try await check()
        return try await withThrowingTaskGroup(of: (Int, [MediaItem], (String, Int)?).self) { group in
            var count = 0
            for kind in kinds {
                // Jellyfin calls a mixed library a folder. On Plex a folder holds photos.
                for library in libraries where library.kind == kind || library.kind == .mixedLibrary
                    || (library.kind == .folder && provider.kind != .plex) {
                    let key = Self.libraryOffsetKey(account: account, libraryID: library.id, kind: kind)
                    let initialOffset: Int
                    if let offsets {
                        guard let saved = offsets[key] else { continue }
                        initialOffset = saved
                    } else {
                        initialOffset = 0
                    }
                    let slot = count
                    count += 1
                    group.addTask {
                        var collected: [MediaItem] = []
                        var startIndex = initialOffset
                        var nextOffset: Int?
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
                                    nextOffset = next
                                    startIndex = next
                                    if collected.count >= limit { break }
                                } else {
                                    nextOffset = nil
                                    break
                                }
                            }
                            return (slot, collected, nextOffset.map { (key, $0) })
                        } catch MediaSearchFilterError.unsupportedFilter {
                            return (slot, collected, nil) // The catalog answers these and marks what is owned.
                        }
                    }
                }
            }
            var pages: [Int: [MediaItem]] = [:]
            var nextOffsets: [String: Int] = [:]
            for try await (slot, items, next) in group {
                pages[slot] = items
                if let (key, offset) = next { nextOffsets[key] = offset }
            }
            return (SearchViewModel.interleave((0..<count).compactMap { pages[$0] }), nextOffsets)
        }
    }

    // MARK: Catalog

    private func discovery(
        _ filters: MediaSearchFilters, kinds: [MediaItemKind],
        cursors: [MediaItemKind: MediaSearchDiscoveryPage.Cursor]?,
        concurrentPages: Int = 1
    ) async -> (items: [MediaItem], failed: Bool, nextCursors: [MediaItemKind: MediaSearchDiscoveryPage.Cursor]) {
        guard let discover = catalog.discover else { return ([], false, [:]) }
        return await withTaskGroup(of: (Int, MediaItemKind, [MediaItem], Bool, MediaSearchDiscoveryPage.Cursor?).self) { group in
            for (index, kind) in kinds.enumerated() {
                let initialCursor = cursors?[kind]
                group.addTask {
                    if concurrentPages > 1, let initial = initialCursor {
                        return await self.fetchDiscoveryBatchConcurrently(
                            discover: discover, filters: filters, kind: kind,
                            index: index, initial: initial, batchPages: concurrentPages
                        )
                    }
                    var found: [MediaItem] = []
                    var cursor: MediaSearchDiscoveryPage.Cursor? = initialCursor
                    do {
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
                        return (index, kind, found, false, cursor)
                    } catch MediaSearchFilterError.unsupportedFilter {
                        return (index, kind, [], false, nil)
                    } catch {
                        // Keep the pages that did arrive.
                        return (index, kind, found, true, cursor)
                    }
                }
            }
            var byKind: [Int: [MediaItem]] = [:]
            var failed = false
            var nextCursors: [MediaItemKind: MediaSearchDiscoveryPage.Cursor] = [:]
            for await (index, kind, items, didFail, nextCursor) in group {
                byKind[index] = items
                failed = failed || didFail
                if let nextCursor { nextCursors[kind] = nextCursor }
            }
            return (SearchViewModel.interleave(kinds.indices.compactMap { byKind[$0] }), failed, nextCursors)
        }
    }

    private func fetchDiscoveryBatchConcurrently(
        discover: @escaping @Sendable (MediaSearchFilters, MediaItemKind, MediaSearchDiscoveryPage.Cursor?) async throws -> MediaSearchDiscoveryPage,
        filters: MediaSearchFilters,
        kind: MediaItemKind,
        index: Int,
        initial: MediaSearchDiscoveryPage.Cursor,
        batchPages: Int
    ) async -> (Int, MediaItemKind, [MediaItem], Bool, MediaSearchDiscoveryPage.Cursor?) {
        let plannedCount = max(1, min(batchPages, Self.maximumDiscoveryPage - initial.page + 1))
        let plannedCursors = (0..<plannedCount).map { offset in
            MediaSearchDiscoveryPage.Cursor(page: initial.page + offset, minimumVotes: initial.minimumVotes)
        }
        enum PageOutcome {
            case loaded(items: [MediaItem], next: MediaSearchDiscoveryPage.Cursor?)
            case unsupported
            case failed
        }
        var outcomes: [Int: PageOutcome] = [:]
        await withTaskGroup(of: (Int, PageOutcome).self) { pageGroup in
            for (offset, cursor) in plannedCursors.enumerated() {
                pageGroup.addTask {
                    do {
                        let page = try await discover(filters, kind, cursor)
                        try await self.check()
                        let matched = try await self.catalog.matchLibrary(page.items)
                        try await self.check()
                        guard matched.count == page.items.count else { throw AppError.invalidResponse }
                        let accepted = await self.checkingWatched(matched, filters: filters).filter { item in
                            switch filters.ownership {
                            case .any: true
                            case .owned: item.locallyValidatedPlayableSource
                            case .notOwned: !item.locallyValidatedPlayableSource
                            }
                        }
                        return (offset, .loaded(items: accepted, next: page.next))
                    } catch MediaSearchFilterError.unsupportedFilter {
                        return (offset, .unsupported)
                    } catch {
                        return (offset, .failed)
                    }
                }
            }
            for await (offset, outcome) in pageGroup {
                outcomes[offset] = outcome
            }
        }
        var found: [MediaItem] = []
        var nextCursor: MediaSearchDiscoveryPage.Cursor? = initial
        var failed = false
        for offset in 0..<plannedCount {
            switch outcomes[offset] {
            case .loaded(let items, let next):
                found += items
                nextCursor = next
                if next == nil { return (index, kind, found, false, nil) }
            case .unsupported:
                return (index, kind, [], false, nil)
            case .failed, nil:
                failed = true
                nextCursor = plannedCursors[offset]
                return (index, kind, found, failed, nextCursor)
            }
        }
        return (index, kind, found, failed, nextCursor)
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

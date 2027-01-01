import CoreModels
import Foundation

/// A TV show's numbered seasons reconciled across the viewer's library, the catalog,
/// and (when available) Seerr request state.
public struct MissingSeasonsAnswer: Equatable, Sendable {
    public enum Filter: Hashable, Sendable {
        case missing
        case all
    }

    public enum SeasonStatus: Equatable, Sendable {
        case owned(episodes: Int)
        case partial(owned: Int, total: Int, isRequested: Bool)
        case missing(total: Int, isRequested: Bool)
        case unaired
    }

    public struct SeasonEntry: Equatable, Sendable, Identifiable {
        public let number: Int
        public let name: String  // l10n:content — season name from the catalog or media server
        public let customName: String?  // l10n:content — non-default season title from the catalog or server
        public let year: Int?
        public let posterURL: URL?
        public let status: SeasonStatus
        public let item: MediaItem

        public init(
            number: Int,
            name: String,  // l10n:content — season name from the catalog or media server
            customName: String? = nil,  // l10n:content — non-default season title from the catalog or server
            year: Int? = nil,
            posterURL: URL? = nil,
            status: SeasonStatus,
            item: MediaItem
        ) {
            self.number = number
            self.name = name
            self.customName = customName
            self.year = year
            self.posterURL = posterURL
            self.status = status
            self.item = item
        }

        public var id: Int { number }

        public var isMissingOrPartial: Bool {
            switch status {
            case .partial, .missing: true
            case .owned, .unaired: false
            }
        }

        public var isRequested: Bool {
            switch status {
            case .partial(_, _, let isRequested), .missing(_, let isRequested): isRequested
            case .owned, .unaired: false
            }
        }

        public var isRequestable: Bool {
            switch status {
            case .partial(_, _, let isRequested), .missing(_, let isRequested): !isRequested
            case .owned, .unaired: false
            }
        }

        fileprivate func markingRequested() -> SeasonEntry {
            let updatedStatus: SeasonStatus
            switch status {
            case .missing(let total, _):
                updatedStatus = .missing(total: total, isRequested: true)
            case .partial(let owned, let total, _):
                updatedStatus = .partial(owned: owned, total: total, isRequested: true)
            case .owned, .unaired:
                return self
            }
            var updatedItem = item
            updatedItem.availability = .pending
            return SeasonEntry(
                number: number,
                name: name,
                customName: customName,
                year: year,
                posterURL: posterURL,
                status: updatedStatus,
                item: updatedItem
            )
        }
    }

    /// The library's copy when owned; otherwise the catalog show.
    public let show: MediaItem
    public let title: MediaSearchFilters.Title?
    /// Numbered seasons (`1...N`) in ascending order.
    public let seasons: [SeasonEntry]
    public var filter: Filter
    /// Whether Seerr requests can be submitted for this show in the active profile.
    public let canRequest: Bool

    public init(
        show: MediaItem,
        title: MediaSearchFilters.Title? = nil,
        seasons: [SeasonEntry],
        filter: Filter = .missing,
        canRequest: Bool = false
    ) {
        self.show = show
        self.title = title
        self.seasons = seasons.sorted { $0.number < $1.number }
        self.filter = filter
        self.canRequest = canRequest
    }

    /// Seasons visible under the active filter.
    public var listedSeasons: [SeasonEntry] {
        filter == .missing ? seasons.filter(\.isMissingOrPartial) : seasons
    }

    /// Numbers of all missing or partial seasons not yet requested.
    public var requestableSeasonNumbers: [Int] {
        seasons.filter(\.isRequestable).map(\.number)
    }

    /// Total count of missing or partial seasons.
    public var missingCount: Int {
        seasons.count(where: \.isMissingOrPartial)
    }

    /// Returns a copy with the specified season numbers marked as requested after a
    /// successful Seerr submission.
    public func markingRequested(_ seasonNumbers: [Int]) -> MissingSeasonsAnswer {
        let targets = Set(seasonNumbers.filter { $0 > 0 })
        guard !targets.isEmpty else { return self }
        let updated = seasons.map { entry in
            targets.contains(entry.number) && entry.isRequestable ? entry.markingRequested() : entry
        }
        return MissingSeasonsAnswer(
            show: show,
            title: title,
            seasons: updated,
            filter: filter,
            canRequest: canRequest
        )
    }
}

/// Resolves which seasons of a TV show are owned, partial, missing, requested, or unaired
/// across the active library accounts, the catalog, and optional Seerr request availability.
public struct MissingSeasonsSearch: Sendable {
    public let accounts: [ResolvedAccount]
    public let catalog: MediaSearchCatalog
    public let scope: LibraryMatchScope
    public let requestAvailability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    public let isCurrent: @MainActor @Sendable () -> Bool
    public let now: Date
    public let calendar: Calendar

    public init(
        accounts: [ResolvedAccount],
        catalog: MediaSearchCatalog,
        scope: LibraryMatchScope,
        requestAvailability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? = nil,
        isCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.accounts = accounts
        self.catalog = catalog
        self.scope = scope
        self.requestAvailability = requestAvailability
        self.isCurrent = isCurrent
        self.now = now
        self.calendar = calendar
    }

    /// Returns `nil` when no matching show exists in either the library or the catalog.
    public func answer(
        _ phrase: MediaSearchMissingSeasonsPhrase,
        chosen: MediaSearchFilters.Title? = nil
    ) async throws -> MissingSeasonsAnswer? {
        try await check()
        async let ownedRead = chosen == nil ? ownedShow(named: phrase.show) : nil
        async let knownRead = catalog.show(chosen.map { .tmdbID($0.tmdbID) } ?? .name(phrase.show), .all)
        let owned = await ownedRead
        // A catalog outage falls back to the library's own seasons.
        var known = try? await knownRead
        try await check()

        // Prefer the version the viewer owns when multiple shows share a title (e.g. "The Office").
        if let owned, let id = owned.positiveIntProviderID(.tmdb), known?.tmdbID != id {
            known = try? await catalog.show(.tmdbID(id), .all)
            try await check()
        } else if let owned, let candidate = known, owned.providerID(.tmdb) == nil,
                  let year = owned.productionYear, let other = candidate.item.productionYear, abs(year - other) > 1 {
            known = nil
        }

        let resolvedShow: MediaItem
        if let owned {
            resolvedShow = owned
        } else if let known {
            resolvedShow = (try? await catalog.matchLibrary([known.item]).first) ?? known.item
            try await check()
        } else {
            return nil
        }

        let requestTarget = resolvedShow.requestTMDbID != nil ? resolvedShow : (known?.item ?? resolvedShow)
        let availability: MediaRequestAvailability?
        if let requestAvailability, requestTarget.requestTMDbID != nil {
            availability = await requestAvailability(requestTarget)
            try await check()
        } else {
            availability = nil
        }

        let ownedLibrary = await ownedChildren(of: resolvedShow)
        try await check()

        var libraryByNumber: [Int: [OwnedSeason]] = [:]
        for entry in ownedLibrary.seasons {
            if let number = entry.season.seasonNumber, number > 0 {
                libraryByNumber[number, default: []].append(entry)
            }
        }

        let catalogByNumber: [Int: MediaSearchShow.Season] = Dictionary(
            (known?.seasons ?? []).filter { $0.number > 0 }.map { ($0.number, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let seerrByNumber: [Int: MediaSeasonRequestState] = Dictionary(
            (availability?.canonicalNumberedSeasons ?? []).map { ($0.number, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let allNumbers = Set(libraryByNumber.keys)
            .union(catalogByNumber.keys)
            .union(seerrByNumber.keys)
            .filter { $0 > 0 }
            .sorted()

        guard !allNumbers.isEmpty else { return nil }

        let directEpisodeCounts = ownedLibrary.directEpisodeCounts.filter { !libraryByNumber.keys.contains($0.key) }

        var entries: [MissingSeasonsAnswer.SeasonEntry] = []
        entries.reserveCapacity(allNumbers.count)

        for number in allNumbers {
            let ownedList = libraryByNumber[number] ?? []
            let catalogSeason = catalogByNumber[number]
            let seerrSeason = seerrByNumber[number]
            let listedEpisodes = known?.episodes[number] ?? []

            let ownedEpisodeCount: Int
            if !ownedList.isEmpty {
                ownedEpisodeCount = await countOwnedEpisodes(
                    season: number,
                    ownedSeasons: ownedList,
                    tmdbID: known?.tmdbID,
                    catalogEpisodes: listedEpisodes
                )
                try await check()
            } else {
                ownedEpisodeCount = directEpisodeCounts[number] ?? 0
            }

            let airDate = catalogSeason?.airDate ?? seerrSeason?.premiereDate
            let isScheduledFuture = SeasonEpisodeAvailability.scheduled(
                airDate: airDate, now: now, calendar: calendar
            ) == .unaired

            let airedListedCount = listedEpisodes.count { episode in
                guard let releaseDate = episode.releaseDate else { return false }
                return SeasonEpisodeAvailability.scheduled(airDate: releaseDate, now: now, calendar: calendar) != .unaired
            }
            let hasListedReleaseDates = listedEpisodes.contains { $0.releaseDate != nil }
            let totalCount: Int
            if let seerrCount = seerrSeason?.episodesToCover, seerrCount > 0 {
                totalCount = seerrCount
            } else if hasListedReleaseDates {
                totalCount = airedListedCount
            } else if let catalogCount = catalogSeason?.episodeCount, catalogCount > 0 {
                totalCount = catalogCount
            } else {
                totalCount = listedEpisodes.count
            }

            let isRequested = Self.isInFlight(seerrSeason)

            let status: MissingSeasonsAnswer.SeasonStatus
            if ownedEpisodeCount > 0 {
                if totalCount > 0, ownedEpisodeCount < totalCount {
                    status = .partial(owned: ownedEpisodeCount, total: totalCount, isRequested: isRequested)
                } else {
                    status = .owned(episodes: ownedEpisodeCount)
                }
            } else if isScheduledFuture || (totalCount == 0 && (known != nil || seerrSeason == nil)) {
                status = .unaired
            } else {
                status = .missing(total: totalCount, isRequested: isRequested)
            }

            let customSeasonName = Self.customSeasonName(number: number, catalogSeason: catalogSeason, owned: ownedList.first?.season, seerr: seerrSeason)
            let seasonName = customSeasonName ?? "Season \(number)" // l10n:content — fallback season title for MediaItem
            let year = ownedList.first?.season.productionYear ?? airDate.map { date in
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = .gmt
                return utc.component(.year, from: date)
            }
            let posterURL = ownedList.compactMap(\.season.posterURL).first
                ?? catalogSeason?.posterURL
                ?? seerrSeason?.posterURL
                ?? resolvedShow.posterURL

            let item = Self.makeSeasonItem(
                number: number,
                name: seasonName,
                year: year,
                airDate: airDate,
                posterURL: posterURL,
                status: status,
                show: resolvedShow,
                tmdbID: known?.tmdbID ?? resolvedShow.requestTMDbID,
                owned: ownedEpisodeCount > 0 ? ownedList.first : nil
            )

            entries.append(
                MissingSeasonsAnswer.SeasonEntry(
                    number: number,
                    name: seasonName,
                    customName: customSeasonName,
                    year: year,
                    posterURL: posterURL,
                    status: status,
                    item: item
                )
            )
        }

        let title = known.map {
            MediaSearchFilters.Title(tmdbID: $0.tmdbID, name: $0.item.title, year: $0.item.productionYear, kind: .series)
        }
        let canRequest = requestAvailability != nil && (known != nil || resolvedShow.requestTMDbID != nil)
        let initialFilter: MissingSeasonsAnswer.Filter = phrase.initialScope == .all ? .all : .missing

        return MissingSeasonsAnswer(
            show: resolvedShow,
            title: title,
            seasons: entries,
            filter: initialFilter,
            canRequest: canRequest
        )
    }

    // MARK: - Guards

    private func check() async throws {
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
    }

    // MARK: - Library lookups

    private struct OwnedSeason: Sendable {
        let series: MediaItem
        let season: MediaItem
        let provider: any MediaProvider
    }

    /// Finds an owned show matching the full display title in account order, merging
    /// alternate servers with the same TMDb ID.
    private func ownedShow(named name: String) async -> MediaItem? {
        let query = LibrarySearchQuery(name)
        return await withTaskGroup(of: (Int, MediaItem?).self) { group in
            for (index, account) in accounts.enumerated() {
                group.addTask {
                    let items = (try? await account.provider.search(query: name, limit: 20)) ?? []
                    let owner = account.account.id
                    return (index, items.lazy.map { $0.taggingSource(owner) }.first {
                        $0.kind == .series && $0.locallyValidatedPlayableSource && query.matchesWholeDisplayTitle($0)
                            && scope.allows(accountID: owner, libraryID: $0.libraryID)
                    })
                }
            }
            var found: [Int: MediaItem] = [:]
            for await (index, item) in group { found[index] = item }
            guard var first = accounts.indices.lazy.compactMap({ found[$0] }).first else { return nil }
            let others = found.sorted { $0.key < $1.key }.map(\.value).filter {
                $0.sourceAccountID != first.sourceAccountID && first.providerID(.tmdb) != nil && $0.providerID(.tmdb) == first.providerID(.tmdb)
            }
            if first.sources.isEmpty { first.sources = [Self.source(first)].compactMap(\.self) }
            for source in others.compactMap(Self.source) where !first.sources.contains(where: { $0.accountID == source.accountID && $0.itemID == source.itemID }) {
                first.sources.append(source)
            }
            return first
        }
    }

    /// Reads `children(of:)` once per authorized source, returning season nodes and fallback
    /// direct episode counts for servers that attach episodes straight to a series.
    private func ownedChildren(of show: MediaItem) async -> (seasons: [OwnedSeason], directEpisodeCounts: [Int: Int]) {
        guard show.locallyValidatedPlayableSource else { return ([], [:]) }
        let sources = show.sources.isEmpty ? [Self.source(show)].compactMap(\.self) : show.sources
        return await withTaskGroup(of: (Int, [OwnedSeason], [Int: IndexSet]).self) { group in
            for (index, source) in sources.enumerated() {
                guard let provider = accounts.first(where: { $0.account.id == source.accountID })?.provider,
                      scope.allows(accountID: source.accountID, libraryID: source.libraryID) else { continue }
                var series = show
                series.id = source.itemID
                series.sourceAccountID = source.accountID
                series.libraryID = source.libraryID
                let copy = series
                group.addTask {
                    let children = (try? await provider.children(of: copy.id)) ?? []
                    let seasons = children.filter { $0.kind == .season }.compactMap { season in
                        scope.linkedChild(season, of: copy).map { OwnedSeason(series: copy, season: $0, provider: provider) }
                    }
                    var bySeason: [Int: IndexSet] = [:]
                    for child in children where child.kind == .episode {
                        guard let linked = scope.linkedChild(child, of: copy),
                              let season = linked.seasonNumber, season > 0,
                              let start = linked.episodeNumber, start > 0 else { continue }
                        let end = max(start, linked.episodeNumberEnd ?? start)
                        bySeason[season, default: IndexSet()].insert(integersIn: start...end)
                    }
                    return (index, seasons, bySeason)
                }
            }
            var foundSeasons: [Int: [OwnedSeason]] = [:]
            var mergedEpisodes: [Int: IndexSet] = [:]
            for await (index, seasons, partial) in group {
                foundSeasons[index] = seasons
                for (season, numbers) in partial {
                    mergedEpisodes[season, default: IndexSet()].formUnion(numbers)
                }
            }
            return (sources.indices.flatMap { foundSeasons[$0] ?? [] }, mergedEpisodes.mapValues(\.count))
        }
    }

    /// Counts unique owned episodes across every authorized server copy of a season.
    private func countOwnedEpisodes(
        season number: Int,
        ownedSeasons: [OwnedSeason],
        tmdbID: Int?,
        catalogEpisodes: [MediaItem]
    ) async -> Int {
        let roster: SeasonEpisodeRoster?
        if let tmdbID {
            let metadata: [SeasonEpisodeMetadata] = catalogEpisodes.compactMap { episode in
                guard let id = episode.positiveIntProviderID(.tmdb),
                      let episodeNumber = episode.episodeNumber else { return nil }
                return SeasonEpisodeMetadata(
                    id: id,
                    seasonNumber: number,
                    episodeNumber: episodeNumber,
                    title: episode.title,
                    airDate: episode.releaseDate,
                    stillURL: episode.backdropURL
                )
            }
            roster = metadata.isEmpty ? nil : SeasonEpisodeRoster(seriesTMDbID: tmdbID, seasonNumber: number, episodes: metadata)
        } else {
            roster = nil
        }

        var numbered = IndexSet()
        var unnumberedIDs = Set<String>()

        for owned in ownedSeasons {
            guard let items = try? await owned.provider.episodes(inSeason: owned.season.id, ofSeries: owned.series.id) else {
                continue
            }
            var series = owned.series
            if let tmdbID { series.providerIDs["Tmdb"] = String(tmdbID) }
            let list = SeasonEpisodeList(
                series: series,
                seasonNumber: number,
                libraryEpisodes: items.compactMap { scope.linkedChild($0, of: owned.season) },
                roster: roster,
                now: now,
                calendar: calendar
            )
            for episode in list.rows.compactMap(\.libraryEpisodes.first) {
                if let start = episode.episodeNumber, start > 0 {
                    let end = max(start, episode.episodeNumberEnd ?? start)
                    numbered.insert(integersIn: start...end)
                } else {
                    unnumberedIDs.insert(episode.stablePresentationID)
                }
            }
        }
        return numbered.count + unnumberedIDs.count
    }

    // MARK: - Helpers

    private static func source(_ item: MediaItem) -> MediaSourceRef? {
        item.sourceAccountID.map { .init(accountID: $0, itemID: item.id, libraryID: item.libraryID, kind: .series) }
    }

    private static func isInFlight(_ season: MediaSeasonRequestState?) -> Bool {
        guard let season else { return false }
        if season.isInFlight { return true }
        return season.requestStatus == .pending || season.requestStatus == .processing
    }

    private static func customSeasonName( // l10n:content — explicit season title from catalog/server
        number: Int,
        catalogSeason: MediaSearchShow.Season?,
        owned: MediaItem?,
        seerr: MediaSeasonRequestState?
    ) -> String? {
        let defaultEnglish = "season \(number)" // l10n:content — upstream default numeric label comparison
        for candidate in [catalogSeason?.name, owned?.title, seerr?.title] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty,
               trimmed.lowercased() != defaultEnglish {
                return trimmed
            }
        }
        return nil
    }

    private static func makeSeasonItem(
        number: Int,
        name: String,  // l10n:content — season name
        year: Int?,
        airDate: Date?,
        posterURL: URL?,
        status: MissingSeasonsAnswer.SeasonStatus,
        show: MediaItem,
        tmdbID: Int?,
        owned: OwnedSeason?
    ) -> MediaItem {
        if let owned {
            var item = owned.season
            item.kind = .season
            item.seasonNumber = number
            item.parentTitle = item.parentTitle ?? show.title
            item.seriesID = owned.series.id
            item.productionYear = item.productionYear ?? year
            item.releaseDate = item.releaseDate ?? airDate
            item.posterURL = item.posterURL ?? posterURL
            item.seriesPosterURL = item.seriesPosterURL ?? show.posterURL
            item.locallyValidatedPlayableSource = true
            if let tmdbID, item.providerID(.seriesTmdb) == nil {
                item.providerIDs[ProviderIDNamespace.seriesTmdb.canonicalKey] = String(tmdbID)
            }
            switch status {
            case .owned:
                item.availability = .available
            case .partial(_, _, let isRequested):
                item.availability = isRequested ? .pending : .partiallyAvailable
            case .missing(_, let isRequested):
                item.availability = isRequested ? .pending : .unknown
            case .unaired:
                item.availability = .unknown
            }
            return item
        }

        let availability: MediaAvailabilityStatus = switch status {
        case .owned: .available
        case .partial(_, _, let isRequested): isRequested ? .pending : .partiallyAvailable
        case .missing(_, let isRequested): isRequested ? .pending : .unknown
        case .unaired: .unknown
        }
        var providerIDs: [String: String] = [:]
        if let tmdbID { providerIDs["SeriesTmdb"] = String(tmdbID) }
        return MediaItem(
            id: "tmdb:season:\(tmdbID.map(String.init) ?? show.id):\(number)",
            title: name,
            kind: .season,
            parentTitle: show.title,
            seasonNumber: number,
            productionYear: year,
            releaseDate: airDate,
            posterURL: posterURL,
            seriesPosterURL: show.posterURL,
            providerIDs: providerIDs,
            availability: availability,
            locallyValidatedPlayableSource: false
        )
    }
}

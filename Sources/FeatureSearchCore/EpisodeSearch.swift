import CoreModels
import Foundation

/// A show's season, with the episode asked for.
public struct EpisodeSearchAnswer: Equatable, Sendable {
    public struct Season: Hashable, Sendable, Identifiable {
        public let number: Int
        public let name: String?
        public var id: Int { number }
    }

    /// The library's copy when owned.
    public let show: MediaItem
    public let title: MediaSearchFilters.Title?
    public let seasons: [Season]
    public let season: Int
    /// The whole season in order. Owned ones are the library's own.
    public let episodes: [MediaItem]
    /// The one asked for. `nil` when a whole season was, or when it doesn't exist.
    public let requested: MediaItem?
    /// Asked for, and not there.
    public let isMissing: Bool
    /// Shows only those in the library, or only the others.
    public internal(set) var ownership = MediaSearchFilters.Ownership.any

    /// The episode asked for and the ones after it, or the whole season.
    public var listed: [MediaItem] {
        let start = requested.flatMap { requested in episodes.firstIndex { $0.id == requested.id } } ?? 0
        return episodes[start...].filter {
            switch ownership {
            case .any: true
            case .owned: $0.locallyValidatedPlayableSource
            case .notOwned: !$0.locallyValidatedPlayableSource
            }
        }
    }

    /// Seasons in the show's own numbering, without the specials.
    public var seasonCount: Int { seasons.count { $0.number > 0 } }
}

/// Finds the show, season and episode a search names, in the library and the catalog.
struct EpisodeSearch: Sendable {
    let accounts: [ResolvedAccount]
    let catalog: MediaSearchCatalog
    let scope: LibraryMatchScope
    let isCurrent: @MainActor @Sendable () -> Bool

    /// `nil` when there is no such show, so the words are searched as a title instead.
    /// `chosen` is a show picked in place of the one that was understood.
    func answer(_ phrase: MediaSearchEpisodePhrase, chosen: MediaSearchFilters.Title? = nil) async throws -> EpisodeSearchAnswer? {
        try await check()
        let wanted: MediaSearchShow.Wanted = switch (phrase.season, phrase.episode) {
        case (nil, .named): .all
        case (let season?, _): .season(season)
        case (nil, .number(let number)) where !phrase.isLastSeason: .overall(number)
        default: .latest
        }
        async let ownedRead = chosen == nil ? ownedShow(named: phrase.show) : nil
        async let knownRead = catalog.show(chosen.map { .tmdbID($0.tmdbID) } ?? .name(phrase.show), wanted)
        let owned = await ownedRead
        // An outage leaves the library's own answer.
        var known = try? await knownRead
        try await check()
        // "The Office" is whichever one the viewer has, not the better known.
        if let owned, let id = owned.providerID(.tmdb).flatMap(Int.init), known?.tmdbID != id {
            known = try? await catalog.show(.tmdbID(id), wanted)
            try await check()
        } else if let owned, let show = known, owned.providerID(.tmdb) == nil,
                  let year = owned.productionYear, let other = show.item.productionYear, abs(year - other) > 1 {
            known = nil
        }
        guard let known else {
            guard let owned else { return nil }
            return try await libraryAnswer(phrase, show: owned)
        }

        let show: MediaItem
        if let owned { show = owned } else {
            show = try await catalog.matchLibrary([known.item]).first ?? known.item
            try await check()
        }
        var season = phrase.season ?? known.latest?.season ?? known.seasons.last { $0.number > 0 }?.number ?? 1
        var number: Int?
        switch phrase.episode {
        case .number(let wanted):
            number = wanted
            if phrase.season == nil, !phrase.isLastSeason {
                guard let place = known.place(ofOverall: wanted) else {
                    return try await answer(known, show: show, season: season, isMissing: true) { _ in nil }
                }
                (season, number) = (place.season, place.episode)
            }
        case .last:
            // Not the last listed: that one may be months away.
            number = known.latest.flatMap { $0.season == season ? $0.episode : nil } ?? known.episodes[season]?.last?.episodeNumber
        case .named(let name):
            guard let found = Self.episode(named: name, in: known.episodes.values.joined().filter {
                phrase.season == nil || $0.seasonNumber == phrase.season
            }) else {
                return try await answer(known, show: show, season: season, isMissing: true) { _ in nil }
            }
            (season, number) = (found.seasonNumber ?? season, found.episodeNumber)
        case nil: break
        }
        return try await answer(known, show: show, season: season, isMissing: phrase.episode != nil) { episodes in
            number.flatMap { number in episodes.first { Self.covers($0, number) } }
        }
    }

    /// Another season of a show already found.
    func season(_ number: Int, of answer: EpisodeSearchAnswer) async throws -> EpisodeSearchAnswer {
        try await check()
        let known: MediaSearchShow?
        if let title = answer.title { known = try await catalog.show(.tmdbID(title.tmdbID), .season(number)) } else { known = nil }
        try await check()
        if let known { return try await self.answer(known, show: answer.show, season: number, isMissing: false) { _ in nil } }
        let episodes = await ownedEpisodes(season: number, of: answer.show, roster: nil)
        try await check()
        return .init(show: answer.show, title: answer.title, seasons: answer.seasons, season: number,
                     episodes: episodes, requested: nil, isMissing: false)
    }

    private func answer(
        _ known: MediaSearchShow, show: MediaItem, season: Int, isMissing: Bool, pick: ([MediaItem]) -> MediaItem?
    ) async throws -> EpisodeSearchAnswer {
        var listed = known.episodes[season] ?? []
        if listed.isEmpty, known.seasons.contains(where: { $0.number == season }) {
            listed = try await catalog.show(.tmdbID(known.tmdbID), .season(season))?.episodes[season] ?? []
        }
        let owned = await ownedEpisodes(season: season, of: show, roster: .init(seriesTMDbID: known.tmdbID, seasonNumber: season, episodes: listed.compactMap {
            guard let id = $0.providerID(.tmdb).flatMap(Int.init), let number = $0.episodeNumber else { return nil }
            return .init(id: id, seasonNumber: season, episodeNumber: number, title: $0.title, airDate: $0.releaseDate, stillURL: $0.backdropURL)
        }))
        let episodes = await catalog.applyPendingWatches(Self.merge(owned, into: listed))
        try await check()
        let requested = pick(episodes)
        return .init(
            show: show,
            title: .init(tmdbID: known.tmdbID, name: known.item.title, year: known.item.productionYear, kind: .series),
            seasons: known.seasons.map { .init(number: $0.number, name: $0.name) },
            season: season, episodes: episodes, requested: requested, isMissing: isMissing && requested == nil
        )
    }

    private func check() async throws {
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
    }

    // MARK: Library

    /// A show of exactly this name in the library, in account order.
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
            // The same show on other servers can fill in what this one lacks.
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

    private static func source(_ item: MediaItem) -> MediaSourceRef? {
        item.sourceAccountID.map { .init(accountID: $0, itemID: item.id, libraryID: item.libraryID, kind: .series) }
    }

    /// Kids profiles, and shows TMDb doesn't know.
    private func libraryAnswer(_ phrase: MediaSearchEpisodePhrase, show: MediaItem) async throws -> EpisodeSearchAnswer? {
        let seasons = await ownedSeasons(of: show)
        try await check()
        let numbers = Set(seasons.compactMap(\.season.seasonNumber)).sorted()
        let regular = numbers.filter { $0 > 0 }
        guard let last = regular.last ?? numbers.last else { return nil }
        var read: [Int: [MediaItem]] = [:]
        func episodes(_ number: Int) async throws -> [MediaItem] {
            if let known = read[number] { return known }
            let found = await ownedEpisodes(season: number, of: show, roster: nil)
            try await check()
            read[number] = found
            return found
        }
        var season = phrase.season ?? last
        var requested: MediaItem?
        switch phrase.episode {
        case .number(let number) where phrase.season == nil && !phrase.isLastSeason:
            // Without the full list, only the first season counts from the show's start.
            season = regular.first ?? last
            requested = try await episodes(season).first { Self.covers($0, number) }
        case .number(let number): requested = try await episodes(season).first { Self.covers($0, number) }
        case .last: requested = try await episodes(season).last
        case .named(let name):
            var all: [MediaItem] = []
            for number in phrase.season.map({ [$0] }) ?? numbers { all += try await episodes(number) }
            requested = Self.episode(named: name, in: all)
            season = requested?.seasonNumber ?? season
        case nil: break
        }
        let listed = try await catalog.applyPendingWatches(episodes(season))
        return .init(
            show: show, title: nil, seasons: (regular + numbers.filter { $0 == 0 }).map { .init(number: $0, name: nil) }, season: season,
            episodes: listed, requested: listed.first { $0.id == requested?.id }, isMissing: phrase.episode != nil && requested == nil
        )
    }

    private struct OwnedSeason: Sendable {
        let series: MediaItem
        let season: MediaItem
        let provider: any MediaProvider
    }

    /// Every copy the viewer may see, in the show's own order of sources.
    private func ownedSeasons(of show: MediaItem) async -> [OwnedSeason] {
        guard show.locallyValidatedPlayableSource else { return [] }
        let sources = show.sources.isEmpty ? [Self.source(show)].compactMap(\.self) : show.sources
        return await withTaskGroup(of: (Int, [OwnedSeason]).self) { group in
            for (index, source) in sources.enumerated() {
                guard let provider = accounts.first(where: { $0.account.id == source.accountID })?.provider,
                      scope.allows(accountID: source.accountID, libraryID: source.libraryID) else { continue }
                var series = show
                series.id = source.itemID
                series.sourceAccountID = source.accountID
                series.libraryID = source.libraryID
                let copy = series
                group.addTask {
                    let seasons = (try? await provider.children(of: copy.id)) ?? []
                    return (index, seasons.filter { $0.kind == .season }.compactMap { season in
                        scope.linkedChild(season, of: copy).map { .init(series: copy, season: $0, provider: provider) }
                    })
                }
            }
            var found: [Int: [OwnedSeason]] = [:]
            for await (index, seasons) in group { found[index] = seasons }
            return sources.indices.flatMap { found[$0] ?? [] }
        }
    }

    /// The first server's copy of each episode. Numbered as the roster says; a server that
    /// numbers a season differently keeps its own list rather than showing wrong gaps.
    private func ownedEpisodes(season number: Int, of show: MediaItem, roster: SeasonEpisodeRoster?) async -> [MediaItem] {
        var found: [MediaItem] = []
        for owned in await ownedSeasons(of: show) where owned.season.seasonNumber == number {
            guard let items = try? await owned.provider.episodes(inSeason: owned.season.id, ofSeries: owned.series.id) else { continue }
            var series = owned.series
            if let roster { series.providerIDs["Tmdb"] = String(roster.seriesTMDbID) }
            let list = SeasonEpisodeList(
                series: series, seasonNumber: number,
                libraryEpisodes: items.compactMap { scope.linkedChild($0, of: owned.season) }, roster: roster
            )
            for episode in list.rows.compactMap(\.libraryEpisodes.first)
            where !found.contains(where: { $0.id == episode.id || $0.episodeNumber != nil && $0.episodeNumber == episode.episodeNumber }) {
                found.append(episode)
            }
        }
        return EpisodeSequence.sorted(found)
    }

    /// Owned episodes take their place in the full list, with what the server doesn't know.
    private static func merge(_ owned: [MediaItem], into listed: [MediaItem]) -> [MediaItem] {
        guard !listed.isEmpty else { return owned }
        var used = Set<String>()
        var result = listed.compactMap { known -> MediaItem? in
            guard var episode = owned.first(where: { covers($0, known.episodeNumber) }) else { return known }
            guard used.insert(episode.id).inserted else { return nil }
            episode.overview = episode.overview ?? known.overview
            episode.releaseDate = episode.releaseDate ?? known.releaseDate
            episode.runtime = episode.runtime ?? known.runtime
            episode.backdropURL = episode.backdropURL ?? known.backdropURL
            return episode
        }
        result += owned.filter { !used.contains($0.id) }
        return result
    }

    /// One file can hold two episodes.
    private static func covers(_ episode: MediaItem, _ number: Int?) -> Bool {
        guard let number, let start = episode.episodeNumber else { return false }
        return start == number || (start...max(start, episode.episodeNumberEnd ?? start)).contains(number)
    }

    // MARK: Names

    /// Exact first, then one title holding all the words. "Pilot" can be several; the first wins.
    static func episode(named name: String, in episodes: [MediaItem]) -> MediaItem? {
        let wanted = words(name)
        guard !wanted.isEmpty else { return nil }
        let ordered = episodes.sorted { ($0.seasonNumber ?? 0, $0.episodeNumber ?? 0) < ($1.seasonNumber ?? 0, $1.episodeNumber ?? 0) }
        if let exact = ordered.first(where: { words($0.title) == wanted }) { return exact }
        return ordered.first { episode in
            let title = words(episode.title)
            return title.indices.contains { title[$0...].starts(with: wanted) }
        }
    }

    private static func words(_ name: String) -> [String] {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0 != "'" && $0 != "\u{2019}" }
            .split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !["the", "a", "an"].contains($0) }
    }
}

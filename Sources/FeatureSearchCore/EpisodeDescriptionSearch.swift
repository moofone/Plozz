import CoreModels
import CoreNetworking
import Foundation

/// A show's episodes matched against a viewer's natural-language description.
public struct DescribedEpisodesAnswer: Equatable, Sendable {
    /// The library's copy when owned.
    public let show: MediaItem
    public let title: MediaSearchFilters.Title?
    public let seasons: [EpisodeSearchAnswer.Season]
    /// `nil` means "All Seasons"; otherwise a specific season number.
    public var selectedSeason: Int?
    /// Filters results to both owned & outside titles, owned only, or outside only.
    public var ownership: MediaSearchFilters.Ownership
    /// Up to 3 ranked matching episodes, best match first, with owned copies merged
    /// and pending watch states applied.
    public let matches: [MediaItem]
    /// Loaded episodes keyed by season number so switching seasons in the UI needs no refetch.
    public let allEpisodesBySeason: [Int: [MediaItem]]
    /// `true` when the AI endpoint returned a valid ranking reply.
    public let usedAI: Bool
    /// Populated when the AI call failed or returned an unusable reply.
    public let aiFailure: AIEndpointCheck?

    public init(
        show: MediaItem,
        title: MediaSearchFilters.Title?,
        seasons: [EpisodeSearchAnswer.Season],
        selectedSeason: Int? = nil,
        ownership: MediaSearchFilters.Ownership = .any,
        matches: [MediaItem],
        allEpisodesBySeason: [Int: [MediaItem]] = [:],
        usedAI: Bool,
        aiFailure: AIEndpointCheck? = nil
    ) {
        self.show = show
        self.title = title
        self.seasons = seasons
        self.selectedSeason = selectedSeason
        self.ownership = ownership
        self.matches = matches
        self.allEpisodesBySeason = allEpisodesBySeason
        self.usedAI = usedAI
        self.aiFailure = aiFailure
    }

    /// The episodes visible under the current `selectedSeason` and `ownership` filters.
    public var listed: [MediaItem] {
        let base: [MediaItem]
        if let selectedSeason {
            let seasonMatches = matches.filter { $0.seasonNumber == selectedSeason }
            base = seasonMatches.isEmpty ? (allEpisodesBySeason[selectedSeason] ?? []) : seasonMatches
        } else {
            base = matches
        }
        return base.filter {
            switch ownership {
            case .any: true
            case .owned: $0.locallyValidatedPlayableSource
            case .notOwned: !$0.locallyValidatedPlayableSource
            }
        }
    }

    /// Seasons in the show's own numbering, without specials.
    public var seasonCount: Int { seasons.count { $0.number > 0 } }
}

/// Finds up to three episodes of a show matching a viewer's description using a
/// two-stage pipeline: deterministic BM25 / weighted token-overlap pre-ranking followed
/// by optional verification via the viewer's configured AI service.
public struct EpisodeDescriptionSearch: Sendable {
    public typealias Answer = @Sendable ([AIChatMessage]) async throws -> String

    /// Shows with up to this many candidate episodes send all of them to the AI service.
    public static let fullPromptLimit = 60
    /// Larger shows send only the top lexically ranked candidates.
    public static let compactPromptLimit = 40
    /// Maximum ranked episodes returned to the viewer.
    public static let maxMatches = 3
    /// Minimum lexical score required for deterministic fallback matches.
    public static let fallbackScoreThreshold = 0.5

    public let accounts: [ResolvedAccount]
    public let catalog: MediaSearchCatalog
    public let scope: LibraryMatchScope
    public let answer: Answer?
    public let isCurrent: @MainActor @Sendable () -> Bool

    public init(
        accounts: [ResolvedAccount],
        catalog: MediaSearchCatalog,
        scope: LibraryMatchScope,
        answer: Answer? = nil,
        isCurrent: @escaping @MainActor @Sendable () -> Bool = { true }
    ) {
        self.accounts = accounts
        self.catalog = catalog
        self.scope = scope
        self.answer = answer
        self.isCurrent = isCurrent
    }

    /// Returns `nil` when no matching show is found in either the library or the catalog.
    public func search(
        _ phrase: MediaSearchEpisodeDescriptionPhrase,
        chosen: MediaSearchFilters.Title? = nil
    ) async throws -> DescribedEpisodesAnswer? {
        try await check()
        // Always fetch all seasons so switching seasons in the UI works synchronously.
        let wanted: MediaSearchShow.Wanted = .all
        async let ownedRead = chosen == nil ? ownedShow(named: phrase.show) : nil
        async let knownRead = catalog.show(chosen.map { .tmdbID($0.tmdbID) } ?? .name(phrase.show), wanted)
        let owned = await ownedRead
        var known = try? await knownRead
        try await check()

        if known == nil, chosen == nil, !phrase.show.lowercased().hasPrefix("the ") {
            known = try? await catalog.show(.name("the \(phrase.show)"), wanted)
            try await check()
        }

        if let owned, let id = owned.providerID(.tmdb).flatMap(Int.init), known?.tmdbID != id {
            known = try? await catalog.show(.tmdbID(id), wanted)
            try await check()
        } else if let owned, let show = known, owned.providerID(.tmdb) == nil,
                  let year = owned.productionYear, let other = show.item.productionYear, abs(year - other) > 1 {
            known = nil
        }

        guard owned != nil || known != nil else { return nil }

        let resolvedShow: MediaItem
        let title: MediaSearchFilters.Title?
        let seasons: [EpisodeSearchAnswer.Season]
        let allEpisodesBySeason: [Int: [MediaItem]]

        if let known {
            if let owned {
                resolvedShow = owned
            } else {
                resolvedShow = try await catalog.matchLibrary([known.item]).first ?? known.item
                try await check()
            }
            title = .init(tmdbID: known.tmdbID, name: known.item.title, year: known.item.productionYear, kind: .series)
            seasons = known.seasons.map { .init(number: $0.number, name: $0.name) }
            allEpisodesBySeason = try await loadMergedSeasons(known: known, show: resolvedShow, targetSeason: phrase.season)
        } else if let owned {
            resolvedShow = owned
            title = nil
            let (ownedSeasons, loaded) = try await loadOwnedOnlySeasons(show: owned, targetSeason: phrase.season)
            seasons = ownedSeasons
            allEpisodesBySeason = loaded
        } else {
            return nil
        }

        try await check()

        let candidates: [MediaItem]
        if let season = phrase.season {
            candidates = allEpisodesBySeason[season] ?? []
        } else {
            candidates = allEpisodesBySeason.keys.sorted().flatMap { allEpisodesBySeason[$0] ?? [] }
        }

        let ranked = Self.rankLexically(clue: phrase.clue, in: candidates)
        let promptCandidates: [MediaItem]
        if candidates.count <= Self.fullPromptLimit {
            promptCandidates = candidates
        } else {
            var selected = Array(ranked.prefix(Self.compactPromptLimit).map(\.item))
            if selected.count < Self.compactPromptLimit {
                var includedIDs = Set(selected.map(\.id))
                let withOverview = candidates.filter { !($0.overview ?? "").isEmpty }
                let withoutOverview = candidates.filter { ($0.overview ?? "").isEmpty }
                for candidate in withOverview + withoutOverview where includedIDs.insert(candidate.id).inserted {
                    selected.append(candidate)
                    if selected.count == Self.compactPromptLimit { break }
                }
            }
            promptCandidates = selected
        }

        let fallbackMatches = ranked
            .filter { $0.score > Self.fallbackScoreThreshold }
            .prefix(Self.maxMatches)
            .map(\.item)

        guard let answer, !promptCandidates.isEmpty else {
            return DescribedEpisodesAnswer(
                show: resolvedShow,
                title: title,
                seasons: seasons,
                selectedSeason: phrase.season,
                ownership: .any,
                matches: fallbackMatches,
                allEpisodesBySeason: allEpisodesBySeason,
                usedAI: false,
                aiFailure: nil
            )
        }

        let messages = Self.messages(showTitle: resolvedShow.title, season: phrase.season, candidates: promptCandidates, clue: phrase.clue)
        do {
            let reply = try await answer(messages)
            try await check()
            guard let references = Self.parseEpisodeMatches(in: reply) else {
                return DescribedEpisodesAnswer(
                    show: resolvedShow,
                    title: title,
                    seasons: seasons,
                    selectedSeason: phrase.season,
                    ownership: .any,
                    matches: fallbackMatches,
                    allEpisodesBySeason: allEpisodesBySeason,
                    usedAI: false,
                    aiFailure: .notCompatible
                )
            }
            let matched = Self.resolve(references, in: candidates)
            return DescribedEpisodesAnswer(
                show: resolvedShow,
                title: title,
                seasons: seasons,
                selectedSeason: phrase.season,
                ownership: .any,
                matches: matched,
                allEpisodesBySeason: allEpisodesBySeason,
                usedAI: true,
                aiFailure: nil
            )
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            let reason = (error as? AIEndpointFailure)?.reason ?? .unreachable
            return DescribedEpisodesAnswer(
                show: resolvedShow,
                title: title,
                seasons: seasons,
                selectedSeason: phrase.season,
                ownership: .any,
                matches: fallbackMatches,
                allEpisodesBySeason: allEpisodesBySeason,
                usedAI: false,
                aiFailure: reason
            )
        }
    }

    // MARK: AI Prompt & Reply Parsing

    static func messages(showTitle: String, season: Int?, candidates: [MediaItem], clue: String) -> [AIChatMessage] {
        let lines = candidates.map { item -> String in
            let s = item.seasonNumber ?? 0
            let e = item.episodeNumber ?? 0
            let code = String(format: "S%02dE%02d", s, e)
            let overview = (item.overview ?? "")
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            let clipped = overview.count > 220 ? String(overview.prefix(217)) + "..." : overview
            return clipped.isEmpty ? "\(code) | \(item.title)" : "\(code) | \(item.title) | \(clipped)"
        }.joined(separator: "\n")

        var header = "Show: \(showTitle)"
        if let season { header += "\nSeason: \(season)" }
        let userContent = "\(header)\nEpisodes:\n\(lines)\nViewer: \(clue.prefix(300))"

        return [
            .init(.system, """
                You match a viewer's description to episodes of a TV show using ONLY the Episodes list provided.
                Pick 1 to 3 best matching episodes, ranked best match first.
                Respond ONLY with JSON in the exact format: {"episodes":[{"season":2,"episode":6}]}
                Use only season and episode numbers that appear verbatim in the Episodes list. Never invent numbers.
                If none match plausibly, respond with {"episodes":[]}.
                """),
            .init(.user, userContent),
        ]
    }

    /// Parses the first valid `{"episodes": [...]}` JSON object found in the reply,
    /// ignoring markdown code fences or surrounding prose. Returns `nil` when malformed.
    static func parseEpisodeMatches(in text: String) -> [(season: Int, episode: Int)]? {
        let slice = text.prefix(4_000)
        for open in slice.indices where slice[open] == "{" {
            guard let close = closingBrace(slice, from: open),
                  let data = String(slice[open...close]).data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(AIReply.self, from: data)
            else { continue }
            var seen = Set<String>()
            var result: [(season: Int, episode: Int)] = []
            for ref in decoded.episodes {
                let key = "\(ref.season):\(ref.episode)"
                guard seen.insert(key).inserted else { continue }
                result.append((ref.season, ref.episode))
                if result.count == maxMatches { break }
            }
            return result
        }
        return nil
    }

    private struct AIReply: Decodable {
        struct EpisodeRef: Decodable {
            let season: Int
            let episode: Int
        }
        let episodes: [EpisodeRef]
    }

    private static func closingBrace(_ text: Substring, from open: Substring.Index) -> Substring.Index? {
        var depth = 0
        var isQuoted = false
        var isEscaped = false
        for index in text[open...].indices {
            let character = text[index]
            if isEscaped {
                isEscaped = false
            } else if isQuoted {
                if character == "\\" { isEscaped = true } else if character == "\"" { isQuoted = false }
            } else if character == "\"" {
                isQuoted = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return nil
    }

    private static func resolve(_ references: [(season: Int, episode: Int)], in candidates: [MediaItem]) -> [MediaItem] {
        var used = Set<String>()
        var result: [MediaItem] = []
        for ref in references {
            guard let match = candidates.first(where: { $0.seasonNumber == ref.season && covers($0, ref.episode) }),
                  used.insert(match.id).inserted else { continue }
            result.append(match)
            if result.count == maxMatches { break }
        }
        return result
    }

    // MARK: Deterministic BM25 Pre-Scorer

    struct RankedEpisode {
        let item: MediaItem
        let score: Double
    }

    /// Scores episodes against `clue` using BM25 over stemmed, stopword-filtered tokens
    /// with boosted title matches and adjacent-token phrase bonuses.
    static func rankLexically(clue: String, in episodes: [MediaItem]) -> [RankedEpisode] {
        let queryTokens = tokenize(clue)
        guard !queryTokens.isEmpty, !episodes.isEmpty else { return [] }

        let queryBigrams = bigrams(of: queryTokens)
        let docs = episodes.map { episode -> (item: MediaItem, title: [String], overview: [String]) in
            (episode, tokenize(episode.title), tokenize(episode.overview ?? ""))
        }

        let n = Double(docs.count)
        let docLengths = docs.map { Double($0.title.count * 2 + $0.overview.count) }
        let avgLen = max(1.0, docLengths.reduce(0, +) / n)

        var documentFrequency: [String: Int] = [:]
        for doc in docs {
            let unique = Set(doc.title).union(doc.overview)
            for term in unique { documentFrequency[term, default: 0] += 1 }
        }

        let k1 = 1.2
        let b = 0.75
        let titleWeight = 2.5

        var scored: [RankedEpisode] = []
        scored.reserveCapacity(docs.count)
        for (index, doc) in docs.enumerated() {
            var titleTF: [String: Int] = [:]
            var overviewTF: [String: Int] = [:]
            for token in doc.title { titleTF[token, default: 0] += 1 }
            for token in doc.overview { overviewTF[token, default: 0] += 1 }

            let docLen = docLengths[index]
            var score = 0.0
            for term in Set(queryTokens) {
                let weightedTF = Double(titleTF[term, default: 0]) * titleWeight + Double(overviewTF[term, default: 0])
                guard weightedTF > 0 else { continue }
                let df = Double(documentFrequency[term, default: 0])
                let idf = log(1.0 + (n - df + 0.5) / (df + 0.5))
                let denom = weightedTF + k1 * (1.0 - b + b * (docLen / avgLen))
                score += idf * ((weightedTF * (k1 + 1.0)) / denom)
            }

            if !queryBigrams.isEmpty {
                let docBigrams = Set(bigrams(of: doc.title)).union(bigrams(of: doc.overview))
                for phrase in queryBigrams where docBigrams.contains(phrase) {
                    score += 1.5
                }
            }

            if score > 0 {
                scored.append(.init(item: doc.item, score: score))
            }
        }

        return scored.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-9 { return lhs.score > rhs.score }
            let leftKey = (lhs.item.seasonNumber ?? 0, lhs.item.episodeNumber ?? 0)
            let rightKey = (rhs.item.seasonNumber ?? 0, rhs.item.episodeNumber ?? 0)
            return leftKey < rightKey
        }
    }

    private static let stopwords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "so", "as", "at", "by", "for", "from", "in", "into", "of",
        "off", "on", "onto", "out", "over", "to", "under", "up", "with", "about", "after", "before", "between",
        "during", "while", "because", "is", "am", "are", "was", "were", "be", "been", "being",
        "have", "has", "had", "do", "does", "did", "will", "would", "shall", "should", "can", "could",
        "may", "might", "must", "that", "this", "these", "those", "it", "its", "he", "him", "his", "hes",
        "she", "her", "hers", "shes", "they", "them", "their", "theirs", "theyre", "we", "us", "our", "ours",
        "you", "your", "yours", "i", "me", "my", "who", "whom", "whose", "what", "which", "when", "where",
        "why", "how", "there", "here", "not", "no", "dont", "doesnt", "didnt", "cant", "wont", "isnt", "wasnt",
        "werent", "arent", "just", "very", "really", "also", "then", "than", "some", "any", "all", "more", "most",
        "one", "episode", "get", "gets", "got", "back", "again", "even", "still", "ever", "never",
    ]

    static func tokenize(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "'", with: "")
        return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !stopwords.contains($0) && ($0.count >= 2 || $0.allSatisfy(\.isNumber)) }
            .map(stem)
    }

    private static func stem(_ word: String) -> String {
        guard word.count > 3, !word.allSatisfy(\.isNumber) else { return word }
        if word.count > 4, word.hasSuffix("ies") {
            return String(word.dropLast(3)) + "y"
        }
        if word.count > 5, word.hasSuffix("ing") {
            let base = String(word.dropLast(3))
            if base.count >= 3, base.last == base.dropLast().last { return String(base.dropLast()) }
            return base
        }
        if word.count > 4, word.hasSuffix("ed") {
            let base = String(word.dropLast(2))
            if base.count >= 3, base.last == base.dropLast().last { return String(base.dropLast()) }
            return base
        }
        if word.count > 4, ["shes", "ches", "xes", "zes", "sses", "oes"].contains(where: { word.hasSuffix($0) }) {
            return String(word.dropLast(2))
        }
        if word.hasSuffix("s"), !["ss", "us", "is"].contains(where: { word.hasSuffix($0) }) {
            return String(word.dropLast())
        }
        return word
    }

    private static func bigrams(of tokens: [String]) -> [String] {
        guard tokens.count >= 2 else { return [] }
        return zip(tokens, tokens.dropFirst()).map { "\($0) \($1)" }
    }

    // MARK: Library & Catalog Merging

    private func check() async throws {
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
    }

    private func ownedShow(named name: String) async -> MediaItem? {
        let query = LibrarySearchQuery(name)
        let theQuery = name.lowercased().hasPrefix("the ") ? nil : LibrarySearchQuery("the \(name)")
        return await withTaskGroup(of: (Int, MediaItem?).self) { group in
            for (index, account) in accounts.enumerated() {
                group.addTask {
                    let items = (try? await account.provider.search(query: name, limit: 20)) ?? []
                    let owner = account.account.id
                    let tagged = items.map { $0.taggingSource(owner) }.filter {
                        $0.kind == .series && $0.locallyValidatedPlayableSource
                            && scope.allows(accountID: owner, libraryID: $0.libraryID)
                    }
                    let match = tagged.first { query.matchesWholeDisplayTitle($0) }
                        ?? theQuery.flatMap { q in tagged.first { q.matchesWholeDisplayTitle($0) } }
                    return (index, match)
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

    private static func source(_ item: MediaItem) -> MediaSourceRef? {
        item.sourceAccountID.map { .init(accountID: $0, itemID: item.id, libraryID: item.libraryID, kind: .series) }
    }

    private struct OwnedSeason: Sendable {
        let series: MediaItem
        let season: MediaItem
        let provider: any MediaProvider
    }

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

    private func ownedEpisodes(
        season number: Int,
        ownedSeasons: [OwnedSeason],
        roster: SeasonEpisodeRoster?
    ) async -> [MediaItem] {
        var found: [MediaItem] = []
        for owned in ownedSeasons where owned.season.seasonNumber == number {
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

    private func loadMergedSeasons(
        known: MediaSearchShow,
        show: MediaItem,
        targetSeason: Int?
    ) async throws -> [Int: [MediaItem]] {
        let owned = await ownedSeasons(of: show)
        try await check()

        let seasonNumbers = Array(Set(known.seasons.map(\.number)).union(known.episodes.keys)).sorted()

        var result: [Int: [MediaItem]] = [:]
        for number in seasonNumbers {
            var listed = known.episodes[number] ?? []
            if listed.isEmpty, known.seasons.contains(where: { $0.number == number }) {
                listed = (try? await catalog.show(.tmdbID(known.tmdbID), .season(number))?.episodes[number]) ?? []
                try await check()
            }
            let roster = SeasonEpisodeRoster(
                seriesTMDbID: known.tmdbID,
                seasonNumber: number,
                episodes: listed.compactMap {
                    guard let id = $0.providerID(.tmdb).flatMap(Int.init), let ep = $0.episodeNumber else { return nil }
                    return .init(id: id, seasonNumber: number, episodeNumber: ep, title: $0.title, airDate: $0.releaseDate, stillURL: $0.backdropURL)
                }
            )
            let ownedList = await ownedEpisodes(season: number, ownedSeasons: owned, roster: roster)
            let merged = await catalog.applyPendingWatches(Self.merge(ownedList, into: listed))
            try await check()
            if !merged.isEmpty { result[number] = EpisodeSequence.sorted(merged) }
        }
        return result
    }

    private func loadOwnedOnlySeasons(
        show: MediaItem,
        targetSeason: Int?
    ) async throws -> ([EpisodeSearchAnswer.Season], [Int: [MediaItem]]) {
        let owned = await ownedSeasons(of: show)
        try await check()
        let numbers = Set(owned.compactMap(\.season.seasonNumber)).sorted()
        let regular = numbers.filter { $0 > 0 }
        let orderedNumbers = regular + numbers.filter { $0 == 0 }
        let loadNumbers = orderedNumbers

        var result: [Int: [MediaItem]] = [:]
        for number in loadNumbers {
            let episodes = await ownedEpisodes(season: number, ownedSeasons: owned, roster: nil)
            let watchedApplied = await catalog.applyPendingWatches(episodes)
            try await check()
            if !watchedApplied.isEmpty { result[number] = watchedApplied }
        }
        let seasonEntries = orderedNumbers.map { EpisodeSearchAnswer.Season(number: $0, name: nil) }
        return (seasonEntries, result)
    }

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

    private static func covers(_ episode: MediaItem, _ number: Int?) -> Bool {
        guard let number, let start = episode.episodeNumber else { return false }
        return start == number || (start...max(start, episode.episodeNumberEnd ?? start)).contains(number)
    }
}

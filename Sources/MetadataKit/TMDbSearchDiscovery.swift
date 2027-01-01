import CoreModels
import Foundation

/// Turns ``MediaSearchFilters`` into TMDb discover requests. Movies and television
/// are separate catalogs with different filters, so callers ask for each kind.
/// Ownership and watched state are the caller's to resolve against the library.
extension TMDbDiscoveryProvider {
    public func search(
        _ filters: MediaSearchFilters, kind: MediaItemKind, after cursor: MediaSearchDiscoveryPage.Cursor? = nil,
        language: String = "en", now: Date = Date()
    ) async throws -> MediaSearchDiscoveryPage {
        guard isEnabled else { throw DiscoverFeedError.metadataUnavailable }
        guard kind == .movie || kind == .series, !filters.is4K else { throw MediaSearchFilterError.unsupportedFilter }
        try Task.checkCancellation()
        let language = language.replacingOccurrences(of: "_", with: "-")
        if let title = filters.similarTo {
            return try await similar(to: title, filters, kind: kind, language: language, now: now)
        }
        if kind == .series, !filters.people.isEmpty {
            return try await seriesCredits(filters, language: language, now: now)
        }

        let base = try TMDbSearchQuery(filters: filters, kind: kind, language: language, now: now)
        // TMDb's crew filter matches any job, so a producer would pass for a director or writer.
        var crewIDs: Set<Int>?
        for person in filters.people where person.role == .director || person.role == .writer {
            let credits = try await credits(of: person.tmdbID, kind: .movie, language: language)
            let ids = Set(credits.crew.filter {
                person.role == .director ? $0.job == Self.directorJob : $0.isWriter
            }.compactMap(\.record.id))
            crewIDs = crewIDs.map { $0.intersection(ids) } ?? ids
        }
        let hidden = try await titles(byExcludedPeople: filters, kind: kind, language: language)

        let floors = cursor.map { [$0.minimumVotes] } ?? base.voteFloors
        let page = cursor?.page ?? 1
        for (index, floor) in floors.enumerated() {
            try Task.checkCancellation()
            let response = try await http.decode(
                BrowseResponse.self, from: makeRequest(path: base.path, query: base.items(page: page, minimumVotes: floor))
            )
            guard response.page == page, response.total_pages >= 0 else {
                throw MetadataDiscoveryHTTPError.invalidResponse
            }
            // A narrow search ("nature documentaries from 2025") has few well-voted titles.
            let isTooShort = response.total_pages <= 1 && response.results.count < Self.sparseResultCount
            if isTooShort, index < floors.count - 1 { continue }
            var seen = Set<String>()
            let items = response.results.filter { record in
                guard crewIDs == nil || record.id.map({ crewIDs?.contains($0) == true }) == true else { return false }
                guard base.requiredAnyGenres.isEmpty || !base.requiredAnyGenres.isDisjoint(with: Set(record.genre_ids ?? [])) else { return false }
                guard hidden.isEmpty || record.id.map(hidden.contains) != true else { return false }
                // With a release-type filter TMDb returns the first such date, so an
                // older title re-released this month still reports its original date.
                guard let firstDay = base.firstReleaseDay else { return true }
                return record.release_date.map { $0 >= firstDay } == true
            }.compactMap { $0.mediaItem(kind: kind) }.filter { seen.insert($0.id).inserted }
            let hasMore = !response.results.isEmpty && page < min(response.total_pages, Self.lastPage)
            return MediaSearchDiscoveryPage(items: items, next: hasMore ? .init(page: page + 1, minimumVotes: floor) : nil)
        }
        return MediaSearchDiscoveryPage(items: [], next: nil)
    }

    private static let directorJob = "Director"
    private static let sparseResultCount = 10
    private static let lastPage = 500

    // MARK: Similar titles

    /// TMDb's recommendations for a title, closest first. They can't be filtered there, so this
    /// applies what the records answer. Its other list, "similar", only shares keywords and is
    /// mostly unrelated.
    private func similar(
        to title: MediaSearchFilters.Title, _ filters: MediaSearchFilters, kind: MediaItemKind, language: String, now: Date
    ) async throws -> MediaSearchDiscoveryPage {
        guard title.kind == kind else { return MediaSearchDiscoveryPage(items: [], next: nil) }
        guard filters.people.isEmpty, filters.topicKeywordIDs.isEmpty, filters.studio == nil, filters.networkIDs.isEmpty, !filters.isForKids,
              filters.newWithinDays == nil, filters.ageRatings == nil, !filters.excludesByCatalogFilter, filters.minimumRuntimeMinutes == nil, filters.maximumRuntimeMinutes == nil
        else { throw MediaSearchFilterError.unsupportedFilter }
        let genres = try TMDbSearchQuery.genreIDs(filters, kind: kind)
        let anyGenres = try TMDbSearchQuery.anyGenreIDs(filters, kind: kind)
        let excluded = try TMDbSearchQuery.excludedGenreIDs(filters, kind: kind)
        let days = TMDbSearchQuery.releaseDays(filters, now: now)
        let hidden = try await titles(byExcludedPeople: filters, kind: kind, language: language)
        let path = "3/\(kind == .movie ? "movie" : "tv")/\(title.tmdbID)/recommendations"

        // Few of them are owned, so finding those takes a longer list.
        let pages = 1...(filters.ownership == .owned ? 6 : 3)
        let records = try await withThrowingTaskGroup(of: BrowseResponse.self) { group in
            for page in pages {
                group.addTask {
                    try await http.decode(BrowseResponse.self, from: makeRequest(
                        path: path, query: [.init(name: "language", value: language), .init(name: "page", value: String(page))]
                    ))
                }
            }
            var byPage: [Int: [Record]] = [:]
            for try await response in group { byPage[response.page] = response.results }
            return pages.flatMap { byPage[$0] ?? [] }
        }
        var seen: Set<Int> = [title.tmdbID]
        let matches = records.filter { record in
            guard let id = record.id, seen.insert(id).inserted else { return false }
            let own = Set(record.genre_ids ?? [])
            guard genres.isSubset(of: own), anyGenres.isEmpty || !anyGenres.isDisjoint(with: own), excluded.isDisjoint(with: own) else { return false }
            if let language = filters.originalLanguage, record.original_language != language { return false }
            guard hidden.isEmpty || record.id.map(hidden.contains) != true else { return false }
            if filters.stars != nil {
                guard filters.acceptsScore(record.vote_average), (record.vote_count ?? 0) >= TMDbSearchQuery.creditVoteFloor else { return false }
            }
            guard let days else { return true }
            return (record.release_date ?? record.first_air_date).map(days.contains) == true
        }
        let ordered = filters.order == .closest ? matches : matches.enumerated().sorted { lhs, rhs in
            let left = Self.sortKey(lhs.element, order: filters.order), right = Self.sortKey(rhs.element, order: filters.order)
            return left == right ? lhs.offset < rhs.offset : left > right
        }.map(\.element)
        return MediaSearchDiscoveryPage(items: ordered.compactMap { $0.mediaItem(kind: kind) }, next: nil)
    }

    // MARK: Television by person

    /// TMDb can't filter television by person, so this reads the person's own credits
    /// and applies the filters those records can answer.
    private func seriesCredits(
        _ filters: MediaSearchFilters, language: String, now: Date
    ) async throws -> MediaSearchDiscoveryPage {
        guard filters.topicKeywordIDs.isEmpty, filters.studio == nil, filters.networkIDs.isEmpty,
              filters.ageRatings == nil, !filters.excludesByCatalogFilter, filters.minimumRuntimeMinutes == nil, filters.maximumRuntimeMinutes == nil
        else { throw MediaSearchFilterError.unsupportedFilter }
        let genres = try TMDbSearchQuery.genreIDs(filters, kind: .series)
        let anyGenres = try TMDbSearchQuery.anyGenreIDs(filters, kind: .series)
        let excluded = TMDbSearchQuery.unscriptedGenres.subtracting(genres.union(anyGenres))
            .union(try TMDbSearchQuery.excludedGenreIDs(filters, kind: .series))
        let days = TMDbSearchQuery.releaseDays(filters, now: now)

        let hidden = try await titles(byExcludedPeople: filters, kind: .series, language: language)

        var shared: [Int: (record: Record, episodeCount: Int?, allowUnscripted: Bool)] = [:]
        for (index, person) in filters.people.enumerated() {
            let credits = try await credits(of: person.tmdbID, kind: .series, language: language)
            let entries: [(record: Record, episodeCount: Int?, allowUnscripted: Bool)] = switch person.role {
            case .cast:
                credits.cast.compactMap { credit in
                    guard !credit.isArchiveFootage else { return nil }
                    let hosted = credit.isHostedSeries
                    let regularDocOrReality = credit.isRegularDocumentaryOrReality
                    let keep = genres.contains(TMDbSearchQuery.documentaryGenre)
                        || anyGenres.contains(TMDbSearchQuery.documentaryGenre)
                        || hosted || regularDocOrReality
                        || !credit.isAsSelf
                    guard keep else { return nil }
                    return (credit.record, credit.episodeCount, hosted || regularDocOrReality)
                }
            case .director:
                credits.crew.filter { $0.job == Self.directorJob }.map { ($0.record, $0.episodeCount, false) }
            case .writer:
                credits.crew.filter(\.isWriter).map { ($0.record, $0.episodeCount, false) }
            }
            var byID: [Int: (record: Record, episodeCount: Int?, allowUnscripted: Bool)] = [:]
            for entry in entries {
                guard let id = entry.record.id else { continue }
                if let existing = byID[id] {
                    if (entry.episodeCount ?? 0) > (existing.episodeCount ?? 0)
                        || (entry.allowUnscripted && !existing.allowUnscripted) {
                        byID[id] = (
                            entry.record,
                            max(entry.episodeCount ?? 0, existing.episodeCount ?? 0) > 0
                                ? max(entry.episodeCount ?? 0, existing.episodeCount ?? 0) : nil,
                            entry.allowUnscripted || existing.allowUnscripted
                        )
                    }
                } else {
                    byID[id] = entry
                }
            }
            shared = index == 0 ? byID : shared.compactMapValues { current in
                guard let other = byID[current.record.id ?? -1] else { return nil }
                return (
                    current.record,
                    min(current.episodeCount ?? other.episodeCount ?? 0, other.episodeCount ?? current.episodeCount ?? 0) > 0
                        ? min(current.episodeCount ?? other.episodeCount ?? 0, other.episodeCount ?? current.episodeCount ?? 0) : nil,
                    current.allowUnscripted && other.allowUnscripted
                )
            }
        }

        let explicitExcluded = try TMDbSearchQuery.excludedGenreIDs(filters, kind: .series)
        let matches = shared.values.filter { entry in
            let record = entry.record
            let ids = Set(record.genre_ids ?? [])
            let disallowed = entry.allowUnscripted ? explicitExcluded : excluded
            guard genres.isSubset(of: ids), anyGenres.isEmpty || !anyGenres.isDisjoint(with: ids), ids.isDisjoint(with: disallowed) else { return false }
            guard hidden.isEmpty || record.id.map(hidden.contains) != true else { return false }
            if filters.stars != nil {
                guard filters.acceptsScore(record.vote_average), (record.vote_count ?? 0) >= TMDbSearchQuery.creditVoteFloor else { return false }
            }
            if let language = filters.originalLanguage, record.original_language != language { return false }
            guard let days else { return true }
            return record.first_air_date.map { days.contains($0) } == true
        }
        let ordered = matches.sorted { lhs, rhs in
            let left = Self.seriesSortKey(lhs.record, episodeCount: lhs.episodeCount, order: filters.order)
            let right = Self.seriesSortKey(rhs.record, episodeCount: rhs.episodeCount, order: filters.order)
            return left == right ? (lhs.record.id ?? 0) < (rhs.record.id ?? 0) : left > right
        }
        return MediaSearchDiscoveryPage(items: ordered.compactMap { $0.record.mediaItem(kind: .series) }, next: nil)
    }

    private static func seriesSortKey(_ record: Record, episodeCount: Int?, order: MediaSearchFilters.Order) -> Double {
        if order == .bestKnown, let episodeCount, episodeCount >= 4 {
            return Double(record.vote_count ?? 0) * Double(min(episodeCount, 40))
        }
        return sortKey(record, order: order)
    }

    private static func sortKey(_ record: Record, order: MediaSearchFilters.Order) -> Double {
        switch order {
        case .popular, .closest: record.popularity ?? 0
        case .bestKnown: Double(record.vote_count ?? 0)
        case .newest: MediaItem.calendarDayReleaseDate(from: record.release_date ?? record.first_air_date)?.timeIntervalSince1970 ?? -.infinity
        case .oldest:
            MediaItem.calendarDayReleaseDate(from: record.release_date ?? record.first_air_date).map { -$0.timeIntervalSince1970 } ?? -.infinity
        case .topRated:
            (record.vote_count ?? 0) >= TMDbSearchQuery.creditVoteFloor ? (record.vote_average ?? 0) : 0
        }
    }

    /// TMDb can't leave a person out, so their own titles are looked up and left out here.
    private func titles(byExcludedPeople filters: MediaSearchFilters, kind: MediaItemKind, language: String) async throws -> Set<Int> {
        var ids = Set<Int>()
        for case let .person(person) in filters.exclusions {
            let credits = try await credits(of: person.tmdbID, kind: kind, language: language)
            if person.role == .writer {
                ids.formUnion(credits.crew.filter(\.isWriter).compactMap(\.record.id))
            } else {
                ids.formUnion(credits.cast.compactMap(\.record.id))
                ids.formUnion(credits.crew.filter { $0.job == Self.directorJob || $0.isWriter }.compactMap(\.record.id))
            }
        }
        return ids
    }

    private func credits(of personID: Int, kind: MediaItemKind, language: String) async throws -> CreditsResponse {
        try Task.checkCancellation()
        return try await http.decode(CreditsResponse.self, from: makeRequest(
            path: "3/person/\(personID)/\(kind == .movie ? "movie" : "tv")_credits",
            query: [.init(name: "language", value: language)]
        ))
    }

    private struct CreditsResponse: Decodable, Sendable {
        let cast: [Credit]
        let crew: [Credit]
    }

    private struct Credit: Decodable, Sendable {
        let record: Record
        let character: String?
        let job: String?
        let department: String?
        let episodeCount: Int?

        private enum CodingKeys: String, CodingKey {
            case character, job, department
            case episodeCount = "episode_count"
        }

        init(from decoder: Decoder) throws {
            record = try Record(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            character = try container.decodeIfPresent(String.self, forKey: .character)
            job = try container.decodeIfPresent(String.self, forKey: .job)
            department = try container.decodeIfPresent(String.self, forKey: .department)
            episodeCount = try container.decodeIfPresent(Int.self, forKey: .episodeCount)
        }

        private static let writingJobs: Set<String> = ["Writer", "Screenplay", "Story", "Teleplay", "Creator"]

        var isWriter: Bool {
            department == "Writing" || job.map(Self.writingJobs.contains) == true
        }

        private var characterWords: Set<String> {
            Set((character ?? "").lowercased().split { !$0.isLetter }.map(String.init))
        }

        var isArchiveFootage: Bool {
            let words = characterWords
            return words.contains("archive") && words.contains("footage")
        }

        /// An interview or awards night, not a role. Whole words only: "Harry Selfridge" is a part.
        var isAsSelf: Bool {
            !characterWords.isDisjoint(with: ["self", "himself", "herself", "themselves"])
        }

        private var isGuestAppearance: Bool {
            !characterWords.isDisjoint(with: ["guest", "contestant", "panelist"])
        }

        /// Multi-episode host or narrator credits (e.g. Rescue 911, Cosmos, StarTalk) are real
        /// shows the person led, unlike one-off awards-show presenter or talk-show guest spots.
        var isHostedSeries: Bool {
            guard (episodeCount ?? 0) >= 4, !isGuestAppearance else { return false }
            return !characterWords.isDisjoint(with: ["host", "narrator", "presenter", "correspondent"])
        }

        /// Regular cast on a documentary or reality series (excluding talk/news shows).
        var isRegularDocumentaryOrReality: Bool {
            guard (episodeCount ?? 0) >= 6, !isGuestAppearance else { return false }
            let genres = Set(record.genre_ids ?? [])
            return !genres.isDisjoint(with: [TMDbSearchQuery.documentaryGenre, TMDbSearchQuery.realityGenre])
                && genres.isDisjoint(with: [TMDbSearchQuery.talkGenre, TMDbSearchQuery.newsGenre])
        }
    }
}

/// The discover request for one kind of title, without its page or vote floor.
struct TMDbSearchQuery {
    let path: String
    /// Lowest acceptable vote counts, strictest first.
    let voteFloors: [Int?]
    /// Earliest first home release a "new" movie may have.
    let firstReleaseDay: String?
    /// Disjoined genre IDs that must be checked on each record because `with_genres` is already using `,` for required genres.
    let requiredAnyGenres: Set<Int>
    private let query: [URLQueryItem]

    static let documentaryGenre = 99
    static let creditVoteFloor = 20
    private static let kidsGenre = 10762, familyGenre = 10751
    static let newsGenre = 10763, realityGenre = 10764, talkGenre = 10767
    static let unscriptedGenres: Set<Int> = [newsGenre, realityGenre, talkGenre, documentaryGenre]
    /// "Making of" featurettes are filed as documentaries and outrank real ones.
    private static let makingOfKeyword = 50244

    init(filters: MediaSearchFilters, kind: MediaItemKind, language: String, now: Date) throws {
        let isMovie = kind == .movie
        guard isMovie ? filters.networkIDs.isEmpty : filters.ageRatings == nil else { throw MediaSearchFilterError.unsupportedFilter }
        path = isMovie ? "3/discover/movie" : "3/discover/tv"
        var genres = try Self.genreIDs(filters, kind: kind)
        let anyGenres = try Self.anyGenreIDs(filters, kind: kind)
        var query: [URLQueryItem] = [
            .init(name: "language", value: language), .init(name: "include_adult", value: "false")
        ]
        func add(_ name: String, _ value: String) { query.append(.init(name: name, value: value)) }
        func join(_ ids: Set<Int>, _ separator: String) -> String {
            ids.sorted().map(String.init).joined(separator: separator)
        }

        let dateKey = isMovie ? "primary_release_date" : "first_air_date"
        if let released = filters.released {
            add("\(dateKey).gte", Self.day(released.lowerBound))
            add("\(dateKey).lte", Self.day(released.upperBound))
        }
        let newDays = filters.newWithinDays.map { Self.window(days: $0, now: now) }
        if isMovie {
            add("include_video", "false")
            if let newDays {
                // Few other countries have home release dates, and a kids search asks for US age
                // ratings: with any other country here, TMDb finds nothing.
                add("region", "US")
                add("with_release_type", "4|5")
                add("release_date.gte", newDays.lowerBound)
                add("release_date.lte", newDays.upperBound)
            }
            if filters.isForKids {
                genres.insert(Self.familyGenre)
            }
            if let ages = filters.ageRatings ?? (filters.isForKids ? .g ... .pg : nil) {
                add("certification_country", "US")
                add("certification.gte", ages.lowerBound.rawValue)
                add("certification.lte", ages.upperBound.rawValue)
            }
            let cast = Set(filters.people.filter { $0.role == .cast }.map(\.tmdbID))
            let crew = Set(filters.people.filter { $0.role == .director || $0.role == .writer }.map(\.tmdbID))
            if !cast.isEmpty { add("with_cast", join(cast, ",")) }
            if !crew.isEmpty { add("with_crew", join(crew, ",")) }
        } else {
            add("include_null_first_air_dates", "false")
            if let newDays, filters.released == nil {
                add("first_air_date.gte", newDays.lowerBound)
                add("first_air_date.lte", newDays.upperBound)
            }
            if !filters.networkIDs.isEmpty { add("with_networks", join(filters.networkIDs, "|")) }
        }
        if !genres.isEmpty {
            add("with_genres", join(genres, ","))
            requiredAnyGenres = anyGenres
        } else {
            if !anyGenres.isEmpty { add("with_genres", join(anyGenres, "|")) }
            requiredAnyGenres = []
        }
        let excluded = try Self.excludedGenreIDs(filters, kind: kind).union(isMovie ? [] : [Self.newsGenre, Self.talkGenre])
        if !excluded.isEmpty { add("without_genres", join(excluded, ",")) }
        if let score = filters.minimumScore { add("vote_average.gte", String(score)) }
        if let score = filters.scoreLimit { add("vote_average.lte", String(score - 0.001)) }
        var hiddenTopics: Set<Int> = genres.contains(Self.documentaryGenre) ? [Self.makingOfKeyword] : []
        var hiddenStudios = Set<Int>()
        for exclusion in filters.exclusions {
            switch exclusion {
            case let .topic(topic): hiddenTopics.formUnion(topic.keywordIDs)
            case let .studio(studio): hiddenStudios.formUnion(studio.tmdbIDs)
            case .person: continue // Left out of each page.
            }
        }
        if !hiddenTopics.isEmpty { add("without_keywords", join(hiddenTopics, ",")) }
        if !hiddenStudios.isEmpty { add("without_companies", join(hiddenStudios, ",")) }
        if !filters.topicKeywordIDs.isEmpty { add("with_keywords", join(filters.topicKeywordIDs, "|")) }
        if let studio = filters.studio { add("with_companies", join(studio.tmdbIDs, "|")) }
        if let minutes = filters.minimumRuntimeMinutes { add("with_runtime.gte", String(minutes)) }
        if let minutes = filters.maximumRuntimeMinutes { add("with_runtime.lte", String(minutes)) }
        if let language = filters.originalLanguage { add("with_original_language", language) }

        let isDocumentary = genres.contains(Self.documentaryGenre)
        // Any title can average ten with one vote.
        let floors: [Int?] = isMovie ? [300, 50, 5] : [100, 20, 5]
        let ratedFloors = filters.stars == nil ? [nil] : Array(floors.dropFirst())
        switch filters.order {
        case .popular, .closest:
            add("sort_by", "popularity.desc")
            voteFloors = ratedFloors
        case .bestKnown:
            add("sort_by", "vote_count.desc")
            voteFloors = ratedFloors
        case .newest:
            add("sort_by", "\(dateKey).desc")
            if filters.released == nil, newDays == nil { add("\(dateKey).lte", Self.day(now)) }
            voteFloors = ratedFloors
        case .oldest:
            add("sort_by", "\(dateKey).asc")
            // Without a floor these are the first films ever made, which nobody is looking for.
            voteFloors = floors
        case .topRated:
            add("sort_by", "vote_average.desc")
            // Without a floor the top of the list is titles with one perfect vote.
            voteFloors = isDocumentary ? Array(floors.dropFirst()) : floors
        }
        firstReleaseDay = isMovie ? newDays?.lowerBound : nil
        self.query = query
    }

    func items(page: Int, minimumVotes: Int?) -> [URLQueryItem] {
        query + [.init(name: "page", value: String(page))]
            + (minimumVotes.map { [.init(name: "vote_count.gte", value: String($0))] } ?? [])
    }

    static func releaseDays(_ filters: MediaSearchFilters, now: Date) -> ClosedRange<String>? {
        if let released = filters.released { return day(released.lowerBound)...day(released.upperBound) }
        return filters.newWithinDays.map { window(days: $0, now: now) }
    }

    static func genreIDs(_ filters: MediaSearchFilters, kind: MediaItemKind) throws -> Set<Int> {
        var ids = Set<Int>()
        for genre in filters.genres {
            guard let id = kind == .movie ? movieID(genre) : seriesID(genre) else {
                throw MediaSearchFilterError.unsupportedFilter
            }
            ids.insert(id)
        }
        if kind == .series, filters.isForKids { ids.insert(kidsGenre) }
        return ids
    }

    static func anyGenreIDs(_ filters: MediaSearchFilters, kind: MediaItemKind) throws -> Set<Int> {
        var ids = Set<Int>()
        for genre in filters.anyGenres {
            guard let id = kind == .movie ? movieID(genre) : seriesID(genre) else {
                throw MediaSearchFilterError.unsupportedFilter
            }
            ids.insert(id)
        }
        return ids
    }

    static func excludedGenreIDs(_ filters: MediaSearchFilters, kind: MediaItemKind) throws -> Set<Int> {
        Set(try filters.excludedGenres.compactMap { genre in
            if kind == .movie { return movieID(genre) } // Only reality is missing, and no film is that.
            // TMDb files horror series as drama, so it can't tell which to leave out.
            guard let id = seriesID(genre) else { throw MediaSearchFilterError.unsupportedFilter }
            return id
        })
    }

    private static func window(days: Int, now: Date) -> ClosedRange<String> {
        day(now.addingTimeInterval(-Double(max(0, days)) * 86_400))...day(now)
    }

    private static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day())
    }

    /// https://developer.themoviedb.org/reference/genre-movie-list
    private static func movieID(_ genre: MediaSearchFilters.Genre) -> Int? {
        switch genre {
        case .action: 28
        case .adventure: 12
        case .animation: 16
        case .comedy: 35
        case .crime: 80
        case .documentary: documentaryGenre
        case .drama: 18
        case .family: familyGenre
        case .fantasy: 14
        case .history: 36
        case .horror: 27
        case .music: 10402
        case .mystery: 9648
        case .reality: nil
        case .romance: 10749
        case .scienceFiction: 878
        case .thriller: 53
        case .war: 10752
        case .western: 37
        }
    }

    /// Television merges some genres and has no equivalent for others.
    /// https://developer.themoviedb.org/reference/genre-tv-list
    private static func seriesID(_ genre: MediaSearchFilters.Genre) -> Int? {
        switch genre {
        case .action, .adventure: 10759
        case .animation: 16
        case .comedy: 35
        case .crime: 80
        case .documentary: documentaryGenre
        case .drama: 18
        case .family: familyGenre
        case .fantasy, .scienceFiction: 10765
        case .mystery: 9648
        case .reality: realityGenre
        case .war: 10768
        case .western: 37
        case .history, .horror, .music, .romance, .thriller: nil
        }
    }
}

private extension MediaSearchFilters {
    /// Only a discover request can leave these out; a list of titles doesn't say who made them.
    var excludesByCatalogFilter: Bool {
        exclusions.contains { if case .person = $0 { false } else { true } }
    }
}

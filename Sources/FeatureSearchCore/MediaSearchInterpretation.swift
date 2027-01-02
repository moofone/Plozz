import CoreModels
import Foundation

/// How a search was understood, for showing and correcting.
public struct MediaSearchInterpretation: Hashable, Sendable {
    /// One part of the search that can be shown, changed or removed on its own.
    public enum Part: Hashable, Sendable {
        case ownership, watch, kinds, genre(MediaSearchFilters.Genre), anyGenres, excludedGenre(MediaSearchFilters.Genre), topic
        case similar, person(MediaSearchFilters.Person), studio, network, kids, released, new, runtime, stars, ageRatings, language
        case excluded(MediaSearchFilters.Exclusion)
        case fourK, order
    }

    public internal(set) var kinds: Set<MediaItemKind>
    public internal(set) var filters: MediaSearchFilters
    /// The topic and network in the viewer's words. The filters only hold catalog IDs.
    public internal(set) var topic: String?
    public internal(set) var network: String?
    /// Words that asked for something no result was checked against.
    public internal(set) var unapplied: [String]
    /// The viewer chose what to narrow by, so a title that doesn't fit no longer belongs
    /// just because it has the same words.
    private(set) var narrowsTitles = false
    /// What was said, by the name it was taken for.
    public internal(set) var heard: [String: String]
    /// The name nobody recognised, when the search was about nothing else. Nothing was
    /// searched for: "comedies with <nobody>" does not ask for every comedy.
    public internal(set) var missingName: String?
    /// The missing name is a title to find others like.
    public internal(set) var isMissingTitle = false
    /// The name turned out to be a topic or nobody known, so titles containing it lead.
    var nameMayBeTitle = false

    init(
        kinds: Set<MediaItemKind> = [], filters: MediaSearchFilters, topic: String? = nil, network: String? = nil,
        unapplied: [String] = [], heard: [String: String] = [:], missingName: String? = nil, isMissingTitle: Bool = false,
        nameMayBeTitle: Bool = false
    ) {
        self.kinds = kinds
        self.filters = filters
        self.topic = topic
        self.network = network
        self.unapplied = unapplied
        self.heard = heard
        self.missingName = missingName
        self.isMissingTitle = isMissingTitle
        self.nameMayBeTitle = nameMayBeTitle
    }

    /// What applies, in the order it is shown. Ownership, watched status, and order always do,
    /// and kind unless a title decides it.
    public var parts: [Part] {
        var parts: [Part] = [.ownership, .watch, filters.similarTo == nil ? .kinds : .similar]
        parts += MediaSearchFilters.Genre.allCases.filter(filters.genres.contains).map(Part.genre)
        if !filters.anyGenres.isEmpty { parts.append(.anyGenres) }
        parts += MediaSearchFilters.Genre.allCases.filter(filters.excludedGenres.contains).map(Part.excludedGenre)
        if !filters.topicKeywordIDs.isEmpty { parts.append(.topic) }
        parts += filters.people.sorted { ($0.name, $0.tmdbID) < ($1.name, $1.tmdbID) }.map(Part.person)
        if filters.studio != nil { parts.append(.studio) }
        if !filters.networkIDs.isEmpty { parts.append(.network) }
        if filters.isForKids { parts.append(.kids) }
        if filters.newWithinDays != nil { parts.append(.new) }
        if filters.released != nil { parts.append(.released) }
        if filters.minimumRuntimeMinutes != nil || filters.maximumRuntimeMinutes != nil { parts.append(.runtime) }
        if filters.stars != nil { parts.append(.stars) }
        if filters.ageRatings != nil { parts.append(.ageRatings) }
        if filters.originalLanguage != nil { parts.append(.language) }
        parts += filters.exclusions.sorted { $0.name < $1.name }.map(Part.excluded)
        if filters.is4K { parts.append(.fourK) }
        return parts + [.order]
    }

    /// The parts that get a filter button. A compared title has its own place beside the
    /// results, and without titles from outside everything shown is already owned.
    public func buttons(includesOutsideTitles: Bool) -> [Part] {
        parts.filter { $0 != .similar && ($0 != .ownership || includesOutsideTitles) }
    }

    /// The part to offer dropping when little was found: when it came out matters less
    /// than what it is about.
    public var loosening: Part? {
        [Part.new, .released, .runtime, .stars, .ageRatings].first(where: parts.contains)
            ?? (filters.watchState != .any ? .watch : nil)
            ?? (parts.contains(.language) ? .language : nil)
    }

    public func removing(_ part: Part) -> Self {
        var result = self
        if ![.ownership, .watch, .kinds, .order].contains(part) { result.narrowsTitles = true }
        switch part {
        case .ownership: result.filters.ownership = .any
        case .watch: result.filters.watchState = .any
        case .kinds: result.kinds = []
        case let .genre(genre): result.filters.genres.remove(genre)
        case .anyGenres: result.filters.anyGenres = []
        case let .excludedGenre(genre): result.filters.excludedGenres.remove(genre)
        case .stars: result.filters.stars = nil
        case .ageRatings: result.filters.ageRatings = nil
        case let .excluded(exclusion): result.filters.exclusions.remove(exclusion)
        case .topic:
            result.filters.topicKeywordIDs = []
            result.topic = nil
            result.nameMayBeTitle = false
        case let .person(person):
            result.filters.people.remove(person)
            if result.filters.people.isEmpty, result.filters.order == .bestKnown { result.filters.order = .popular }
        case .similar:
            result.filters.similarTo = nil
            if result.filters.order == .closest { result.filters.order = .popular }
        case .studio: result.filters.studio = nil
        case .network:
            result.filters.networkIDs = []
            result.network = nil
        case .kids: result.filters.isForKids = false
        case .released: result.filters.released = nil
        case .new: result.filters.newWithinDays = nil
        case .runtime:
            result.filters.minimumRuntimeMinutes = nil
            result.filters.maximumRuntimeMinutes = nil
        case .language: result.filters.originalLanguage = nil
        case .fourK: result.filters.is4K = false
        case .order: result.filters.order = .popular
        }
        return result
    }

    /// Adds a choice, or puts it in the place of `part`. A filter that holds one value
    /// takes the new one either way.
    public func applying(_ choice: MediaSearchChoice, replacing part: Part? = nil) -> Self {
        var result = part.map(removing) ?? self
        switch choice {
        case .ownership, .kinds, .order: break
        case let .watch(state) where state == .any: break
        default: result.narrowsTitles = true
        }
        switch choice {
        case let .ownership(ownership): result.filters.ownership = ownership
        case let .watch(state): result.filters.watchState = state
        case let .kinds(kinds):
            // Movies have no network, so asking for them drops it.
            if kinds != [.series], !filters.networkIDs.isEmpty { result = result.removing(.network) }
            // Only movies have these.
            if kinds != [.movie] { result.filters.ageRatings = nil }
            if let title = filters.similarTo, kinds != [title.kind] { result = result.removing(.similar) }
            result.kinds = kinds
        case let .similar(title):
            result = result.namingWhatWasMissing()
            result.filters.similarTo = title
            result.kinds = [title.kind]
            if result.filters.order == .popular { result.filters.order = .closest }
        case let .genre(genre):
            result.filters.excludedGenres.remove(genre)
            result.filters.genres.insert(genre)
        case let .anyGenres(genres):
            result.filters.excludedGenres.subtract(genres)
            if genres.count == 1, let single = genres.first {
                result.filters.anyGenres = []
                result.filters.genres.insert(single)
            } else {
                result.filters.genres.subtract(genres)
                result.filters.anyGenres = genres
            }
        case let .excludedGenre(genre):
            result.filters.genres.remove(genre)
            result.filters.anyGenres.remove(genre)
            if result.filters.anyGenres.count == 1, let remaining = result.filters.anyGenres.first {
                result.filters.anyGenres = []
                result.filters.genres.insert(remaining)
            }
            result.filters.excludedGenres.insert(genre)
        case let .topic(topic):
            result = result.namingWhatWasMissing()
            result.filters.exclusions = result.filters.exclusions.filter {
                if case let .topic(excluded) = $0 { excluded.keywordIDs.isDisjoint(with: topic.keywordIDs) } else { true }
            }
            result.filters.topicKeywordIDs = topic.keywordIDs
            result.topic = topic.name
        case let .person(person):
            result = result.namingWhatWasMissing()
            result.filters.people = result.filters.people.filter { $0.tmdbID != person.tmdbID }
            result.filters.exclusions = result.filters.exclusions.filter {
                if case let .person(excluded) = $0 { excluded.tmdbID != person.tmdbID } else { true }
            }
            result.filters.people.insert(person)
            if case .person = part {
                result.filters.order = filters.order
            } else if result.filters.order == .popular {
                result.filters.order = .bestKnown
            }
        case let .studio(studio):
            result.filters.studio = studio
            result.filters.exclusions.remove(.studio(studio))
        case let .excluded(exclusion):
            switch exclusion {
            case let .person(person): result.filters.people = result.filters.people.filter { $0.tmdbID != person.tmdbID }
            case let .studio(studio): if filters.studio == studio { result.filters.studio = nil }
            case let .topic(topic): if filters.topicKeywordIDs == topic.keywordIDs { result = result.removing(.topic) }
            }
            result.filters.exclusions.insert(exclusion)
        case let .network(network):
            result.kinds = [.series]
            result.filters.ageRatings = nil
            result.filters.networkIDs = network.tmdbIDs
            result.network = network.name
        case .kids: result.filters.isForKids = true
        case .new: result.filters.newWithinDays = MediaSearchFilters.defaultNewReleaseDays
        case .unwatched: result.filters.watchState = .unwatched
        case .fourK: result.filters.is4K = true
        case let .released(dates): result.filters.released = dates
        case let .runtime(minimum, maximum):
            result.filters.minimumRuntimeMinutes = minimum
            result.filters.maximumRuntimeMinutes = maximum
        case let .stars(stars): result.filters.stars = stars
        case let .ageRatings(ratings):
            result = result.removing(.network)
            result.kinds = [.movie]
            result.filters.ageRatings = ratings
        case let .language(code): result.filters.originalLanguage = code
        case let .order(order): result.filters.order = order
        }
        return result.keepingWhatSimilarTitlesAnswer()
    }

    /// TMDb lists what is like a title without saying who is in it, how long it is or who
    /// made it. Those parts are named as unchecked rather than left looking applied.
    func keepingWhatSimilarTitlesAnswer() -> Self {
        guard let title = filters.similarTo else { return self }
        var result = self
        func report(_ words: String) { if !result.unapplied.contains(words) { result.unapplied.append(words) } }
        if !kinds.isEmpty, !kinds.contains(title.kind) { report(title.kind == .series ? "movies" : "shows") }
        result.kinds = [title.kind]
        for part in parts {
            switch part {
            case .topic: report(topic ?? "topic")
            case let .person(person): report(person.name)
            case .studio: report(filters.studio?.name ?? "studio")
            case .network: report(network ?? "network")
            case .new: report("new")
            case .runtime: report("length")
            case .ageRatings: report(filters.ageRatings?.upperBound.rawValue ?? "rating")
            case .excluded(.person): continue // Their own titles are known.
            case let .excluded(exclusion): report("no \(exclusion.name)")
            case .fourK: report("4K")
            case .kids:
                // Not every family title is for kids, but no other kind is.
                report("kids")
                result.filters.genres.insert(.family)
            default: continue
            }
            let (narrows, order) = (result.narrowsTitles, result.filters.order)
            result = result.removing(part)
            (result.narrowsTitles, result.filters.order) = (narrows, order == .bestKnown ? .closest : order)
        }
        return result
    }

    /// Whether a title must also be in the filtered answer.
    var requiresFilteredTitles: Bool {
        narrowsTitles && (filters.watchState != .any || parts.contains { ![.ownership, .watch, .kinds, .order].contains($0) })
    }

    /// The value a part has now.
    public func choice(for part: Part) -> MediaSearchChoice? {
        switch part {
        case .ownership: .ownership(filters.ownership)
        case .watch: .watch(filters.watchState)
        case .kinds: .kinds(kinds)
        case let .genre(genre): .genre(genre)
        case .anyGenres: .anyGenres(filters.anyGenres)
        case let .excludedGenre(genre): .excludedGenre(genre)
        case .topic: .topic(.init(keywordIDs: filters.topicKeywordIDs, name: topic ?? ""))
        case let .person(person): .person(person)
        case .similar: filters.similarTo.map(MediaSearchChoice.similar)
        case .studio: filters.studio.map(MediaSearchChoice.studio)
        case .network: .network(.init(tmdbIDs: filters.networkIDs, name: network ?? ""))
        case .kids: .kids
        case .new: .new
        case .released: filters.released.map(MediaSearchChoice.released)
        case .runtime: .runtime(minimum: filters.minimumRuntimeMinutes, maximum: filters.maximumRuntimeMinutes)
        case .stars: filters.stars.map(MediaSearchChoice.stars)
        case .ageRatings: filters.ageRatings.map(MediaSearchChoice.ageRatings)
        case let .excluded(exclusion): .excluded(exclusion)
        case .language: filters.originalLanguage.map(MediaSearchChoice.language)
        case .fourK: .fourK
        case .order: .order(filters.order)
        }
    }

    /// A picked person or topic stands in for the name nobody recognised.
    private func namingWhatWasMissing() -> Self {
        guard let missingName else { return self }
        var result = withoutMissingName()
        result.unapplied.removeAll { $0 == missingName }
        return result
    }

    /// Searches for the rest of what was asked.
    public func withoutMissingName() -> Self {
        var result = self
        result.missingName = nil
        result.nameMayBeTitle = false
        return result
    }

    /// The release dates as whole years, when they are.
    public var releaseYears: ClosedRange<Int>? {
        filters.released.flatMap(Self.wholeYears)
    }

    /// `nil` when the dates start or end inside a year.
    public static func wholeYears(_ released: ClosedRange<Date>) -> ClosedRange<Int>? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let first = calendar.component(.year, from: released.lowerBound)
        let last = calendar.component(.year, from: released.upperBound)
        guard first <= last, MediaSearchFilters.years(first...last) == released else { return nil }
        return first...last
    }
}

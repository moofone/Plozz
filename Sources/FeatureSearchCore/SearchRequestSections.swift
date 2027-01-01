import CoreModels

/// One reading of the query, searched as a title.
struct TitleSearchOutcome {
    let query: LibrarySearchQuery
    let sections: [SearchSection]
    let library: [MediaItem]
    let discovery: [MediaItem]
    let hasSourceFailures: Bool
    let discoveryFailed: Bool
    let libraryError: AppError?

    func contains(where matches: (MediaItem) -> Bool) -> Bool {
        library.contains(where: matches) || discovery.contains(where: matches)
    }

    /// Ranked, playable first.
    fileprivate var titles: [MediaItem] { sections.first?.items ?? [] }
    fileprivate var requestable: [MediaItem] { sections.first { $0.kind == .notInLibrary }?.items ?? [] }
}

extension SearchSection {
    /// Combines a filtered answer with the same words searched as a title: what is
    /// certainly meant, then what is owned, then what can be requested.
    static func requestSections(
        _ answer: FilteredMediaSearch.Answer, titles outcomes: [TitleSearchOutcome]
    ) -> [SearchSection] {
        let filters = answer.interpretation?.filters ?? .init()
        let kinds = answer.interpretation?.kinds ?? []
        let requestable = Set(outcomes.flatMap(\.requestable).map(\.stablePresentationID))
        func isAllowed(_ item: MediaItem, isOutside: Bool) -> Bool {
            if !filters.acceptsWatchState(item) { return false }
            if answer.isRefined, !kinds.isEmpty, !kinds.contains(item.kind) { return false }
            return switch filters.ownership {
            case .any: true
            case .owned: !isOutside
            case .notOwned: isOutside
            }
        }

        let fitting = answer.interpretation?.requiresFilteredTitles == true
            ? (answer.owned + answer.outside).reduce(into: Set<String>()) { $0.formUnion(MediaItemIdentity.overlapKeys(for: $1)) } : nil
        typealias Entry = (item: MediaItem, isOutside: Bool)
        var leading: [Entry] = []
        var trailing: [Entry] = []
        for (index, outcome) in outcomes.enumerated() {
            // "batman movies": the last reading is the name alone.
            let namesTitle = answer.namesMayBeTitle && index == outcomes.count - 1
            // Every common word is somebody's title. An unowned film called "Horror" must
            // not lead a search for horror, but "Scary Movie" may.
            var canLeadUnowned = outcome.query.text.contains(" ") || namesTitle
            for item in outcome.titles where outcome.query.matchesTitleText(item) {
                let entry = (item, requestable.contains(item.stablePresentationID))
                guard isAllowed(item, isOutside: entry.1) else { continue }
                if let fitting, fitting.isDisjoint(with: MediaItemIdentity.overlapKeys(for: item)) { continue }
                let isExact = outcome.query.matchesWholeDisplayTitle(item)
                if isExact, !entry.1 || canLeadUnowned {
                    if entry.1 { canLeadUnowned = false }
                    leading.append(entry)
                } else if namesTitle, kinds.isEmpty || kinds.contains(item.kind) {
                    leading.append(entry)
                } else if kinds.isEmpty {
                    trailing.append(entry)
                }
            }
        }

        // The filtered answer may know a copy the title search missed.
        let owned = answer.owned.map { (item: $0, keys: MediaItemIdentity.overlapKeys(for: $0)) }
        let candidates = leading.map { entry -> Entry in
            guard entry.isOutside else { return entry }
            let keys = MediaItemIdentity.overlapKeys(for: entry.item)
            return owned.first { !$0.keys.isDisjoint(with: keys) }.map { ($0.item, false) } ?? entry
        } + owned.map { ($0.item, false) } + answer.outside.map { ($0, true) } + trailing
        var seen = Set<String>()
        var keys = Set<String>()
        let entries = candidates.filter { entry in
            let identity = MediaItemIdentity.overlapKeys(for: entry.item)
            guard keys.isDisjoint(with: identity), seen.insert(entry.item.stablePresentationID).inserted else { return false }
            keys.formUnion(identity)
            return true
        }

        let people = outcomes.flatMap { $0.sections.first?.people ?? [] }
        // "documentaries about jazz" asks for something to watch.
        let music = kinds.isEmpty ? outcomes.first?.sections.first?.music ?? [] : []
        guard !entries.isEmpty || !people.isEmpty || !music.isEmpty else { return [] }

        let items = entries.map(\.item)
        var result = [SearchSection(kind: .topResults, items: items, people: people, music: music)]
        result += sections(from: items)
        if !music.isEmpty, !items.isEmpty { result.append(SearchSection(kind: .music, items: [], music: music)) }
        if !people.isEmpty { result.append(SearchSection(kind: .castAndCrew, items: [], people: people)) }
        let outside = entries.filter(\.isOutside).map(\.item)
        if !outside.isEmpty { result.append(SearchSection(kind: .notInLibrary, items: outside)) }
        return result
    }
}

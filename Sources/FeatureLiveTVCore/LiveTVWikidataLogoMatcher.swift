import Foundation
import MetadataKit

/// Matches channel names to Wikidata items using the same rules as the TMDB matcher (normalised
/// name, alias table, stripped alternate name), against each item's label and English aliases.
/// A country is mandatory: the list is already one country's, so every item counts as that
/// country. Two different items that tie stay unmatched.
struct LiveTVWikidataLogoMatcher: Sendable {
    // Pseudo IDs only mean something inside this matcher, even for equal refresh dates.
    private let snapshot = UUID()
    let entries: [WikidataLogoEntry]
    private let names: LiveTVTMDbLogoMatcher
    /// Pseudo network ID (a name's index) to the entry it came from and whether that name was its primary label.
    private let owners: [Int: (entryIndex: Int, isPrimaryLabel: Bool)]

    init(entries: [WikidataLogoEntry]) {
        self.entries = entries
        var pseudo: [TMDbNetworkEntry] = []
        var owners: [Int: (entryIndex: Int, isPrimaryLabel: Bool)] = [:]
        for (index, entry) in entries.enumerated() {
            owners[pseudo.count] = (index, true)
            pseudo.append(TMDbNetworkEntry(id: pseudo.count, name: entry.label))
            for name in entry.altLabels {
                owners[pseudo.count] = (index, false)
                pseudo.append(TMDbNetworkEntry(id: pseudo.count, name: name))
            }
        }
        self.names = LiveTVTMDbLogoMatcher(networks: pseudo, usesCuratedTMDbIDs: false)
        self.owners = owners
    }

    func match(_ query: LiveTVTMDbChannelQuery, country: String) -> WikidataLogoEntry? {
        select(names.candidates(for: query), country: country)
    }

    func match(_ request: LiveTVLogoRequest, country: String, date: Date,
               lookup: inout LiveTVArtworkLookup<WikidataLogoEntry>) -> WikidataLogoEntry? {
        let candidates = names.candidates(for: request.query)
        guard !candidates.isEmpty else { return nil }
        let key = request.artworkIdentity.flatMap { $0.country == country ? $0 : nil }
        if let hit = lookup.result(for: key, date: date, snapshot: snapshot, candidates: candidates) { return hit }
        guard let entry = select(candidates, country: country) else { return nil }
        lookup.record(entry, for: key, date: date, snapshot: snapshot, candidates: candidates)
        return entry
    }

    private func select(_ candidates: [LiveTVTMDbCandidate], country: String) -> WikidataLogoEntry? {
        var best: [Int: (candidate: LiveTVTMDbCandidate, matchedName: String, isPrimary: Bool)] = [:]
        for candidate in candidates {
            guard let owner = owners[candidate.networkID] else { continue }
            if let existing = best[owner.entryIndex] {
                if existing.candidate.confidence > candidate.confidence { continue }
                if existing.candidate.confidence == candidate.confidence, existing.isPrimary || !owner.isPrimaryLabel { continue }
            }
            // Use the entry's own primary `label` as `networkName` so two different items sharing an alias (`WHUT-TV`
            // with altLabel "PBS" vs `PBS`) never collapse into one brand bucket inside `select()`.
            let entryLabel = entries[owner.entryIndex].label
            best[owner.entryIndex] = (
                LiveTVTMDbCandidate(
                    networkID: owner.entryIndex, networkName: entryLabel,
                    confidence: candidate.confidence, rule: candidate.rule
                ),
                candidate.networkName,
                owner.isPrimaryLabel
            )
        }
        // Resolve equal-score aliases before grouping collapsed names: the pseudo-ID
        // tiebreaker within a single brand would otherwise depend on directory order.
        let primaryScores = Set(best.values.filter(\.isPrimary).map(\.candidate.confidence))
        let allCandidates = best.values.filter {
            $0.isPrimary || !primaryScores.contains($0.candidate.confidence)
        }.map(\.candidate)
        let countries = Dictionary(uniqueKeysWithValues: best.keys.map { ($0, Optional(country)) })
        var selected = LiveTVTMDbLogoMatcher.select(
            from: allCandidates, originCountries: countries, channelCountry: country
        )
        // Break ties cleanly when exactly one tied entry matched via its primary Wikidata label (e.g., PBS vs WHUT-TV, FOX vs Star Channel).
        if selected == nil {
            let primaryOnly = best.values.filter(\.isPrimary).map(\.candidate)
            if !primaryOnly.isEmpty, primaryOnly.count < allCandidates.count {
                selected = LiveTVTMDbLogoMatcher.select(
                    from: primaryOnly, originCountries: countries, channelCountry: country
                )
            }
        }
        guard let selected, let matched = best[selected.networkID] else { return nil }
        let entry = entries[selected.networkID]
        // TMDB can break a same-brand tie by network ID. Here IDs are just array
        // positions: equally strong claims by distinct items must not depend on order.
        for (index, other) in best where entries[index].qid != entry.qid {
            if other.candidate.confidence == selected.confidence,
               other.isPrimary == matched.isPrimary { return nil }
        }
        // A match through an alias whose logo file names the item's own, different brand is another channel's logo.
        return Self.fileNamesAnotherBrand(file: entry.file, label: entry.label, matchedName: matched.matchedName) ? nil : entry
    }

    /// True when the item was matched through a name other than its label (a former name or alias: "Animal Planet" on the item
    /// "CTV Wild Channel") and its Commons file is named after the label rather than the matched name ("CTV Wild Channel Logo.png").
    /// The logo then belongs to the item's present brand, not to the channel that was asked for.
    static func fileNamesAnotherBrand(file: String, label: String, matchedName: String) -> Bool {
        let matched = compact(matchedName), labelKey = compact(label)
        guard !matched.isEmpty, !labelKey.isEmpty, matched != labelKey, !labelKey.contains(matched) else { return false }
        var stem = file
        if let dot = stem.lastIndex(of: ".") { stem = String(stem[..<dot]) }
        let fileKey = compact(stem)
        return !fileKey.contains(matched) && fileKey.contains(labelKey)
    }

    private static func compact(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}

import Foundation
import MetadataKit

/// Matches channel names to Wikidata items using the same rules as the TMDB matcher (normalised
/// name, alias table, stripped alternate name), against each item's label and English aliases.
/// A country is mandatory: the list is already one country's, so every item counts as that
/// country. Two different items that tie stay unmatched.
struct LiveTVWikidataLogoMatcher: Sendable {
    private let entries: [WikidataLogoEntry]
    private let names: LiveTVTMDbLogoMatcher
    /// Pseudo network ID (a name's index) to the entry it came from.
    private let owners: [Int: Int]

    init(entries: [WikidataLogoEntry]) {
        self.entries = entries
        var pseudo: [TMDbNetworkEntry] = []
        var owners: [Int: Int] = [:]
        for (index, entry) in entries.enumerated() {
            for name in [entry.label] + entry.altLabels {
                owners[pseudo.count] = index
                pseudo.append(TMDbNetworkEntry(id: pseudo.count, name: name))
            }
        }
        self.names = LiveTVTMDbLogoMatcher(networks: pseudo, usesCuratedTMDbIDs: false)
        self.owners = owners
    }

    func match(_ query: LiveTVTMDbChannelQuery, country: String) -> WikidataLogoEntry? {
        var best: [Int: LiveTVTMDbCandidate] = [:]
        for candidate in names.candidates(for: query) {
            guard let owner = owners[candidate.networkID] else { continue }
            if let existing = best[owner], existing.confidence >= candidate.confidence { continue }
            best[owner] = LiveTVTMDbCandidate(
                networkID: owner, networkName: candidate.networkName,
                confidence: candidate.confidence, rule: candidate.rule
            )
        }
        let countries = Dictionary(uniqueKeysWithValues: best.keys.map { ($0, Optional(country)) })
        guard let selected = LiveTVTMDbLogoMatcher.select(
            from: Array(best.values), originCountries: countries, channelCountry: country
        ) else { return nil }
        return entries[selected.networkID]
    }
}

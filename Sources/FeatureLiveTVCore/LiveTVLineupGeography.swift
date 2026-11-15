import CoreModels
import Foundation

/// What a lineup's own channels show its ambiguous prefixes to mean.
///
/// `CA` is Canada or Catalan, `AR` Argentina or Arabic. A lineup settles it:
/// when the channels filed under a prefix mostly carry guide identities from
/// that country (`tsn1.ca`), the prefix is the country; when they mostly come
/// from elsewhere, it is the language. A prefix with too little evidence is a
/// country only when the language is that country's own.
public struct LiveTVLineupGeography: Equatable, Sendable {
    public enum Meaning: Equatable, Sendable {
        case country(String)
        case language(String)
    }

    /// Fewer identified channels than this settle nothing.
    static let minimumEvidence = 5

    private let meanings: [String: Meaning]

    public static let none = LiveTVLineupGeography(meanings: [:])

    private init(meanings: [String: Meaning]) { self.meanings = meanings }

    /// - Parameter channels: Each channel's name, category and guide identity.
    public init(channels: some Sequence<(name: String, category: LiveTVChannelLabels.Category?, guideID: String?)>) {
        var tallies: [String: (country: String, language: String, origins: [String: Int])] = [:]
        for channel in channels {
            guard let origin = LiveTVChannelLabels.guideCountry(channel.guideID) else { continue }
            // A prefix on the name says more about the channel than its category's.
            let prefix = LiveTVChannelNameInterpretation.ambiguousPrefix(in: channel.name)
                ?? channel.category?.interpretation.ambiguousPrefix
            guard let prefix else { continue }
            tallies[prefix.country, default: (prefix.country, prefix.language, [:])].origins[origin, default: 0] += 1
        }
        meanings = tallies.compactMapValues { tally in
            guard tally.origins.values.reduce(0, +) >= Self.minimumEvidence,
                  let most = tally.origins.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return nil }
            return most.key == tally.country ? .country(tally.country) : .language(tally.language)
        }
    }

    /// What a prefix that could name `country` or `language` means in this lineup.
    public func meaning(country: String, language: String) -> Meaning? {
        if let meaning = meanings[country] { return meaning }
        return LiveTVChannelLabels.homeCountry(ofLanguage: language) == country ? .country(country) : nil
    }
}

extension LiveTVChannelNameInterpretation {
    /// The prefix that could be a country or a language, if the name has one.
    var ambiguousPrefix: (country: String, language: String)? {
        for annotation in annotations {
            if case .ambiguousGeography(let country, let language) = annotation.kind { return (country, language) }
        }
        return nil
    }

    /// ``ambiguousPrefix`` for `name`, without reading names that have no delimiter.
    static func ambiguousPrefix(in name: String) -> (country: String, language: String)? {
        guard name.unicodeScalars.prefix(12).contains(where: { $0 == "|" || $0 == ":" || $0 == "│" || $0 == "┃" })
        else { return nil }
        return LiveTVChannelNameInterpretation(name).ambiguousPrefix
    }
}

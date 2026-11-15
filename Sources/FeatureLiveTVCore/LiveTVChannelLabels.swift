import CoreModels
import Foundation

/// What a provider's channel is, read from its own name, category and guide identity.
///
/// Labels describe an entry for filtering and search. They are derived only from
/// evidence the entry carries, and stay empty where that evidence is missing or
/// ambiguous. They perform no I/O and change no identity, visibility or playback choice.
public struct LiveTVChannelLabels: Equatable, Sendable {
    /// Bumped whenever a rule changes, so derived caches can be recomputed.
    public static let ruleSetVersion = 1

    public enum Kind: String, Sendable {
        /// An ordinary scheduled station.
        case channel
        /// A looping single-title feed (`24/7`).
        case loop
        case radio
        /// A slot for one scheduled event, named by the provider with its status.
        case event
        /// A section banner inside a lineup, not a station.
        case divider
    }

    public enum Genre: String, CaseIterable, Sendable {
        case sport, news, kids, movies, documentary, music, entertainment
    }

    public let kind: Kind
    /// A `LiveTVRegionMetadata` country code, when the entry names exactly one country.
    public let country: String?
    public let genre: Genre?
    /// The entry claims Ultra HD and nothing lower. `8K` is a provider marketing label and is ignored.
    public let isUltraHD: Bool

    public init(name: String, category: String? = nil, guideID: String? = nil, providerCountry: String? = nil) {
        let name = LiveTVChannelNameInterpretation(name)
        let category = category.map(LiveTVChannelNameInterpretation.init)
        let nameWords = Self.words(name.raw)
        let categoryWords = category.map { Self.words($0.raw) } ?? []

        if name.isDividerCandidate {
            kind = .divider
        } else if Self.isEventSlot(name.raw) || !Self.eventCategoryWords.isDisjoint(with: categoryWords) {
            kind = .event
        } else if nameWords.contains("RADIO") || categoryWords.contains("RADIO") {
            kind = .radio
        } else if nameWords.contains("24/7") || categoryWords.contains("24/7") {
            kind = .loop
        } else {
            kind = .channel
        }

        let guideCountry = Self.guideCountry(guideID)
        country = providerCountry.flatMap { LiveTVRegionMetadata.knownCountry($0) }
            ?? Self.country(name, guideCountry: guideCountry)
            ?? category.flatMap { Self.country($0, guideCountry: guideCountry) }

        genre = Self.genre(nameWords) ?? Self.genre(categoryWords)
        isUltraHD = Self.claimsUltraHD(name) || (category.map(Self.claimsUltraHD) ?? false)
    }

    // MARK: Kind

    private static let eventStatuses: Set<String> = ["NEXT", "ENDED", "END"]
    private static let eventCategoryWords: Set<String> = ["PPV", "EVENT", "EVENTS"]

    /// `NEXT | NHL DALLAS - FLORIDA | Mon 16 Nov 02:05`: a status, then delimited fields.
    private static func isEventSlot(_ raw: String) -> Bool {
        guard let delimiter = raw.firstIndex(where: { "|│┃".contains($0) }) else { return false }
        let status = raw[..<delimiter].trimmingCharacters(in: .whitespaces)
        return eventStatuses.contains(LiveTVGuideMatcher.compatibilityFolded(status).uppercased())
    }

    // MARK: Country

    /// The one country a name's prefix supports.
    ///
    /// A code shared by a country and a language counts as the country only when
    /// the language is that country's own (`DE`, `FR`) or the guide identity names
    /// the same country (`CA` with `tsn1.ca`). `AR` alone stays unresolved.
    private static func country(_ name: LiveTVChannelNameInterpretation, guideCountry: String?) -> String? {
        for annotation in name.annotations {
            switch annotation.kind {
            case .countryHint(let country):
                return country
            case .ambiguousGeography(let country, let language):
                if guideCountry == country || homeCountry(ofLanguage: language) == country { return country }
                return nil
            default:
                continue
            }
        }
        return nil
    }

    /// The country in a guide identity's final label, as in `bbcone.uk`.
    private static func guideCountry(_ guideID: String?) -> String? {
        guard let guideID, let dot = guideID.lastIndex(of: ".") else { return nil }
        let label = guideID[guideID.index(after: dot)...]
        guard label.count == 2, label.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return LiveTVRegionMetadata.knownCountry(String(label))
    }

    private static func homeCountry(ofLanguage language: String) -> String? {
        // `de-Latn-DE`; a language without a likely region has no home country.
        let parts = Locale.Language(identifier: language).maximalIdentifier.split(separator: "-")
        guard parts.count == 3 else { return nil }
        return LiveTVRegionMetadata.knownCountry(String(parts[2]))
    }

    // MARK: Ultra HD

    private static func claimsUltraHD(_ name: LiveTVChannelNameInterpretation) -> Bool {
        var ultra: [Range<String.Index>] = []
        var lower: [Range<String.Index>] = []
        for annotation in name.annotations {
            switch annotation.kind {
            case .qualityClaim("4K"), .qualityClaim("UHD"), .scanClaim(lines: 2160, interlaced: _):
                ultra.append(annotation.range)
            case .qualityClaim("8K"):
                continue
            case .qualityClaim, .scanClaim:
                lower.append(annotation.range)
            default:
                continue
            }
        }
        // `HD/4K` labels a mixed section, not an Ultra HD feed.
        return ultra.contains { !lower.contains($0) }
    }

    // MARK: Genre

    private static let genreWords: [(Genre, Set<String>)] = [
        (.sport, ["SPORT", "SPORTS", "SPORTSNET", "EUROSPORT", "ESPN", "ESPN+", "BEIN", "DAZN", "TSN", "FOOTBALL",
                  "SOCCER", "GOLF", "TENNIS", "CRICKET", "RACING", "HOCKEY", "F1", "NBA", "NFL", "NHL", "MLB",
                  "UFC", "WWE"]),
        (.news, ["NEWS", "CNN", "CNBC", "BLOOMBERG", "JAZEERA"]),
        (.kids, ["KIDS", "JUNIOR", "CARTOON", "CARTOONS", "NICKELODEON", "NICK", "BOOMERANG", "CBEEBIES", "CBBC"]),
        (.movies, ["MOVIE", "MOVIES", "CINEMA", "FILM", "FILMS", "HBO", "STARZ"]),
        (.documentary, ["DISCOVERY", "NATGEO", "GEOGRAPHIC", "HISTORY", "DOCUMENTARY", "DOCUMENTARIES"]),
        (.music, ["MUSIC", "MTV"]),
        (.entertainment, ["ENTERTAINMENT", "COMEDY", "DRAMA"])
    ]

    /// The first genre a whole word names. Words are never matched in part.
    private static func genre(_ words: Set<String>) -> Genre? {
        genreWords.first { !$0.1.isDisjoint(with: words) }?.0
    }

    // MARK: Words

    /// The name's words as compared: compatibility-folded, upper case, split at
    /// anything but letters, digits and the marks station names use (`24/7`, `ESPN+`).
    private static func words(_ raw: String) -> Set<String> {
        let folded = LiveTVGuideMatcher.compatibilityFolded(raw).uppercased()
        return Set(folded.split { !($0.isLetter || $0.isNumber || "/+&".contains($0)) }.map(String.init))
    }
}

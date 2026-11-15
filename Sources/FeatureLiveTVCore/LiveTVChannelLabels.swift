import CoreModels
import Foundation

/// What a provider's channel is, read from its own name, category and guide identity.
///
/// Labels describe an entry for filtering and search. They are derived only from
/// evidence the entry carries, and stay empty where that evidence is missing or
/// ambiguous. They perform no I/O and change no identity, visibility or playback choice.
public struct LiveTVChannelLabels: Equatable, Sendable {
    /// Bumped whenever a rule changes, so derived caches can be recomputed.
    public static let ruleSetVersion = 2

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

    /// What an event slot's own name says about its event.
    public enum EventStatus: String, Sendable {
        /// The slot carries no event: a placeholder, or a slot label with no title.
        case empty
        case ended
        case upcoming
        case live
    }

    public enum Genre: String, CaseIterable, Sendable {
        case sport, news, kids, movies, documentary, music, entertainment
    }

    /// A category's reading, made once and shared by every channel in it.
    public struct Category: Sendable {
        let interpretation: LiveTVChannelNameInterpretation
        let words: Set<String>

        public init(_ name: String) {
            interpretation = LiveTVChannelNameInterpretation(name)
            words = LiveTVChannelLabels.words(name)
        }
    }

    /// The channel's name as read for these labels.
    public let name: LiveTVChannelNameInterpretation
    public let kind: Kind
    /// Set only for an event slot whose name states it.
    public let eventStatus: EventStatus?
    /// A `LiveTVRegionMetadata` country code, when the entry names exactly one country.
    public let country: String?
    public let genre: Genre?
    /// The entry claims Ultra HD and nothing lower. `8K` is a provider marketing label and is ignored.
    public let isUltraHD: Bool

    public init(
        name: String, category: String? = nil, guideID: String? = nil, providerCountry: String? = nil,
        geography: LiveTVLineupGeography = .none
    ) {
        self.init(
            name: name, category: category.map(Category.init), guideID: guideID,
            providerCountry: providerCountry, geography: geography
        )
    }

    public init(
        name rawName: String, category context: Category?, guideID: String? = nil, providerCountry: String? = nil,
        geography: LiveTVLineupGeography = .none
    ) {
        let name = LiveTVChannelNameInterpretation(rawName)
        self.name = name
        let category = context?.interpretation
        let nameWords = Self.words(name.raw)
        let categoryWords = context?.words ?? []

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

        eventStatus = kind == .event ? Self.eventStatus(name.raw) : nil

        country = providerCountry.flatMap { LiveTVRegionMetadata.knownCountry($0) }
            ?? Self.country(name: name, category: category, guideID: guideID, geography: geography)

        genre = Self.genre(nameWords) ?? Self.genre(categoryWords)
        isUltraHD = Self.claimsUltraHD(name) || (category.map(Self.claimsUltraHD) ?? false)
    }

    // MARK: Kind

    private static let eventStatuses: [String: EventStatus] = [
        "NEXT": .upcoming, "ENDED": .ended, "END": .ended, "LIVE": .live, "LIVE NOW": .live, "NOW": .live
    ]
    private static let eventCategoryWords: Set<String> = ["PPV", "EVENT", "EVENTS"]

    /// `NEXT | NHL DALLAS - FLORIDA | Mon 16 Nov 02:05`: a status, then delimited fields.
    private static func isEventSlot(_ raw: String) -> Bool {
        guard let delimiter = raw.unicodeScalars.firstIndex(where: { $0 == "|" || $0 == "│" || $0 == "┃" })
        else { return false }
        let status = raw[..<delimiter].trimmingCharacters(in: .whitespaces)
        return eventStatuses[LiveTVGuideMatcher.compatibilityFolded(status).uppercased()] != nil
    }

    /// The status an event slot's name states, or `nil` when it states none.
    ///
    /// A slot is empty when it says so (`NO EVENT STREAMING`), when nothing but
    /// bracketed labels follows its first delimiter (`US (MiLB 002) | (2098-12-31 08:00:01)`),
    /// or when its title side of a colon is blank (`:Milb 02`, `UFC 09:`).
    private static func eventStatus(_ raw: String) -> EventStatus? {
        let text = LiveTVGuideMatcher.compatibilityFolded(raw).uppercased().trimmingCharacters(in: .whitespaces)
        if text.contains("NO EVENT") || text.hasPrefix(":") || text.hasSuffix(":") { return .empty }
        guard let delimiter = text.firstIndex(where: { "|│┃".contains($0) }) else { return nil }
        var depth = 0
        let titled = text[text.index(after: delimiter)...].contains { character in
            if "([".contains(character) { depth += 1 } else if ")]".contains(character) { depth = max(0, depth - 1) }
            return depth == 0 && (character.isLetter || character.isNumber)
        }
        let status = eventStatuses[text[..<delimiter].trimmingCharacters(in: .whitespaces)]
        return titled ? status : .empty
    }

    // MARK: Country

    /// The one country the name, then the category, supports.
    static func country(
        name: LiveTVChannelNameInterpretation, category: LiveTVChannelNameInterpretation?, guideID: String?,
        geography: LiveTVLineupGeography = .none
    ) -> String? {
        let guideCountry = guideCountry(guideID)
        return country(name, guideCountry: guideCountry, geography: geography)
            ?? category.flatMap { country($0, guideCountry: guideCountry, geography: geography) }
    }

    /// The one country a name's prefix supports.
    ///
    /// A code shared by a country and a language counts as the country only when
    /// the guide identity names the same country (`CA` with `tsn1.ca`), the
    /// lineup's other channels show it does, or the language is that country's
    /// own (`DE`, `FR`). `AR` alone stays unresolved.
    private static func country(
        _ name: LiveTVChannelNameInterpretation, guideCountry: String?, geography: LiveTVLineupGeography
    ) -> String? {
        for annotation in name.annotations {
            switch annotation.kind {
            case .countryHint(let country):
                return country
            case .ambiguousGeography(let country, let language):
                if guideCountry == country { return country }
                if case .country(let country) = geography.meaning(country: country, language: language) { return country }
                return nil
            default:
                continue
            }
        }
        return nil
    }

    /// The country in a guide identity's final label, as in `bbcone.uk`.
    static func guideCountry(_ guideID: String?) -> String? {
        guard let guideID, let dot = guideID.lastIndex(of: ".") else { return nil }
        let label = guideID[guideID.index(after: dot)...]
        guard label.count == 2, label.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return LiveTVRegionMetadata.knownCountry(String(label))
    }

    static func homeCountry(ofLanguage language: String) -> String? { homeCountries[language] }

    /// Each two-letter language's likely country, as in `de-Latn-DE`. A language
    /// without a likely region has none.
    private static let homeCountries: [String: String] = {
        var result: [String: String] = [:]
        for language in Locale.LanguageCode.isoLanguageCodes {
            guard let code = language.identifier(.alpha2) else { continue }
            let parts = Locale.Language(identifier: code).maximalIdentifier.split(separator: "-")
            if parts.count == 3, let country = LiveTVRegionMetadata.knownCountry(String(parts[2])) { result[code] = country }
        }
        return result
    }()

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
        words.compactMap { genreRanks[$0] }.min().map { genreWords[$0].0 }
    }

    /// Each genre word's place in ``genreWords``; an earlier genre wins.
    private static let genreRanks: [String: Int] = {
        var result: [String: Int] = [:]
        for (rank, entry) in genreWords.enumerated() { for word in entry.1 { result[word] = rank } }
        return result
    }()

    // MARK: Words

    /// The name's words as compared: compatibility-folded, upper case, split at
    /// anything but letters, digits and the marks station names use (`24/7`, `ESPN+`).
    fileprivate static func words(_ raw: String) -> Set<String> {
        let folded = LiveTVGuideMatcher.compatibilityFolded(raw).uppercased()
        return Set(folded.split { character in
            // ASCII is decided without a Unicode property lookup.
            if let ascii = character.asciiValue {
                return !((0x30...0x39).contains(ascii) || (0x41...0x5A).contains(ascii) || "/+&".utf8.contains(ascii))
            }
            return !(character.isLetter || character.isNumber)
        }.map(String.init))
    }
}

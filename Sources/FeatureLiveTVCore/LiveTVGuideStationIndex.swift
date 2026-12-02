import CoreModels
import Foundation

/// Finds the XMLTV station for a lineup row that has no usable guide id: the row's cleaned name and its country against the
/// stations' id stems and display names. One rule for every country; nothing here is specific to a place or a provider.
///
/// A station id such as `AMC.us`, `BBC2.uk` or `BBCAmerica.us@SD` is a station name followed by a region suffix. Its key is the
/// name folded to lower-case letters and digits (`amc`, `bbc2`, `bbcamerica`); the same fold is applied to the display names.
/// A row's key is its name with the country/language prefix, the feed descriptors and bracketed tags (`(R)`, `(CA)`) removed.
/// Everything the lookups need is built once per guide (`init`); a row costs a few dictionary reads.
///
/// Lookup order for a row whose country is known (the first rule that finds a station wins):
/// 1. the row's key, or an alias of it (`LiveTVGuideStationData.aliases`), among stations of the row's country (a station with no
///    region suffix serves any country; the shortest id wins, so `AMC.us` beats `AMC.us2`);
/// 2. the *loose* key (generic words such as `channel`, `network`, `tv`, the country's own name and `ici` dropped, camel-case
///    ids split into words: `TheWeatherNetwork` = `WEATHER NETWORK`), only when it names one station base in that country;
/// 3. a feed of another country the row's country shares (`LiveTVGuideStationData.sharedFeedCountries`), in that country's
///    order, when the station's country speaks the row's language (the tag `FR` in `CA FR:`, else the country's first language).
/// A key that is claimed by several different stations of one country is ambiguous and gives nothing: a wrong guide is
/// worse than none. A row whose country is unknown takes a key only when its stations are of one region.
public struct LiveTVGuideStationIndex: Sendable {
    struct Station: Sendable {
        let id: String
        /// The upper-case ISO country the id's suffix names (`uk` is `GB`); nil when the id has none.
        let country: String?
        /// The id's name folded (`AMC` for `AMC.us2`).
        let stemKey: String
    }

    struct Resolution: Equatable, Sendable {
        let id: String
        /// `.displayName` for the row's own country, `.foreignFeed` for a feed of a country that shares its feeds.
        let method: LiveTVGuideMatchMethod
    }

    private let exact: [String: [Station]]
    private let loose: [String: [Station]]

    init(guideChannels: [String: [String]]) {
        var exactTable: [String: [Station]] = [:]
        var looseTable: [String: [Station]] = [:]
        for (id, names) in guideChannels {
            let stem = Self.stem(of: id)
            let stemKey = Self.key(of: stem.name) ?? ""
            let station = Station(id: id, country: stem.country, stemKey: stemKey)
            var keys = Set<String>()
            var looseKeys = Set<String>()
            if !stemKey.isEmpty {
                keys.insert(stemKey)
                if let key = Self.looseKey(words: Self.camelWords(stem.name)) { looseKeys.insert(key) }
            }
            for name in names {
                if let key = Self.key(of: name) { keys.insert(key) }
                if let key = Self.looseKey(words: Self.words(of: name)) { looseKeys.insert(key) }
            }
            for key in keys { exactTable[key, default: []].append(station) }
            for key in looseKeys { looseTable[key, default: []].append(station) }
        }
        func order(_ stations: [Station]) -> [Station] { stations.sorted { ($0.id.count, $0.id) < ($1.id.count, $1.id) } }
        exact = exactTable.mapValues(order)
        loose = looseTable.mapValues(order)
    }

    var isEmpty: Bool { exact.isEmpty }

    /// The station id for a row, or nil when none matches or the match would cross countries.
    func resolve(name: String, country: String?, language: String? = nil) -> String? {
        resolution(name: name, country: country, language: language)?.id
    }

    func resolution(name: String, country: String?, language: String? = nil) -> Resolution? {
        guard !exact.isEmpty else { return nil }
        let row = Self.rowNames(name)
        let rowLanguage = row.language ?? language
        for text in row.texts {
            if let found = lookup(text, country: country, language: rowLanguage) { return found }
        }
        return nil
    }

    /// Whether any station of any country carries the row's name, exactly or loosely: false means the guide has nothing
    /// for the row (a provider gap), true means a matcher rule declined it.
    func hasAnyStation(named name: String) -> Bool {
        Self.rowNames(name).texts.contains { text in
            exact[text.exact] != nil || Self.aliasedKey(text.exact).flatMap { exact[$0] } != nil
                || text.loose.flatMap { loose[$0] } != nil
        }
    }

    private func lookup(_ text: RowText, country: String?, language: String?) -> Resolution? {
        let direct = exact[text.exact] ?? Self.aliasedKey(text.exact).flatMap { exact[$0] } ?? []
        guard let country else {
            guard !direct.isEmpty, Set(direct.map(\.country)).count == 1 else { return nil }
            return Resolution(id: direct[0].id, method: .displayName)
        }
        let near = text.loose.flatMap { loose[$0] } ?? []
        // A country's own stations decide first; two of them claiming the name is an ambiguity, not a reason to look abroad.
        for candidates in [direct, near] {
            switch Self.pick(candidates, country: country) {
            case .station(let station): return Resolution(id: station.id, method: .displayName)
            case .ambiguous: return nil
            case .none: continue
            }
        }
        guard let sharing = LiveTVGuideStationData.sharedFeedCountries[country] else { return nil }
        let wanted = language ?? LiveTVGuideStationData.countryLanguages[country]?.first
        for other in sharing {
            guard let wanted, LiveTVGuideStationData.countryLanguages[other]?.contains(wanted) == true else { continue }
            for candidates in [direct, near] {
                if case .station(let station) = Self.pick(candidates, country: other) {
                    return Resolution(id: station.id, method: .foreignFeed)
                }
            }
        }
        return nil
    }

    private enum Pick {
        case station(Station), ambiguous, none
    }

    /// The station of `country` (or one with no region) among `stations`; ambiguous when two different stations claim the key.
    private static func pick(_ stations: [Station], country: String) -> Pick {
        for region in [country, nil] as [String?] {
            let same = stations.filter { $0.country == region }
            guard !same.isEmpty else { continue }
            guard Set(same.map(\.stemKey)).count == 1 else { return .ambiguous }
            return .station(same[0])
        }
        return .none
    }

    private static func aliasedKey(_ key: String) -> String? { LiveTVGuideStationData.aliases[key] }

    // MARK: Names

    struct RowText {
        let exact: String
        let loose: String?
    }

    /// The texts to try for a row, whole name first; `NOW: ALIBI` has a provider package label before the colon.
    private static func rowNames(_ name: String) -> (texts: [RowText], language: String?) {
        let split = IPTVChannelName.split(colonPrefix(removingTagBrackets(name)))
        let cleaned = split.name
        var language: String?
        for tag in split.tags { if case let .language(code) = tag { language = code } }
        var sources = [cleaned]
        if let separator = cleaned.firstIndex(where: { $0 == ":" || $0 == "|" }) {
            sources.append(String(cleaned[cleaned.index(after: separator)...]))
        }
        var texts: [RowText] = []
        for source in sources {
            guard let exact = key(of: source) else { continue }
            let loose = looseKey(words: words(of: source))
            texts.append(RowText(exact: exact, loose: loose))
        }
        return (texts, language)
    }

    private static let dashPrefix = try? NSRegularExpression(pattern: #"^([A-Z]{2})(?:[ /-]([A-Z]{2}))?\s*[-\u2013\u2014]\s*(?=\S)"#)

    /// `CA - NAME` and `CA-EN- NAME` read as `CA: NAME` and `CA EN: NAME` (the split reads a colon or ` |` after the codes).
    static func colonPrefix(_ name: String) -> String {
        let range = NSRange(name.startIndex..., in: name)
        guard let match = dashPrefix?.firstMatch(in: name, range: range), let whole = Range(match.range, in: name),
              let first = Range(match.range(at: 1), in: name) else { return name }
        var codes = [String(name[first])]
        if let second = Range(match.range(at: 2), in: name) { codes.append(String(name[second])) }
        guard codes.allSatisfy({ LiveTVGuideStationData.bracketTags.contains($0) }) else { return name }
        return codes.joined(separator: " ") + ": " + name[whole.upperBound...]
    }

    /// `name` without bracketed tags that carry no part of the name: `(R)`, `(CA)`, `[FR]`, `(HD)`, `(BACKUP)`.
    static func removingTagBrackets(_ name: String) -> String {
        guard name.contains(where: { $0 == "(" || $0 == "[" }) else { return name }
        var result = ""
        var index = name.startIndex
        while index < name.endIndex {
            let character = name[index]
            if character == "(" || character == "[", let close = name[index...].firstIndex(where: { $0 == ")" || $0 == "]" }) {
                let inner = name[name.index(after: index)..<close].trimmingCharacters(in: .whitespaces).uppercased()
                if LiveTVGuideStationData.bracketTags.contains(inner) {
                    index = name.index(after: close)
                    continue
                }
            }
            result.append(character)
            index = name.index(after: index)
        }
        return result
    }

    /// Lower-case words of a name, diacritics folded and `&` read as `and`.
    static func words(of name: String) -> [String] {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// The words of a camel-case id: `CTVDrama` is `ctv drama`, `TheWeatherNetwork` is `the weather network`.
    static func camelWords(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        let characters = Array(text)
        for (offset, character) in characters.enumerated() {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { parts.append(current); current = "" }
                continue
            }
            if let previous = current.last {
                let lowerToUpper = previous.isLowercase && character.isUppercase
                let acronymEnd = previous.isUppercase && character.isUppercase
                    && offset + 1 < characters.count && characters[offset + 1].isLowercase
                if lowerToUpper || acronymEnd { parts.append(current); current = "" }
            }
            current.append(character)
        }
        if !current.isEmpty { parts.append(current) }
        return parts.flatMap { words(of: $0) }
    }

    /// The words without the generic ones (`channel`, `network`, `tv`…) and with the phrase rewrites applied, joined;
    /// nil when nothing is left.
    static func looseKey(words: [String]) -> String? {
        var rewritten: [String] = []
        var index = 0
        outer: while index < words.count {
            for (phrase, replacement) in LiveTVGuideStationData.phraseRewrites
            where index + phrase.count <= words.count && Array(words[index..<index + phrase.count]) == phrase {
                rewritten.append(contentsOf: replacement)
                index += phrase.count
                continue outer
            }
            rewritten.append(words[index])
            index += 1
        }
        let kept = rewritten.filter { !LiveTVGuideStationData.genericWords.contains($0) }
        let key = kept.joined()
        return key.isEmpty ? nil : key
    }

    /// The name without a trailing `.xx`, `.xx2` region suffix or `@SD` feed marker, and that region.
    private static func stem(of id: String) -> (name: String, country: String?) {
        var text = Substring(id.trimmingCharacters(in: .whitespacesAndNewlines))
        if let at = text.firstIndex(of: "@") { text = text[..<at] }
        guard let dot = text.lastIndex(of: "."), text.distance(from: dot, to: text.endIndex) >= 3 else { return (String(text), nil) }
        let suffix = text[text.index(after: dot)...]
        let letters = suffix.prefix { $0.isLetter }
        guard letters.count == 2, suffix.dropFirst(2).allSatisfy(\.isNumber) else { return (String(text), nil) }
        return (String(text[..<dot]), String(letters).uppercased() == "UK" ? "GB" : String(letters).uppercased())
    }

    /// Lower-case letters and digits of a name, diacritics and `&` folded; nil when nothing is left.
    static func key(of name: String) -> String? {
        var folded = String.UnicodeScalarView()
        for scalar in name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and").unicodeScalars
        where CharacterSet.alphanumerics.contains(scalar) {
            folded.append(scalar)
        }
        let key = String(folded)
        return key.isEmpty ? nil : key
    }
}

/// The matcher's tables, as data. Adding a provider's quirk is a row here and a test, never a branch in the matcher.
enum LiveTVGuideStationData {
    /// Bracketed text that is a tag, not part of a name (upper case).
    static let bracketTags: Set<String> = [
        "R", "HD", "FHD", "UHD", "SD", "4K", "8K", "HDR", "RAW", "BK", "VIP", "ALT", "BACKUP", "HEVC",
        "EN", "FR", "ES", "DE", "IT", "PT", "NL", "AR", "CA", "US", "UK", "GB", "AU", "NZ", "IE"
    ]

    /// Words that name a kind of thing or a place rather than the station (a loose key drops them).
    static let genericWords: Set<String> = ["the", "channel", "network", "tv", "television", "canal", "ici", "canada", "canadian"]

    /// Word runs read as another run before the generic words are dropped (`ICI RADIO-CANADA TELE X` is `ICI TELE X`).
    static let phraseRewrites: [(phrase: [String], replacement: [String])] = [
        (["radio", "canada"], []), (["radio", "tele"], ["tele"])
    ]

    /// A row key that reads as another station key: abbreviations the guide's own ids use (`GlobalBC` for Global Vancouver).
    static let aliases: [String: String] = [
        "globalvancouver": "globalbc", "ctvnewschannel": "ctvnc", "rds1": "rds", "icirdi": "rdinews"
    ]

    /// Countries whose rows may use another country's feed of the same station when it has none of its own, in order.
    static let sharedFeedCountries: [String: [String]] = ["CA": ["US"]]

    /// ISO 639-1 languages by ISO 3166 country, the country's first language first; for the countries above.
    static let countryLanguages: [String: [String]] = [
        "CA": ["EN", "FR"], "US": ["EN", "ES"], "GB": ["EN"], "IE": ["EN", "GA"], "AU": ["EN"], "NZ": ["EN"]
    ]
}

extension LiveTVGuideStationIndex {
    /// The country a row belongs to, read the way the lineup reads it: the provider's value, then the group, then the name prefix.
    static func country(of channel: LiveTVPrototypeChannel, classifier: inout LiveTVLineupClassifier) -> String? {
        if case .country(let code) = classifier.placement(of: channel) { return code }
        return nil
    }
}

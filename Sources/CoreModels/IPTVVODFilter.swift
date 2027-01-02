import CryptoKit
import Foundation

/// Per-profile, per-IPTV-account filter for VOD movies and TV shows.
/// Mirrors `LiveTVLineup`'s Countries / Regions / Without a Country / Adult model
/// so viewers can hide non-English or unwanted regional VOD catalogs from Libraries,
/// Search, and Home without affecting Live TV channels.
public struct IPTVVODFilter: Codable, Equatable, Hashable, Sendable {
    public var placeIDs: Set<String>
    public var includesEveryPlace: Bool
    public var removedGroupIDs: Set<String>
    public var includesAdult: Bool
    public var adultApproval: String?

    public init(
        placeIDs: Set<String> = [],
        includesEveryPlace: Bool = true,
        removedGroupIDs: Set<String> = [],
        includesAdult: Bool = true,
        adultApproval: String? = nil
    ) {
        self.placeIDs = placeIDs
        self.includesEveryPlace = includesEveryPlace
        self.removedGroupIDs = removedGroupIDs
        self.includesAdult = includesAdult
        self.adultApproval = adultApproval
    }

    public static let standard = IPTVVODFilter()

    public var isFiltering: Bool {
        !includesEveryPlace || !removedGroupIDs.isEmpty || !includesAdult
    }

    public func keepsPlace(_ id: String) -> Bool {
        includesEveryPlace || placeIDs.contains(id)
    }

    public func keeps(code: String) -> Bool {
        keepsPlace(code) || IPTVVODPlace.regionIDs(containing: code).contains(where: placeIDs.contains)
    }

    public func keepsGroup(_ id: String) -> Bool {
        !removedGroupIDs.contains(id)
    }

    public func keeps(_ placement: IPTVVODPlacement) -> Bool {
        switch placement {
        case .country(let code):
            keeps(code: code)
        case .region(let id):
            keepsPlace(id)
        case .group(let id):
            keepsGroup(id)
        case .adult:
            includesAdult
        }
    }

    /// Stable hash appended to `IPTVProvider.catalogListingFingerprint()` when filtering is active
    /// so `IdentityIndexModel` automatically re-indexes Search/Home when the filter changes.
    public var fingerprint: String {
        guard isFiltering else { return "" }
        let parts = [
            "vod-filter-v1",
            includesEveryPlace ? "all" : "places:" + placeIDs.sorted().joined(separator: ","),
            "removed:" + removedGroupIDs.sorted().joined(separator: "\u{1F}"),
            includesAdult ? "adult:1" : "adult:0"
        ].joined(separator: "|")
        return String(DigestHex.encode(SHA256.hash(data: Data(parts.utf8))).prefix(16))
    }

    /// Expanded set of country codes kept by `placeIDs` (including countries inside any selected region).
    public var allowedCountryCodes: Set<String> {
        var codes = Set(placeIDs.filter { !$0.hasPrefix("region.") })
        for region in IPTVVODPlace.regions where placeIDs.contains(region.id) {
            codes.formUnion(region.codes)
            if region.id == "region.asia" || region.id == "region.europe"
                || region.id == "region.caribbean" || region.id == "region.kurdistan" {
                for iso in IPTVVODPlace.isoCountryCodes where IPTVVODPlace.contains(iso, inRegion: region.id) {
                    codes.insert(iso)
                }
            }
        }
        return codes
    }

    /// Selected region IDs in `placeIDs`.
    public var allowedRegionIDs: Set<String> {
        Set(placeIDs.filter { $0.hasPrefix("region.") })
    }
}

public enum IPTVVODPlacement: Equatable, Hashable, Sendable {
    case country(String)
    case region(String)
    case group(String)
    case adult

    public var kindKey: String {
        switch self {
        case .country: "country"
        case .region: "region"
        case .group: "group"
        case .adult: "adult"
        }
    }

    public var placeID: String {
        switch self {
        case .country(let code): code
        case .region(let id): id
        case .group(let id): id
        case .adult: "adult"
        }
    }

    public init?(kindKey: String, placeID: String) {
        switch kindKey {
        case "country": self = .country(placeID)
        case "region": self = .region(placeID)
        case "group": self = .group(placeID)
        case "adult": self = .adult
        default: return nil
        }
    }
}

public enum IPTVVODPlace {
    public struct Region: Equatable, Sendable {
        public let id: String
        public let title: String
        public let codes: Set<String>
        public let prefixes: Set<String>
    }

    /// Special pseudo-code for IPTV VOD catalogs tagged explicitly as English (`EN - ...`, `ENG`, `ENGLISH`).
    public static let englishCode = "EN"

    public static let arabicRegion: Set<String> = [
        "SA", "AE", "EG", "IQ", "JO", "KW", "LB", "LY", "MA", "OM", "QA", "SY", "TN", "YE", "BH", "DZ", "SD", "PS"
    ]
    public static let africaRegion: Set<String> = [
        "ZA", "NG", "KE", "GH", "ET", "UG", "TZ", "SN", "CI", "CM", "DZ", "MA", "TN", "EG", "SO", "ZW", "ZM", "AO", "MZ", "CV", "RW"
    ]
    public static let latinAmericaRegion: Set<String> = [
        "MX", "AR", "BR", "CO", "CL", "PE", "VE", "EC", "UY", "PY", "BO", "CR", "PA", "DO", "GT", "HN", "SV", "NI", "CU"
    ]
    public static let balkansRegion: Set<String> = [
        "AL", "BA", "BG", "HR", "XK", "MK", "ME", "RS", "SI"
    ]

    public static let regions: [Region] = [
        Region(id: "region.africa", title: "Africa", codes: africaRegion, prefixes: ["AFR", "AF", "AFRICA"]),
        Region(id: "region.arabic", title: "Arabic", codes: arabicRegion, prefixes: ["ARAB", "AR", "ARABIC"]),
        Region(id: "region.latin-america", title: "Latin America", codes: latinAmericaRegion, prefixes: ["LATAM", "LAT", "LA", "LATINO"]),
        Region(id: "region.balkans", title: "Balkans", codes: balkansRegion, prefixes: ["EXYU", "EX-YU", "YU", "BALK", "BALKAN", "BALKANS"]),
        Region(id: "region.asia", title: "Asia", codes: [], prefixes: ["ASIA", "ASIAN"]),
        Region(id: "region.europe", title: "Europe", codes: [], prefixes: ["EU", "EUR", "EUROPE", "EUROPEAN"]),
        Region(id: "region.kurdistan", title: "Kurdistan", codes: [], prefixes: ["KU", "KURD", "KURDISH"]),
        Region(id: "region.caribbean", title: "Caribbean", codes: [], prefixes: ["CARIB", "CARIBBEAN", "CRB", "CR"])
    ]

    public static let isoCountryCodes: Set<String> = Set(
        Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
    )

    public static func regionIDs(containing code: String) -> [String] {
        regions.filter { contains(code, inRegion: $0.id) }.map(\.id)
    }

    public static func contains(_ country: String, inRegion id: String) -> Bool {
        if regions.first(where: { $0.id == id })?.codes.contains(country) == true { return true }
        guard isoCountryCodes.contains(country) else { return false }
        let place = Locale.Region(country)
        return switch id {
        case "region.asia": place.continent?.identifier == "142"
        case "region.europe": place.continent?.identifier == "150"
        case "region.caribbean": place.containingRegion?.identifier == "029"
        case "region.kurdistan": ["IQ", "IR", "SY", "TR"].contains(country)
        default: false
        }
    }

    public static func region(forPrefix prefix: String) -> Region? {
        regions.first { $0.prefixes.contains(prefix) }
    }

    public static func title(ofCode code: String, locale: Locale = Locale(identifier: "en_GB")) -> String {
        if code == englishCode { return "English" }
        switch code {
        case "US": return "United States"
        case "GB": return "United Kingdom"
        default: return locale.localizedString(forRegionCode: code) ?? code
        }
    }

    public static func shortTitle(ofCode code: String, locale: Locale = Locale(identifier: "en_GB")) -> String {
        switch code {
        case englishCode: "English"
        case "GB": "UK"
        case "US": "US"
        default: title(ofCode: code, locale: locale)
        }
    }
}

public struct IPTVVODInventory: Codable, Equatable, Sendable {
    public struct Group: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public var count: Int

        public init(id: String, title: String, count: Int) {
            self.id = id
            self.title = title
            self.count = count
        }
    }

    public var total: Int
    public var movieCount: Int
    public var seriesCount: Int
    public var codeCounts: [String: Int]
    public var regionCounts: [String: Int]
    public var groups: [Group]
    public var adultCount: Int

    public init(
        total: Int = 0,
        movieCount: Int = 0,
        seriesCount: Int = 0,
        codeCounts: [String: Int] = [:],
        regionCounts: [String: Int] = [:],
        groups: [Group] = [],
        adultCount: Int = 0
    ) {
        self.total = total
        self.movieCount = movieCount
        self.seriesCount = seriesCount
        self.codeCounts = codeCounts
        self.regionCounts = regionCounts
        self.groups = groups
        self.adultCount = adultCount
    }

    public static let empty = IPTVVODInventory()

    public func count(ofRegion region: IPTVVODPlace.Region) -> Int {
        codeCounts.reduce(0) { $0 + (IPTVVODPlace.contains($1.key, inRegion: region.id) ? $1.value : 0) }
            + (regionCounts[region.id] ?? 0)
    }

    public func keptCount(by filter: IPTVVODFilter) -> Int {
        codeCounts.reduce(0) { $0 + (filter.keeps(code: $1.key) ? $1.value : 0) }
            + regionCounts.reduce(0) { $0 + (filter.keepsPlace($1.key) ? $1.value : 0) }
            + groups.reduce(0) { $0 + (filter.keepsGroup($1.id) ? $1.count : 0) }
            + (filter.includesAdult ? adultCount : 0)
    }
}

/// Pure, deterministic classifier that maps an IPTV VOD movie or series onto a country,
/// language (`EN`), region, uncountry-tagged group, or adult bucket.
public enum IPTVVODClassifier {
    public static func classify(
        title: String,
        listingName: String? = nil,
        edition: String? = nil,
        tags: [String] = [],
        officialRating: String? = nil
    ) -> IPTVVODPlacement {
        if isExplicitAdultRating(officialRating) { return .adult }
        if tags.contains(where: isAdultText) { return .adult }
        if isAdultName(listingName ?? title) { return .adult }

        // 1. Category tags (e.g. "PT/BR - ANIMAÇÃO", "GR - ΠΑΙΔΙΚΑ", "EN - 4K MOVIES", "FR | FILMS")
        for tag in tags {
            if let placement = placementFromCategory(tag) { return placement }
        }
        // 2. Parsed edition (e.g. "PT", "GR", "FR", "EN", "US", "4K-FR")
        if let edition, let placement = placementFromEdition(edition) {
            return placement
        }
        // 3. Raw listing name prefix (e.g. "FR - Film (2024)", "EN | Movie")
        if let listingName, let placement = placementFromLeadingPrefix(listingName) {
            return placement
        }
        // 4. Fall back to the first category group ("Without a Country") so users can toggle groups individually.
        let group = tags.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .group(group)
    }

    // MARK: - Category / edition / prefix classification

    private static func placementFromCategory(_ raw: String) -> IPTVVODPlacement? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = trimmed.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).uppercased()

        // Leading delimited prefix before "-", "|", ":", "•", "—" (e.g. "PT/BR - ANIMAÇÃO", "GR - ΠΑΙΔΙΚΑ", "EN | 4K")
        if let placement = placementFromLeadingPrefix(folded) {
            return placement
        }

        // Check word tokens for explicit language/country keywords (e.g. "FRENCH MOVIES", "BOLLYWOOD 4K", "VOSTFR")
        let words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for word in words {
            if let placement = keywordPlacement(word) { return placement }
        }
        return nil
    }

    private static func placementFromEdition(_ raw: String) -> IPTVVODPlacement? {
        let folded = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).uppercased()
        guard !folded.isEmpty else { return nil }
        let tokens = folded.split(whereSeparator: { $0 == "-" || $0 == "/" || $0 == " " || $0 == "|" }).map(String.init)
        for token in tokens {
            if ignoredPrefixTokens.contains(token) || isQualityToken(token) { continue }
            if let placement = codeTokenPlacement(token) { return placement }
        }
        return nil
    }

    private static func placementFromLeadingPrefix(_ raw: String) -> IPTVVODPlacement? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = trimmed.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).uppercased()
        var text = folded[...]
        while let first = text.first, first == "|" || first == "[" || first == "(" || first == " " {
            text = text.dropFirst()
        }
        var sepIndex: Substring.Index?
        let limit = text.index(text.startIndex, offsetBy: min(24, text.count))
        var cursor = text.startIndex
        while cursor < limit {
            let ch = text[cursor]
            if ch == "|" || ch == ":" || ch == "•" || ch == "—" || ch == "–"
                || (ch == "-" && isDashSeparator(in: text, at: cursor)) {
                sepIndex = cursor
                break
            }
            cursor = text.index(after: cursor)
        }
        guard let sepIndex else {
            return nil
        }
        let prefixChunk = text[..<sepIndex]
            .trimmingCharacters(in: CharacterSet(charactersIn: " []()|"))
        guard !prefixChunk.isEmpty else { return nil }

        // Split compound prefixes like "PT/BR", "US/UK", "EN-4K", "4K FR", "VOD EN"
        let subtokens = prefixChunk.split(whereSeparator: {
            $0 == "/" || $0 == "-" || $0 == " " || $0 == "+" || $0 == "&" || $0 == "="
        }).map(String.init)
        guard !subtokens.isEmpty, subtokens.count <= 4 else { return nil }

        // Special-case "FR AFRICA" / "FR AFRIQUE" -> region.africa (matches LiveTVLineupPlace)
        if subtokens.first == "FR", subtokens.contains(where: { $0 == "AFRICA" || $0 == "AFRIQUE" }) {
            return .region("region.africa")
        }

        for token in subtokens {
            if ignoredPrefixTokens.contains(token) || isQualityToken(token) { continue }
            if let placement = codeTokenPlacement(token) { return placement }
        }
        return nil
    }

    private static func isDashSeparator(in text: Substring, at index: Substring.Index) -> Bool {
        let next = text.index(after: index)
        guard next < text.endIndex else { return false }
        if text[next].isWhitespace { return true }
        if index > text.startIndex, text[text.index(before: index)].isWhitespace { return true }
        return false
    }

    private static func codeTokenPlacement(_ token: String) -> IPTVVODPlacement? {
        if token == "EN" || token == "ENG" || token == "ENGLISH" {
            return .country(IPTVVODPlace.englishCode)
        }
        if let region = IPTVVODPlace.region(forPrefix: token) {
            return .region(region.id)
        }
        if let alias = codeAliases[token] {
            return .country(alias)
        }
        if let keyword = keywordPlacement(token) {
            return keyword
        }
        if !ignoredISOCodes.contains(token), IPTVVODPlace.isoCountryCodes.contains(token) {
            return .country(token)
        }
        return nil
    }

    private static func keywordPlacement(_ word: String) -> IPTVVODPlacement? {
        if let code = keywordCountry[word] { return .country(code) }
        if let regionID = keywordRegion[word] { return .region(regionID) }
        return nil
    }

    private static func isQualityToken(_ token: String) -> Bool {
        if qualityTokens.contains(token) { return true }
        if token.count == 2, let first = token.first, let last = token.last,
           (first == "4" || first == "8") && last.isLetter {
            return true
        }
        return false
    }

    private static func isExplicitAdultRating(_ rating: String?) -> Bool {
        guard let rating else { return false }
        let upper = rating.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return upper == "18+" || upper == "+18" || upper == "XXX" || upper == "NC-17"
    }

    private static func isAdultText(_ text: String) -> Bool {
        let tokens = text.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .uppercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "+" })
            .map(String.init)
        return isAdultTokens(tokens)
    }

    private static func isAdultName(_ name: String) -> Bool {
        var run = 0
        for byte in name.utf8 {
            if byte == 0x58 || byte == 0x78 { run += 1; if run == 3 { return true } } else { run = 0 }
        }
        return false
    }

    private static func isAdultTokens(_ words: [String]) -> Bool {
        words.indices.contains { index in
            let word = words[index]
            guard adultWords.contains(word) else { return false }
            guard word == "ADULT" else { return true }
            if index > 0, words[index - 1] == "YOUNG" { return false }
            return index + 1 == words.count || !harmlessAfterAdult.contains(words[index + 1])
        }
    }

    // MARK: - Lookup tables

    private static let qualityTokens: Set<String> = [
        "HD", "FHD", "UHD", "SD", "4K", "8K", "HDR", "HDR10", "DV", "HEVC", "H264", "H265", "3D", "CAM", "TS", "RIP", "WEB", "WEBDL", "BLURAY"
    ]

    private static let ignoredPrefixTokens: Set<String> = [
        "VOD", "MOVIES", "MOVIE", "FILMS", "FILM", "SERIES", "SHOWS", "TV", "ALL", "NEW", "TOP", "LATEST", "RECENT",
        "MULTI", "SUB", "SUBS", "DUB", "DUBBED", "KIDS", "ANIMATION", "ANIME", "ACTION", "COMEDY", "DRAMA", "HORROR",
        "NETFLIX", "DISNEY", "PRIME", "AMAZON", "APPLE", "HBO", "MAX", "HULU", "PARAMOUNT", "PEACOCK", "SHOWTIME", "STARZ",
        "VIP", "PREMIUM", "RAW", "BACKUP", "SRS", "NF", "MC", "SS", "TF", "SC", "TK"
    ]

    /// ISO 2-letter codes that collide with common non-country VOD tokens.
    private static let ignoredISOCodes: Set<String> = [
        "TV", "NF", "MC", "SS", "TF", "SC", "TK", "LA", "AR", "AF", "EU", "KU", "CR", "HD", "SD", "TS", "AM", "PM", "NO", "IN", "IS", "IT", "TO", "AT", "BY", "DO", "MY", "SO", "ME"
    ]

    /// Explicit 2/3-letter prefix aliases safe in delimited prefix position (including ISO codes excluded from bare collisions when unambiguously used as prefixes).
    private static let codeAliases: [String: String] = [
        "UK": "GB", "USA": "US", "GBR": "GB", "CAN": "CA", "AUS": "AU",
        "FRA": "FR", "FRE": "FR", "DEU": "DE", "GER": "DE",
        "ESP": "ES", "SPA": "ES", "ITA": "IT", "IT": "IT",
        "POR": "PT", "PRT": "PT", "BRA": "BR", "PT": "PT", "BR": "BR",
        "GRE": "GR", "GRC": "GR", "ELL": "GR", "GR": "GR",
        "TUR": "TR", "NLD": "NL", "DUT": "NL", "POL": "PL",
        "RUS": "RU", "SWE": "SE", "NOR": "NO", "NO": "NO",
        "DAN": "DK", "DNK": "DK", "FIN": "FI", "FL": "FI",
        "IND": "IN", "IN": "IN", "PAK": "PK", "BAN": "BD", "SRI": "LK",
        "IRN": "IR", "PER": "IR", "FA": "IR", "FAR": "IR",
        "JPN": "JP", "JAP": "JP", "KOR": "KR", "CHN": "CN", "ZH": "CN",
        "VNM": "VN", "THA": "TH", "IDN": "ID", "PHL": "PH",
        "ISR": "IL", "HEB": "IL", "ROM": "RO", "ROU": "RO", "HUN": "HU",
        "CZE": "CZ", "SVK": "SK", "UKR": "UA", "BUL": "BG", "BU": "BG",
        "ALB": "AL", "SRB": "RS", "SR": "RS", "CRO": "HR", "BOS": "BA", "BH": "BA",
        "MEX": "MX", "ARG": "AR", "COL": "CO", "CHL": "CL", "PR": "PE",
        "IRL": "IE", "AUT": "AT", "AT": "AT", "CHE": "CH", "BEL": "BE",
        "ISL": "IS", "IS": "IS", "MYS": "MY", "MY": "MY", "SGP": "SG",
        "NIG": "NG", "GHA": "GH", "ETH": "ET", "KEN": "KE", "KN": "KE",
        "ARM": "AM", "GEO": "GE", "AZE": "AZ", "KAZ": "KZ", "UZB": "UZ",
        "QC": "CA"
    ]

    private static let keywordCountry: [String: String] = [
        "ENGLISH": IPTVVODPlace.englishCode,
        "FRENCH": "FR", "FRANCAIS": "FR", "FRANCAISE": "FR", "VOSTFR": "FR", "TRUEFRENCH": "FR", "VFF": "FR", "VFQ": "CA",
        "QUEBEC": "CA", "QUEBECOIS": "CA",
        "PORTUGUESE": "PT", "PORTUGUES": "PT", "PORTUGAL": "PT", "BRAZIL": "BR", "BRASIL": "BR", "BRAZILIAN": "BR",
        "SPANISH": "ES", "ESPANOL": "ES", "CASTELLANO": "ES", "SPAIN": "ES",
        "GERMAN": "DE", "DEUTSCH": "DE", "GERMANY": "DE",
        "ITALIAN": "IT", "ITALIANO": "IT", "ITALY": "IT",
        "GREEK": "GR", "GREECE": "GR", "ELLINIKA": "GR",
        "TURKISH": "TR", "TURKEY": "TR", "TURKIYE": "TR",
        "DUTCH": "NL", "NEDERLANDS": "NL", "NETHERLANDS": "NL", "HOLLAND": "NL",
        "POLISH": "PL", "POLSKA": "PL", "POLAND": "PL",
        "RUSSIAN": "RU", "RUSSIA": "RU",
        "SWEDISH": "SE", "SVENSKA": "SE", "SWEDEN": "SE",
        "NORWEGIAN": "NO", "NORSK": "NO", "NORWAY": "NO",
        "DANISH": "DK", "DANSK": "DK", "DENMARK": "DK",
        "FINNISH": "FI", "SUOMI": "FI", "FINLAND": "FI",
        "PERSIAN": "IR", "FARSI": "IR", "IRANIAN": "IR", "IRAN": "IR",
        "HINDI": "IN", "BOLLYWOOD": "IN", "TAMIL": "IN", "TELUGU": "IN", "PUNJABI": "IN", "MALAYALAM": "IN", "INDIAN": "IN", "INDIA": "IN",
        "PAKISTANI": "PK", "URDU": "PK",
        "KOREAN": "KR", "KOREA": "KR",
        "JAPANESE": "JP", "JAPAN": "JP",
        "CHINESE": "CN", "MANDARIN": "CN", "CANTONESE": "CN", "CHINA": "CN",
        "VIETNAMESE": "VN", "VIETNAM": "VN",
        "THAI": "TH", "THAILAND": "TH",
        "INDONESIAN": "ID", "INDONESIA": "ID",
        "TAGALOG": "PH", "FILIPINO": "PH", "PINOY": "PH", "PHILIPPINES": "PH",
        "HEBREW": "IL", "ISRAEL": "IL", "ISRAELI": "IL",
        "ROMANIAN": "RO", "ROMANIA": "RO",
        "HUNGARIAN": "HU", "HUNGARY": "HU",
        "CZECH": "CZ", "CZECHIA": "CZ",
        "UKRAINIAN": "UA", "UKRAINE": "UA",
        "BULGARIAN": "BG", "BULGARIA": "BG",
        "ALBANIAN": "AL", "SHQIP": "AL", "ALBANIA": "AL",
        "SERBIAN": "RS", "CROATIAN": "HR", "BOSNIAN": "BA",
        "MEXICAN": "MX", "MEXICO": "MX",
        "BRITISH": "GB", "ENGLAND": "GB",
        "AMERICAN": "US"
    ]

    private static let keywordRegion: [String: String] = [
        "ARABIC": "region.arabic", "ARAB": "region.arabic",
        "LATINO": "region.latin-america", "LATAM": "region.latin-america",
        "AFRICA": "region.africa", "AFRICAN": "region.africa", "AFRIQUE": "region.africa",
        "BALKAN": "region.balkans", "BALKANS": "region.balkans", "EXYU": "region.balkans",
        "KURDISH": "region.kurdistan", "KURDISTAN": "region.kurdistan",
        "CARIBBEAN": "region.caribbean",
        "ASIAN": "region.asia"
    ]

    private static let adultWords: Set<String> = [
        "XXX", "18+", "+18", "PORN", "PORNO", "HENTAI", "EROTIC", "EROTICA", "EROTIK", "EROTIQUE", "EROTICO", "EROTICOS",
        "ADULT", "ADULTS", "ADULTE", "ADULTES", "ADULTO", "ADULTOS", "ADULTI", "ERWACHSENE", "VOLWASSENEN", "DOROSLYCH", "YETISKIN",
        "ВЗРОСЛЫЕ", "ВЗРОСЛЫХ", "للكبار"
    ]

    private static let harmlessAfterAdult: Set<String> = [
        "SWIM", "CONTEMPORARY", "HITS", "EDUCATION", "LEARNING"
    ]
}

// MARK: - Persistence

public protocol IPTVVODFilterStoring: Sendable {
    func loadFilter() -> IPTVVODFilter
    func loadInventory() -> IPTVVODInventory
    func save(filter: IPTVVODFilter) throws
    func save(inventory: IPTVVODInventory) throws
}

public enum IPTVVODFilterStoreError: Error, Equatable, Sendable {
    case encodingFailed
}

public final class IPTVVODFilterStore: IPTVVODFilterStoring, @unchecked Sendable {
    public static let didSave = Notification.Name("com.plozz.iptv.vodFilter.didSave")
    public static let accountIDKey = "accountID"
    public static let namespaceKey = "namespace"

    private let defaults: UserDefaults
    private let accountID: String
    private let namespace: String?
    private let filterKey: String
    private let inventoryKey: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, accountID: String, namespace: String? = nil) {
        self.defaults = defaults
        self.accountID = accountID
        self.namespace = namespace
        let base = "com.plozz.iptv.vodFilter.\(accountID)"
        self.filterKey = SettingsKey.scoped(base, namespace: namespace)
        self.inventoryKey = SettingsKey.scoped(base + ".inventory", namespace: namespace)
    }

    public static func purge(accountID: String, namespace: String?, defaults: UserDefaults = .standard) {
        let base = "com.plozz.iptv.vodFilter.\(accountID)"
        defaults.removeObject(forKey: SettingsKey.scoped(base, namespace: namespace))
        defaults.removeObject(forKey: SettingsKey.scoped(base + ".inventory", namespace: namespace))
    }

    public func loadFilter() -> IPTVVODFilter {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: filterKey),
              let decoded = try? JSONDecoder().decode(IPTVVODFilter.self, from: data) else {
            return .standard
        }
        return decoded
    }

    public func loadInventory() -> IPTVVODInventory {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: inventoryKey),
              let decoded = try? JSONDecoder().decode(IPTVVODInventory.self, from: data) else {
            return .empty
        }
        return decoded
    }

    public func save(filter: IPTVVODFilter) throws {
        guard let data = try? JSONEncoder().encode(filter) else {
            throw IPTVVODFilterStoreError.encodingFailed
        }
        lock.lock()
        defer { lock.unlock() }
        defaults.set(data, forKey: filterKey)
        let accountID = self.accountID
        let namespace = self.namespace ?? ""
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: Self.didSave,
                object: nil,
                userInfo: [Self.accountIDKey: accountID, Self.namespaceKey: namespace]
            )
        }
    }

    public func save(inventory: IPTVVODInventory) throws {
        guard let data = try? JSONEncoder().encode(inventory) else {
            throw IPTVVODFilterStoreError.encodingFailed
        }
        lock.lock()
        defer { lock.unlock() }
        defaults.set(data, forKey: inventoryKey)
    }
}

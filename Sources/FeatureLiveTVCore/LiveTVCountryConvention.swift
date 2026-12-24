import CoreModels
import Foundation

/// Where one playlist writes a channel's country, learned from the whole list.
///
/// A single row cannot say whether `CA` is Canada or California, or whether `US` ends a title (`THIS IS US`). A list can: each
/// place a label can stand (`Position`) is trusted only when enough rows use it and independent evidence (the group's country,
/// `tvg-country`, the guide id's suffix) agrees. No provider, separator or package is named here.
///
/// The result is one form for every layout: the name without its label, and the ISO country beside it.
struct LiveTVCountryConvention {
    enum Position: Hashable, CaseIterable {
        case leadingBracket, leadingSeparated, leadingBare
        case trailingBracket, trailingSeparated, trailingBare
    }

    struct Row {
        var name: String
        var groups: [String]
        var country: String?
        var guideID: String?
    }

    struct Reading: Equatable {
        var name: String
        var country: String
    }

    private struct Candidate {
        var position: Position
        var token: String
        var country: String
        var name: String
    }

    private struct Tally {
        var rows = 0
        var agreeing = 0
        var disagreeing = 0
        var stateCodes = 0
        var otherStateCodes = 0
    }

    private static let minimumRows = 8
    private static let minimumShare = 0.25
    private static let minimumAgreement = 0.7

    private(set) var learned: Set<Position> = []
    private var countriesByGroup: [String: Set<String>] = [:]
    private var qualityWords: [String: Bool] = [:]

    init(rows: some Sequence<Row>) {
        var tallies: [Position: Tally] = [:]
        var total = 0
        for row in rows {
            total += 1
            let evidence = evidence(for: row)
            for candidate in candidates(in: row.name) {
                var tally = tallies[candidate.position, default: Tally()]
                tally.rows += 1
                if Self.stateCodes.contains(candidate.token) { tally.stateCodes += 1 }
                if !evidence.isEmpty {
                    if evidence.contains(candidate.country) { tally.agreeing += 1 } else { tally.disagreeing += 1 }
                }
                tallies[candidate.position] = tally
            }
            // `DALLAS TX`: a state that is no country shows what the list's endings are.
            if let ending = lastWord(of: row.name), Self.stateCodes.contains(ending), Self.country(of: ending) == nil {
                tallies[.trailingBare, default: Tally()].otherStateCodes += 1
                tallies[.trailingBracket, default: Tally()].otherStateCodes += 1
            }
        }
        for (position, tally) in tallies where tally.rows >= Self.minimumRows {
            let judged = tally.agreeing + tally.disagreeing
            let agrees = judged >= Self.minimumRows
                && Double(tally.agreeing) >= Double(judged) * Self.minimumAgreement
            let contradicted = judged >= Self.minimumRows && !agrees
            let common = Double(tally.rows) >= Double(total) * Self.minimumShare
            let namesStates = tally.otherStateCodes * 4 >= max(tally.stateCodes, 1) && tally.stateCodes * 2 > tally.rows
            if agrees || (common && !contradicted && !namesStates) { learned.insert(position) }
        }
    }

    /// The row's name without its country label, and that country; `nil` when nothing supports reading one.
    mutating func read(_ row: Row) -> Reading? {
        let listed = listedCountries(for: row)
        let evidence = listed.isEmpty ? evidence(for: row) : listed
        var fallback: Reading?
        for candidate in candidates(in: row.name) {
            let supported = evidence.contains(candidate.country)
            // `CBS ATLANTA GA` in a US group is Georgia, whatever the list does elsewhere.
            if Self.stateCodes.contains(candidate.token), !listed.isEmpty, !supported { continue }
            if learned.contains(candidate.position) { return Reading(name: candidate.name, country: candidate.country) }
            if supported, candidate.position != .leadingBare, candidate.position != .trailingBare, fallback == nil {
                fallback = Reading(name: candidate.name, country: candidate.country)
            }
        }
        if let fallback { return fallback }
        // The title alone says it (`Live: Norway`). Prefixed groups are read where they always were.
        guard row.country?.isEmpty != false, listed.count == 1, let country = listed.first,
              !row.groups.contains(where: Self.opensWithUnderstoodPrefix) else { return nil }
        return Reading(name: row.name, country: country)
    }

    // MARK: Evidence

    private mutating func evidence(for row: Row) -> Set<String> {
        let listed = listedCountries(for: row)
        guard listed.isEmpty, let suffix = Self.guideCountry(row.guideID) else { return listed }
        return [suffix]
    }

    /// The countries the provider states or groups the row under. A guide id's suffix is weaker: lists reuse one id across countries.
    private mutating func listedCountries(for row: Row) -> Set<String> {
        if let stated = row.country, !stated.isEmpty {
            let codes = LiveTVPrototypeChannel.metadataValues(stated).compactMap { Self.country(of: $0.uppercased()) }
            if !codes.isEmpty { return Set(codes) }
        }
        var found: Set<String> = []
        for group in row.groups {
            if let known = countriesByGroup[group] { found.formUnion(known); continue }
            let named = Self.countriesNamed(in: group)
            countriesByGroup[group] = named
            found.formUnion(named)
        }
        return found
    }

    /// Every country a group title names: `Live: USA & Canada` is both, `UK| SPORTS` is one, `African Countries` none.
    static func countriesNamed(in group: String) -> Set<String> {
        var found: Set<String> = []
        let segments = spellingFlags(IPTVChannelName.foldingSuperscripts(group)).split {
            !$0.isLetter && !$0.isNumber && !$0.isWhitespace && $0 != "+"
        }
        for segment in segments {
            let words = segment.split(whereSeparator: \.isWhitespace).map(String.init)
            // A code counts when labels fill the segment (`UK`, `ENGLISH US`); in a phrase only a spelled-out country does.
            if segment == Substring(segment.uppercased()), !LiveTVLineupPlace.packagePrefixes.contains(words.first ?? ""),
               let code = LiveTVChannelLabelParser.place(in: String(segment))?.country ?? country(of: words.first ?? ""),
               words.count == 1 || LiveTVChannelLabelParser.place(in: String(segment)) != nil {
                found.insert(code)
                continue
            }
            var index = 0
            let folded = words.map(fold)
            while index < folded.count {
                var length = min(3, folded.count - index)
                while length > 0 {
                    let phrase = folded[index..<(index + length)].joined(separator: " ")
                    if phrase.count > 2 || phrase == "UK", !isPartOfAnotherPlace(phrase, before: index > 0 ? folded[index - 1] : nil),
                       let code = phrase == "CZECH" ? "CZ" : LiveTVLineupPlace.countryByName[phrase] {
                        found.insert(code)
                        break
                    }
                    length -= 1
                }
                index += max(length, 1)
            }
        }
        return found
    }

    /// `NEW MEXICO`, `NEW JERSEY`, `LATIN AMERICA` and the state of Georgia are not the country their last word names.
    private static func isPartOfAnotherPlace(_ phrase: String, before: String?) -> Bool {
        phrase == "GEORGIA" || phrase == "AMERICA" && before != nil || before == "NEW"
    }

    /// The region a group title spells out, when it names no country: `African Countries`, `ex-Yu`.
    static func regionNamed(in group: String) -> String? {
        let words = fold(IPTVChannelName.foldingSuperscripts(group)).split { !$0.isLetter }.map(String.init)
        for (index, word) in words.enumerated() {
            let next = index + 1 < words.count ? words[index + 1] : ""
            switch word {
            case "AFRICA", "AFRICAN", "AFRIQUE": return "region.africa"
            case "ARAB", "ARABIC", "ARABIA": return "region.arabic"
            case "LATIN" where next == "AMERICA", "LATINO", "LATAM": return "region.latin-america"
            case "BALKAN", "BALKANS", "EXYU", "YUGOSLAVIA": return "region.balkans"
            case "EX" where next == "YU": return "region.balkans"
            case "ASIA", "ASIAN": return "region.asia"
            case "KURDISTAN", "KURDISH": return "region.kurdistan"
            case "CARIBBEAN": return "region.caribbean"
            default: continue
            }
        }
        return nil
    }

    /// `BBCOne.uk` and `BBCOne.uk@SD`: the country a guide id ends in.
    static func guideCountry(_ guideID: String?) -> String? {
        guard let id = guideID?.split(separator: "@").first, let dot = id.lastIndex(of: ".") else { return nil }
        let suffix = id[id.index(after: dot)...]
        guard suffix.count == 2 else { return nil }
        return country(of: suffix.uppercased())
    }

    // MARK: Candidates

    private static let closers: [Character: Character] = ["[": "]", "(": ")", "{": "}", "<": ">", "«": "»", "【": "】", "┃": "┃", "|": "|"]
    private static let nameMarks: Set<Character> = ["&", "+", "'", "’", "`", ".", ",", "!", "?", "/", "#", "%", "@", "°", "*", "_"]

    private static func isSeparator(_ character: Character) -> Bool {
        !character.isLetter && !character.isNumber && !character.isWhitespace && !nameMarks.contains(character)
            && !"[](){}<>«»【】".contains(character)
    }

    private mutating func candidates(in raw: String) -> [Candidate] {
        let text = Self.spellingFlags(raw).trimmingCharacters(in: .whitespaces)
        // `UK: ITV 3` is the form every later stage reads already, whatever else the name ends in.
        if Self.opensWithUnderstoodPrefix(text) { return [] }
        var found: [Candidate] = []
        if let (position, token, rest) = Self.leading(text), let country = Self.country(of: token), Self.isName(rest) {
            found.append(Candidate(position: position, token: token, country: country, name: rest))
        }
        // `ITV 3 UK HD` and `ITV 3 HD UK` say the same, so quality words are set aside while the end is read.
        let (body, quality) = settingAsideQuality(text)
        if let (position, token, rest) = Self.trailing(body), let country = Self.country(of: token), Self.isName(rest) {
            let name = quality.isEmpty ? rest : rest + " " + quality
            found.append(Candidate(position: position, token: token, country: country, name: name))
        }
        return found
    }

    private static func opensWithUnderstoodPrefix(_ text: String) -> Bool {
        guard let end = text.prefix(14).firstIndex(where: { $0 == ":" || $0 == "|" }), end != text.startIndex else { return false }
        return text[..<end].split(separator: " ").first.map { isUnderstood(String($0)) } == true
    }

    private static func isUnderstood(_ token: String) -> Bool {
        let token = token.uppercased()
        return token.count == 2 && (token == "UK" || LiveTVLineupPlace.isISOCountry(token))
            || LiveTVLineupPlace.countryPrefixAliases[token] != nil || LiveTVLineupPlace.region(forPrefix: token) != nil
    }

    private static func leading(_ text: String) -> (Position, String, String)? {
        guard let first = text.first else { return nil }
        if let closer = closers[first] {
            let inner = text.dropFirst()
            guard let end = inner.prefix(20).firstIndex(of: closer) else { return nil }
            return (.leadingBracket, label(inner[..<end]), trimmed(inner[inner.index(after: end)...]))
        }
        if let mark = text.prefix(20).firstIndex(where: isSeparator) {
            let token = label(text[..<mark])
            // A hyphen inside a word (`M-Net`) separates nothing.
            let hyphen = text[mark] == "-" || text[mark] == "–"
            if !hyphen || text[..<mark].last?.isWhitespace == true {
                return (.leadingSeparated, token, trimmed(text[text.index(after: mark)...]))
            }
        }
        guard let space = text.firstIndex(where: \.isWhitespace) else { return nil }
        let word = String(text[..<space])
        guard isCode(word) else { return nil }
        return (.leadingBare, word, trimmed(text[space...]))
    }

    private static func trailing(_ text: String) -> (Position, String, String)? {
        guard let last = text.last else { return nil }
        if let opener = closers.first(where: { $0.value == last })?.key {
            let inner = text.dropLast()
            guard let start = inner.lastIndex(of: opener) else { return nil }
            return (.trailingBracket, label(inner[inner.index(after: start)...]), trimmed(inner[..<start]))
        }
        guard let space = text.lastIndex(where: { $0.isWhitespace || isSeparator($0) && $0 != "-" }) else { return nil }
        let word = String(text[text.index(after: space)...])
        let before = trimmedEnd(text[...space])
        // What follows a colon is the title (`BRAND: USA`), never its label.
        if before.last == ":" { return nil }
        if before.last.map(isSeparator) == true { return (.trailingSeparated, word, trimmed(before)) }
        guard isCode(word) else { return nil }
        return (.trailingBare, word, trimmed(text[..<space]))
    }

    private mutating func settingAsideQuality(_ text: String) -> (body: String, quality: String) {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var quality: [String] = []
        while words.count > 1, let last = words.last, isQuality(last) {
            quality.insert(last, at: 0)
            words.removeLast()
        }
        return (words.joined(separator: " "), quality.joined(separator: " "))
    }

    private mutating func isQuality(_ word: String) -> Bool {
        guard word.utf8.count <= 24 else { return false }
        if let known = qualityWords[word] { return known }
        let value = IPTVChannelName.split("X " + word).name == "X"
        qualityWords[word] = value
        return value
    }

    private mutating func lastWord(of name: String) -> String? {
        settingAsideQuality(name).body.split { !$0.isLetter && !$0.isNumber }.last.map(String.init)
    }

    private static func trimmed(_ text: Substring) -> String {
        let start = text.drop { $0.isWhitespace || isSeparator($0) }
        return String(trimmedMarks(start))
    }

    private static func trimmedMarks(_ text: Substring) -> Substring {
        var text = text
        while let last = text.last, last.isWhitespace || isSeparator(last) { text.removeLast() }
        return text
    }

    private static func trimmedEnd(_ text: Substring) -> Substring {
        var text = text
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }

    private static func label(_ text: Substring) -> String { text.trimmingCharacters(in: .whitespaces) }

    private static func isName(_ text: String) -> Bool {
        text.count(where: { !$0.isWhitespace }) >= 2 && text.contains(where: \.isLetter)
    }

    // MARK: Countries

    /// US states and Canadian provinces: a two-letter ending that may be one of these needs evidence before it is a country.
    static let stateCodes: Set<String> = [
        "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA", "ME", "MD",
        "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA", "RI", "SC",
        "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY", "DC", "ON", "QC", "BC", "AB", "MB", "SK", "NS", "NB", "NL", "PE"
    ]

    private static func isCode(_ word: String) -> Bool {
        (2...3).contains(word.utf8.count) && word.utf8.allSatisfy { $0 >= 0x41 && $0 <= 0x5A }
    }

    /// An ISO alpha-2 or alpha-3 code, `UK`, or a country's English name. Codes must be capitals: `Us` and `it` are words.
    static func country(of token: String) -> String? {
        if isCode(token) {
            if token == "UK" { return "GB" }
            if token.utf8.count == 2 { return LiveTVLineupPlace.isISOCountry(token) && token != "TV" ? token : nil }
            return countryByAlpha3[token] ?? LiveTVLineupPlace.countryByName[token]
        }
        guard token.count > 3 else { return nil }
        return LiveTVLineupPlace.countryByName[fold(token)]
    }

    /// The alpha-3 codes playlists write.
    private static let countryByAlpha3: [String: String] = Dictionary(uniqueKeysWithValues: [
        "GB": "GBR", "US": "USA", "CA": "CAN", "DE": "DEU", "FR": "FRA", "ES": "ESP", "IT": "ITA", "PT": "PRT", "NL": "NLD",
        "BE": "BEL", "CH": "CHE", "AT": "AUT", "SE": "SWE", "NO": "NOR", "DK": "DNK", "FI": "FIN", "PL": "POL", "CZ": "CZE",
        "SK": "SVK", "HU": "HUN", "RO": "ROU", "BG": "BGR", "GR": "GRC", "TR": "TUR", "RU": "RUS", "UA": "UKR", "RS": "SRB",
        "HR": "HRV", "SI": "SVN", "BA": "BIH", "AL": "ALB", "MK": "MKD", "IE": "IRL", "AU": "AUS", "NZ": "NZL", "BR": "BRA",
        "MX": "MEX", "AR": "ARG", "CO": "COL", "CL": "CHL", "PE": "PER", "IN": "IND", "PK": "PAK", "BD": "BGD", "TH": "THA",
        "JP": "JPN", "KR": "KOR", "CN": "CHN", "ZA": "ZAF", "NG": "NGA", "EG": "EGY", "MA": "MAR", "IL": "ISR", "SA": "SAU",
        "AE": "ARE", "QA": "QAT", "IR": "IRN", "IQ": "IRQ", "LB": "LBN"
    ].map { ($0.value, $0.key) })

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive], locale: nil).uppercased()
    }

    /// `🇬🇧 ITV` reads as `[GB] ITV`.
    private static func spellingFlags(_ text: String) -> String {
        let base: UInt32 = 0x1F1E6
        guard text.unicodeScalars.contains(where: { (base...(base + 25)).contains($0.value) }) else { return text }
        return text.map { character -> String in
            let letters = character.unicodeScalars.compactMap { scalar in
                (base...(base + 25)).contains(scalar.value) ? Unicode.Scalar(scalar.value - base + 65) : nil
            }
            return letters.count == 2 ? "[" + String(String.UnicodeScalarView(letters)) + "] " : String(character)
        }.joined()
    }
}

/// A playlist row or a server's row, as the convention reads and rewrites it.
protocol LiveTVCountryLabelled {
    var countryRow: LiveTVCountryConvention.Row { get }
    func labelled(_ reading: LiveTVCountryConvention.Reading) -> Self
    func droppingGuideID() -> Self
}

extension LiveTVCountryConvention {
    /// `rows` with each country label moved from the name to the country field, and guide ids the list uses as filler dropped
    /// (`LiveTVGuideIDTrust`). Channel ids and groups are untouched.
    static func normalizing<Labelled: LiveTVCountryLabelled>(_ rows: [Labelled]) -> [Labelled] {
        let trust = LiveTVGuideIDTrust(rows: rows.lazy.map(\.countryRow))
        let rows = rows.map { trust.isFiller($0.countryRow) ? $0.droppingGuideID() : $0 }
        // A section title (`▬ Norway [NO] ▬`) keeps the drawing it is recognised by.
        let isTitle = { (row: Row) in
            row.groups.contains { IPTVChannelName.isSectionMarker(name: row.name, groupTitle: $0) }
        }
        var convention = LiveTVCountryConvention(rows: rows.lazy.map(\.countryRow).filter { !isTitle($0) })
        return rows.map { row in
            let value = row.countryRow
            return isTitle(value) ? row : convention.read(value).map(row.labelled) ?? row
        }
    }
}

extension LiveTVPrototypeChannel: LiveTVCountryLabelled {
    var countryRow: LiveTVCountryConvention.Row {
        .init(name: name, groups: groups ?? [], country: country, guideID: guideID)
    }
}

extension ServerLiveTVChannel: LiveTVCountryLabelled {
    var countryRow: LiveTVCountryConvention.Row {
        .init(name: name, groups: groups, country: guideCountry, guideID: guideID)
    }

    func labelled(_ reading: LiveTVCountryConvention.Reading) -> Self {
        Self(
            id: id, name: reading.name, number: number, imageURL: imageURL, isRadio: isRadio, groups: groups,
            currentProgramme: currentProgramme, replayAvailability: replayAvailability, guideID: guideID,
            guideName: guideName, guideCountry: reading.country, guideLogoURL: guideLogoURL
        )
    }

    func droppingGuideID() -> Self {
        Self(
            id: id, name: name, number: number, imageURL: imageURL, isRadio: isRadio, groups: groups,
            currentProgramme: currentProgramme, replayAvailability: replayAvailability,
            guideName: guideName, guideCountry: guideCountry, guideLogoURL: guideLogoURL
        )
    }
}

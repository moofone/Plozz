import CoreModels
import Foundation
import os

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

    struct Row: Sendable {
        var name: String
        var groups: [String]
        var country: String?
        var guideID: String?
    }

    struct Reading: Equatable, Sendable {
        var name: String
        var country: String
    }

    private struct Candidate: Sendable {
        var position: Position
        var token: String
        var country: String
        var name: String
    }

    /// All a row says by itself, before the list decides what to trust.
    private struct Facts: Sendable {
        var isTitle = false
        var candidates: [Candidate] = []
        var listed: Set<String> = []
        var evidence: Set<String> = []
        /// `DALLAS TX`: ends in a state that is no country.
        var endsInState = false
        /// Whether the group title alone may name the country; prefixed groups are read where they always were.
        var groupMayDecide = false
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

    private var learned: Set<Position> = []

    private init(_ facts: [Facts]) {
        var tallies: [Position: Tally] = [:]
        var total = 0
        for row in facts where !row.isTitle {
            total += 1
            for candidate in row.candidates {
                var tally = tallies[candidate.position, default: Tally()]
                tally.rows += 1
                if Self.stateCodes.contains(candidate.token) { tally.stateCodes += 1 }
                if !row.evidence.isEmpty {
                    if row.evidence.contains(candidate.country) { tally.agreeing += 1 } else { tally.disagreeing += 1 }
                }
                tallies[candidate.position] = tally
            }
            if row.endsInState {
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
    private func reading(of name: String, _ facts: Facts) -> Reading? {
        guard !facts.isTitle else { return nil }
        var fallback: Reading?
        for candidate in facts.candidates {
            let supported = facts.evidence.contains(candidate.country)
            // `CBS ATLANTA GA` in a US group is Georgia, whatever the list does elsewhere.
            if Self.stateCodes.contains(candidate.token), !facts.listed.isEmpty, !supported { continue }
            if learned.contains(candidate.position) { return Reading(name: candidate.name, country: candidate.country) }
            if supported, candidate.position != .leadingBare, candidate.position != .trailingBare, fallback == nil {
                fallback = Reading(name: candidate.name, country: candidate.country)
            }
        }
        if let fallback { return fallback }
        // The title alone says it (`Live: Norway`).
        guard facts.groupMayDecide, let country = facts.listed.first else { return nil }
        return Reading(name: name, country: country)
    }

    /// What each row says, in input order. Rows are independent, so a long list is read in chunks side by side.
    private static func facts(of rows: [Row]) -> [Facts] {
        let workers = min(8, ProcessInfo.processInfo.activeProcessorCount, rows.count / 4_096)
        guard workers > 1 else {
            var reader = Reader()
            return rows.map { reader.facts(of: $0) }
        }
        let chunks = OSAllocatedUnfairLock(initialState: [[Facts]](repeating: [], count: workers))
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            var reader = Reader()
            let read = rows[(rows.count * worker / workers)..<(rows.count * (worker + 1) / workers)].map { reader.facts(of: $0) }
            chunks.withLock { $0[worker] = read }
        }
        return chunks.withLock { $0.flatMap(\.self) }
    }

    // MARK: Evidence

    /// Reads rows one by one, remembering the groups and words lists repeat thousands of times.
    private struct Reader {
        private var countriesByGroup: [String: Set<String>] = [:]
        private var prefixedGroups: [String: Bool] = [:]
        private var qualityWords: [Substring: Bool] = [:]
        private var understoodTokens: [Substring: Bool] = [:]

        mutating func facts(of row: Row) -> Facts {
            // A section title (`▬ Norway [NO] ▬`) keeps the drawing it is recognised by.
            if IPTVChannelName.opensLikeSectionMarker(row.name),
               row.groups.contains(where: { IPTVChannelName.isSectionMarker(name: row.name, groupTitle: $0) }) {
                return Facts(isTitle: true)
            }
            var facts = Facts()
            facts.listed = listedCountries(for: row)
            facts.evidence = facts.listed.isEmpty
                ? LiveTVCountryConvention.guideCountry(row.guideID).map { [$0] } ?? [] : facts.listed
            let plain = LiveTVCountryConvention.isPlain(row.name)
            let text = plain && row.name.utf8.first != 0x20 && row.name.utf8.last != 0x20
                ? row.name : LiveTVCountryConvention.spellingFlags(row.name).trimmingCharacters(in: .whitespaces)
            let (body, quality) = settingAsideQuality(text, plain: plain)
            if let ending = LiveTVCountryConvention.lastCode(of: body, plain: plain) {
                facts.endsInState = LiveTVCountryConvention.stateCodes.contains(ending)
                    && LiveTVCountryConvention.country(of: ending) == nil
            }
            // `UK: ITV 3` is the form every later stage reads already, whatever else the name ends in.
            if !opensWithUnderstoodPrefix(text, plain: plain) {
                facts.candidates = LiveTVCountryConvention.candidates(in: text, body: body, quality: quality)
            }
            if row.country?.isEmpty != false, facts.listed.count == 1 {
                facts.groupMayDecide = !row.groups.contains { isPrefixedGroup($0) }
            }
            return facts
        }

        /// The countries the provider states or groups the row under. A guide id's suffix is weaker: lists reuse one id across countries.
        private mutating func listedCountries(for row: Row) -> Set<String> {
            if let stated = row.country, !stated.isEmpty {
                let codes = LiveTVPrototypeChannel.metadataValues(stated).compactMap { LiveTVCountryConvention.country(of: $0.uppercased()) }
                if !codes.isEmpty { return Set(codes) }
            }
            guard let first = row.groups.first else { return [] }
            return row.groups.dropFirst().reduce(into: countriesNamed(in: first)) { $0.formUnion(countriesNamed(in: $1)) }
        }

        private mutating func countriesNamed(in group: String) -> Set<String> {
            if let known = countriesByGroup[group] { return known }
            let named = LiveTVCountryConvention.countriesNamed(in: group)
            countriesByGroup[group] = named
            return named
        }

        private mutating func isPrefixedGroup(_ group: String) -> Bool {
            if let known = prefixedGroups[group] { return known }
            let value = opensWithUnderstoodPrefix(group, plain: LiveTVCountryConvention.isPlain(group))
            prefixedGroups[group] = value
            return value
        }

        private mutating func opensWithUnderstoodPrefix(_ text: String, plain: Bool) -> Bool {
            let mark = plain
                ? text.utf8.prefix(14).firstIndex { $0 == 0x3A || $0 == 0x7C }
                : text.prefix(14).firstIndex { $0 == ":" || $0 == "|" }
            guard let end = mark, end != text.startIndex,
                  let token = text[..<end].split(separator: " ", maxSplits: 1).first else { return false }
            if let known = understoodTokens[token] { return known }
            let value = LiveTVCountryConvention.isUnderstood(String(token))
            understoodTokens[token] = value
            return value
        }

        /// `ITV 3 UK HD` and `ITV 3 HD UK` say the same, so quality words are set aside while the end is read.
        private mutating func settingAsideQuality(_ text: String, plain: Bool) -> (body: Substring, quality: Substring) {
            var end = text.endIndex
            while let space = plain
                    ? text.utf8[..<end].lastIndex(of: 0x20) : text[..<end].lastIndex(where: \.isWhitespace),
                  isQuality(text[text.index(after: space)..<end]) {
                let before = LiveTVCountryConvention.trimmedEnd(text[..<space])
                if before.isEmpty { break }
                end = before.endIndex
            }
            return end == text.endIndex ? (text[...], "") : (text[..<end], LiveTVCountryConvention.trimmedStart(text[end...]))
        }

        private mutating func isQuality(_ word: Substring) -> Bool {
            guard word.utf8.count <= 24 else { return false }
            if let known = qualityWords[word] { return known }
            let value = IPTVChannelName.split("X " + word).name == "X"
            qualityWords[word] = value
            return value
        }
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

    private static func candidates(in text: String, body: Substring, quality: Substring) -> [Candidate] {
        var found: [Candidate] = []
        if let (position, token, rest) = leading(text), let country = country(of: token), isName(rest) {
            found.append(Candidate(position: position, token: token, country: country, name: rest))
        }
        if let (position, token, rest) = trailing(body), let country = country(of: token), isName(rest) {
            let name = (quality.isEmpty ? rest : rest + " " + quality).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            found.append(Candidate(position: position, token: token, country: country, name: name))
        }
        return found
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

    private static func trailing(_ text: Substring) -> (Position, String, String)? {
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

    /// The last run of letters and digits when it is written like a code.
    private static func lastCode(of text: Substring, plain: Bool) -> String? {
        if plain {
            let isWord = { (byte: UInt8) in byte >= 0x30 && byte <= 0x39 || byte >= 0x41 && byte <= 0x5A || byte >= 0x61 && byte <= 0x7A }
            guard let last = text.utf8.lastIndex(where: isWord) else { return nil }
            let word = text[...last].utf8.suffix(4).reversed().prefix(while: isWord)
            guard word.count <= 3 else { return nil }
            let code = String(decoding: word.reversed(), as: UTF8.self)
            return isCode(code) ? code : nil
        }
        var end = text.endIndex
        while end > text.startIndex, !isWordCharacter(text[text.index(before: end)]) { end = text.index(before: end) }
        var start = end
        while start > text.startIndex, isWordCharacter(text[text.index(before: start)]) {
            start = text.index(before: start)
            if text.utf8.distance(from: start, to: end) > 3 { return nil }
        }
        let word = String(text[start..<end])
        return isCode(word) ? word : nil
    }

    /// Printable ASCII, where a byte is a character and a space the only whitespace: nearly every name, read without Unicode's rules.
    private static func isPlain(_ text: String) -> Bool { text.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F } }

    private static func isWordCharacter(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    private static func trimmedStart(_ text: Substring) -> Substring { text.drop(while: \.isWhitespace) }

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
        guard !isPlain(text), text.unicodeScalars.contains(where: { (base...(base + 25)).contains($0.value) }) else { return text }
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
        let values = rows.map(\.countryRow)
        let trust = LiveTVGuideIDTrust(rows: values)
        var trusted = values
        for index in trusted.indices where trust.isFiller(trusted[index]) { trusted[index].guideID = nil }
        let facts = facts(of: trusted)
        let convention = LiveTVCountryConvention(facts)
        return rows.indices.map { index in
            var row = rows[index]
            if trusted[index].guideID != values[index].guideID { row = row.droppingGuideID() }
            return convention.reading(of: trusted[index].name, facts[index]).map(row.labelled) ?? row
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

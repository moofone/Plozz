import CoreModels
import Foundation

/// The networks of a lineup, derived from its own channel names: a Network chip is a brand family ("CTV" covers CTV Toronto, CTV 2
/// Ottawa, CTV News Channel), never a fixed list. It is a filter tag only: nothing here changes a channel's logo, guide station,
/// display name or region.
///
/// Per country (a row's own `country`, so another country's channel of the same name is never counted toward this one's network):
/// 1. **Stem.** The cleaned name without its country/package prefix, bracketed notes, trailing places (`LiveTVGazetteer`, the places the
///    region parser reads) and feed material: pay-per-view phrases, `EXTRA n`, `LIVE EVENTS n`, `WORLD`, `ONE`. A `A/B` compound at the
///    start of a name (`TSN/RDS EXTRA 1`) and a ` / ` pair (`CRAVE 1 / TMN 1`) are each a stem of their own.
/// 2. **Space-free key.** Stems compare by their letters and digits (`SPORTSN ET` is `SPORTSNET`, `CITY TV` is `CITYTV`).
/// 3. **Feed numbers.** A trailing number is stripped only when the stem occurs with two or more different numbers in the country
///    (`TSN 1`…`TSN 5`); a single number is part of the name (`CP24`, `TV5`).
/// 4. **Families.** A stem belongs to the shortest alias (`LiveTVNetworkAliases.tsv`, data) or the shortest other stem of the country
///    that is a prefix of it as whole words (`CTV NEWS CHANNEL` → `CTV`, `TVA SPORTS 2` → `TVA`). Words that only share a first word
///    (`CANAL D`, `CANAL VIE`) are never merged.
/// 5. **Threshold.** A family earns a chip with two or more channels in the country, or one when the alias file verifies it there.
///
/// Event slots carry the network their own group names (`CBC 10: …` in `CA| CBC PPV`), never a league.
enum LiveTVNetworkFamilies {
    struct Derived: Sendable {
        /// Network tag identifier → ascending channel positions.
        var postings: [String: [Int32]] = [:]
        /// Network tag identifier → title.
        var titles: [String: String] = [:]
    }

    // MARK: Tag identity

    /// A network's identifier: the former fixed networks keep their plain identifiers, every other one is "network-" and its key.
    static func tagID(forKey key: String) -> String {
        legacyTagIDByKey[key] ?? LiveTVFilterTagCatalog.networkIDPrefix + key
    }

    private static let legacyTagIDByKey: [String: String] = Dictionary(
        LiveTVFilterTagCatalog.legacyNetworkTitles.map { (key(ofTitle: $0), LiveTVFilterTagCatalog.tagID($0)) },
        uniquingKeysWith: { first, _ in first })
    private static let legacyTitleByID: [String: String] = Dictionary(
        uniqueKeysWithValues: LiveTVFilterTagCatalog.legacyNetworkTitles.map { (LiveTVFilterTagCatalog.tagID($0), $0) })

    // MARK: Derivation

    /// A stem's words as the name spells them, their comparison keys, and the feed number that ended it.
    private struct Stem {
        var words: [String]
        var keys: [String]
        var number: Int?
    }

    private struct Resolved {
        let familyKey: String
        let spelling: String
        let alias: LiveTVNetworkAliases.Entry?
    }

    static func derive(channels: [LiveTVPrototypeChannel]) -> Derived {
        let aliases = LiveTVNetworkAliases.shared
        let groupWords = IPTVChannelName.GroupWordCache()
        var stemMemo: [String: Stem?] = [:]
        func memoStem(_ part: String) -> Stem? {
            if let known = stemMemo[part] { return known }
            let made = stem(of: part)
            stemMemo[part] = .some(made)
            return made
        }

        // Pass 1: every row's stems, grouped by country.
        var buckets: [String: [(position: Int32, stems: [Stem])]] = [:]
        for (position, channel) in channels.enumerated() {
            guard !channel.isSectionMarker else { continue }
            let split = IPTVChannelName.split(channel.name, groups: channel.categories, cache: groupWords)
            let text = split.name
            var stems: [Stem] = []
            if channel.eventSlot != nil {
                if let found = eventStem(text: text, groups: channel.categories, groupWords: groupWords, memo: memoStem) { stems = [found] }
            } else {
                if mightBeRadio(text), LiveTVChannelKind.isRadio(name: text) { continue }
                stems = compoundParts(of: text).compactMap(memoStem)
            }
            guard !stems.isEmpty else { continue }
            // The row's country as the model set it, else the one its name's prefix gives, else the one its group's prefix gives.
            let country = channel.countries.first ?? split.tags.lazy.compactMap(\.country).first
                ?? channel.categories.lazy.compactMap(groupCountry).first ?? ""
            buckets[country, default: []].append((Int32(position), stems))
        }

        // Pass 2: per country, feed numbers, families, threshold.
        var derived = Derived()
        var votes: [String: [String: Int]] = [:]
        for (country, rows) in buckets {
            var numbers: [String: Set<Int>] = [:]
            for row in rows {
                for stem in row.stems { if let number = stem.number { numbers[stem.keys.joined(), default: []].insert(number) } }
            }
            // The stems of the country after feed numbers: a prefix that is one of them is a family's bare brand.
            var finals: [[Stem]] = []
            finals.reserveCapacity(rows.count)
            var bareKeys = Set<String>()
            for row in rows {
                let settledStems = row.stems.map { settled($0, numbers: numbers) }
                for stem in settledStems { bareKeys.insert(stem.keys.joined()) }
                finals.append(settledStems)
            }
            var resolutions: [[Resolved]] = []
            resolutions.reserveCapacity(rows.count)
            var counts: [String: Int] = [:]
            for row in finals {
                var seen = Set<String>()
                var resolved: [Resolved] = []
                for stem in row {
                    guard let found = resolve(stem, bareKeys: bareKeys, aliases: aliases), seen.insert(found.familyKey).inserted else { continue }
                    resolved.append(found)
                    counts[found.familyKey, default: 0] += 1
                }
                resolutions.append(resolved)
            }
            for (offset, row) in rows.enumerated() {
                for found in resolutions[offset] {
                    let earns = (counts[found.familyKey] ?? 0) >= 2 || aliases.isVerified(found.familyKey, in: country)
                    guard earns else { continue }
                    let id = tagID(forKey: found.familyKey)
                    derived.postings[id, default: []].append(row.position)
                    if let title = found.alias?.title { derived.titles[id] = title }
                    votes[id, default: [:]][found.spelling, default: 0] += 1
                }
            }
        }
        for id in derived.postings.keys {
            derived.postings[id]?.sort()
            if derived.titles[id] == nil { derived.titles[id] = legacyTitleByID[id] ?? title(fromVotes: votes[id] ?? [:], id: id) }
        }
        return derived
    }

    /// The country code a group label starts with (`CA| CBC PPV`): two upper-case letters then `|`.
    private static func groupCountry(_ group: String) -> String? {
        let bytes = Array(group.utf8.prefix(3))
        guard bytes.count == 3, bytes[2] == 0x7C, bytes[0] >= 0x41, bytes[0] <= 0x5A, bytes[1] >= 0x41, bytes[1] <= 0x5A else { return nil }
        return String(decoding: bytes[0..<2], as: UTF8.self)
    }

    // MARK: Stems

    /// The parts of a name that name a network each: `TSN/RDS EXTRA 1` is `TSN EXTRA 1` and `RDS EXTRA 1`; `CRAVE 1 / TMN 1` is two.
    private static func compoundParts(of text: String) -> [String] {
        guard text.utf8.contains(0x2F) else { return [text] }
        if text.contains(" / ") {
            let parts = text.components(separatedBy: " / ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if parts.count > 1 { return parts }
        }
        let scalars = Array(text.unicodeScalars)
        var firstWordEnd = 0
        while firstWordEnd < scalars.count, scalars[firstWordEnd].properties.isAlphabetic { firstWordEnd += 1 }
        guard firstWordEnd >= 2, firstWordEnd + 1 < scalars.count, scalars[firstWordEnd] == "/",
              scalars[firstWordEnd + 1].properties.isAlphabetic else { return [text] }
        var secondEnd = firstWordEnd + 1
        while secondEnd < scalars.count, scalars[secondEnd].properties.isAlphabetic { secondEnd += 1 }
        guard secondEnd - firstWordEnd - 1 >= 2 else { return [text] }
        let tail = String(String.UnicodeScalarView(scalars[secondEnd...]))
        return [String(String.UnicodeScalarView(scalars[..<firstWordEnd])) + tail,
                String(String.UnicodeScalarView(scalars[(firstWordEnd + 1)..<secondEnd])) + tail]
    }

    /// Words that end a stem without being part of the brand: pay-per-view phrases, overflow feeds and feed variants. A number after
    /// one belongs to it (`EXTRA 4`, `A LA CARTE 1`).
    private static let feedSuffixes: [[String]] = [
        ["tele", "a", "la", "carte"], ["a", "la", "carte"], ["pay", "per", "view"], ["payperview"], ["ppv"],
        ["live", "events"], ["live", "event"], ["events"], ["event"], ["extra"], ["backup"], ["world"], ["one"]
    ]
    private static let genericTail: Set<String> = ["television", "network", "channel"]

    private static func stem(of part: String) -> Stem? {
        var words: [String] = []
        var keys: [String] = []
        var depth = 0
        for raw in part.split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "\t" }) {
            var text = String(raw)
            // A bracketed note ("(WJAR)", "[BACKUP]") is not part of the name; a word may open or close one.
            if depth > 0 || text.utf8.contains(0x28) || text.utf8.contains(0x5B) {
                var kept = ""
                for character in text {
                    if character == "(" || character == "[" { depth += 1 } else if character == ")" || character == "]" { depth = max(0, depth - 1) } else if depth == 0 { kept.append(character) }
                }
                text = kept
            }
            let key = LiveTVTMDbLogoMatcher.normalized(text)
            guard !key.isEmpty else { continue }
            let (head, glued) = splitGluedNumber(text, key: key)
            if let glued {
                words.append(head); keys.append(LiveTVTMDbLogoMatcher.normalized(head))
                words.append(String(glued)); keys.append(String(glued))
            } else {
                words.append(text.trimmingCharacters(in: CharacterSet(charactersIn: "-.,;:!?'\"")))
                keys.append(key)
            }
        }
        guard !words.isEmpty else { return nil }
        // A trailing place is the station's town (`CBC CALGARY`), and a local newscast is the station's brand (`CTV CALGARY NEWS`).
        while words.count > 1, let size = trailingPlaceWords(words) { words.removeLast(size); keys.removeLast(size) }
        if words.count >= 3, keys[keys.count - 1] == "news", let size = trailingPlaceWords(Array(words.dropLast())) {
            words.removeLast(size + 1); keys.removeLast(size + 1)
            while words.count > 1, let more = trailingPlaceWords(words) { words.removeLast(more); keys.removeLast(more) }
        }
        if words.count > 1, keys[0] == "the" { words.removeFirst(); keys.removeFirst() }

        var number: Int?
        var changed = true
        while changed {
            changed = false
            // Feed material, with the number that follows it (`EXTRA 4`); then again, for `SPORTSN ET WORLD EXTRA 4`.
            for withNumber in [true, false] {
                var end = keys.count
                if withNumber {
                    guard end > 1, isNumber(keys[end - 1]) else { continue }
                    end -= 1
                }
                for suffix in feedSuffixes where end >= suffix.count && keys[(end - suffix.count)..<end].elementsEqual(suffix) {
                    let remaining = end - suffix.count
                    if remaining == 0 { return nil }
                    words.removeSubrange(remaining...)
                    keys.removeSubrange(remaining...)
                    changed = true
                    break
                }
                if changed { break }
            }
        }
        if keys.count > 1, isNumber(keys[keys.count - 1]), let value = Int(keys[keys.count - 1]) {
            number = value
            words.removeLast(); keys.removeLast()
        }
        while keys.count > 1, genericTail.contains(keys[keys.count - 1]) { words.removeLast(); keys.removeLast() }
        guard keys.joined().contains(where: \.isLetter) else { return nil }
        return Stem(words: words, keys: keys, number: number)
    }

    private static func isNumber(_ key: String) -> Bool { key.utf8.count <= 3 && key.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }

    /// `CTV2` is `CTV` and `2`: a word of two or more letters followed by one to three digits.
    private static func splitGluedNumber(_ text: String, key: String) -> (String, Substring?) {
        let bytes = Array(text.utf8)
        guard bytes.count >= 3, bytes.count <= 12, let last = bytes.last, last >= 0x30, last <= 0x39 else { return (text, nil) }
        var digits = 0
        while digits < bytes.count, bytes[bytes.count - 1 - digits] >= 0x30, bytes[bytes.count - 1 - digits] <= 0x39 { digits += 1 }
        let letters = bytes.count - digits
        guard digits <= 3, letters >= 2, bytes[0..<letters].allSatisfy({ ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) }) else { return (text, nil) }
        let cut = text.index(text.startIndex, offsetBy: letters)
        return (String(text[..<cut]), text[cut...])
    }

    private static func trailingPlaceWords(_ words: [String]) -> Int? {
        for size in stride(from: min(LiveTVGazetteer.maximumPhraseWords, words.count - 1), through: 1, by: -1) {
            let phrase = words.suffix(size).map { $0.lowercased().replacingOccurrences(of: "'", with: "").trimmingCharacters(in: .punctuationCharacters) }
                .joined(separator: " ")
            if LiveTVGazetteer.places.contains(phrase) { return size }
        }
        return nil
    }

    /// A cheap superset of what `LiveTVChannelKind.isRadio` accepts: the letters `FM`, or the word `RADIO`.
    private static func mightBeRadio(_ text: String) -> Bool {
        let word: [UInt8] = Array("RADIO".utf8)
        var matched = 0
        var previous: UInt8 = 0
        for byte in text.utf8 {
            let upper = byte >= 97 && byte <= 122 ? byte - 32 : byte
            if previous == 0x46, upper == 0x4D { return true }
            if upper == word[matched] { matched += 1; if matched == word.count { return true } } else { matched = upper == word[0] ? 1 : 0 }
            previous = upper
        }
        return false
    }

    /// A feed number kept only when the stem has a single number in the country (`CP24`); the stem without it otherwise.
    private static func settled(_ stem: Stem, numbers: [String: Set<Int>]) -> Stem {
        guard let number = stem.number else { return stem }
        if (numbers[stem.keys.joined()]?.count ?? 0) >= 2 { return Stem(words: stem.words, keys: stem.keys, number: nil) }
        return Stem(words: stem.words + [String(number)], keys: stem.keys + [String(number)], number: nil)
    }

    // MARK: Families

    private static func resolve(_ stem: Stem, bareKeys: Set<String>, aliases: LiveTVNetworkAliases) -> Resolved? {
        let count = stem.keys.count
        var key = ""
        for size in 1...count {
            key += stem.keys[size - 1]
            if let alias = aliases.entry(forKey: key), size == count || key.count >= 3 {
                return Resolved(familyKey: alias.familyKey, spelling: alias.title, alias: alias)
            }
            if size < count, bareKeys.contains(key), isUsableBrand(Array(stem.words[0..<size])) {
                return Resolved(familyKey: key, spelling: stem.words[0..<size].joined(separator: " "), alias: nil)
            }
        }
        guard isUsableBrand(stem.words) else { return nil }
        return Resolved(familyKey: stem.keys.joined(), spelling: stem.words.joined(separator: " "), alias: nil)
    }

    private static func isUsableBrand(_ words: [String]) -> Bool { LiveTVTMDbLogoMatcher.isUsableBrandPrefix(words.joined(separator: " ")) }

    /// An event slot's network: the label its name starts with, or the tail it ends with, when the row's own group names the same word
    /// (`CBC 10: …` in `CA| CBC PPV`, `… | CA: DAZN PPV 7` in `CA| DAZN PPV`) and the word is not a sport or a league.
    private static func eventStem(
        text: String, groups: [String], groupWords: IPTVChannelName.GroupWordCache, memo: (String) -> Stem?
    ) -> Stem? {
        var labels: [String] = []
        if let end = text.firstIndex(where: { $0 == ":" || $0 == "|" }) { labels.append(String(text[..<end])) }
        if let bar = text.lastIndex(of: "|") { labels.append(IPTVChannelName.split(String(text[text.index(after: bar)...])).name) }
        let groupKeys = Set(groups.compactMap { groupWords.firstWord(of: $0) }.map { LiveTVTMDbLogoMatcher.normalized($0) })
        for label in labels {
            guard let stem = memo(label.trimmingCharacters(in: .whitespaces)), let first = stem.keys.first,
                  groupKeys.contains(first), !LiveTVChannelTagging.isSportWord(stem.words[0].uppercased()) else { continue }
            return stem
        }
        return nil
    }

    // MARK: Titles

    /// The commonest spelling (fewer words, then alphabetical, on a tie), in readable case.
    private static func title(fromVotes votes: [String: Int], id: String) -> String {
        let best = votes.min {
            ($1.value, $0.key.split(separator: " ").count, $0.key) < ($0.value, $1.key.split(separator: " ").count, $1.key)
        }?.key ?? String(id.dropFirst(LiveTVFilterTagCatalog.networkIDPrefix.count))
        return readable(best)
    }

    /// An all-capitals name read as a title: a word of up to four letters, or one with a digit or symbol ("A&E", "CANAL+", "TV5"), stays
    /// as it is (acronyms); a longer word is capitalised ("HALLMARK" → "Hallmark"). A name with any lower-case letter is the provider's
    /// own spelling and stays as written.
    static func readable(_ spelling: String) -> String {
        guard !spelling.contains(where: \.isLowercase) else { return spelling }
        return spelling.split(separator: " ").map { word -> String in
            guard word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" }) else { return String(word) }
            return word.split(separator: "-", omittingEmptySubsequences: false).map { part -> String in
                part.filter(\.isLetter).count <= 4 ? String(part) : part.prefix(1) + part.dropFirst().lowercased()
            }.joined(separator: "-")
        }.joined(separator: " ")
    }

    /// The comparison key of a network's title, for the alias file and the former fixed networks.
    static func key(ofTitle title: String) -> String {
        var keys = title.split(separator: " ").map { LiveTVTMDbLogoMatcher.normalized(String($0)) }.filter { !$0.isEmpty }
        if keys.count > 1, keys[0] == "the" { keys.removeFirst() }
        while keys.count > 1, genericTail.contains(keys[keys.count - 1]) { keys.removeLast() }
        return keys.joined()
    }
}

/// The data-only alias table (`Resources/LiveTVNetworkAliases.tsv`): a stem → the network it belongs to, and the countries where a
/// network is verified, so one channel of it earns a chip.
struct LiveTVNetworkAliases: Sendable {
    struct Entry: Sendable {
        let familyKey: String
        let title: String
    }

    private var entries: [String: Entry] = [:]
    private var verified: [String: Set<String>] = [:]

    static let shared = LiveTVNetworkAliases(contentsOf: Bundle.module.url(forResource: "LiveTVNetworkAliases", withExtension: "tsv"))

    init(contentsOf url: URL?) {
        self.init(text: url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
    }

    init(text: String) {
        var header = true
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) where !line.hasPrefix("#") {
            if header { header = false; continue }   // the column names
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count >= 2, !columns[0].isEmpty, !columns[1].isEmpty else { continue }
            let key = columns[0].split(separator: " ").map { LiveTVTMDbLogoMatcher.normalized(String($0)) }.joined()
            let familyKey = LiveTVNetworkFamilies.key(ofTitle: columns[1])
            guard !key.isEmpty, !familyKey.isEmpty else { continue }
            entries[key] = Entry(familyKey: familyKey, title: columns[1])
            if columns.count >= 3, !columns[2].isEmpty {
                verified[familyKey, default: []].formUnion(columns[2].split(separator: ";").map { String($0).uppercased() })
            }
        }
    }

    func entry(forKey key: String) -> Entry? { entries[key] }

    func isVerified(_ familyKey: String, in country: String) -> Bool { verified[familyKey]?.contains(country.uppercased()) ?? false }
}

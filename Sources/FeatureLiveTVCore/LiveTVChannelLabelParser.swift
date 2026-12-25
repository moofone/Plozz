import CoreModels
import Foundation

/// Separates the labels a playlist writes around a channel's name (country, language, package) from the name itself.
///
/// Countries and languages are read as codes or English names, before any common delimiter, in brackets, or after the
/// name. Package labels are learned from the rows being compared, so no provider or package is listed here: a leading
/// label counts as a package when it precedes many different names and enough of those names also exist without it.
/// That second test keeps brands whole: `SKY SPORTS | F1` stays intact because `F1` is not a channel elsewhere.
struct LiveTVChannelLabelParser {
    struct Place: Equatable {
        var country: String?
        var language: String?
    }

    struct Reading: Equatable {
        var name: String
        var country: String?
        var language: String?
    }

    private static let minimumLabelledNames = 8
    private static let minimumSharedNames = 0.2
    private static let maximumLabelLength = 24
    /// Punctuation that belongs to names (`A&E`, `Canal+`, `E!`, `M-Net`, `24/7`). Every other symbol can separate a label,
    /// so a list's own choice of separator needs no entry here. A spaced dash also separates.
    private static let nameMarks: Set<Character> = ["&", "+", "'", "’", "`", ".", ",", "!", "?", "-", "–", "/", "#", "%", "@", "°", "*", "_"]
    private static let closers: [Character: Character] = ["[": "]", "(": ")", "{": "}", "<": ">", "«": "»", "【": "】"]

    private static func isSeparator(_ character: Character) -> Bool {
        !character.isLetter && !character.isNumber && !character.isWhitespace && !nameMarks.contains(character)
            && closers[character] == nil && !closers.values.contains(character)
    }

    private var packagesBySource: [String: Set<String>] = [:]
    /// Leading words that only repeat their group's label (`MLB ATLANTA BRAVES` in `US | MLB`).
    private var groupWordsBySource: [String: Set<String>] = [:]
    private var placeByGroup: [String: Place] = [:]

    private static let minimumSharedGroupWordNames = 0.5

    init(channels: [LiveTVPrototypeChannel]) {
        var namesByLabel: [String: [String: Set<String>]] = [:]
        // For each name, up to two distinct labels it was seen under ("" for none): enough to answer "seen under another label?".
        var labelsByName: [String: Set<String>] = [:]
        var namesByGroupWord: [String: [String: Set<String>]] = [:]
        for channel in channels {
            let unplaced = Self.removingPlaces(from: channel.name, knownCountry: nil).name
            let segment = Self.leadingSegment(of: unplaced)
            let label = segment.map { Self.labelKey($0.label) } ?? ""
            let name = Self.nameKey(segment?.rest ?? unplaced)
            guard !name.isEmpty else { continue }
            if labelsByName[name, default: []].count < 2 { labelsByName[name, default: []].insert(label) }
            if label.isEmpty, let word = Self.groupWord(of: unplaced, groups: channel.categories) {
                namesByGroupWord[Self.sourceKey(channel), default: [:]][word.label, default: []].insert(Self.nameKey(word.rest))
            }
            if !label.isEmpty { namesByLabel[Self.sourceKey(channel), default: [:]][label, default: []].insert(name) }
        }
        for (source, labels) in namesByLabel {
            for (label, names) in labels where names.count >= Self.minimumLabelledNames {
                let shared = names.count { name in labelsByName[name]?.contains { $0 != label } == true }
                if Double(shared) >= Double(names.count) * Self.minimumSharedNames {
                    packagesBySource[source, default: []].insert(label)
                }
            }
        }
        for (source, words) in namesByGroupWord {
            for (word, names) in words where names.count >= Self.minimumLabelledNames {
                let shared = names.count { labelsByName[$0] != nil }
                if Double(shared) >= Double(names.count) * Self.minimumSharedGroupWordNames {
                    groupWordsBySource[source, default: []].insert(word)
                }
            }
        }
    }

    /// The first word of a name when its group is labelled with it and at least two words follow.
    private static func groupWord(of name: String, groups: [String]) -> (label: String, rest: String)? {
        let parts = name.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].count >= 2, parts[1].first?.isLetter == true,
              // `FOX` in a FOX group is the channel's name, not a label.
              LiveTVCallSignData.networks[parts[0].lowercased()] == nil,
              // What is left must identify a channel by itself: `ATLANTA BRAVES`, not `XTRA 5`.
              parts[1].split(separator: " ").count(where: {
                  $0.count > 1 && $0.allSatisfy(\.isLetter) && !["HD", "FHD", "UHD", "SD", "RAW", "HEVC"].contains($0.uppercased())
              }) >= 2 else { return nil }
        let word = parts[0].uppercased()
        guard groups.contains(where: { group in
            group.uppercased().split { !$0.isLetter && !$0.isNumber }.contains { $0 == word }
        }) else { return nil }
        return (word, String(parts[1]))
    }

    mutating func read(_ channel: LiveTVPrototypeChannel) -> Reading {
        var place = Place()
        for group in channel.categories {
            let found = groupPlace(group)
            if place.country == nil { place.country = found.country }
            if place.language == nil { place.language = found.language }
        }
        let stated = LiveTVPrototypeChannel.metadataValues(channel.country).lazy.compactMap { LiveTVCountryConvention.country(of: $0.uppercased()) }.first
        // `AR|` reads as Arabic by itself; on a row known to be Argentine it is the country's code.
        if let stated, place.language == stated, LiveTVLineupPlace.region(forPrefix: stated) != nil { place.language = nil }
        var reading = Self.removingPlaces(from: channel.name, knownCountry: place.country ?? stated)
        if let packages = packagesBySource[Self.sourceKey(channel)],
           let segment = Self.leadingSegment(of: reading.name), packages.contains(Self.labelKey(segment.label)),
           Self.isDistinctive(segment.rest) {
            // `UK-NOWTV|` states the country inside the package label.
            let head = segment.label.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
            let labelCountry = segment.label.contains("-") ? Self.place(in: head)?.country : nil
            let inner = Self.removingPlaces(from: segment.rest, knownCountry: place.country ?? reading.country ?? labelCountry)
            reading.name = inner.name
            reading.country = reading.country ?? labelCountry ?? inner.country
            reading.language = reading.language ?? inner.language
        }
        if let words = groupWordsBySource[Self.sourceKey(channel)],
           let word = Self.groupWord(of: reading.name, groups: channel.categories), words.contains(word.label) {
            reading.name = word.rest
        }
        // The group files the row; a name label such as `CA|` inside a US group is a state, not Canada.
        reading.country = place.country ?? reading.country
        reading.language = reading.language ?? place.language
        return reading
    }

    // MARK: Places

    /// The country and language a label states, or `nil` unless every word of it is one.
    static func place(in label: String) -> Place? {
        let words = IPTVChannelName.foldingSuperscripts(label)
            .folding(options: [.diacriticInsensitive], locale: nil).uppercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty, words.count <= 5 else { return nil }
        var place = Place()
        var index = 0
        while index < words.count {
            var matched = 0
            if place.country == nil {
                for length in stride(from: min(3, words.count - index), through: 1, by: -1) {
                    if let code = LiveTVLineupPlace.country(named: words[index..<(index + length)].joined(separator: " ")) {
                        place.country = code
                        matched = length
                        break
                    }
                }
                if matched == 0, let code = countryCode(words[index]) {
                    place.country = code
                    matched = 1
                }
            }
            if matched == 0, place.language == nil, let language = languageCode(words[index]) {
                place.language = language
                matched = 1
            }
            guard matched > 0 else { return nil }
            index += matched
        }
        return place
    }

    private static func countryCode(_ word: String) -> String? {
        guard (2...3).contains(word.count), LiveTVLineupPlace.region(forPrefix: word) == nil,
              !LiveTVLineupPlace.packagePrefixes.contains(word) else { return nil }
        return LiveTVLineupPlace.countryPrefixAliases[word] ?? (LiveTVLineupPlace.isISOCountry(word) ? word : nil)
    }

    private static let languageByName: [String: String] = {
        let english = Locale(identifier: "en_GB")
        var table: [String: String] = [:]
        for language in Locale.LanguageCode.isoLanguageCodes where language.identifier.count == 2 {
            guard let name = english.localizedString(forLanguageCode: language.identifier) else { continue }
            table[name.folding(options: [.diacriticInsensitive], locale: nil).uppercased()] = language.identifier.uppercased()
        }
        return table
    }()

    private static func languageCode(_ word: String) -> String? {
        languageByName[word] ?? (languageCodes.contains(word) ? word : nil)
    }

    private static let languageCodes = Set(languageByName.values)

    private mutating func groupPlace(_ group: String) -> Place {
        if let known = placeByGroup[group] { return known }
        var result = Place()
        let text = Self.spellingFlags(IPTVChannelName.foldingSuperscripts(group)).replacingOccurrences(of: " - ", with: "|")
        for segment in text.split(whereSeparator: {
            Self.isSeparator($0) || Self.closers[$0] != nil || Self.closers.values.contains($0)
        }) {
            if let place = Self.place(in: String(segment)) {
                result.country = result.country ?? place.country
                result.language = result.language ?? place.language
            } else if result.language == nil, let last = segment.split(separator: " ").last {
                // `SPORTS FRENCH`: only a spelled-out language, since a trailing two-letter word is rarely one.
                result.language = Self.languageByName[last.uppercased()]
            }
        }
        placeByGroup[group] = result
        return result
    }

    // MARK: Names

    /// `raw` without its leading and trailing country and language labels.
    private static func removingPlaces(from raw: String, knownCountry: String?) -> Reading {
        var reading = Reading(name: spellingFlags(strippingBadges(strippingQualityPlus(raw))))
        for _ in 0..<3 {
            guard let segment = leadingSegment(of: reading.name), let place = place(in: segment.label),
                  isDistinctive(segment.rest) else { break }
            reading.name = segment.rest
            if reading.country == nil { reading.country = place.country }
            if reading.language == nil { reading.language = place.language }
        }
        while let segment = trailingSegment(of: reading.name), isDistinctive(segment.rest) {
            let rest = segment.rest
            // A separated quality word (`CNN - FHD`) ends the name too.
            if nameKey(segment.label).isEmpty { reading.name = rest; continue }
            guard let place = place(in: segment.label) else { break }
            // `(CA)` on a US row is California, so it stays in the name.
            if let known = knownCountry ?? reading.country, let stated = place.country, stated != known { break }
            reading.name = rest
            if reading.country == nil { reading.country = place.country }
            if reading.language == nil { reading.language = place.language }
        }
        return reading
    }

    /// The label before the first delimiter, and what follows it.
    static func leadingSegment(of name: String) -> (label: String, rest: String)? {
        let text = name.drop { $0.isWhitespace || isSeparator($0) }
        guard let first = text.first else { return nil }
        let labelEnd: String.Index
        let restStart: String.Index
        if let closer = closers[first] {
            guard let close = text.prefix(maximumLabelLength).firstIndex(of: closer) else { return nil }
            labelEnd = close
            restStart = text.index(after: close)
        } else {
            let window = text.prefix(maximumLabelLength)
            let mark = window.firstIndex(where: isSeparator)
            let dash = window.range(of: " - ") ?? window.range(of: " – ")
            if let mark, dash.map({ mark < $0.lowerBound }) ?? true {
                labelEnd = mark
                restStart = text.index(after: mark)
            } else if let dash {
                labelEnd = dash.lowerBound
                restStart = dash.upperBound
            } else {
                return nil
            }
        }
        let label = text[..<labelEnd].drop { closers[$0] != nil }.trimmingCharacters(in: .whitespaces)
        let rest = text[restStart...].drop { $0.isWhitespace || isSeparator($0) }
            .trimmingCharacters(in: .whitespaces)
        // `24/7:` marks a kind of channel, not a package.
        guard label.first?.isLetter == true, !rest.isEmpty else { return nil }
        return (label, rest)
    }

    /// The bracketed or separated label that ends a name, and what precedes it.
    static func trailingSegment(of name: String) -> (label: String, rest: String)? {
        var text = Substring(name)
        while let last = text.last, last.isWhitespace || isSeparator(last) { text.removeLast() }
        guard let last = text.last else { return nil }
        let label: Substring
        let rest: Substring
        if let opener = closers.first(where: { $0.value == last })?.key {
            guard let open = text.lastIndex(of: opener) else { return nil }
            label = text[text.index(after: open)...].dropLast()
            rest = text[..<open]
        } else {
            let window = text.suffix(maximumLabelLength)
            let mark = window.lastIndex(where: isSeparator)
            let dash = window.range(of: " - ", options: .backwards) ?? window.range(of: " – ", options: .backwards)
            if let mark, dash.map({ mark >= $0.upperBound }) ?? true {
                label = text[text.index(after: mark)...]
                rest = text[..<mark]
            } else if let dash {
                label = text[dash.upperBound...]
                rest = text[..<dash.lowerBound]
            } else {
                return nil
            }
        }
        let trimmed = rest.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : (label.trimmingCharacters(in: .whitespaces), trimmed)
    }

    /// Flag emoji written as separated country codes: `🇺🇸 CNN` reads as `|US| CNN`.
    private static func spellingFlags(_ text: String) -> String {
        let base: UInt32 = 0x1F1E6
        guard text.unicodeScalars.contains(where: { (base...(base + 25)).contains($0.value) }) else { return text }
        return text.map { character -> String in
            let letters = character.unicodeScalars.compactMap { scalar in
                (base...(base + 25)).contains(scalar.value) ? Unicode.Scalar(scalar.value - base + 65) : nil
            }
            return letters.count == 2 ? "|" + String(String.UnicodeScalarView(letters)) + "|" : String(character)
        }.joined()
    }

    /// Circled letters are status badges in some public lists (`Ⓢ`, `Ⓖ`), never part of the name.
    private static func strippingBadges(_ name: String) -> String {
        guard name.utf8.contains(where: { $0 >= 0x80 }) else { return name }
        let kept = name.unicodeScalars.filter { !(0x24B6...0x24E9).contains($0.value) }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
    }

    private static let qualityPlus = try? NSRegularExpression(
        pattern: #"(?<![a-z0-9])((?:u|f)?hd|[48]k|\d{3,4}p)\s?\+(?![a-z0-9])"#, options: .caseInsensitive)

    /// `UHD/4K+` and `³⁸⁴⁰ᴾ+` praise the picture; the plus is not part of the name.
    private static func strippingQualityPlus(_ name: String) -> String {
        guard name.utf8.contains(0x2B), let qualityPlus else { return name }
        let text = IPTVChannelName.foldingSuperscripts(name)
        let range = NSRange(text.startIndex..., in: text)
        guard qualityPlus.firstMatch(in: text, range: range) != nil else { return name }
        return qualityPlus.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
    }

    /// Whether `text` still identifies a channel by itself: `CHAMP | 01` must not become `01`.
    private static func isDistinctive(_ text: String) -> Bool {
        let key = nameKey(text)
        return key.count >= 2 && key.contains(where: \.isLetter)
    }

    private static func nameKey(_ name: String) -> String {
        LiveTVChannelDeduplicator.normalizeBaseName(IPTVChannelName.split(name).name, country: nil)
    }

    private static func labelKey(_ label: String) -> String {
        let key = IPTVChannelName.foldingSuperscripts(label).uppercased().trimmingCharacters(in: .whitespaces)
        // `UK-NOWTV` and `DE-NOWTV` are one package, so a small country's rows still count towards it.
        let parts = key.split(separator: "-", maxSplits: 1).map(String.init)
        return parts.count == 2 && place(in: parts[0])?.country != nil && place(in: parts[1]) == nil ? "-" + parts[1] : key
    }

    private static func sourceKey(_ channel: LiveTVPrototypeChannel) -> String {
        channel.configuredSourceID ?? channel.source.rawValue
    }
}

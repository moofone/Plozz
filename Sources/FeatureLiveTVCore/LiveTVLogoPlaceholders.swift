import Foundation

/// A logo URL that one playlist source uses for many unrelated channels.
public struct LiveTVPlaceholderLogo: Hashable, Sendable {
    public let sourceID: String
    public let url: URL
}

/// Finds guide (XMLTV) icons that are placeholders (a country flag, a provider brand, a generic TV icon) rather than a
/// channel's logo. The playlist provider's own logos are never drawn, so they are not read here.
///
/// A URL used by channels of three or more unrelated brands within one playlist source is a placeholder. Counting brand keys,
/// not raw names, keeps a real logo shared by one brand's regional variants (CBC Calgary and CBC Edmonton are both "CBC"); counting
/// families of related brands keeps one shared by a brand's other spellings (Disney Junior and Disney Jr, Willow Sports and Willow
/// Cricket, AHC and American Heroes Channel, ICI Montréal and ICI Télé Estrie). One dictionary pass over the catalogue.
public enum LiveTVLogoPlaceholders {
    public static let minimumBrandKeys = 3

    /// The channel name with prefix, quality words, decorations and trailing city removed, folded for comparison.
    public static func brandKey(_ name: String) -> String {
        LiveTVTMDbLogoMatcher.normalized(LiveTVTMDbLogoMatcher.alternateKey(droppingTrailingCountryCode(name)))
    }

    /// Regional editions of one channel carry a country code ("7th Heaven DK", "7th Heaven NO"): one brand, not three.
    private static let countryCodes: Set<String> = [
        "DK", "NO", "SE", "FI", "IS", "UK", "US", "CA", "DE", "FR", "ES", "IT", "NL", "BE", "PL", "PT", "AT", "CH", "IE", "AU", "NZ"
    ]

    private static func droppingTrailingCountryCode(_ name: String) -> String {
        let words = name.split(separator: " ")
        guard words.count >= 3, let last = words.last, countryCodes.contains(String(last)) else { return name }
        return words.dropLast().joined(separator: " ")
    }

    public static func placeholders(in channels: [LiveTVPrototypeChannel]) -> Set<LiveTVPlaceholderLogo> {
        placeholders(in: channels.lazy.flatMap { channel -> [(sourceID: String, url: URL, name: String)] in
            guard channel.source != .plozz, !channel.isSectionMarker else { return [] }
            return channel.guideLogoURL.map { [(channel.playlistSourceID ?? channel.source.rawValue, $0, channel.name)] } ?? []
        })
    }

    /// Quality, feed, and locale noise words stripped only when checking single-network affiliate evidence.
    private static let affiliateNoiseWords: Set<String> = [
        "hd", "uhd", "fhd", "sd", "4k", "8k", "raw", "us", "city", "a3", "virtual", "local", "east", "west"
    ]

    /// Sub-brand category words that keep a channel distinct from its parent network (news affiliates may collapse).
    private static let nonNewsSubBrandWords = BrandSignature.subBrandWords.subtracting(["news"])

    /// Common 4-letter English words starting with K or W that are not unbracketed broadcast call signs.
    private static let excludedStandaloneCallSigns: Set<String> = {
        var words = Set(LiveTVGuideStationData.unbracketedNotCallSigns.map { $0.lowercased() })
        words.formUnion([
            "kick", "kill", "kind", "king", "keep", "knee", "knew", "knot", "know",
            "wait", "wake", "walk", "wall", "want", "warm", "wash", "wave", "ways",
            "wear", "well", "went", "were", "what", "when", "whom", "wide", "wife",
            "wifi", "wiki", "will", "wind", "wing", "wins", "wire", "wise", "wish",
            "with", "wolf", "wont", "wood", "word", "wore", "worn", "wrap", "writ", "walt"
        ])
        return words
    }()

    /// Splits fused `<network><1...99>` tokens (e.g. `abc7` -> `["abc", "7"]`) for network affiliate detection.
    private static func splitFusedNetworkTokens(_ words: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(words.count)
        for word in words {
            if let lastLetter = word.lastIndex(where: { !$0.isNumber }) {
                let next = word.index(after: lastLetter)
                if next < word.endIndex {
                    let prefix = String(word[..<next])
                    let digits = String(word[next...])
                    if digits.count <= 2, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                       let number = Int(digits), (1...99).contains(number),
                       LiveTVCallSignData.networks[prefix] != nil {
                        result.append(prefix)
                        result.append(digits)
                        continue
                    }
                }
            }
            result.append(word)
        }
        return result
    }

    /// A standalone 4-letter North American broadcast call sign (`[kw][a-z]{3}`) excluding common words.
    private static func standaloneBroadcastCallSign(in words: [String]) -> String? {
        var found: Set<String> = []
        for word in words where word.utf8.count == 4 {
            let bytes = Array(word.utf8)
            guard bytes[0] == 0x6B || bytes[0] == 0x77,
                  bytes.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }),
                  !excludedStandaloneCallSigns.contains(word) else { continue }
            found.insert(word)
        }
        return found.count == 1 ? found.first : nil
    }

    private static func broadcastCallSign(in name: String, words: [String]) -> String? {
        if let sign = LiveTVCallSignData.callSign(inDisplayName: name)?.base, sign.count == 4 { return sign }
        if let sign = LiveTVGuideStationIndex.callSign(in: name)?.base, sign.count == 4 { return sign }
        return standaloneBroadcastCallSign(in: words)
    }

    private static func normalizedAffiliateWords(_ name: String) -> [String] {
        let primary = BrandSignature.droppingGroupPrefix(LiveTVTMDbLogoMatcher.primaryKey(name))
        let split = splitFusedNetworkTokens(LiveTVGuideStationIndex.words(of: primary))
        return split.filter { !affiliateNoiseWords.contains($0) }
    }

    private static func uniqueNetwork(inWords words: [String]) -> String? {
        let networks = LiveTVCallSignData.networks(inWords: words)
        return networks.count == 1 ? networks.first : nil
    }

    private static func hasAffiliateEvidence(name: String, words: [String], network: String) -> Bool {
        if broadcastCallSign(in: name, words: words) != nil { return true }
        for (index, word) in words.enumerated() where LiveTVCallSignData.networks[word] == network {
            guard index + 1 < words.count else { continue }
            let next = words[index + 1]
            if next.count <= 2, next.allSatisfy({ $0.isASCII && $0.isNumber }),
               let number = Int(next), (1...99).contains(number) {
                return true
            }
        }
        return false
    }

    // Numbered affiliates often have multiple markets, a call sign and a state after the dial.
    // Don't depend on the city dictionary knowing every market. This grouping is for rejection
    // only: it neither supplies artwork nor changes identity keys used by the logo cache.
    private static func placeholderBrand(_ name: String) -> String {
        if let affiliate = LiveTVMarketAffiliate(name) { return affiliate.network }
        let words = normalizedAffiliateWords(name)
        if let network = uniqueNetwork(inWords: words),
           !words.contains(where: nonNewsSubBrandWords.contains),
           hasAffiliateEvidence(name: name, words: words, network: network) {
            return network
        }
        return brandKey(name)
    }

    private struct LogoBrandRecord {
        let signature: BrandSignature
        let callSign: String?
        let network: String?
        let hasNonNewsSubBrand: Bool
    }

    /// The same rule over bare (source, logo URL, channel name) triples, in catalogue order.
    static func placeholders<Entries: Sequence>(
        in entries: Entries
    ) -> Set<LiveTVPlaceholderLogo> where Entries.Element == (sourceID: String, url: URL, name: String) {
        var brandsByLogo: [LiveTVPlaceholderLogo: [String: LogoBrandRecord]] = [:]
        var callSignNetworks: [LiveTVPlaceholderLogo: [String: Set<String>]] = [:]
        var countsByLogo: [LiveTVPlaceholderLogo: Int] = [:]
        for entry in entries where !entry.name.hasPrefix("#") {
            let brand = placeholderBrand(entry.name)
            guard !brand.isEmpty else { continue }
            let logo = LiveTVPlaceholderLogo(sourceID: entry.sourceID, url: entry.url)
            let words = normalizedAffiliateWords(entry.name)
            let hasNonNews = words.contains(where: nonNewsSubBrandWords.contains)
            let callSign = broadcastCallSign(in: entry.name, words: words)
            let network = hasNonNews ? nil : uniqueNetwork(inWords: words)
            if let callSign, let network {
                callSignNetworks[logo, default: [:]][callSign, default: []].insert(network)
            }
            if brandsByLogo[logo]?[brand] == nil {
                brandsByLogo[logo, default: [:]][brand] = LogoBrandRecord(
                    signature: BrandSignature(entry.name),
                    callSign: callSign,
                    network: network,
                    hasNonNewsSubBrand: hasNonNews
                )
                countsByLogo[logo, default: 0] += 1
            }
        }
        var placeholders = Set<LiveTVPlaceholderLogo>()
        for (logo, brandRecords) in brandsByLogo where (countsByLogo[logo] ?? 0) >= minimumBrandKeys {
            let signMap = callSignNetworks[logo]
            var families: [[BrandSignature]] = []
            for (_, record) in brandRecords {
                // Call-sign transitive equivalence: a bare call-sign entry sharing `(sourceID, url)` with a unique
                // recognized network for that exact 4-letter call sign joins that network's family.
                if record.network == nil, !record.hasNonNewsSubBrand,
                   let sign = record.callSign, let nets = signMap?[sign], nets.count == 1,
                   let targetNetwork = nets.first, brandRecords[targetNetwork] != nil {
                    continue
                }
                let signature = record.signature
                var merged = [signature]
                var rest: [[BrandSignature]] = []
                for family in families {
                    if family.contains(where: { $0.isRelated(to: signature) }) { merged += family } else { rest.append(family) }
                }
                rest.append(merged)
                families = rest
                // Avoid quadratic work on massive placeholder flags; realistic single-brand logos never split this widely.
                if families.count >= 32 { break }
            }
            if families.count >= minimumBrandKeys {
                placeholders.insert(logo)
            }
        }
        return placeholders
    }

    /// What decides whether two brands sharing a logo are one brand's spellings: the first distinctive word of the name, the
    /// initials of its words, and the category words that make a network's own channel ("NBC Sports", "NBC News").
    struct BrandSignature: Equatable {
        let lead: String
        let words: [String]
        let initials: String?
        let owner: String?
        let categories: Set<String>

        init(_ name: String) {
            var cleaned = Array(
                LiveTVGuideStationIndex.words(of: LiveTVTMDbLogoMatcher.primaryKey(Self.droppingGroupPrefix(name)))
                    .drop { $0 == "the" }
            )
            // Leading "canal" acts like "the" when another non-generic brand word follows (protecting "CANAL+").
            if cleaned.count >= 2, cleaned[0] == "canal", cleaned[1] != "plus",
               !LiveTVGuideStationData.genericCategoryWords.contains(cleaned[1]) {
                cleaned.removeFirst()
            }
            words = cleaned
            lead = cleaned.first { !LiveTVGuideStationData.genericCategoryWords.contains($0) } ?? cleaned.first ?? ""
            initials = cleaned.count >= 2 ? String(cleaned.compactMap(\.first)) : nil
            categories = Set(cleaned).intersection(Self.subBrandWords)
            if let byIndex = cleaned.firstIndex(of: "by"), byIndex >= 1, byIndex + 1 < cleaned.count,
               let candidate = cleaned[(byIndex + 1)...].drop(while: { $0 == "the" }).first,
               candidate.count >= 2,
               !LiveTVGuideStationData.genericCategoryWords.contains(candidate) {
                owner = candidate
            } else {
                owner = nil
            }
        }

        /// A provider's group label before the name ("AT&T: ", "PRIME: ", "MUSIC: ", "CA EN| "): not part of the brand.
        static func droppingGroupPrefix(_ name: String) -> String {
            guard let separator = name.firstIndex(where: { $0 == ":" || $0 == "|" }),
                  name.distance(from: name.startIndex, to: separator) <= maximumGroupPrefix else { return name }
            let rest = name[name.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? name : rest
        }

        static let maximumGroupPrefix = 10

        /// Category words that name a network's separate channel; "tv" and "live" do not.
        static let subBrandWords = LiveTVGuideStationData.genericCategoryWords.subtracting(["tv", "live"])

        /// Matches when `short` starts with `longWords[0]` (length >= 2) and its remaining suffix equals the initials
        /// of `longWords[1...]` (either full or with "channel"/"tv" dropped), e.g. `QXM` <-> `QX Movie Channel`.
        private static func isBrandPrefixInitials(short: String, longWords: [String]) -> Bool {
            guard longWords.count >= 2 else { return false }
            let prefix = longWords[0]
            guard prefix.count >= 2, short.count > prefix.count, short.hasPrefix(prefix) else { return false }
            let suffix = short.dropFirst(prefix.count)
            let tail = longWords.dropFirst()
            if String(tail.compactMap(\.first)) == suffix { return true }
            let trimmed = tail.filter { $0 != "channel" && $0 != "tv" }
            return !trimmed.isEmpty && String(trimmed.compactMap(\.first)) == suffix
        }

        /// The same category words, and: the same lead word ("disney junior", "disney jr"), one lead a stem of the other
        /// ("america heroes", "american heroes"; four letters at least), or one name the initials of the other ("ahc",
        /// "american heroes channel"); or owner attribution ("by <brand>"); or brand-prefix + initials ("qxm" / "qx movies").
        func isRelated(to other: BrandSignature) -> Bool {
            guard !lead.isEmpty, !other.lead.isEmpty else { return false }
            if let owner, owner == other.lead || owner == other.owner { return true }
            if let otherOwner = other.owner, otherOwner == lead { return true }
            if Self.isBrandPrefixInitials(short: lead, longWords: other.words)
                || Self.isBrandPrefixInitials(short: other.lead, longWords: words) { return true }
            guard categories == other.categories else { return false }
            if lead == other.lead || lead == other.initials || other.lead == initials { return true }
            let (short, long) = lead.count <= other.lead.count ? (lead, other.lead) : (other.lead, lead)
            return short.count >= Self.minimumStem && long.hasPrefix(short)
        }

        static let minimumStem = 4
    }
}

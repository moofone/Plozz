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

    // Numbered affiliates often have multiple markets, a call sign and a state after the dial.
    // Don't depend on the city dictionary knowing every market. This grouping is for rejection
    // only: it neither supplies artwork nor changes identity keys used by the logo cache.
    private static func placeholderBrand(_ name: String) -> String {
        if let affiliate = LiveTVMarketAffiliate(name) { return affiliate.network }
        let primary = LiveTVTMDbLogoMatcher.primaryKey(name)
        let words = LiveTVGuideStationIndex.words(of: primary)
        if words.count >= 2, let network = LiveTVCallSignData.networks[words[0]],
           let number = Int(words[1]), (1...99).contains(number),
           LiveTVCallSignData.networks(inWords: words).count == 1,
           !words.dropFirst(2).contains(where: LiveTVGuideStationData.genericCategoryWords.contains) {
            return network
        }
        return brandKey(name)
    }

    /// The same rule over bare (source, logo URL, channel name) triples, in catalogue order.
    static func placeholders<Entries: Sequence>(
        in entries: Entries
    ) -> Set<LiveTVPlaceholderLogo> where Entries.Element == (sourceID: String, url: URL, name: String) {
        var brands: [LiveTVPlaceholderLogo: Set<String>] = [:]
        var families: [LiveTVPlaceholderLogo: [[BrandSignature]]] = [:]
        var placeholders = Set<LiveTVPlaceholderLogo>()
        for entry in entries where !entry.name.hasPrefix("#") {
            let brand = placeholderBrand(entry.name)
            guard !brand.isEmpty else { continue }
            let logo = LiveTVPlaceholderLogo(sourceID: entry.sourceID, url: entry.url)
            if placeholders.contains(logo) { continue }
            guard brands[logo, default: []].insert(brand).inserted else { continue }
            // The new brand joins every family it is related to, merging them; otherwise it starts its own.
            let signature = BrandSignature(entry.name)
            var merged = [signature]
            var rest: [[BrandSignature]] = []
            for family in families[logo, default: []] {
                if family.contains(where: { $0.isRelated(to: signature) }) { merged += family } else { rest.append(family) }
            }
            rest.append(merged)
            if rest.count >= minimumBrandKeys {
                placeholders.insert(logo)
                brands[logo] = nil
                families[logo] = nil
            } else {
                families[logo] = rest
            }
        }
        return placeholders
    }

    /// What decides whether two brands sharing a logo are one brand's spellings: the first distinctive word of the name, the
    /// initials of its words, and the category words that make a network's own channel ("NBC Sports", "NBC News").
    struct BrandSignature: Equatable {
        let lead: String
        let initials: String?
        let categories: Set<String>

        init(_ name: String) {
            let words = LiveTVGuideStationIndex.words(of: LiveTVTMDbLogoMatcher.primaryKey(Self.droppingGroupPrefix(name)))
                .drop { $0 == "the" }
            lead = words.first { !LiveTVGuideStationData.genericCategoryWords.contains($0) } ?? words.first ?? ""
            initials = words.count >= 2 ? String(words.compactMap(\.first)) : nil
            categories = Set(words).intersection(Self.subBrandWords)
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

        /// The same category words, and: the same lead word ("disney junior", "disney jr"), one lead a stem of the other
        /// ("america heroes", "american heroes"; four letters at least), or one name the initials of the other ("ahc",
        /// "american heroes channel").
        func isRelated(to other: BrandSignature) -> Bool {
            guard !lead.isEmpty, !other.lead.isEmpty, categories == other.categories else { return false }
            if lead == other.lead || lead == other.initials || other.lead == initials { return true }
            let (short, long) = lead.count <= other.lead.count ? (lead, other.lead) : (other.lead, lead)
            return short.count >= Self.minimumStem && long.hasPrefix(short)
        }

        static let minimumStem = 4
    }
}

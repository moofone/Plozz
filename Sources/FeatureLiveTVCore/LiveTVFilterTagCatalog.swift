import Foundation

/// A tag a favourite filter can require: the mockup's curated vocabulary, never free text.
/// `Arabic` is both a region and a language and is one tag (the mockup keys tags by identifier), listed in both sections.
public struct LiveTVFilterTag: Hashable, Sendable {
    public enum Section: String, CaseIterable, Sendable {
        case genre, sport, channels, countryRegion, region, language, network

        /// The section title the tag picker shows.
        public var title: String {
            switch self {
            case .genre: "Genre"
            case .sport: "Sport"
            case .channels: "Channels"
            case .countryRegion: "Country & Region"
            case .region: "Region"
            case .language: "Language"
            case .network: "Network"
            }
        }
    }

    public let id: String
    public let title: String
    public let section: Section
    /// The name used inside a filter's auto-generated name ("UK", "Favourites"), as the mockup abbreviates it.
    public let shortTitle: String
}

/// The tag vocabulary (the mockup's `TAG_SECTIONS`), its identifiers and the suggested list.
public enum LiveTVFilterTagCatalog {
    /// The mockup's `tagId`: lower case, `&` → "and", `+` → "plus", everything else non-alphanumeric → "-".
    public static func tagID(_ title: String) -> String {
        var result = ""
        var pendingSeparator = false
        for character in title.lowercased() {
            let piece: String
            switch character {
            case "&": piece = "and"
            case "+": piece = "plus"
            default:
                if character.isASCII, character.isLetter || character.isNumber { piece = String(character) } else { pendingSeparator = true; continue }
            }
            if pendingSeparator, !result.isEmpty { result += "-" }
            pendingSeparator = false
            result += piece
        }
        return result
    }

    /// A region tag's identifier: "region-" and the place's slug, so a place never collides with a country or a network.
    public static func regionTagID(_ place: String) -> String { "region-" + tagID(place) }

    public static let favouriteChannelsID = tagID("Favourite Channels")
    public static let recentlyWatchedID = tagID("Recently Watched")
    public static let liveEventsID = tagID("Live Events")
    public static let ultraHDID = tagID("4K")
    public static let twentyFourSevenID = tagID("24/7")
    public static let radioID = tagID("Radio")
    public static let payPerViewID = tagID("Pay-per-view")

    /// Tags decided from the live favourites and recents, never from the lineup build.
    public static let liveTagIDs: Set<String> = [favouriteChannelsID, recentlyWatchedID]

    private static let abbreviations = ["Favourite Channels": "Favourites", "United Kingdom": "UK", "United States": "US"]

    private static let sectionTitles: [(Tag.Section, [String])] = [
        (.genre, ["Sports", "Movies", "Entertainment", "News", "Kids", "Family", "Documentary", "Music", "Comedy", "Drama", "Reality",
                  "Lifestyle", "Food", "Nature", "History", "Religion"]),
        (.sport, ["Football", "Formula 1", "Motorsport", "Golf", "Tennis", "Cricket", "Rugby", "Basketball", "American Football",
                  "Ice Hockey", "Baseball", "Boxing & MMA", "Cycling", "Darts & Snooker"]),
        (.channels, ["Favourite Channels", "Recently Watched", "Live Events", "4K", "24/7", "Radio", "Pay-per-view"]),
        (.countryRegion, ["United Kingdom", "Ireland", "United States", "Canada", "Australia", "New Zealand", "France", "Germany", "Spain",
                          "Italy", "Portugal", "Netherlands", "Belgium", "Switzerland", "Austria", "Sweden", "Norway", "Denmark",
                          "Finland", "Poland", "Turkey", "Greece", "India", "Pakistan", "Brazil", "Mexico", "Argentina", "Philippines",
                          "Israel", "Saudi Arabia", "Africa", "Arabic", "Latin America", "Balkans"]),
        (.region, LiveTVPlaceNames.tagPlaces),
        (.language, ["English", "Arabic", "Spanish", "German", "Turkish", "French", "Dutch", "Italian", "Portuguese", "Polish", "Greek",
                     "Russian", "Persian", "Hindi", "Urdu", "Punjabi", "Tamil", "Swedish"])
    ]

    /// The fixed Network list the vocabulary used to have. Networks are derived from the lineup now (`LiveTVNetworkFamilies`); these
    /// titles only keep the old tag identifiers resolving, and a derived network with the same key reuses its identifier.
    static let legacyNetworkTitles = [
        "Sky", "BBC", "ITV", "Channel 4", "Now TV", "TNT Sports", "Eurosport", "DAZN", "ESPN", "beIN Sports", "Canal+", "SuperSport",
        "Paramount+", "Discovery", "National Geographic", "Comedy Central", "CNN", "Fox", "NBC", "DStv", "CBC", "CTV", "TSN", "Sportsnet"
    ]

    /// A derived network's identifier starts with this ("network-citytv"); the former fixed networks keep their plain identifiers.
    public static let networkIDPrefix = "network-"
    private typealias Tag = LiveTVFilterTag

    /// Every tag, in the picker's section order.
    public static let all: [LiveTVFilterTag] = sectionTitles.flatMap { section, titles in
        titles.map {
            LiveTVFilterTag(id: section == .region ? regionTagID($0) : tagID($0), title: $0, section: section, shortTitle: abbreviations[$0] ?? $0)
        }
    }

    private static let byID: [String: LiveTVFilterTag] = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })

    private static let legacyNetworkByID: [String: LiveTVFilterTag] = Dictionary(
        uniqueKeysWithValues: legacyNetworkTitles.map {
            (tagID($0), LiveTVFilterTag(id: tagID($0), title: $0, section: .network, shortTitle: $0))
        })

    /// The tag for an identifier: a vocabulary tag, a former fixed network, or a derived network. A derived network's real title is
    /// the lineup's (`LiveTVChannelTagIndex.networkTitles`); the one given here is read from the identifier, for a lineup not loaded yet.
    public static func tag(id: String) -> LiveTVFilterTag? {
        if let known = byID[id] ?? legacyNetworkByID[id] { return known }
        guard id.hasPrefix(networkIDPrefix), id.count > networkIDPrefix.count else { return nil }
        return derivedNetworkTag(id: id, title: String(id.dropFirst(networkIDPrefix.count)).uppercased())
    }

    /// A derived network's tag with the title the lineup gives it.
    public static func derivedNetworkTag(id: String, title: String) -> LiveTVFilterTag {
        LiveTVFilterTag(id: id, title: title, section: .network, shortTitle: title)
    }

    public static func tags(in section: LiveTVFilterTag.Section) -> [LiveTVFilterTag] { all.filter { $0.section == section } }

    /// The mockup's quick picks, before they are filtered to what the lineup has.
    static let suggestedTitles = ["Favourite Channels", "Recently Watched", "Live Events", "United Kingdom", "Sports", "Football",
                                  "Formula 1", "News", "Movies", "Family", "Kids", "4K"]

    /// The name of a filter: its tags' short names joined with " · ", as the mockup names a saved filter.
    /// `networkTitles` holds the lineup's titles of derived networks (tag identifier → title).
    public static func name(for tagIDs: [String], networkTitles: [String: String] = [:]) -> String {
        tagIDs.compactMap { networkTitles[$0] ?? tag(id: $0)?.shortTitle }.joined(separator: " · ")
    }
}

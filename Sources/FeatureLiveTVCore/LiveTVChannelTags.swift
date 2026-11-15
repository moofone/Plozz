import CoreModels
import Foundation

/// One thing a Live TV channel can be filtered by.
///
/// A channel carries many tags at once: a kids' documentary channel from the
/// UK in Ultra HD has four. `value` is a stable lower-case key, not display text.
public struct LiveTVChannelTag: Hashable, Sendable {
    public enum Facet: String, CaseIterable, Sendable {
        /// What the entry is: `24/7`, `radio`, `event`, `ppv`, `live`, `upcoming`.
        case kind
        case genre
        case sport
        case league
        /// A `LiveTVRegionMetadata` country code.
        case country
        /// A `LiveTVRegionMetadata` language code.
        case language
        /// A broad region that is not a country.
        case region
        case quality
        /// A word the lineup itself uses often, such as a network's name.
        case word
    }

    public let facet: Facet
    public let value: String

    public init(_ facet: Facet, _ value: String) {
        self.facet = facet
        self.value = value
    }
}

/// The curated vocabulary: which words in a name or category mean which tags.
enum LiveTVChannelTagVocabulary {
    typealias Tag = LiveTVChannelTag

    /// The tags `labels` and the entry's `words` support. Words are as ``LiveTVChannelSearchIndex/terms(_:)`` makes them.
    static func tags(
        labels: LiveTVChannelLabels, category: LiveTVCategoryLabels?, words: some Sequence<String>,
        isAdult: Bool = false
    ) -> Set<Tag> {
        var tags = Set<Tag>()
        switch labels.kind {
        case .loop: tags.insert(Tag(.kind, "24/7"))
        case .radio: tags.insert(Tag(.kind, "radio"))
        case .event: tags.insert(Tag(.kind, "event"))
        case .channel, .divider: break
        }
        switch labels.eventStatus {
        case .live: tags.insert(Tag(.kind, "live"))
        case .upcoming: tags.insert(Tag(.kind, "upcoming"))
        case .empty, .ended, nil: break
        }
        if labels.isUltraHD { tags.insert(Tag(.quality, "4k")) }
        if let country = labels.country { tags.insert(Tag(.country, country)) }
        switch category?.group {
        case .language(let language): tags.insert(Tag(.language, language))
        case .region(let region): tags.insert(Tag(.region, region))
        case .country, .ultraHD, .other, nil: break
        }
        for word in words {
            if let found = byWord[word] { tags.formUnion(found) }
        }
        // The provider's own flag decides; the words only cover providers that set none.
        if isAdult { tags.insert(adult) }
        if tags.contains(adult) {
            // Whatever else its name says, an adult entry is never offered as children's or family viewing.
            tags.remove(Tag(.genre, "kids"))
            tags.remove(Tag(.genre, "family"))
        }
        return tags
    }

    /// The words that mean `tag`, for matching what a viewer types.
    static func aliases(of tag: Tag) -> [String] { aliasesByTag[tag] ?? [] }

    static let adult = Tag(.genre, "adult")

    private static let genre: [(String, [String])] = [
        ("kids", ["KIDS", "KID", "CARTOON", "CARTOONS", "JUNIOR", "NICKELODEON", "NICK", "BOOMERANG", "CBEEBIES", "CBBC",
                  "KINDEREN", "KINDER", "ENFANTS", "BAMBINI", "DZIECI", "INFANTIL", "CRIANCAS", "COCUKLAR", "BARN"]),
        ("news", ["NEWS", "CNN", "CNBC", "BLOOMBERG", "JAZEERA", "NOTICIAS", "NACHRICHTEN", "INFORMACYJNE", "LAJME"]),
        ("movies", ["MOVIE", "MOVIES", "CINEMA", "FILM", "FILMS", "FILME", "KINO", "PELICULAS", "HBO", "STARZ"]),
        ("documentary", ["DOCUMENTARY", "DOCUMENTARIES", "DISCOVERY", "NATGEO", "GEOGRAPHIC", "DOKU", "DOKUMENTAR",
                         "DOCUMENTARIO", "DOCUMENTAIRE"]),
        ("music", ["MUSIC", "MTV", "MUSIK", "MUSICA", "MUSIQUE"]),
        ("entertainment", ["ENTERTAINMENT", "UNTERHALTUNG"]),
        ("comedy", ["COMEDY", "COMEDIE"]),
        ("drama", ["DRAMA"]),
        ("crime", ["CRIME", "INVESTIGATION"]),
        ("cooking", ["COOKING", "FOOD", "KITCHEN", "CUISINE", "GOURMET"]),
        ("history", ["HISTORY", "HISTORIA", "HISTOIRE"]),
        ("nature", ["NATURE", "ANIMAL", "ANIMALS", "WILD", "WILDLIFE"]),
        ("travel", ["TRAVEL"]),
        ("lifestyle", ["LIFESTYLE", "HOME", "GARDEN"]),
        ("religion", ["RELIGION", "RELIGIOUS", "ISLAM", "ISLAMIC", "QURAN", "CHRISTIAN", "GOSPEL"]),
        ("family", ["FAMILY", "FAMILIE", "FAMILIA", "FAMILLE", "FAMIGLIA"]),
        ("shopping", ["SHOPPING", "QVC"]),
        // Not `ADULT` or `SEX`: in a lineup those are mostly Adult Swim and series titles.
        ("adult", ["XXX", "18+", "PORN", "EROTIC", "BRAZZERS", "HUSTLER", "DORCEL", "PLAYBOY", "PENTHOUSE"]),
        ("sport", ["SPORT", "SPORTS", "SPORTSNET", "EUROSPORT", "ESPN", "ESPN+", "BEIN", "DAZN", "TSN", "DEPORTES",
                   "DESPORTO", "SPOR"])
    ]

    /// Every sport is also the `sport` genre.
    private static let sport: [(String, [String])] = [
        ("soccer", ["SOCCER", "FUTBOL", "FUSSBALL", "CALCIO"]),
        ("football", ["FOOTBALL"]),
        ("basketball", ["BASKETBALL", "HOOPS"]),
        ("baseball", ["BASEBALL"]),
        ("hockey", ["HOCKEY"]),
        ("fight", ["FIGHT", "FIGHTS", "BOXING", "MMA", "WRESTLING", "GRAPPLING"]),
        ("motorsport", ["MOTORSPORT", "RACING", "FORMULA", "MOTOGP", "NASCAR", "INDYCAR"]),
        ("golf", ["GOLF"]),
        ("tennis", ["TENNIS"]),
        ("cricket", ["CRICKET"]),
        ("rugby", ["RUGBY"]),
        ("cycling", ["CYCLING"])
    ]

    /// Every league is also its sport.
    private static let league: [(String, String, [String])] = [
        ("nba", "basketball", ["NBA"]),
        ("wnba", "basketball", ["WNBA"]),
        ("ncaab", "basketball", ["NCAAB", "NCAAM", "NCAAW"]),
        ("mlb", "baseball", ["MLB"]),
        ("milb", "baseball", ["MILB"]),
        ("nhl", "hockey", ["NHL"]),
        ("nfl", "football", ["NFL"]),
        ("ncaaf", "football", ["NCAAF"]),
        ("mls", "soccer", ["MLS"]),
        ("epl", "soccer", ["EPL"]),
        ("uefa", "soccer", ["UEFA"]),
        ("laliga", "soccer", ["LALIGA"]),
        ("bundesliga", "soccer", ["BUNDESLIGA"]),
        ("ufc", "fight", ["UFC"]),
        ("wwe", "fight", ["WWE"]),
        ("f1", "motorsport", ["F1"]),
        ("pga", "golf", ["PGA"]),
        ("atp", "tennis", ["ATP", "WTA"])
    ]

    private static let kind: [(String, [String])] = [("ppv", ["PPV"])]

    private static let byWord: [String: [Tag]] = {
        var result: [String: [Tag]] = [:]
        for (value, words) in genre { for word in words { result[word, default: []].append(Tag(.genre, value)) } }
        for (value, words) in kind { for word in words { result[word, default: []].append(Tag(.kind, value)) } }
        let sportGenre = Tag(.genre, "sport")
        for (value, words) in sport {
            for word in words { result[word, default: []] += [Tag(.sport, value), sportGenre] }
        }
        for (value, itsSport, words) in league {
            for word in words { result[word, default: []] += [Tag(.league, value), Tag(.sport, itsSport), sportGenre] }
        }
        return result
    }()

    /// Each tag's own words. A league's word is not an alias of its sport.
    private static let aliasesByTag: [Tag: [String]] = {
        var result: [Tag: [String]] = [:]
        for (value, words) in genre { result[Tag(.genre, value)] = words }
        for (value, words) in kind { result[Tag(.kind, value)] = words }
        for (value, words) in sport { result[Tag(.sport, value)] = words }
        for (value, _, words) in league { result[Tag(.league, value)] = words }
        return result
    }()
}

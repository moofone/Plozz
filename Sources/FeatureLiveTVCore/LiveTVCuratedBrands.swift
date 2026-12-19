import Foundation

/// One brand in the curated table: the comparison key and the identifiers of its logo sources.
/// IDs only, never images.
public struct LiveTVCuratedBrand: Equatable, Sendable {
    /// The brand's `LiveTVTMDbLogoMatcher.collapsedKey`.
    public let key: String
    public let tmdbNetworkID: Int?
    public let wikidataQID: String?
    /// The entry also covers names that continue with other words ("STARZ ENCORE BLACK" for `STARZ`). Such an entry applies only
    /// when the generic rules found nothing; an entry without it applies to the exact brand and beats every heuristic.
    public let acceptsDescriptors: Bool
    /// The entry applies only to a channel of this country ("TV5" is Québec's for a Canadian channel and the Philippines' for another).
    public let country: String?
}

/// The bundled curated brand table: our own data, licence-clean, built from the provider export's unmatched channels.
///
/// It only adds aliases the generic matcher cannot derive; the matcher stays generic. Its lookup comes right after the user's
/// override. Every entry was verified on 2026-11-16 against TMDB (name, origin country, a logo exists) or Wikidata (a `P154` logo
/// image exists, country `P17`); the evidence is the comment on its line. A network that TMDB lists only under another name or not at all
/// is given by its Wikidata item. Items verified as having no logo image (Tennis Channel, Télémagino) are deliberately absent.
public enum LiveTVCuratedBrands {
    static let entries: [String: LiveTVCuratedBrand] = Dictionary(
        uniqueKeysWithValues: table.map {
            let key = LiveTVTMDbLogoMatcher.collapsedKey($0.name)
            return (key, LiveTVCuratedBrand(key: key, tmdbNetworkID: $0.tmdb, wikidataQID: $0.qid, acceptsDescriptors: $0.descriptors, country: $0.country))
        }
    )

    /// Entries whose brand continues with descriptor words, longest brand first when searching.
    static let descriptorKeys: [String] = entries.values.filter(\.acceptsDescriptors).map(\.key)

    struct Row {
        let name: String
        let tmdb: Int?
        let qid: String?
        let descriptors: Bool
        let country: String?
    }

    private static func row(_ name: String, tmdb: Int? = nil, qid: String? = nil, descriptors: Bool = false, country: String? = nil) -> Row {
        Row(name: name, tmdb: tmdb, qid: qid, descriptors: descriptors, country: country)
    }

    static let table: [Row] = [
        // Distinct numbered networks. Names, countries and original PNGs verified against
        // the public TMDB network pages (2026-12-16); do not fold into a parent brand.
        row("CTV 2", tmdb: 494, country: "CA"),                       // CTV Two
        row("FOX SPORTS 1", tmdb: 2317, country: "US"),              // FS1
        row("FOX SPORTS 2", tmdb: 875, country: "US"),               // Fox Sports 2
        row("ESPN2", tmdb: 70, country: "US"),                       // ESPN2
        // Canada: brands the same on both sides of the border, or that TMDB lists only under a foreign origin (verified 2026-11-16)
        row("A&E CANADA", tmdb: 129),                                  // TMDB 129 "A&E", US, logo; A&E Canada carries the A&E logo
        row("NBA TV", tmdb: 301),                                      // TMDB 301 "NBA TV", US, logo; "NBA TV Canada" carries it
        row("MAV TV", tmdb: 796),                                      // TMDB 796 "MAVTV", US, logo
        row("SPORTSMAN", tmdb: 957),                                   // TMDB 957 "Sportsman Channel", US, logo
        row("TCM", tmdb: 408),                                         // TMDB 408 "Turner Classic Movies", US, logo
        row("UNIVISION", tmdb: 28),                                    // TMDB 28 "Univision", US, logo (2447 is Puerto Rico's: two origins make the plain name a tie)
        row("VISION", tmdb: 237, country: "CA"),                       // TMDB 237 "VisionTV", CA, logo; the channel's current short name
        row("AHC", tmdb: 1430),                                        // TMDB 1430 "AHC", US, logo
        row("BABY TV", tmdb: 5770),                                    // TMDB 5770 "BabyTV", GB, logo (Wikidata Q2014847 agrees)
        row("CGTN", tmdb: 6360),                                       // TMDB 6360 "CGTN", CN, logo
        row("EWTN", tmdb: 6726),                                       // TMDB 6726 "EWTN", US, logo
        row("FRANCE 24", tmdb: 8148),                                  // TMDB 8148 "France 24", FR, logo
        row("DISCOVERY VELOCITY", tmdb: 435),                          // TMDB 435 "Velocity", US, logo; Discovery Velocity is Canada's licensee of the same brand
        row("CRIME + INVESTIGATION", tmdb: 2392, country: "CA"),         // TMDB 2392 "Crime + Investigation", GB, logo; 2393 (AU) and 1402 (IT) make the plain name a tie; Canada carries the original brand
        row("CANAL SAVOIR", tmdb: 2798),                               // TMDB 2798 "Savoir média", CA, logo; Canal Savoir is its channel
        row("ICI", tmdb: 141, descriptors: true, country: "CA"),       // TMDB 141 "ICI Radio-Canada Télé", CA, logo; "ICI MONTREAL", "ICI VANCOUVER", "ICI TELEVISION", "ICI RADIO TELE TORONTO"
        row("NOOVO", tmdb: 4161, descriptors: true),                   // TMDB 4161 "Noovo", CA, logo; "NOOVO V-TELE"
        row("TV5", tmdb: 1533, country: "CA"),                         // TMDB 1533 "TV5 Québec Canada", CA, logo; "TV5 HD", "TV 5 QUÉBEC" (the Philippines' 42 and Finland's 6736 are other TV5s)
        row("TV5 MONDE", tmdb: 2922, descriptors: true),               // TMDB 2922 "TV5Monde", FR, logo; "TV5 MONDE INFO", "TV5 MONDE STYLE"
        row("CITY NEWS", qid: "Q5122969", descriptors: true, country: "CA"), // Wikidata Q5122969 "CityNews", CA, P154; "CITY NEWS TORONTO ON", "CITYNEWS 24/7"
        row("CITY NEWS TORONTO ON", qid: "Q5122969", country: "CA"),  // same item; "ON" is not in the place list because it is also a word
        row("TRACE URBAN", qid: "Q1755296"),                           // Wikidata Q1755296 "Trace Urban", P154 (Africa, Naija and Toca have no Wikidata item)
        row("MEZZO", qid: "Q854003", descriptors: true),               // Wikidata Q854003 "Mezzo TV", FR, P154; "MEZZO LIVE HD"
        row("MUSIC PLUS", qid: "Q3328571", country: "CA"),             // Wikidata Q3328571 "MusiquePlus", CA (Q16), P154; the French channel written "MUSIC PLUS"
        row("ENGLISH CLUB TV", qid: "Q2152911"),                       // Wikidata Q2152911 "English Club TV", P154
        row("CTV NEWS LIVE EVENTS", tmdb: 673, descriptors: true),      // TMDB 673 "CTV News Channel", CA, logo; 6 channels "CTV NEWS LIVE EVENTS 1-6"
        row("SPORTSNET PPV", tmdb: 1019),                              // TMDB 1019 "Sportsnet", CA, logo; "CA EN: SPORTSNET PPV HD" (a channel, not a PPV group)
        row("SUPER CHANNEL", tmdb: 783, qid: "Q1325023", descriptors: true, country: "CA"), // TMDB 783 + Wikidata Q1325023 "Super Channel (Canada)", CA, P154 (PD)
        row("ICI TELE", tmdb: 141, descriptors: true),                  // TMDB 141 "ICI Radio-Canada Télé", CA, logo; 9 regional "ICI TELE <city>" channels
        row("RDI", tmdb: 2290),                                        // TMDB 2290 "ICI RDI", CA, logo
        row("TSN", tmdb: 641, descriptors: true),                       // TMDB 641 "The Sports Network", CA, logo (verified 2026-11-16); TSN 1-5, "TSN RDS EXTRA n"
        row("CRAVE", tmdb: 1344, descriptors: true),                    // TMDB 1344 "Crave", CA, logo; "CRAVE 1 / TMN 1" ×4
        row("TELETOON FRENCH", tmdb: 83),                              // TMDB 83 "Teletoon", CA, logo
        // US: NBCUniversal feeds written "NBC <network>"
        row("NBC TELEMUNDO", tmdb: 193),                               // TMDB 193 "Telemundo", US, logo; 14 Telemundo stations written "NBC (KDEN) TELEMUNDO"
        row("NBC NEWS NOW", qid: "Q123488148"),                        // Wikidata Q123488148 "NBC News Now", P154; 7 channels
        row("NBC SPORTS", qid: "Q3046048", descriptors: true),         // Wikidata Q3046048 "NBC Sports", US, P154; NBC SPORTS NOW ×5, regional "NBC SPORTS <region> PLUS" ×6
        row("FOX NEWS", tmdb: 45, descriptors: true),                   // TMDB 45 "Fox News Channel", US, logo; FOX NEWS is its own brand and must never take FOX's logo
        row("NBC OXYGEN", tmdb: 132),                                  // TMDB 132 "Oxygen", US, logo; "NBC OXYGEN (WEST)"
        row("NBC CNBC", tmdb: 175),                                    // TMDB 175 "CNBC", US, logo
        row("NBC E", tmdb: 76),                                        // TMDB 76 "E!", US, logo
        row("NBC SYFY", tmdb: 77),                                     // TMDB 77 "Syfy", US, logo
        row("NBC USA NETWORK", tmdb: 30),                              // TMDB 30 "USA Network", US, logo
        row("NBC BRAVO", tmdb: 74),                                    // TMDB 74 "Bravo", US, logo
        row("NBC GOLF", tmdb: 420),                                    // TMDB 420 "Golf Channel", US, logo ("NBC GOLF" and "NBC GOLF CHANNEL")
        row("NBC MS NOW", tmdb: 8703),                                 // TMDB 8703 "MS NOW", US, logo
        // US: carriers and regional sports
        // Rochester's P154 is the shared Spectrum News 1 mark, not NY1, News 13 or the parent service.
        row("SPECTRUM NEWS 1", qid: "Q8045983", descriptors: true, country: "US"),
        row("FOX SPORTS", qid: "Q75776", descriptors: true, country: "US"), // US national brand, not the regional family
        row("FOX SOUL", qid: "Q105081974"),                            // Wikidata Q105081974 "Fox Soul", US, P154
        row("FOX WEATHER", qid: "Q107431409"),                         // Wikidata Q107431409 "Fox Weather", P154; 7 channels
        row("MSG", tmdb: 227, descriptors: true),                       // TMDB 227 "MSG", US, logo; "MSG ALT-1…3", "MSG SPORTSNET"
        row("BIG TEN NETWORK", tmdb: 917, descriptors: true),           // TMDB 917 "Big Ten Network", US, logo; "BIG TEN NETWORK OVERFLOW 2-4"
        row("BTN", tmdb: 917),                                         // same network, the provider's abbreviation
        row("NESN", qid: "Q3338942", descriptors: true),                // Wikidata Q3338942 "New England Sports Network", US, P154
        row("COURT TV", tmdb: 4138, descriptors: true),                 // TMDB 4138 "Court TV", US, logo
        // US: premium cable families ("STARZ ENCORE BLACK", "SHOWTIME NEXT", "CINEMAX ACTION", "HBO HITS EAST")
        row("STARZ", tmdb: 318, qid: "Q2422698", descriptors: true),    // TMDB 318 + Wikidata Q2422698 "Starz", US, P154 (PD)
        row("SHOWTIME", tmdb: 67, qid: "Q23589", descriptors: true),    // TMDB 67 + Wikidata Q23589 "Showtime", US, P154 (PD)
        row("CINEMAX", tmdb: 359, qid: "Q249892", descriptors: true),   // TMDB 359 + Wikidata Q249892 "Cinemax", US, P154 (PD)
        row("HBO", tmdb: 49, qid: "Q23633", descriptors: true),         // TMDB 49 + Wikidata Q23633 "HBO", US, P154 (PD)
        row("EPIX", tmdb: 922, descriptors: true),                      // TMDB 922 "Epix", US, logo
        row("TUDN", qid: "Q6156913", descriptors: true),                // Wikidata Q6156913 "Univision Deportes Network", US, P154; "TUDN EXTRA 1-11"
        row("ZONA TUDN", qid: "Q6156913"),                             // same
        row("DAZN", tmdb: 2558, qid: "Q30133334", descriptors: true),   // TMDB 2558 + Wikidata Q30133334 "DAZN", P154 (PD)
        row("MLB NETWORK", tmdb: 748, descriptors: true),               // TMDB 748 "MLB Network", US, logo; "MLB NETWORK ALT."
        row("BET", tmdb: 24, qid: "Q880256", descriptors: true),        // TMDB 24 + Wikidata Q880256 "BET", US, P154 (PD)
        row("OXYGEN TRUE CRIME", tmdb: 132),                           // TMDB 132 "Oxygen", US, logo
        row("CNNI", tmdb: 373, qid: "Q1282786"),                        // TMDB 373 + Wikidata Q1282786 "CNN International", P154 (PD)
        row("BBC NEWS", tmdb: 375),                                    // TMDB 375 "BBC News", GB, logo (carried on US lineups)
        row("SKY NEWS", tmdb: 480),                                    // TMDB 480 "Sky News", GB, logo
        row("THE MOVIE CHANNEL", tmdb: 651, descriptors: true),         // TMDB 651 "The Movie Channel", US, logo; "THE MOVIE CHANNEL XTRA"
        // Verified global/US/GB/FR Wikidata brands (P154 + Commons PD/CC BY-SA verified 2026-12-06)
        row("PBS", qid: "Q215616", descriptors: true, country: "US"),   // Wikidata Q215616 "PBS", US, P154 (PD); avoids WHUT-TV station photo
        row("CBS NEWS", qid: "Q861764", descriptors: true, country: "US"), // Wikidata Q861764 "CBS News", US, P154 (PD); regional CBS News feeds
        row("AMC", qid: "Q294660", descriptors: true),                  // Wikidata Q294660 "AMC", US, P154 (PD); AMC+, AMC Thrillers
        row("ESPN+", qid: "Q46996011", descriptors: true),              // Wikidata Q46996011 "ESPN+", US, P154 (PD)
        row("ESPN", qid: "Q217776", descriptors: true, country: "US"),  // Wikidata Q217776 "ESPN", US, P154 (PD); fallback for ESPN Ocho, etc.
        row("ABC NEWS LIVE", qid: "Q2819007", descriptors: true),       // Wikidata Q2819007 "ABC News Live", P154 (PD)
        row("MARQUEE SPORTS NETWORK", qid: "Q65121496", descriptors: true), // Wikidata Q65121496 "Marquee Sports Network", P154 (PD)
        row("COOKING CHANNEL", qid: "Q2711805"),                        // Wikidata Q2711805 "Cooking Channel", P154 (PD)
        row("NAT GEO WILD", tmdb: 1043, qid: "Q138709", descriptors: true), // TMDB 1043 + Wikidata Q138709 "Nat Geo Wild", P154 (PD)
        row("DISCOVERY SCIENCE", qid: "Q3602222", descriptors: true),   // Wikidata Q3602222 "Discovery Science", P154 (PD)
        row("SCIENCE CHANNEL", qid: "Q845056"),                         // Wikidata Q845056 "Science Channel", P154 (PD)
        row("DISCOVERY TURBO", qid: "Q5281982"),                        // Wikidata Q5281982 "Discovery Turbo", P154 (PD)
        row("LOVE NATURE", qid: "Q3347892", descriptors: true),         // Wikidata Q3347892 "Love Nature", P154 (PD)
        row("STINGRAY", qid: "Q3094527", descriptors: true),            // Wikidata Q3094527 "Stingray Music", P154 (PD)
        row("BEIN SPORTS", qid: "Q13473", descriptors: true),           // Wikidata Q13473 "beIN Sports", P154 (PD)
        row("BEIN SPORT", qid: "Q13473", descriptors: true),            // singular spelling
        row("BEIN MAX", qid: "Q13473", descriptors: true),              // beIN Sports Max
        row("EUROSPORT", qid: "Q21484379", descriptors: true),          // Wikidata Q21484379 "Eurosport", P154 (PD) (also covers "EURO SPORT")
        row("NETFLIX", qid: "Q907311", descriptors: true),              // Wikidata Q907311 "Netflix", P154 (PD)
        row("HULU", qid: "Q1630304", descriptors: true),                // Wikidata Q1630304 "Hulu", P154 (PD)
        row("HBO MAX", qid: "Q65359104", descriptors: true),            // Wikidata Q65359104 "HBO Max", P154 (PD)
        row("DISNEY+", qid: "Q54958752", descriptors: true),            // Wikidata Q54958752 "Disney+", P154 (PD)
        row("APPLE TV+", qid: "Q62446736", descriptors: true),          // Wikidata Q62446736 "Apple TV+", P154 (PD)
        row("PRIME VIDEO", qid: "Q4740856", descriptors: true),         // Wikidata Q4740856 "Prime Video", P154 (PD)
        row("AMAZON PRIME", qid: "Q4740856", descriptors: true),        // same brand
        row("PARAMOUNT+", qid: "Q27903045", descriptors: true),         // Wikidata Q27903045 "Paramount+", P154 (PD)
        row("TENNIS CHANNEL", qid: "Q2747964", descriptors: true),      // Wikidata Q2747964 "Tennis Channel", P154 (PD)
        row("VIAPLAY", qid: "Q18246842", descriptors: true),            // Wikidata Q18246842 "Viaplay", P154 (PD)
        row("BLOOMBERG", tmdb: 666, qid: "Q13975", descriptors: true),  // TMDB 666 + Wikidata Q13975 "Bloomberg Television", P154 (PD)
        row("E!", qid: "Q830215"),                                      // Wikidata Q830215 "E!", P154 (PD); avoids Q3045680 Bravo logo in FR
        // GB verified Wikidata brand families
        row("SKY SPORTS", qid: "Q1340204", descriptors: true, country: "GB"), // Wikidata Q1340204 "Sky Sports", GB, P154 (PD)
        row("SKY CINEMA", qid: "Q2033167", descriptors: true, country: "GB"), // Wikidata Q2033167 "Sky", GB, P154 (PD); sub-channels lack P154
        row("SKY", qid: "Q2033167", descriptors: true, country: "GB"),  // Wikidata Q2033167 "Sky", GB, P154 (PD); fallback after specific Sky channels
        row("ITV", qid: "Q220072", descriptors: true, country: "GB"),   // Wikidata Q220072 "ITV", GB, P154 (PD); fallback for ITV2/4/Be
        row("BBC RED BUTTON", qid: "Q795594", descriptors: true, country: "GB"), // Wikidata Q795594 "BBC Red Button", GB, P154 (PD)
        row("BBC IPLAYER", qid: "Q2557489", descriptors: true, country: "GB"), // Wikidata Q2557489 "BBC iPlayer", GB, P154 (PD)
        row("BFBS", qid: "Q81617", descriptors: true, country: "GB"),   // Wikidata Q81617 "BFBS", GB, P154 (PD)
        // FR verified Wikidata brand families
        row("BFM", qid: "Q517444", country: "FR"),                      // Wikidata Q517444 "BFM TV", FR, P154 (PD); beats BFM Business altLabel
        row("BEIN", qid: "Q13473", descriptors: true, country: "FR"),   // Wikidata Q13473 "beIN Sports", P154 (PD); BEIN OD / ACTION
        row("PARAMOUNT CHANNEL", qid: "Q47460738", descriptors: true, country: "FR"), // Wikidata Q47460738 "Paramount Network", P154 (PD)
        row("CANAL+", qid: "Q1032540", descriptors: true, country: "FR"), // Wikidata Q1032540 "Canal+", FR, P154 (PD); Canal+ Live 1..19, Box Office
        row("CINE+", qid: "Q125936151", descriptors: true, country: "FR"), // Wikidata Q125936151 "Ciné+ OCS", FR, P154 (PD)
        row("OCS", qid: "Q125936151", descriptors: true, country: "FR"), // Wikidata Q125936151 "Ciné+ OCS", FR, P154 (PD)
        row("ORANGE CINEMA", qid: "Q125936151", descriptors: true, country: "FR"), // same
        row("RMC SPORT", qid: "Q28494638", descriptors: true, country: "FR"), // Wikidata Q28494638 "RMC Sport", FR, P154 (CC BY-SA 4.0)
        row("RMC ACCESS SPORT", qid: "Q28494638", descriptors: true, country: "FR"), // same
        row("L'EQUIPE", qid: "Q1662140", descriptors: true, country: "FR"), // Wikidata Q1662140 "L'Équipe", FR, P154 (CC BY-SA 4.0)
        row("CSTAR", qid: "Q1952735", descriptors: true, country: "FR"), // Wikidata Q1952735 "CStar", FR, P154 (PD)
        // Canadian domestic (verified 2026-12-17 against TMDB confirmed.json and Wikidata P154 + Commons PD/CC-BY-SA)
        row("APTN", qid: "Q2821715", country: "CA"),
        row("BNN", qid: "Q1017576", country: "CA"),
        row("BUSINESS NEWS NETWORK", qid: "Q1017576", country: "CA"),
        row("CHCH", qid: "Q2407543", country: "CA"),
        row("TVO", qid: "Q3512565", country: "CA"),
        row("MUCH MUSIC", qid: "Q1857828", country: "CA"),
        row("PRISE 2", qid: "Q3403783", country: "CA"),
        row("DOCUMENTARY", qid: "Q3005427", country: "CA"),
        row("TEMOIN", qid: "Q4170565", country: "CA"),
        row("VRAK TV", qid: "Q641859", country: "CA"),
        row("CTV WILD", qid: "Q4764866", country: "CA"),
        row("FAMILY JUNIOR", tmdb: 1847, qid: "Q5282459", country: "CA"),
        row("CANAL INVESTIGATION", tmdb: 3294, country: "CA"),
        row("CITY", tmdb: 92, country: "CA"),                           // collapsedKey("CITY TV") == "city" covers both CITY and CITY TV
        row("NOOVOO", tmdb: 4161, descriptors: true, country: "CA"),
        row("TMN", tmdb: 1344, descriptors: true, country: "CA"),
        row("SPORTSN ET", tmdb: 1019, descriptors: true, country: "CA"),
        row("BBC CANADA", qid: "Q795538", country: "CA"),
        row("BBC FIRST", qid: "Q5629647", country: "CA"),
        row("BOOK TV", qid: "Q2910440", country: "CA"),
        row("SALT LIGHT", qid: "Q3546722", country: "CA"),
        row("JOYTV", qid: "Q5011244", country: "CA"),
        row("YES", tmdb: 2707, qid: "Q3003819", country: "CA"),
        row("CF JC", qid: "Q5010656", country: "CA"),
        row("THE FIGHT NETWORK", qid: "Q3071623", country: "CA"),
        row("WFN", qid: "Q28453102", country: "CA"),
        row("ASSEMBLEE NATIONALE", qid: "Q1492249", country: "CA"),
        row("LE CANAL DE L ASSEMBLEE", qid: "Q1492249", country: "CA"),
        row("PLANETE+ CANADA", qid: "Q531982", country: "CA"),
        row("TIVI 5", qid: "Q28197230", country: "CA"),
        row("TV ROGERS", qid: "Q374767", descriptors: true, country: "CA"),
        row("VU!", qid: "Q7943267", descriptors: true, country: "CA"),
        row("PRIME ASIA", qid: "Q55137543", country: "CA"),
        row("CBN", qid: "Q5153700", country: "CA"),
        row("WOWTV", qid: "Q7954110", country: "CA"),
        row("UNIVISION CANADA", qid: "Q3512228", country: "CA"),
        row("ZOOM CANADA", qid: "Q4654775", country: "CA"),
        // ATN & Multicultural (CA, verified 2026-12-17)
        row("ATN AASTHA", qid: "Q4662749", country: "CA"),
        row("ATN ABP NEWS", qid: "Q3630156", country: "CA"),
        row("ATN ARY NEWS", qid: "Q4653979", country: "CA"),
        row("ATN BANGLA", qid: "Q3350728", country: "CA"),
        row("ATN COLORS", qid: "Q3595312", descriptors: true, country: "CA"),
        row("ATN RISHTEY", qid: "Q7336083", country: "CA"),
        row("ATN DD INDIA", qid: "Q5204743", country: "CA"),
        row("ATN DD NEWS", qid: "Q349806", country: "CA"),
        row("ATN IBC TAMIL", qid: "Q12978896", country: "CA"),
        row("ATN MTV INDIA", qid: "Q756445", country: "CA"),
        row("ATN NEWS 18", qid: "Q19891764", country: "CA"),
        row("ATN", qid: "Q2819549", descriptors: true, country: "CA"),
        row("ARY DIGITAL", qid: "Q717759", country: "CA"),
        row("ARY QTV", qid: "Q4653987", country: "CA"),
        row("B4U CANADA", qid: "Q4834437", country: "CA"),
        row("BENFICA TV", qid: "Q4887579", country: "CA"),
        row("CCTV4-CHINA CENTRAL TV", qid: "Q923179", country: "CA"),
        row("CCTV ENTERTAINMENT", qid: "Q207936", country: "CA"),
        row("CINELATINO", qid: "Q3206411", country: "CA"),
        row("MEDIASET ITALIA CANADA", qid: "Q368151", country: "CA"),
        row("MEDIASET TGCOM 24", qid: "Q3875645", country: "CA"),
        row("MEGA COSMOS", qid: "Q6715335", country: "CA"),
        row("NDTV 24X7 CANADA", qid: "Q3403060", country: "CA"),
        row("RAI NEWS 24", qid: "Q125875", country: "CA"),
        row("SONY AATH", qid: "Q7562421", country: "CA"),
        row("THE AFRICA CHANNEL", qid: "Q7712777", country: "CA"),
        row("TVI INTERNATIONAL", qid: "Q3512549", country: "CA"),
        row("ZEE TAMIL", qid: "Q3532106", country: "CA"),
        row("TRACE TOCA", qid: "Q17640134"),
        row("TRACE", qid: "Q2838009", descriptors: true, country: "CA"),
        // Cross-border US / International (CA, verified 2026-12-17)
        row("A&E", tmdb: 129, country: "CA"),
        row("HLN", tmdb: 181, country: "CA"),
        row("MTV 2", tmdb: 17, qid: "Q3241928", country: "CA"),
        row("CNN INTERNATIONAL", tmdb: 373, qid: "Q1282786"),
        row("CNN NEWS", tmdb: 59, country: "CA"),
        row("CRIME & INVESTIGATION", tmdb: 2392, country: "CA"),
        row("CMT CANADA", tmdb: 377, country: "CA"),
        row("DISCOVERY CANADA", tmdb: 64, country: "CA"),
        row("TLC CANADA", tmdb: 84, country: "CA"),
        row("NAT GEO", tmdb: 43, country: "CA"),
        row("NICK", tmdb: 13, country: "CA"),
        row("E! ENTERTAINMENT", tmdb: 76, qid: "Q830215"),
        row("BOOMERANG", tmdb: 523, country: "CA"),
        row("DAYSTAR", tmdb: 659, qid: "Q827000", country: "CA"),
        row("DIY", tmdb: 625, qid: "Q1982556", country: "CA"),
        row("FYI", tmdb: 1080, country: "CA"),
        row("H2", tmdb: 849, country: "CA"),
        row("GSN", tmdb: 63, qid: "Q3243012", country: "CA"),
        row("GAME SHOW NETWORK", tmdb: 63, qid: "Q3243012", country: "CA"),
        row("THE WEATHER CHANNEL", tmdb: 306, qid: "Q2043935", country: "CA"),
        row("CW", tmdb: 71, country: "CA"),
        row("KTLA", tmdb: 134, qid: "Q1140873", country: "CA"),
        row("WGN", qid: "Q426594", country: "CA"),
        row("WSBK", qid: "Q3564793", country: "CA"),
        row("NASA", qid: "Q1818552", country: "CA"),
        row("RUSSIA TODAY", qid: "Q22868", country: "CA"),
        row("PRESS TV", qid: "Q912429", country: "CA"),
        row("KTO", qid: "Q539409", country: "CA"),
        row("CGTN FRANCAIS", tmdb: 6360),
        row("DISNEY JUNIOR FRANCE", tmdb: 281),
        row("SPIKE TV / PARAMOUNT", tmdb: 2076),
        row("FASHION TELEVISION CHANNEL", qid: "Q1330225", country: "CA"),
        row("FTV CANADA", qid: "Q1330225", country: "CA")
    ]
}

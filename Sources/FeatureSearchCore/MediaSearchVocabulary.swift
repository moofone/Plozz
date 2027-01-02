import CoreModels

/// The words ``MediaSearchPhrase`` knows. English only. Keys are lower-case, without
/// apostrophes, and with hyphens read as spaces ("sci-fi" is "sci fi").
enum MediaSearchVocabulary {
    enum Effect {
        /// A topic is called what the viewer called it unless it has a name here.
        case genre(MediaSearchFilters.Genre), kids, topic(Set<Int>, name: String? = nil), studio(MediaSearchFilters.Studio)
        case network(Set<Int>), language(String), order(MediaSearchFilters.Order), new
        case watch(MediaSearchFilters.WatchState), ownership(MediaSearchFilters.Ownership), fourK, kinds(Set<MediaItemKind>)
        case stars(ClosedRange<Double>), ageRatings(ClosedRange<MediaSearchFilters.AgeRating>), runtime(minimum: Int?, maximum: Int?)
        /// How long that is depends on the kind of title.
        case short, long
        /// Gives way to a year that is said as well.
        case old
        /// Understood, but nothing can filter by it yet.
        case unsupported
    }

    /// How strongly a word says that titles are being asked for rather than named.
    /// "The Lego Movie" is a name; "lego movies" is a request.
    enum Noun { case none, singular, plural }

    struct Term {
        var effects: [Effect]
        var noun = Noun.none
    }

    static let longestTerm = terms.keys.map { $0.split(separator: " ").count }.max() ?? 1

    static let terms: [String: Term] = {
        var terms: [String: Term] = [:]
        func add(_ phrases: [String], _ effects: Effect..., noun: Noun = .none) {
            for phrase in phrases { terms[phrase] = Term(effects: effects, noun: noun) }
        }

        add(["movie", "film"], .kinds([.movie]), noun: .singular)
        add(["movies", "films", "flicks"], .kinds([.movie]), noun: .plural)
        add(["show", "series", "tv", "television", "tv show", "tv series", "television show", "television series"],
            .kinds([.series]), noun: .singular)
        add(["shows", "tv shows", "television shows", "tv programs", "programs", "programmes"], .kinds([.series]), noun: .plural)
        add(["anything", "everything", "titles"], .kinds([]), noun: .plural)

        func genre(_ genre: MediaSearchFilters.Genre, _ words: [String], nouns: [String] = []) {
            add(words, .genre(genre))
            add(nouns, .genre(genre), noun: .plural)
        }
        genre(.action, ["action"])
        genre(.adventure, ["adventure"], nouns: ["adventures"])
        genre(.animation, ["animated", "animation", "cartoon"], nouns: ["cartoons", "animations"])
        genre(.comedy, ["comedy", "funny"], nouns: ["comedies"])
        genre(.crime, ["crime"])
        genre(.documentary, ["documentary", "doc"], nouns: ["documentaries", "docs"])
        genre(.drama, ["drama"], nouns: ["dramas"])
        genre(.family, ["family", "families", "whole family", "entire family"])
        genre(.fantasy, ["fantasy"])
        genre(.history, ["history", "historical"])
        genre(.horror, ["horror", "scary"], nouns: ["horrors"])
        genre(.music, ["music", "musical", "concert"], nouns: ["musicals", "concerts"])
        genre(.mystery, ["mystery", "whodunit"], nouns: ["mysteries", "whodunits"])
        genre(.reality, ["reality"])
        genre(.romance, ["romance", "romantic"], nouns: ["romances"])
        // Dictation spells it several ways.
        genre(.scienceFiction, ["sci fi", "scifi", "syfy", "sci fy", "sigh fi", "si fi", "science fiction"])
        genre(.thriller, ["thriller", "suspense"], nouns: ["thrillers"])
        genre(.war, ["war"])
        genre(.western, ["western"], nouns: ["westerns"])
        add(["rom com", "romcom", "romantic comedy"], .genre(.romance), .genre(.comedy))
        add(["rom coms", "romcoms", "romantic comedies"], .genre(.romance), .genre(.comedy), noun: .plural)
        add(["sitcom"], .genre(.comedy), .kinds([.series]), noun: .singular)
        add(["sitcoms"], .genre(.comedy), .kinds([.series]), noun: .plural)
        add(["docuseries"], .genre(.documentary), .kinds([.series]), noun: .plural)
        add(["anime"], .genre(.animation), .language("ja"))
        add(["k drama", "kdrama"], .genre(.drama), .language("ko"), .kinds([.series]), noun: .singular)
        add(["k dramas", "kdramas"], .genre(.drama), .language("ko"), .kinds([.series]), noun: .plural)

        add(["kids", "kid", "children", "childrens", "childs", "toddler", "toddlers", "kid friendly", "kids friendly",
             "child friendly", "family friendly", "pg and under", "pg or under"], .kids)

        // TMDb keyword IDs. Other topics are looked up by name when asked for.
        func topic(_ ids: Set<Int>, _ words: [String]) { add(words, .topic(ids)) }
        topic([18330, 9902, 221355, 324404, 270, 18165], ["nature", "wildlife", "animal", "animals"])
        topic([270], ["ocean", "oceans", "under the sea"])
        topic([9882, 252634, 3801, 14626], ["space", "outer space", "astronaut", "astronauts"])
        let christmas = Effect.topic([207317], name: "christmas")
        add(["christmas", "xmas", "x mas", "chrismas", "chrismtas", "christams", "cristmas",
             "christmastime", "christmas time", "christmassy", "christmasy",
             "merry christmas"], christmas)
        add(["christmas specials", "xmas specials"], christmas, noun: .plural)
        // TMDb's own "holiday" keyword also covers vacations.
        add(holidays, .topic([207317, 7328], name: "holiday"))
        topic([3335], ["halloween"])
        topic([9715], ["superhero", "superheroes", "super hero", "super heroes"])
        topic([12377], ["zombie", "zombies"])
        topic([3133], ["vampire", "vampires"])
        topic([33722], ["true crime"])
        topic([6075], ["sports", "sport"])
        topic([10637, 1918], ["food", "cooking"])
        topic([12616], ["dinosaur", "dinosaurs"])
        topic([10051], ["heist", "heists"])
        topic([4379], ["time travel"])
        topic([9951], ["alien", "aliens"])
        topic([15097], ["shark", "sharks"])
        topic([15162], ["dog", "dogs"])
        topic([14544], ["robot", "robots"])
        topic([470], ["spy", "spies"])
        topic([1956], ["world war ii", "world war 2", "world war two", "ww2", "wwii"])
        topic([779, 780], ["martial arts", "kung fu", "karate"])
        topic([10714], ["serial killer", "serial killers"])
        topic([10391, 3149], ["mafia", "gangster", "gangsters", "mob"])
        topic([9672], ["true story", "true stories", "based on a true story", "based on true stories"])
        topic([282, 41645], ["video game", "video games", "based on a video game", "based on video games"])
        topic([4458, 4565], ["post apocalyptic", "apocalyptic", "dystopian", "dystopia"])
        topic([162846, 3358], ["ghost", "ghosts", "haunted house", "haunted houses"])
        topic([12988], ["pirate", "pirates"])
        topic([10039, 830, 242128], ["racing", "car racing", "motorsport"])
        topic([5565], ["biography", "biographies", "biopic", "biopics"])
        topic([10683], ["coming of age"])
        topic([9716], ["stand up", "standup", "stand up comedy"])
        add(["stand up special", "stand up specials", "standup specials", "comedy specials", "stand up comedy specials"], .topic([9716], name: "stand up"), noun: .plural)
        add(["plot twist", "plot twists", "twist ending", "twist endings", "a twist", "surprise ending",
             "a plot twist", "a twist ending", "a surprise ending"],
            .topic([275311, 326438, 373440], name: "plot twist"))
        add(["cult classic", "cult film", "cult movie"], .topic([374649, 391007], name: "cult classic"), noun: .singular)
        add(["cult classics", "cult films", "cult movies"], .topic([374649, 391007], name: "cult classic"), noun: .plural)
        add(["miniseries", "mini series", "limited series"], .topic([11162], name: "miniseries"), .kinds([.series]), noun: .plural)

        func studio(_ ids: Set<Int>, _ name: String, _ words: [String]) {
            add(words, .studio(.init(tmdbIDs: ids, name: name)))
        }
        // "Disney Pixar" is Pixar's own label. The last few are how dictation hears it.
        studio([3], "Pixar", ["pixar", "pixars", "disney pixar", "disney pixars", "disneys pixar", "pixar studios",
                              "pixar animation studios", "picsar", "pixer", "pix are"])
        studio([2, 6125], "Walt Disney", ["disney", "disneys", "walt disney", "walt disneys"])
        studio([420], "Marvel", ["marvel", "marvel studios", "mcu"])
        studio([184898, 128064], "DC", ["dc", "dc comics"])
        studio([521], "DreamWorks", ["dreamworks", "dream works"])
        studio([10342], "Studio Ghibli", ["ghibli", "studio ghibli"])
        studio([6704], "Illumination", ["illumination"])
        studio([41077], "A24", ["a24", "a 24"])
        studio([3172], "Blumhouse", ["blumhouse"])
        studio([1], "Lucasfilm", ["lucasfilm", "lucas film"])
        studio([174], "Warner Bros", ["warner bros", "warner brothers", "warner"])
        studio([33], "Universal Pictures", ["universal pictures", "universal studios"])
        studio([4], "Paramount", ["paramount", "paramount pictures"])
        studio([5], "Columbia Pictures", ["columbia pictures"])
        studio([25, 127928], "20th Century", ["20th century fox", "twentieth century fox", "20th century studios"])
        studio([21], "Metro-Goldwyn-Mayer", ["mgm"])
        studio([1632], "Lionsgate", ["lionsgate", "lions gate"])
        studio([297], "Aardman", ["aardman"])
        studio([11537], "LAIKA", ["laika"])
        studio([34, 5, 559], "Sony", ["sony", "sony pictures"])
        studio([10146], "Focus Features", ["focus features"])
        studio([12], "New Line", ["new line", "new line cinema"])
        studio([43, 127929], "Searchlight", ["searchlight", "searchlight pictures", "fox searchlight"])
        studio([14], "Miramax", ["miramax"])
        studio([559], "TriStar", ["tristar", "tri star", "tristar pictures"])
        studio([923], "Legendary", ["legendary pictures"])
        studio([10163], "Working Title", ["working title"])
        studio([882], "Toho", ["toho"])
        studio([1314], "Hammer Film", ["hammer horror", "hammer films"])

        func network(_ ids: Set<Int>, _ words: [String]) { add(words, .network(ids)) }
        network([213], ["netflix"])
        network([49, 3186], ["hbo", "hbo max"])
        network([2552], ["apple tv", "apple tv plus"])
        network([2739], ["disney plus"])
        network([1024], ["amazon", "amazon prime", "prime video", "amazon prime video"])
        network([453], ["hulu"])
        network([4, 332], ["bbc"])
        network([6], ["nbc"])
        network([2], ["abc"])
        network([16], ["cbs"])
        network([14], ["pbs"])
        network([174], ["amc"])
        network([88], ["fx"])
        network([67], ["showtime"])
        network([318], ["starz"])
        network([71], ["the cw", "cw"])
        network([4330], ["paramount plus"])
        network([3353], ["peacock"])
        network([43], ["national geographic", "nat geo"])
        network([64], ["discovery channel"])
        network([65], ["history channel"])
        network([77], ["syfy channel", "sci fi channel"])
        network([13], ["nickelodeon"])
        network([54], ["disney channel"])
        network([56], ["cartoon network"])
        network([80], ["adult swim"])
        network([47], ["comedy central"])
        network([26], ["channel 4", "channel four"])
        network([9], ["itv"])
        network([1112], ["crunchyroll", "crunchy roll"])
        network([143], ["food network"])
        network([210], ["hgtv"])
        network([129], ["a and e"])
        network([30], ["usa network"])
        network([33], ["mtv"])
        network([68], ["tbs"])
        network([41], ["tnt"])
        // These names are also everyday words.
        for (id, name) in [(19, "fox"), (74, "bravo"), (34, "lifetime"), (3186, "max")] {
            network([id], ["on \(name)", "\(name) network"])
            add(["\(name) shows", "\(name) series"], .network([id]), .kinds([.series]), noun: .plural)
        }

        for (code, words) in [
            "en": ["english"], "fr": ["french"], "es": ["spanish"], "de": ["german"], "it": ["italian"],
            "ja": ["japanese"], "ko": ["korean"], "zh": ["mandarin", "chinese"], "cn": ["cantonese"],
            "hi": ["hindi", "bollywood"], "pt": ["portuguese"], "ru": ["russian"], "sv": ["swedish"],
            "da": ["danish"], "no": ["norwegian"], "tr": ["turkish"], "pl": ["polish"], "ar": ["arabic"], "th": ["thai"]
        ] {
            add(words + words.map { "\($0) language" }, .language(code))
        }

        add(["top rated", "highest rated", "best rated", "well rated", "highly rated", "best", "top", "greatest", "good", "great",
             "good ratings", "great ratings", "high ratings", "good reviews", "great reviews", "critically acclaimed", "acclaimed",
             "highly acclaimed", "well reviewed", "highest rated first", "best first"], .order(.topRated))
        for count in ["5", "10", "20", "25", "50", "100", "five", "ten", "twenty", "fifty", "hundred"] {
            add(["top \(count)"], .order(.topRated))
        }
        add(["popular", "most popular", "trending", "most popular first"], .order(.popular))
        add(["newest", "latest", "most recent", "recent", "newest first", "latest first", "most recent first", "newest to oldest"],
            .order(.newest))
        add(["oldest", "earliest", "oldest first", "oldest to newest"], .order(.oldest))
        for by in ["sorted by", "sort by", "ordered by", "order by", "ranked by", "by"] {
            add(["\(by) rating", "\(by) ratings", "\(by) score"], .order(.topRated))
            add(["\(by) popularity"], .order(.popular))
            add(["\(by) date", "\(by) year", "\(by) release date", "\(by) newest", "\(by) most recent"], .order(.newest))
            add(["\(by) oldest"], .order(.oldest))
            add(["\(by) length", "\(by) runtime", "\(by) name", "\(by) title"], .unsupported)
        }
        add(["worst", "worst rated", "lowest rated"], .stars(1...2))
        add(["short", "shortest"], .short)
        add(["long", "longest"], .long)
        add(["short film", "short movie"], .runtime(minimum: nil, maximum: 40), .kinds([.movie]), noun: .singular)
        add(["short films"], .runtime(minimum: nil, maximum: 40), .kinds([.movie]), noun: .plural)
        add(["old", "older"], .old)
        add(["classic", "old classic"], .old, .order(.topRated))
        add(["classics", "old classics"], .old, .order(.topRated), noun: .plural)

        for (names, rating) in [(["g"], MediaSearchFilters.AgeRating.g), (["pg"], .pg), (["pg 13", "pg13"], .pg13), (["r"], .r), (["nc 17", "nc17"], .nc17)] {
            for name in names {
                // A letter alone could be anything.
                add((name.count > 1 ? [name] : []) + ["rated \(name)", "\(name) rated"], .ageRatings(rating ... rating))
                guard rating == .pg13 || rating == .r else { continue }
                for below in ["and under", "or under", "and below", "or below", "or lower", "or less"] {
                    add(["\(name) \(below)", "rated \(name) \(below)"], .ageRatings(.g ... rating))
                }
            }
        }
        add(["for teens", "for teenagers", "teen friendly"], .ageRatings(.g ... .pg13))
        add(["new", "brand new", "newly released", "just released", "just came out", "new releases", "new release"], .new)
        add(["4k", "four k", "4 k", "uhd", "ultra hd", "ultra high definition", "in 4k", "2160p"], .fourK)

        for who in ["i", "we"] {
            add(["havent \(who) watched", "havent \(who) seen", "havent \(who) started",
                 "have \(who) not watched", "have \(who) not seen", "have \(who) not started"], .watch(.unwatched))
            for verb in ["watched", "seen", "watch", "see", "started"] {
                add(["\(who) havent \(verb)", "\(who) have not \(verb)", "\(who) havent yet \(verb)",
                     "\(who) have not yet \(verb)", "\(who) havent already \(verb)", "\(who) have not already \(verb)",
                     "\(who) never \(verb)", "\(who) have never \(verb)", "\(who)ve never \(verb)",
                     "\(who)ve not \(verb)", "\(who) didnt \(verb)", "\(who) did not \(verb)", "\(who) hadnt \(verb)"],
                    .watch(.unwatched))
            }
            add(["\(who) didnt start", "\(who) did not start"], .watch(.unwatched))
            for verb in ["watched", "seen"] {
                add(["\(who) have \(verb)", "\(who)ve \(verb)", "\(who) already \(verb)", "\(who) have already \(verb)",
                     "\(who)ve already \(verb)", "ones \(who) have \(verb)", "ones \(who)ve \(verb)"], .watch(.watched))
            }
            add(["\(who) own", "\(who) already own", "\(who) have", "\(who) already have", "\(who)ve got", "\(who) have got",
                 "do \(who) have", "do \(who) own", "have \(who) got"], .ownership(.owned))
            add(["\(who) dont own", "\(who) dont have", "\(who) do not own", "\(who) do not have", "\(who) dont already own",
                 "\(who) dont already have", "\(who) havent got", "dont \(who) have", "dont \(who) own"], .ownership(.notOwned))
        }
        for who in ["i", "we", "you"] {
            for verb in ["started", "started watching", "began", "began watching"] {
                add(["\(who) \(verb)", "\(who) have \(verb)", "\(who)ve \(verb)",
                     "\(who) already \(verb)", "\(who) have already \(verb)", "\(who)ve already \(verb)",
                     "\(who) just \(verb)", "\(who) have just \(verb)", "\(who)ve just \(verb)",
                     "ones \(who) \(verb)", "ones \(who) have \(verb)", "ones \(who)ve \(verb)"], .watch(.inProgress))
            }
            for verb in ["finished", "finished watching"] {
                add(["\(who) havent \(verb)", "\(who) have not \(verb)", "\(who) havent yet \(verb)",
                     "\(who) have not yet \(verb)", "\(who)ve not \(verb)", "\(who) hadnt \(verb)"], .watch(.inProgress))
            }
            add(["\(who) didnt finish", "\(who) did not finish",
                 "\(who) didnt finish watching", "\(who) did not finish watching"], .watch(.inProgress))
        }
        add(["unwatched", "unseen", "not watched", "not seen", "never watched", "never seen", "havent watched", "havent seen",
             "not yet watched", "not yet seen", "not already watched", "not already seen",
             "havent already watched", "havent already seen", "havent yet watched", "havent yet seen",
             "have not watched", "have not seen", "have not yet watched", "have not yet seen",
             "have not already watched", "have not already seen",
             "not started", "never started", "havent started", "have not started", "not yet started"], .watch(.unwatched))
        add(["watched", "already watched", "already seen", "watched only", "rewatch"], .watch(.watched))
        add(["watched or not", "include watched", "including watched"], .watch(.any))
        add(["in progress", "halfway through", "im halfway through", "were halfway through",
             "started", "already started", "just started", "started watching", "already started watching",
             "partially watched", "partially seen", "half watched", "midway through",
             "not finished", "havent finished", "have not finished", "not finished watching", "havent finished watching",
             "currently watching", "still watching", "im watching", "were watching", "ive been watching", "weve been watching",
             "unfinished", "continue watching"], .watch(.inProgress))
        add(["owned", "already owned"], .ownership(.owned))
        add(["i can request", "we can request", "to request"], .ownership(.notOwned))
        add(["not owned", "unowned"], .ownership(.notOwned))
        for whose in ["my", "our", "the"] {
            for place in ["library", "collection", "server"] {
                add(["in \(whose) \(place)", "on \(whose) \(place)", "from \(whose) \(place)"], .ownership(.owned))
                add(["not in \(whose) \(place)", "not on \(whose) \(place)", "missing from \(whose) \(place)"], .ownership(.notOwned))
            }
        }

        add(["hdr", "hdr10", "dolby vision", "atmos", "dolby atmos", "imax", "3d", "1080p", "hd",
             "surround sound", "surround", "dolby digital", "in 51", "in 71", "51 surround", "71 surround", "imdb", "rotten tomatoes", "metacritic", "letterboxd",
             "upcoming", "coming soon", "recently added", "just added", "newly added", "alphabetical", "alphabetically", "alphabetical order",
             "in alphabetical order", "a to z", "random", "randomly", "shuffled", "foreign", "indie", "independent", "oscar winning", "award winning", "oscar nominated", "feel good",
             "in theaters", "in theatres", "in cinemas", "subtitles", "subtitled", "dubbed", "episode", "episodes",
             "nobody has watched", "nobody has seen", "no one has watched", "no one has seen"], .unsupported)
        return terms
    }()

    /// Ones to list, as they write themselves.
    static let offeredNetworks: [MediaSearchChoice.Network] = [
        .init(tmdbIDs: [213], name: "Netflix"), .init(tmdbIDs: [49, 3186], name: "HBO"), .init(tmdbIDs: [2552], name: "Apple TV"),
        .init(tmdbIDs: [4, 332], name: "BBC"), .init(tmdbIDs: [2739], name: "Disney+"), .init(tmdbIDs: [1024], name: "Prime Video"),
        .init(tmdbIDs: [453], name: "Hulu"), .init(tmdbIDs: [14], name: "PBS")
    ]

    /// The studios it knows, biggest first.
    static let studios: [MediaSearchFilters.Studio] = {
        var ids = Set<Set<Int>>()
        let known = terms.values.flatMap(\.effects).compactMap { effect -> MediaSearchFilters.Studio? in
            if case let .studio(studio) = effect, ids.insert(studio.tmdbIDs).inserted { studio } else { nil }
        }
        let order = [2, 420, 3, 174, 33, 4, 25, 5, 1, 521, 41077, 10342, 6704, 1632, 184898, 21, 3172, 297, 11537, 1314]
        func rank(_ studio: MediaSearchFilters.Studio) -> Int { order.firstIndex(where: studio.tmdbIDs.contains) ?? order.count }
        return known.sorted { (rank($0), $0.name) < (rank($1), $1.name) }
    }()

    /// "New" is part of these, so "set in New York" asks for a place.
    static let newPlaces: Set<String> = ["york", "zealand", "orleans", "jersey", "england", "mexico", "delhi"]

    /// The season when listing titles ("holiday movies"), otherwise part of a name ("The Holiday").
    static let holidays = ["holiday", "holidays"]

    /// Everyday words that are as often part of a name: "The Old Man & the Sea", "The Big Short".
    static let adjectives: Set<String> = ["old", "older", "oldest", "classic", "short", "shortest", "long", "longest", "worst", "earliest", "random", "started"]

    static let otherCredits: Set<String> = ["scored", "produced", "composed", "created", "shot", "edited", "hosted", "narrated"]

    // MARK: Wording

    /// Small words that belong together, dropped as one.
    static let asides = ["of all time", "in order", "in it", "for tonight"]
    static let politeness = ["please", "can you", "could you", "would you", "can i", "could i", "hey", "ok", "okay", "um", "uh"]
    /// Longer ones first.
    static let commands = [
        "i want to watch", "i want to see", "i want to find", "i would like to watch", "i would like to see",
        "id like to watch", "id like to see", "i am looking for", "where can i watch", "where can i find", "were looking for",
        "we want to watch", "we want to see", "im looking for", "search for", "look for", "looking for", "look up",
        "is there", "are there", "do you have", "have you got", "what are", "what is", "whats on", "show me", "show us",
        "find me", "find us", "get me", "get us", "give me", "give us", "i want", "we want", "whats",
        "find", "search", "show", "get", "list", "give", "what", "which", "watch", "play", "recommend", "suggest"
    ]
    static let introducers: [String: MediaSearchPhrase.Mention.Role] = [
        "with": .cast, "starring": .cast, "staring": .cast, "stars": .cast, "featuring": .cast, "actor": .cast, "actress": .cast,
        "directed by": .director, "director": .director, "by director": .director, "by": .director,
        "written by": .writer, "writer": .writer, "by writer": .writer, "screenwriter": .writer,
        "screenplay by": .writer, "script by": .writer,
        "about": .topic, "on": .topic, "involving": .topic, "related to": .topic, "set in": .topic,
        "set at": .topic, "set during": .topic, "set around": .topic,
        "from": .unspecified, "like": .similar, "similar to": .similar, "similar too": .similar
    ]
    /// "something like Heat"
    static let anyTitle: Set<String> = ["something", "anything", "stuff", "things", "more"]
    /// Words that can begin the rest of a request after a title.
    static let afterTitle: Set<String> = [
        "that", "thats", "which", "but", "from", "in", "on", "we", "i", "you", "weve", "ive", "youve", "not", "unwatched", "unseen", "started", "made", "released",
        "before", "after", "since", "between", "for", "without", "rated", "only", "missing", ","
    ]
    static let negations: Set<String> = [
        "not", "no", "without", "except", "excluding", "non", "isnt", "arent", "minus", "but not", "nothing"
    ]
    static let fillers: Set<String> = [
        "a", "an", "the", "of", "and", "that", "thats", "which", "who", "are", "is", "was", "were", "in", "for", "to", "at",
        "some", "any", "all", "every", "more", "other", "me", "us", "please", "we", "i", "im", "youre", "theyre", "hes", "shes",
        "whats", "my", "our", "you", "it", "its",
        "be", "been", "ever", "now", "made", "released", "came", "come", "coming", "out", "only", "just", "also", "both",
        "yet", "before", "already", "watch", "tonight", "today", "something", "stuff", "things", "ones", "there", "theres",
        "really", "very", "most", "have", "has", "do", "does", "but", "so", "or", "nor", "they", "can", "could", "would", "should", "available", "themed"
    ]
}

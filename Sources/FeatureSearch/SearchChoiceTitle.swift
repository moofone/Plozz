#if os(tvOS)
import CoreModels
import FeatureSearchCore
import SwiftUI

/// How a filter's value reads on its button and in every list it can be picked from.
enum SearchChoiceTitle {
    static func text(_ choice: MediaSearchChoice, locale: Locale) -> Text {
        switch choice {
        case let .ownership(ownership):
            switch ownership {
            case .any: Text("Mixed", comment: "Search results from both the viewer's library and outside it.")
            case .owned: Text("In Your Library")
            case .notOwned: Text(SearchSection.Kind.notInLibrary.title)
            }
        case let .watch(state):
            switch state {
            case .any: Text("Watched or Not")
            case .unwatched: Text("Unwatched")
            case .watched: Text("Watched")
            case .inProgress: Text("In Progress")
            }
        case let .kinds(kinds):
            switch kinds {
            case [.movie]: Text("Movies")
            case [.series]: Text("TV Shows")
            default: Text("Movies & Shows")
            }
        case let .genre(genre): Text(genre.title)
        case let .anyGenres(genres): anyGenres(genres, locale: locale)
        case let .excludedGenre(genre): Text("No \(Text(genre.title))", comment: "A search filter that leaves out a genre, such as No Animation.")
        case .topic, .person, .studio, .network: Text(verbatim: name(choice, locale: locale))
        case let .similar(title): Text("Like \(title.name)", comment: "A search filter for titles similar to one, such as Like Snatch.")
        case .kids: Text("Kids")
        case .new: Text("New Releases")
        case let .released(dates): released(dates, locale: locale)
        case let .runtime(minimum, maximum):
            switch (minimum, maximum) {
            case let (minimum?, maximum?): Text("\(minimum)–\(maximum) min")
            case (120?, nil): Text("Over 2 Hours")
            case let (minimum?, nil): Text("Over \(minimum) min")
            case (nil, 120?): Text("Under 2 Hours")
            default: Text("Under \(maximum ?? 0) min")
            }
        case let .excluded(exclusion): Text("No \(excludedName(exclusion, locale: locale))", comment: "A search filter that leaves out a genre, such as No Animation.")
        case let .stars(stars): rating(stars, locale: locale)
        case let .ageRatings(ages):
            if ages.lowerBound == .g, ages.upperBound > .g {
                Text("\(ages.upperBound.rawValue) & Under", comment: "An age rating and every milder one, such as PG-13 & Under.")
            } else {
                Text(verbatim: ages.lowerBound == ages.upperBound ? ages.lowerBound.rawValue : "\(ages.lowerBound.rawValue)–\(ages.upperBound.rawValue)")
            }
        case let .language(code):
            Text(verbatim: locale.localizedString(forLanguageCode: code == "cn" ? "yue" : code) ?? code)
        case .unwatched: Text("Unwatched")
        case .fourK: Text(verbatim: "4K")
        case let .order(order):
            switch order {
            case .popular: Text("Most Popular")
            case .topRated: Text("Top Rated")
            case .bestKnown: Text("Best Known")
            case .newest: Text("Newest First")
            case .oldest: Text("Oldest First")
            case .closest: Text("Most Similar")
            }
        }
    }

    static func excludedName(_ exclusion: MediaSearchFilters.Exclusion, locale: Locale) -> String {
        if case let .topic(topic) = exclusion { titled(topic.name, locale: locale) } else { exclusion.name }
    }

    private static func anyGenres(_ genres: Set<MediaSearchFilters.Genre>, locale: Locale) -> Text {
        let names = MediaSearchFilters.Genre.allCases.filter(genres.contains).map { genre -> String in
            var resource = genre.title
            resource.locale = locale
            return String(localized: resource) // l10n:content — combined into a localized disjunction list
        }
        return Text(verbatim: names.formatted(.list(type: .or).locale(locale)))
    }

    private static func rating(_ stars: ClosedRange<Double>, locale: Locale) -> Text {
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1)).locale(locale)) }
        let low = number(stars.lowerBound), high = number(stars.upperBound)
        if stars.lowerBound == stars.upperBound {
            return Text(verbatim: "★ \(low)").accessibilityLabel(Text("\(low) stars"))
        }
        if stars.upperBound == 5 {
            return Text("★ \(low)+", comment: "At least this many stars out of five.").accessibilityLabel(Text("At least \(low) stars"))
        }
        return Text(verbatim: "★ \(low)–\(high)").accessibilityLabel(Text("\(low) to \(high) stars"))
    }

    /// Text to search within, for the values that are picked by name.
    static func plain(_ choice: MediaSearchChoice, locale: Locale) -> String {
        if case let .similar(title) = choice {
            // Several share a name, so the year and kind tell them apart.
            let details = [title.year.map { String($0) }, title.kind == .series ? String(localized: "TV", locale: locale) : nil].compactMap(\.self) // l10n:content — matched against typed letters, resolved in the view's locale
            return details.isEmpty ? title.name : "\(title.name) (\(details.joined(separator: ", ")))"
        }
        guard case let .genre(genre) = choice else { return name(choice, locale: locale) }
        var resource = genre.title
        resource.locale = locale
        return String(localized: resource) // l10n:content — matched against typed letters, resolved in the view's locale
    }

    /// The name of something TMDb knows. Typed and dictated ones arrive in lower case: "hbo".
    static func name(_ choice: MediaSearchChoice, locale: Locale) -> String {
        switch choice {
        case let .topic(topic): titled(topic.name, locale: locale)
        case let .network(network):
            network.name.count <= 4 && !network.name.contains(where: \.isUppercase)
                ? network.name.uppercased(with: locale) : titled(network.name, locale: locale)
        default: name(choice)
        }
    }

    /// As it was resolved.
    static func name(_ choice: MediaSearchChoice) -> String {
        switch choice {
        case let .topic(topic): topic.name
        case let .person(person): person.name
        case let .studio(studio): studio.name
        case let .similar(title): title.name
        case let .network(network): network.name
        default: ""
        }
    }

    private static func titled(_ name: String, locale: Locale) -> String {
        name.contains(where: \.isUppercase) ? name : name.capitalized(with: locale)
    }

    private static func released(_ dates: ClosedRange<Date>, locale: Locale) -> Text {
        if let years = MediaSearchInterpretation.wholeYears(dates) {
            if years.count == 1 { return Text(verbatim: String(years.lowerBound)) }
            if years.lowerBound == 1900 { return Text("Before \(String(years.upperBound + 1))") }
            if years.count == 10, years.lowerBound.isMultiple(of: 10) {
                return Text("\(String(years.lowerBound))s", comment: "A decade, such as 1990s.")
            }
            return Text(verbatim: "\(years.lowerBound)–\(years.upperBound)")
        }
        var style = Date.IntervalFormatStyle(date: .abbreviated, time: .omitted, locale: locale)
        style.timeZone = .gmt
        return Text(verbatim: (dates.lowerBound..<max(dates.upperBound, dates.lowerBound)).formatted(style))
    }
}

extension MediaSearchFilterKind {
    var title: LocalizedStringKey {
        switch self {
        case .topic: "Topic"
        case .genre: "Genre"
        case .person: "Actor, Director, or Writer"
        case .similar: "Similar To"
        case .released: "Year"
        case .new: "New Releases"
        case .kids: "Kids"
        case .stars: "Rating"
        case .ageRatings: "Age Rating"
        case .runtime: "Length"
        case .studio: "Studio"
        case .network: "TV Network"
        case .language: "Language"
        }
    }
}

extension MediaSearchFilters.Genre {
    var title: LocalizedStringResource {
        switch self {
        case .action: "Action"
        case .adventure: "Adventure"
        case .animation: "Animation"
        case .comedy: "Comedy"
        case .crime: "Crime"
        case .documentary: "Documentary"
        case .drama: "Drama"
        case .family: "Family"
        case .fantasy: "Fantasy"
        case .history: "History"
        case .horror: "Horror"
        case .music: "Music"
        case .mystery: "Mystery"
        case .reality: "Reality"
        case .romance: "Romance"
        case .scienceFiction: "Sci-Fi"
        case .thriller: "Thriller"
        case .war: "War"
        case .western: "Western"
        }
    }
}
#endif

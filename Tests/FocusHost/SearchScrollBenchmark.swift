import CoreModels
import FeatureSearchCore

/// Search as `LibraryScrollBenchmark` shows it with its filters: a person's movies, half of them in
/// the library with their watch marks and the rest from the catalog, and an AI service to ask.
@MainActor
enum SearchScrollBenchmark {
    static func model(titles: [MediaItem]) -> SearchViewModel {
        let person = MediaSearchFilters.Person(tmdbID: 380, name: "Robert De Niro")
        let owned = titles.enumerated().filter { $0.offset < titles.count / 2 }.map(\.element)
        let library = Dictionary(uniqueKeysWithValues: owned.map { ($0.title, $0) })
        let online = titles.enumerated().map { number, title in
            MediaItem(
                id: "tmdb:\(number + 1)", title: title.title, kind: .movie, productionYear: title.productionYear,
                posterURL: title.posterURL, providerIDs: ["Tmdb": String(number + 1)],
                allowsTitleBasedMetadataMatching: false, availability: number % 5 == 0 ? .pending : .unknown,
                locallyValidatedPlayableSource: false
            )
        }
        let model = SearchViewModel(accounts: [], limit: titles.count, catalog: MediaSearchCatalog(
            resolve: { _, filters in
                var result = MediaSearchResolution(filters: filters)
                result.filters.people = [person]
                result.filters.order = .bestKnown
                return result
            },
            discover: { _, kind, _ in .init(items: kind == .movie ? online : [], next: nil) },
            matchLibrary: { items in items.map { library[$0.title] ?? $0 } }
        ), assistant: { MediaSearchAssistant(host: "ai.example.com") { _ in "{}" } })
        model.query = "movies with robert de niro"
        return model
    }
}

import CoreModels

/// The viewer's own titles for a request such as "comedies with bill murray", for Siri. The same
/// parser and search as the page; what can only be requested is left out.
public enum OwnedMediaSearch {
    /// Empty for anything that reads as a title or an episode, and for a name nobody knows.
    public static func items(
        for words: String, accounts: [ResolvedAccount], scope: LibraryMatchScope, catalog: MediaSearchCatalog,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef], limit: Int,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> [MediaItem] {
        var phrase = MediaSearchPhrase(words)
        guard phrase.isRequest,
              MediaSearchEpisodePhrase(words) == nil,
              MediaSearchEpisodeDescriptionPhrase(words) == nil,
              MediaSearchMissingSeasonsPhrase(words) == nil,
              phrase.filters.ownership != .notOwned
        else { return [] }
        phrase.keepOwned()
        let answer = try await FilteredMediaSearch(
            accounts: accounts, catalog: catalog, scope: scope, identitySources: identitySources, limit: limit, isCurrent: isCurrent
        ).answer(phrase)
        if answer.interpretation == nil || (answer.owned.isEmpty && (answer.discoveryFailed || !answer.libraryFailures.isEmpty)) {
            throw AppError.serverUnreachable
        }
        return answer.owned.filter {
            $0.locallyValidatedPlayableSource && !$0.isExtra && !$0.isUpcomingUnaired && ($0.kind == .movie || $0.kind == .series)
        }
    }
}

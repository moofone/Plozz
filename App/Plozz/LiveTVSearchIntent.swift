import AppIntents
import FeatureLiveTVCore

/// Receives completed system searches without waiting for a guide refresh.
struct LiveTVSearchIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search Live TV Programs"
    static let searchScopes: [StringSearchScope] = [.general]
    static let openAppWhenRun = true

    @Parameter(title: "Program Title")
    var criteria: StringSearchCriteria

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        LiveTVSearchInbox.system.submit(criteria.term)
        return .result()
    }
}

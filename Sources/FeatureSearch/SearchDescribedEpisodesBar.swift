#if os(tvOS)
import CoreModels
import CoreUI
import FeatureSearchCore
import SwiftUI

/// Over described episode results: All Seasons / Season 1..N first, then the library
/// filter when outside titles are included, then the result count, and Ask AI last.
struct SearchDescribedEpisodesBar: View {
    let described: DescribedEpisodesAnswer
    let count: Int
    let includesOutsideTitles: Bool
    let focus: FocusState<SearchFilterFocus?>.Binding
    let selectSeason: (Int?) -> Void
    let filter: (MediaSearchFilters.Ownership) -> Void
    var ask: SearchAskButton?
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                Menu {
                    Picker("Season", selection: Binding(get: { described.selectedSeason }, set: selectSeason)) {
                        Text("All Seasons").tag(Optional<Int>.none)
                        ForEach(described.seasons) { seasonName($0.number).tag(Optional($0.number)) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 10) {
                        seasonLabel.fixedSize()
                        SearchChevron()
                    }
                }
                .buttonStyle(SearchPillStyle(surface: .bare))
                .focusEffectDisabled()
                .focused(focus, equals: .season)
                .accessibilityLabel(seasonLabel)
                .accessibilityIdentifier("search-episode-season")

                if includesOutsideTitles {
                    Menu {
                        Picker("Library", selection: Binding(get: { described.ownership }, set: filter)) {
                            ForEach([MediaSearchFilters.Ownership.any, .owned, .notOwned], id: \.self) { ownership in
                                SearchChoiceTitle.text(.ownership(ownership), locale: locale).tag(ownership)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        HStack(spacing: 10) {
                            SearchChoiceTitle.text(.ownership(described.ownership), locale: locale).fixedSize()
                            SearchChevron()
                        }
                    }
                    .buttonStyle(SearchPillStyle(surface: .bare))
                    .focusEffectDisabled()
                    .focused(focus, equals: .episodeOwnership)
                    .accessibilityLabel(SearchChoiceTitle.text(.ownership(described.ownership), locale: locale))
                    .accessibilityIdentifier("search-episode-ownership")
                }

                if count > 0 {
                    countLabel
                        .font(.system(size: 24))
                        .plozzForeground(.secondary)
                        .fixedSize()
                        .padding(.leading, PlozzTheme.Spacing.small)
                        .accessibilityIdentifier("search-result-count")
                }

                ask?.padding(.leading, 10)
            }
            .padding(.vertical, PlozzTheme.Spacing.small)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .modifier(SearchTVRowFade(isOn: true))
        .focusSection()
        .accessibilityIdentifier("search-filter-row")
    }

    private var seasonLabel: Text {
        if let selected = described.selectedSeason { return seasonName(selected) }
        return Text("All Seasons")
    }

    private var countLabel: Text {
        if described.selectedSeason == nil {
            return Text("^[\(count) likely episode](inflect: true)")
        }
        return Text("^[\(count) episode](inflect: true)")
    }

    private func seasonName(_ number: Int) -> Text {
        if number > 0 { return Text("Season \(number)") }
        return described.seasons.first { $0.number == 0 }?.name.map { Text(verbatim: $0) } ?? Text("Specials")
    }
}
#endif

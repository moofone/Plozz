#if os(tvOS)
import CoreModels
import CoreUI
import FeatureSearchCore
import SwiftUI

/// Over a show's episodes: its seasons first, then the library filter, then Ask AI.
struct SearchEpisodeBar: View {
    let episodes: EpisodeSearchAnswer
    let count: Int
    let includesOutsideTitles: Bool
    let focus: FocusState<SearchFilterFocus?>.Binding
    let showSeason: (Int) -> Void
    let filter: (MediaSearchFilters.Ownership) -> Void
    var ask: SearchAskButton?
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                Menu {
                    Picker("Season", selection: Binding(get: { episodes.season }, set: { number in
                        if number != episodes.season { showSeason(number) }
                    })) {
                        ForEach(episodes.seasons) { name($0.number).tag($0.number) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 10) {
                        name(episodes.season).fixedSize()
                        SearchChevron()
                    }
                }
                .buttonStyle(SearchPillStyle(surface: .bare))
                .focusEffectDisabled()
                .focused(focus, equals: .season)
                .accessibilityLabel(name(episodes.season))
                .accessibilityIdentifier("search-episode-season")
                if includesOutsideTitles {
                    Menu {
                        Picker("Library", selection: Binding(get: { episodes.ownership }, set: filter)) {
                            ForEach([MediaSearchFilters.Ownership.any, .owned, .notOwned], id: \.self) { ownership in
                                SearchChoiceTitle.text(.ownership(ownership), locale: locale).tag(ownership)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        HStack(spacing: 10) {
                            SearchChoiceTitle.text(.ownership(episodes.ownership), locale: locale).fixedSize()
                            SearchChevron()
                        }
                    }
                    .buttonStyle(SearchPillStyle(surface: .bare))
                    .focusEffectDisabled()
                    .focused(focus, equals: .episodeOwnership)
                    .accessibilityLabel(SearchChoiceTitle.text(.ownership(episodes.ownership), locale: locale))
                    .accessibilityIdentifier("search-episode-ownership")
                }
                if count > 0 {
                    Text("^[\(count) episode](inflect: true)")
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

    private func name(_ number: Int) -> Text {
        if number > 0 { return Text("Season \(number)") }
        return episodes.seasons.first { $0.number == 0 }?.name.map { Text(verbatim: $0) } ?? Text("Specials")
    }
}

/// Shared leading-edge scroll fade for TV show search filter rows (mirrors `SearchRowFade`
/// in `SearchFilterBar.swift`).
struct SearchTVRowFade: ViewModifier {
    let isOn: Bool
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        if isOn {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    min(PlozzTheme.Spacing.xLarge, max(0, geometry.contentOffset.x + geometry.contentInsets.leading))
                } action: { _, value in
                    width = value
                }
                .leadingEdgeFadeMask(fadeWidth: width, verticalOverhang: 44, horizontalOverhang: 44)
        } else {
            content
        }
    }
}
#endif

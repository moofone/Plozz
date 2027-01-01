#if os(tvOS)
import CoreModels
import CoreUI
import FeatureSearchCore
import SwiftUI

/// Filter bar for TV Show Page 2 ("Missing Seasons"): Missing / All Seasons menu first,
/// Request All Missing action when eligible, summary count, and Ask AI last.
struct SearchMissingSeasonsBar: View {
    let answer: MissingSeasonsAnswer
    let focus: FocusState<SearchFilterFocus?>.Binding
    let setFilter: (MissingSeasonsAnswer.Filter) -> Void
    let onRequestSeasons: (([Int]) -> Void)?
    var ask: SearchAskButton?
    @Environment(\.locale) private var locale
    @State private var confirmsRequestAll = false

    var body: some View {
        let requestable = answer.requestableSeasonNumbers
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                Menu {
                    Picker("Seasons", selection: Binding(get: { answer.filter }, set: setFilter)) {
                        Text("Missing").tag(MissingSeasonsAnswer.Filter.missing)
                        Text("All Seasons").tag(MissingSeasonsAnswer.Filter.all)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 10) {
                        filterTitle.fixedSize()
                        SearchChevron()
                    }
                }
                .buttonStyle(SearchPillStyle(surface: .bare))
                .focusEffectDisabled()
                .focused(focus, equals: .missingFilter)
                .accessibilityLabel(filterTitle)
                .accessibilityIdentifier("search-missing-seasons-filter")

                if answer.canRequest, !requestable.isEmpty, let onRequestSeasons {
                    Button {
                        confirmsRequestAll = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 21, weight: .semibold))
                                .accessibilityHidden(true)
                            Text("Request All Missing").fixedSize()
                        }
                    }
                    .buttonStyle(SearchPillStyle(surface: .bare))
                    .focusEffectDisabled()
                    .focused(focus, equals: .requestAllMissing)
                    .accessibilityIdentifier("search-request-all-missing")
                    .confirmationDialog(
                        requestable.count == 1
                            ? Text("Request 1 missing season?")
                            : Text("Request \(requestable.count) missing seasons?"),
                        isPresented: $confirmsRequestAll,
                        titleVisibility: .visible
                    ) {
                        Button("Request All Missing") { onRequestSeasons(requestable) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        seasonList(requestable)
                    }
                }

                summaryText
                    .font(.system(size: 24))
                    .plozzForeground(.secondary)
                    .fixedSize()
                    .padding(.leading, PlozzTheme.Spacing.small)
                    .accessibilityIdentifier("search-result-count")

                // Ask AI sits last on TV show pages.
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

    private var filterTitle: Text {
        answer.filter == .missing ? Text("Missing") : Text("All Seasons")
    }

    private func seasonList(_ numbers: [Int]) -> Text {
        let names = numbers.map { number -> String in
            var resource: LocalizedStringResource = "Season \(number)"
            resource.locale = locale
            return String(localized: resource) // l10n:content — combined into a localized season list
        }
        return Text(verbatim: names.formatted(.list(type: .and).locale(locale)))
    }

    private var summaryText: Text {
        if answer.filter == .missing {
            let count = answer.listedSeasons.count
            return count == 0 ? Text("All seasons in library") : Text("\(count) missing")
        }
        let count = answer.seasons.count
        return Text("^[\(count) season](inflect: true)")
    }
}

/// Poster grid displaying a show's seasons with coverage subtitles, dark glass status badges,
/// and request / open actions.
struct SearchMissingSeasonsGrid: View {
    let answer: MissingSeasonsAnswer
    var columns: Int = 5
    let onOpenSeason: (MissingSeasonsAnswer.SeasonEntry) -> Void
    let onRequestSeasons: (([Int]) -> Void)?
    let onShowAll: (() -> Void)?

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.themePalette) private var palette
    @State private var selectedForRequest: MissingSeasonsAnswer.SeasonEntry?

    var body: some View {
        let listed = answer.listedSeasons
        if listed.isEmpty {
            emptyState
        } else {
            let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 36, alignment: .top), count: max(2, columns))
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 44) {
                ForEach(listed) { entry in
                    SeasonCard(
                        entry: entry,
                        showPosterURL: answer.show.posterURL,
                        canRequest: answer.canRequest && onRequestSeasons != nil,
                        metrics: metrics,
                        artworkPolicy: artworkPolicy,
                        palette: palette,
                        onSelect: { handleSelect(entry) },
                        onOpen: { onOpenSeason(entry) },
                        onRequest: { selectedForRequest = entry }
                    )
                }
            }
            .focusSection()
            .padding(.top, PlozzTheme.Spacing.small)
            .padding(.bottom, 70)
            .confirmationDialog(
                selectedForRequest.map(Self.seasonTitle) ?? Text("Season"),
                isPresented: Binding(
                    get: { selectedForRequest != nil },
                    set: { if !$0 { selectedForRequest = nil } }
                ),
                titleVisibility: .visible,
                presenting: selectedForRequest
            ) { entry in
                if answer.canRequest, entry.isRequestable, let onRequestSeasons {
                    Button("Request Season \(entry.number)") {
                        selectedForRequest = nil
                        onRequestSeasons([entry.number])
                    }
                }
                Button(entry.item.locallyValidatedPlayableSource ? "Open Season" : "Open Show") {
                    selectedForRequest = nil
                    onOpenSeason(entry)
                }
                Button("Cancel", role: .cancel) { selectedForRequest = nil }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: PlozzTheme.Spacing.medium) {
            Text("You have all released seasons of \(answer.show.title).")
                .font(.system(size: 30, weight: .semibold))
                .plozzForeground(.primary)
                .multilineTextAlignment(.center)
            if answer.filter == .missing, !answer.seasons.isEmpty, let onShowAll {
                Button("Show All Seasons", action: onShowAll)
                    .buttonStyle(SearchPillStyle())
                    .focusEffectDisabled()
                    .accessibilityIdentifier("search-missing-seasons-show-all")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
        .focusSection()
    }

    private func handleSelect(_ entry: MissingSeasonsAnswer.SeasonEntry) {
        if case .missing = entry.status, answer.canRequest, entry.isRequestable, onRequestSeasons != nil {
            selectedForRequest = entry
        } else {
            onOpenSeason(entry)
        }
    }

    fileprivate static func seasonTitle(_ entry: MissingSeasonsAnswer.SeasonEntry) -> Text {
        if let customName = entry.customName {
            return Text(verbatim: customName)
        }
        return Text("Season \(entry.number)")
    }
}

private struct SeasonCard: View {
    let entry: MissingSeasonsAnswer.SeasonEntry
    let showPosterURL: URL?
    let canRequest: Bool
    let metrics: PlozzMetrics
    let artworkPolicy: ArtworkPresentationPolicy
    let palette: ThemePalette
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onRequest: () -> Void

    @Environment(\.isFocused) private var isFocused

    private var badgeGlyph: String? {
        switch entry.status {
        case .missing(_, isRequested: true), .partial(_, _, isRequested: true):
            return "clock"
        case .missing(_, isRequested: false):
            return "plus"
        case .partial(_, _, isRequested: false):
            return canRequest ? "plus" : nil
        case .owned, .unaired:
            return nil
        }
    }

    private var subtitle: Text {
        switch entry.status {
        case .owned(let episodes):
            if episodes > 0 {
                return Text("In Your Library · ^[\(episodes) episode](inflect: true)")
            }
            return Text("In Your Library")
        case .partial(let owned, let total, let isRequested):
            if isRequested {
                return Text("Have \(owned) of \(total) · Requested")
            }
            return Text("Have \(owned) of \(total)")
        case .missing(let total, let isRequested):
            if isRequested {
                return Text("Requested")
            }
            if total > 0 {
                return Text("Missing · ^[\(total) episode](inflect: true)")
            }
            return Text("Missing")
        case .unaired:
            return Text("Not Yet Released")
        }
    }

    private var badgeAccessibilityLabel: LocalizedStringResource? {
        switch entry.status {
        case .missing(_, isRequested: true), .partial(_, _, isRequested: true):
            return MediaLibraryMark.requested.accessibilityLabel
        case .missing(_, isRequested: false):
            return canRequest ? MediaLibraryMark.requestable.accessibilityLabel : MediaLibraryMark.notInLibrary.accessibilityLabel
        case .partial(_, _, isRequested: false):
            return canRequest ? MediaLibraryMark.requestable.accessibilityLabel : nil
        case .owned, .unaired:
            return nil
        }
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                poster
                VStack(alignment: .leading, spacing: 4) {
                    SearchMissingSeasonsGrid.seasonTitle(entry)
                        .font(.system(size: PosterCaptionStyle.leadingTitleSize(metrics), weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    subtitle
                        .font(.system(size: max(18, PosterCaptionStyle.leadingTitleSize(metrics) - 4)))
                        .foregroundStyle(palette.primaryText.opacity(0.68))
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(SeasonCardButtonStyle())
        .focusEffectDisabled()
        .accessibilityLabel(spokenLabel)
        .accessibilityIdentifier("search-season-card-\(entry.number)")
        .contextMenu {
            if canRequest, entry.isRequestable {
                Button("Request Season \(entry.number)", systemImage: "plus.circle", action: onRequest)
            }
            Button(entry.item.locallyValidatedPlayableSource ? "Open Season" : "Open Show", systemImage: "rectangle.stack", action: onOpen)
        }
    }

    private var poster: some View {
        let radius = metrics.posterArtworkCornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let urls = [entry.posterURL, showPosterURL].compactMap { $0 }
        let badgeDiameter = SearchPosterBadge.diameter(scale: metrics.scale)
        return ZStack(alignment: .topTrailing) {
            Group {
                if urls.isEmpty {
                    placeholder(shape: shape)
                } else {
                    FallbackAsyncImage(
                        urls: urls,
                        variant: .posterCard,
                        previewVariant: .posterPreview,
                        artworkPolicy: artworkPolicy
                    ) {
                        placeholder(shape: shape)
                    }
                }
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(shape)

            if let glyph = badgeGlyph {
                Circle()
                    .fill(Color(white: SearchPosterBadge.discWhite))
                    .overlay {
                        Image(systemName: glyph)
                            .font(.system(size: SearchPosterBadge.glyphSize(diameter: badgeDiameter), weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: badgeDiameter, height: badgeDiameter)
                    .padding(SearchPosterBadge.inset(diameter: badgeDiameter))
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            shape.strokeBorder(palette.primaryText.opacity(0.08), lineWidth: 1)
        }
    }

    private func placeholder(shape: RoundedRectangle) -> some View {
        shape.fill(palette.cardSurface)
            .overlay {
                Image(systemName: "tv")
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(palette.primaryText.opacity(0.3))
            }
    }

    private var spokenLabel: Text {
        let title = SearchMissingSeasonsGrid.seasonTitle(entry)
        if let badgeAccessibilityLabel {
            return Text("\(title), \(subtitle), \(Text(badgeAccessibilityLabel))")
        }
        return Text("\(title), \(subtitle)")
    }
}

private struct SeasonCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardFocusWrapper(configuration: configuration)
    }

    private struct CardFocusWrapper: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.97 : isFocused ? 1.06 : 1)
                .shadow(color: .black.opacity(isFocused ? 0.55 : 0), radius: 22, y: 12)
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}
#endif

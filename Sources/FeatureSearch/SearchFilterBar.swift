#if os(tvOS)
import CoreModels
import CoreUI
import FeatureSearchCore
import SwiftUI

/// Where focus is in the filter row, so it can return to a filter after the keyboard.
enum SearchFilterFocus: Hashable {
    case ask, part(MediaSearchInterpretation.Part), add, season, episodeOwnership, missingFilter, requestAllMissing
}

/// The filters a sentence just changed.
struct SearchLit {
    let serial: Int
    let parts: Set<MediaSearchInterpretation.Part>
}

/// What a plain-English search was understood as: Ask AI when a service is saved, then one
/// button per filter, each opening a short menu to change or remove it, then Add Filter.
struct SearchFilterBar: View {
    let understood: MediaSearchInterpretation
    let includesOutsideTitles: Bool
    let focus: FocusState<SearchFilterFocus?>.Binding
    let person: (MediaSearchFilters.Person) async -> SearchPerson
    let alternatives: (MediaSearchInterpretation.Part) async -> [MediaSearchChoice]
    let onSelectPerson: ((SearchPerson) -> Void)?
    /// Opens the keyboard to type or say a value.
    let pick: (MediaSearchNamePicker) -> Void
    let refine: (MediaSearchInterpretation) -> Void
    var ask: SearchAskButton?
    var lit: SearchLit?
    /// The row starts partway across the screen, so what scrolls off its start fades there.
    var fadesLeading = false
    /// How many titles are listed, once they are. `hasMore` when others may match too.
    var found: (count: Int, hasMore: Bool)?
    @Environment(\.locale) private var locale
    @State private var people: [Int: SearchPerson] = [:]
    @State private var others: [MediaSearchInterpretation.Part: [MediaSearchChoice]] = [:]

    var body: some View {
        let parts = understood.buttons(includesOutsideTitles: includesOutsideTitles)
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ask?.padding(.trailing, 10)
                ForEach(parts, id: \.self) { part in
                    Menu {
                        choices(for: part)
                    } label: {
                        label(for: part)
                    }
                    .buttonStyle(SearchPillStyle(surface: .bare, lit: lit.flatMap { $0.parts.contains(part) ? $0.serial : nil }))
                    .focusEffectDisabled()
                    .focused(focus, equals: .part(part))
                    .accessibilityLabel(understood.choice(for: part).map { SearchChoiceTitle.text($0, locale: locale) } ?? Text(verbatim: ""))
                    .accessibilityIdentifier("search-filter-\(identifier(part))")
                }
                SearchAddFilterMenu(understood: understood, includesOutsideTitles: includesOutsideTitles, pick: pick, refine: refine)
                    .focused(focus, equals: .add)
                if let found, found.count > 0 {
                    Text(found.hasMore ? "\(found.count)+ titles" : "^[\(found.count) title](inflect: true)")
                        .font(.system(size: 24))
                        .plozzForeground(.secondary)
                        .fixedSize()
                        .padding(.leading, PlozzTheme.Spacing.small)
                        .accessibilityIdentifier("search-result-count")
                }
            }
            // Room for a focused button to grow.
            .padding(.vertical, PlozzTheme.Spacing.small)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .modifier(SearchRowFade(isOn: fadesLeading))
        .focusSection()
        .accessibilityIdentifier("search-filter-row")
        .task(id: understood.filters.people) {
            for wanted in understood.filters.people where people[wanted.tmdbID] == nil {
                people[wanted.tmdbID] = await person(wanted)
            }
        }
        // Ready before a menu opens, since an open menu can't be added to.
        .task(id: understood) {
            others = others.filter { parts.contains($0.key) }
            for part in parts {
                let found = await alternatives(part)
                guard !Task.isCancelled else { return }
                others[part] = found
            }
        }
    }

    private func label(for part: MediaSearchInterpretation.Part) -> some View {
        HStack(spacing: 10) {
            if case let .person(person) = part, let portrait = people[person.tmdbID]?.person, portrait.imageURL != nil {
                PersonSearchPortrait(person: portrait)
                    .frame(width: 42, height: 42)
                    .padding(.leading, -14)
            }
            understood.choice(for: part).map { SearchChoiceTitle.text($0, locale: locale) }?.fixedSize()
            SearchChevron()
        }
    }

    // MARK: Changing a filter

    @ViewBuilder
    private func choices(for part: MediaSearchInterpretation.Part) -> some View {
        switch part {
        case .ownership:
            picker("Library", part, [.any, .owned, .notOwned].map(MediaSearchChoice.ownership))
        case .watch:
            picker("Watched", part, MediaSearchFilters.WatchState.allCases.map(MediaSearchChoice.watch))
        case .kinds:
            picker("Type", part, [[], [.movie], [.series]].map(MediaSearchChoice.kinds))
        case .order:
            let first: [MediaSearchFilters.Order] = understood.filters.similarTo != nil ? [.closest]
                : understood.filters.people.isEmpty ? [] : [.bestKnown]
            picker("Sort", part, (first + [.popular, .topRated, .newest, .oldest]).map(MediaSearchChoice.order))
        case .released: listed(part, .released, "Any Year")
        case .runtime: listed(part, .runtime, "Any Length")
        case .stars: listed(part, .stars, "Any Rating")
        case .ageRatings: listed(part, .ageRatings, "Any Age Rating")
        case .language: listed(part, .language, "Any Language")
        case .network: listed(part, .network, "Any Network")
        case .genre: named(part, "Any Genre")
        case .anyGenres:
            if case let .anyGenres(genres) = understood.choice(for: part) {
                let sorted = MediaSearchFilters.Genre.allCases.filter(genres.contains)
                Section {
                    ForEach(sorted, id: \.self) { genre in
                        Button {
                            refine(understood.applying(.genre(genre), replacing: part))
                        } label: {
                            SearchChoiceTitle.text(.genre(genre), locale: locale)
                        }
                    }
                }
                Section { remove(part, "Any Genre") }
            }
        case .topic: named(part, "Remove Topic")
        case .studio: named(part, "Any Studio")
        // Changed from its own place beside the results.
        case .similar: EmptyView()
        case let .person(person):
            named(part, "Remove Person", extra: {
                picker("Role", part, [.cast, .director, .writer].map { role in
                    .person(.init(tmdbID: person.tmdbID, name: person.name, role: role))
                }) { choice in
                    if case let .person(person) = choice {
                        switch person.role {
                        case .cast: Text("As an actor")
                        case .director: Text("As a director")
                        case .writer: Text("As a writer")
                        }
                    } else {
                        Text(verbatim: "")
                    }
                }
                if let onSelectPerson, let found = people[person.tmdbID] {
                    Button("Open Person’s Page") { onSelectPerson(found) }
                }
            })
        case let .excludedGenre(genre): remove(part, "Allow \(Text(genre.title))")
        case let .excluded(exclusion): remove(part, "Allow \(SearchChoiceTitle.excludedName(exclusion, locale: locale))")
        case .kids: remove(part, "Not Only Kids")
        case .new: remove(part, "Any Release Date")
        case .fourK: remove(part, "Any Quality")
        }
    }

    /// A short list of values. The one in use leads when it isn't among them.
    @ViewBuilder
    private func listed(_ part: MediaSearchInterpretation.Part, _ filter: MediaSearchFilterKind, _ removal: LocalizedStringKey) -> some View {
        if case let .list(values) = filter.entry(), let current = understood.choice(for: part) {
            picker(filter.title, part, values.contains(current) ? values : [current] + values)
        }
        remove(part, removal)
    }

    /// Too many values to list, so likely ones and a way to type or say another.
    private func named(
        _ part: MediaSearchInterpretation.Part, _ removal: LocalizedStringKey,
        @ViewBuilder extra: () -> some View = { EmptyView() }
    ) -> some View {
        Group {
            if let current = understood.choice(for: part) {
                let heard = understood.heard[SearchChoiceTitle.name(current)]
                if let heard { Section { Text("Heard “\(heard)”") } }
                picker("Filter", part, [current] + (others[part] ?? []))
            }
            if let picker = MediaSearchNamePicker(replacing: part, includesTopics: includesOutsideTitles) {
                Section { Button("Type or Say Another…", systemImage: "magnifyingglass") { pick(picker) } }
            }
            extra()
            Section { remove(part, removal) }
        }
    }

    private func picker(
        _ name: LocalizedStringKey, _ part: MediaSearchInterpretation.Part, _ values: [MediaSearchChoice],
        title: ((MediaSearchChoice) -> Text)? = nil
    ) -> some View {
        Picker(name, selection: Binding(
            get: { understood.choice(for: part) },
            set: { choice in
                guard let choice, choice != understood.choice(for: part) else { return }
                refine(understood.applying(choice, replacing: part))
            }
        )) {
            ForEach(values, id: \.self) { value in
                (title?(value) ?? SearchChoiceTitle.text(value, locale: locale)).tag(Optional(value))
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private func remove(_ part: MediaSearchInterpretation.Part, _ title: LocalizedStringKey) -> some View {
        Button(title, systemImage: "xmark") { refine(understood.removing(part)) }
    }

    private func identifier(_ part: MediaSearchInterpretation.Part) -> String {
        switch part {
        case let .genre(genre): genre.rawValue
        case .anyGenres: "any-genres"
        case let .excludedGenre(genre): "no-\(genre.rawValue)"
        case let .person(person): "person-\(person.tmdbID)"
        case let .excluded(exclusion): "no-\(exclusion.name)"
        default: "\(part)"
        }
    }
}

/// Faint beside a filter's words until focus turns them into a button.
struct SearchChevron: View {
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 17, weight: .bold))
            .opacity(isFocused ? 0.65 : 0.45)
            .accessibilityHidden(true)
    }
}

private struct SearchRowFade: ViewModifier {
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
                // Reaches past the row for a focused button's growth and shadow.
                .leadingEdgeFadeMask(fadeWidth: width, verticalOverhang: 44, horizontalOverhang: 44)
        } else {
            content
        }
    }
}

/// Words with a plus until focused, like the filters it follows.
struct SearchAddFilterMenu: View {
    let understood: MediaSearchInterpretation
    let includesOutsideTitles: Bool
    let pick: (MediaSearchNamePicker) -> Void
    let refine: (MediaSearchInterpretation) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let addable = understood.addableFilters(includesCatalog: includesOutsideTitles)
        if !addable.isEmpty {
            Menu {
                // Its button can be disabled while focus is elsewhere, which includes this menu.
                ForEach(addable, id: \.self) { additions(for: $0) }.environment(\.isEnabled, true)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus").font(.system(size: 21, weight: .bold)).accessibilityHidden(true)
                    Text("Add Filter").fixedSize()
                }
            }
            .buttonStyle(SearchPillStyle(surface: .bare))
            .focusEffectDisabled()
            .accessibilityLabel(Text("Add Filter"))
            .accessibilityIdentifier("search-filter-add")
        }
    }

    @ViewBuilder
    private func additions(for filter: MediaSearchFilterKind) -> some View {
        switch filter.entry() {
        case let .only(choice):
            Button(filter.title) { refine(understood.applying(choice)) }
        case let .list(choices):
            Menu(filter.title) {
                ForEach(choices, id: \.self) { choice in
                    Button { refine(understood.applying(choice)) } label: { SearchChoiceTitle.text(choice, locale: locale) }
                }
            }
        case .search:
            Button(filter.title) {
                if let picker = MediaSearchNamePicker(adding: filter, includesTopics: includesOutsideTitles) { pick(picker) }
            }
        }
    }
}

/// What the filters could not do, under the row that shows what they did.
struct SearchFilterNote: View {
    let unapplied: [String]
    @Environment(\.locale) private var locale

    var body: some View {
        let words = unapplied.map { "\u{201C}\($0)\u{201D}" }.formatted(.list(type: .and).locale(locale))
        Label {
            Text("Couldn’t check for \(words), so results may not match it.")
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.callout)
        .plozzForeground(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("search-filter-note")
    }
}

/// Offers to drop one filter. The search never does that on its own.
struct SearchLooseningOffer: View {
    let understood: MediaSearchInterpretation
    let part: MediaSearchInterpretation.Part
    /// Below results it says why it is there; an empty page has said so already.
    let hasResults: Bool
    let refine: (MediaSearchInterpretation) -> Void

    var body: some View {
        HStack(spacing: PlozzTheme.Spacing.large) {
            if hasResults { Text("Not many matches.").plozzForeground(.secondary) }
            Button { refine(understood.removing(part)) } label: { Text(title) }
                .buttonStyle(SearchPillStyle())
                .focusEffectDisabled()
                .accessibilityIdentifier("search-filter-loosen")
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: hasResults ? .leading : .center)
        .focusSection()
    }

    private var title: LocalizedStringKey {
        switch part {
        case .released: "Try Any Year"
        case .new: "Try Any Release Date"
        case .runtime: "Try Any Length"
        case .stars: "Try Any Rating"
        case .ageRatings: "Try Any Age Rating"
        case .language: "Try Any Language"
        case .watch:
            understood.filters.watchState == .unwatched ? "Try Including Watched" : "Try Watched or Not"
        default: "Try Watched or Not"
        }
    }
}
#endif

#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

public struct SearchView: View {
    @State private var viewModel: SearchViewModel
    @State private var scope = SearchSection.Kind.topResults
    @State private var refresh = 0
    @State private var completedSearch: SearchWork?
    @State private var browseHasFocus = false
    /// Reported by the results. A `@FocusState` here would run this whole page again on every move
    /// between two of them, header included.
    @State private var gridHasFocus = false
    #if os(tvOS)
    /// The search spoken to the remote, until its first result has focus.
    @State private var spokenQuery: String?
    /// While set, the search field and its keyboard pick a value instead.
    @State private var picker: MediaSearchNamePicker?
    /// While set, the search field takes a sentence for the viewer's AI service.
    @State private var ask: SearchAsk?
    @State private var said: Said?
    @State private var saidSerial = 0
    /// Focus goes back to Ask AI once a new title search brings its row back.
    @State private var returnsToAsk = false
    /// Where the Ask AI stage starts: just under the row.
    @State private var stageTop: CGFloat = 0
    @State private var editorTop: CGFloat = 0
    @State private var toStage = SearchFocusHandoff()
    /// The header hosts its own focus state, so it is asked to move it.
    @State private var filterRequest: SearchFocusRequest?
    @State private var focusHeaderTask: Task<Void, Never>?
    @State private var headerHasFocus = false
    @State private var toFilters = SearchFocusHandoff()
    @State private var toResults = SearchFocusHandoff()
    /// The compared title, beside the results.
    @State private var comparedHasFocus = false
    @State private var toCompared = SearchFocusHandoff()
    @State private var pageBackOwner = UUID()
    @State private var headerKeepsSearchCollapsed = false
    @State private var scene = SearchScene()
    /// The compared title is entered from the results, never on the way out of the keyboard.
    @State private var comparedIsReachable = false
    @State private var wantsCompared = false
    @State private var requestFailure: MediaRequestActionResult?
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    #endif
    @Environment(\.plozzMetrics) private var metrics
    @Binding private var submittedTerm: String?
    @Environment(\.plozzPinnedSidebarInteraction) private var pinnedSidebarInteraction
    @Environment(\.locale) private var locale

    private let spoilerSettings: SpoilerSettings
    private let isActive: Bool
    private let hasBrowse: Bool
    private let browse: (Bool) -> AnyView
    private let onSelect: (MediaItem) -> Void
    private let onSelectPerson: ((SearchPerson) -> Void)?
    private let musicCard: ((MusicSearchHit) -> AnyView)?

    public init(
        viewModel: SearchViewModel,
        spoilerSettings: SpoilerSettings = .default,
        onSelect: @escaping (MediaItem) -> Void
    ) {
        self.init(viewModel: viewModel, spoilerSettings: spoilerSettings, isActive: true,
                  hasBrowse: false, browse: { _ in EmptyView() }, onSelect: onSelect)
    }

    public init<Browse: View>(
        viewModel: SearchViewModel,
        spoilerSettings: SpoilerSettings = .default,
        isActive: Bool,
        hasBrowse: Bool,
        submittedTerm: Binding<String?> = .constant(nil),
        onSelectPerson: ((SearchPerson) -> Void)? = nil,
        musicCard: ((MusicSearchHit) -> AnyView)? = nil,
        @ViewBuilder browse: @escaping (Bool) -> Browse,
        onSelect: @escaping (MediaItem) -> Void
    ) {
        _viewModel = State(initialValue: viewModel)
        self.spoilerSettings = spoilerSettings
        self.isActive = isActive
        self.hasBrowse = hasBrowse
        _submittedTerm = submittedTerm
        self.browse = { AnyView(browse($0)) }
        self.onSelect = onSelect
        self.onSelectPerson = onSelectPerson
        self.musicCard = musicCard
    }

    #if os(tvOS)
    /// What the last sentence did, shown while the search it left is on screen.
    private struct Said {
        let serial: Int
        let query: String
        let note: MediaSearchFollowUpNote
        var isLit = true
        var isRecent = true

        var mood: MediaSearchAskMood { isRecent ? note.mood : .ready }
    }
    #endif

    private var query: String { SearchPolicy.normalized(viewModel.query) }
    private var showsBrowser: Bool { hasBrowse && query.isEmpty }

    public var body: some View {
        let work = SearchWork(query: viewModel.query, refresh: refresh, historyRevision: viewModel.watchHistoryRevision,
                              musicLibraries: viewModel.musicLibraries, refinement: viewModel.refinement)
        #if !os(tvOS)
        let scopes = query.isEmpty ? [] : SearchSection.scopes(in: viewModel.state.value ?? [])
        #endif
        ZStack {
            if hasBrowse {
                browse(showsBrowser && isActive)
                .disabled(!showsBrowser || !isActive)
                .allowsHitTesting(showsBrowser && isActive)
                .accessibilityHidden(!showsBrowser || !isActive)
                .opacity(showsBrowser ? 1 : 0)
                #if os(tvOS)
                .background {
                    NativeFocusRegionObserver(
                        isEnabled: showsBrowser && isActive, onFocusExited: { browseHasFocus = false },
                        onFocusEntered: { browseHasFocus = true }
                    )
                }
                #endif
            }
            if !showsBrowser {
                editor
                    #if os(tvOS)
                    .disabled(ask != nil)
                    // Outside the results, so it stays while the new search replaces them.
                    .overlay(alignment: .top) { askStage }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { editorTop = $0 }
                    #endif
            }
        }
        .searchable(text: fieldText, prompt: fieldPrompt)
        #if !os(tvOS)
        .searchScopes($scope) {
            ForEach(scopes, id: \.self) { kind in Text(kind.title).tag(kind) }
        }
        #endif
        .environment(\.plozzCardCaptionView, .search)
        .onChange(of: isActive ? submittedTerm : nil, initial: true) { _, term in
            guard let term else { return }
            scope = .topResults
            viewModel.query = term
            #if os(tvOS)
            spokenQuery = query
            picker = nil
            ask = nil
            said = nil
            #endif
            submittedTerm = nil
        }
        .task(id: isActive ? work : nil) {
            guard isActive, work != completedSearch else { return }
            completedSearch = nil
            await viewModel.search()
            guard !Task.isCancelled else { return }
            completedSearch = work
            #if os(tvOS)
            await focusFirstResultIfSpoken()
            if returnsToAsk, !Task.isCancelled {
                returnsToAsk = false
                focusFilter(.ask)
            }
            if !Task.isCancelled { await viewModel.readTitleAsRequest() }
            #endif
        }
        #if os(tvOS)
        .task(id: isActive && work == completedSearch ? spokenQuery : nil) {
            if isActive, work == completedSearch, spokenQuery != nil {
                await focusFirstResultIfSpoken()
            }
        }
        .task(id: isActive ? viewModel.comparedTitle : nil) {
            if isActive { await viewModel.loadComparedTitle() }
        }
        .onSubmit(of: .search) { submitAsk() }
        .task(id: isActive ? ask?.sentence : nil) { await followUp() }
        .task(id: said?.serial) {
            do {
                try await Task.sleep(for: MediaSearchAskMood.briefly)
                said?.isRecent = false
                try await Task.sleep(for: .milliseconds(1_100))
                said?.isLit = false
            } catch {}
        }
        .onChange(of: isActive) { _, active in
            guard !active else { return }
            if let answer = ask?.answer { remember(answer) }
            ask = nil
        }
        #endif
        .onChange(of: query) { _, query in
            scope = .topResults
            #if os(tvOS)
            if said?.query != query { said = nil }
            #endif
        }
        .onChange(of: (isActive && (showsBrowser ? browseHasFocus : resultsHaveFocus)), initial: true) {
            _, hasFocus in pinnedSidebarInteraction?.setSearchResultsFocused(hasFocus)
        }
        .onChange(of: (isActive && !showsBrowser && (gridHasFocus || (headerHasFocus && headerKeepsSearchCollapsed))), initial: true) {
            _, browsing in pinnedSidebarInteraction?.setSearchGridFocused(browsing)
        }
        .onChange(of: gridHasFocus) { _, focused in
            if focused { headerKeepsSearchCollapsed = true }
        }
        .onChange(of: resultsHaveFocus) { _, focused in
            if !focused { headerKeepsSearchCollapsed = false }
        }
        #if os(tvOS)
        .onChange(of: isActive, initial: true) { _, active in
            guard let interaction = pinnedSidebarInteraction else { return }
            if active {
                interaction.setPageBackHandler(owner: pageBackOwner) { panelsOnly in
                    handleSearchBack(panelsOnly: panelsOnly)
                }
            } else {
                interaction.clearPageBackHandler(owner: pageBackOwner)
            }
        }
        .onExitCommand(perform: searchExitCommandAction)
        .alert(
            requestFailure.map { Text($0.failureTitle ?? "Request Failed") } ?? Text("Request Failed"),
            isPresented: Binding(get: { requestFailure != nil }, set: { if !$0 { requestFailure = nil } }),
            presenting: requestFailure
        ) { _ in
            Button("OK", role: .cancel) { requestFailure = nil }
        } message: { failure in
            switch failure.failureMessage {
            case let .copy(copy): Text(copy)
            case let .serverText(text): Text(verbatim: text)
            case nil: EmptyView()
            }
        }
        #endif
        .onDisappear {
            pinnedSidebarInteraction?.setSearchResultsFocused(false)
            pinnedSidebarInteraction?.setSearchGridFocused(false)
            #if os(tvOS)
            pinnedSidebarInteraction?.clearPageBackHandler(owner: pageBackOwner)
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            if let mutation = MediaItemMutation.from(note) {
                viewModel.applyWatchedState(mutation)
            } else if !query.isEmpty {
                refresh &+= 1
            }
        }
    }

    private var resultsHaveFocus: Bool {
        #if os(tvOS)
        gridHasFocus || headerHasFocus || comparedHasFocus
        #else
        gridHasFocus
        #endif
    }

    #if os(tvOS)
    private var searchExitCommandAction: (() -> Void)? {
        if ask != nil { return closeAsk }
        if picker != nil { return closePicker }
        if pinnedSidebarInteraction == nil, !showsBrowser, resultsHaveFocus {
            return { _ = handleSearchBack(panelsOnly: false) }
        }
        return nil
    }

    /// Three-step Back flow on Search:
    /// 1. In movies/results: jumps to the top-left filter while keeping the search input collapsed.
    /// 2. On the filter bar (or compared title): opens and focuses the top search keyboard.
    /// 3. On the top search keyboard: returns `false` so the shell opens the left menu.
    private func handleSearchBack(panelsOnly: Bool) -> Bool {
        if ask != nil {
            closeAsk()
            return true
        }
        if picker != nil {
            closePicker()
            return true
        }
        guard !panelsOnly, !showsBrowser, resultsHaveFocus else { return false }
        if gridHasFocus, let topLeft = topLeftHeaderFocus {
            headerKeepsSearchCollapsed = true
            toFilters.prepareCollapsedFilterFocus?()
            focusHeader(topLeft)
            return true
        }
        headerKeepsSearchCollapsed = false
        toFilters.revealSearchHeader?()
        if comparedHasFocus {
            toFilters.scrollToTop()
            setResultsAside()
            return toCompared.returnFocusToKeyboard()
        }
        if gridHasFocus {
            toResults.scrollToTop()
            toFilters.scrollToTop()
            return toResults.returnFocusToKeyboard() || toFilters.returnFocusToKeyboard()
        }
        toFilters.scrollToTop()
        return toFilters.returnFocusToKeyboard()
    }

    private var topLeftHeaderFocus: SearchFocusTarget? {
        if viewModel.missingSeasons != nil { return .filter(.missingFilter) }
        if viewModel.episodes != nil || viewModel.describedEpisodes != nil { return .filter(.season) }
        if let understood = viewModel.interpretation {
            if viewModel.assistant != nil { return .filter(.ask) }
            if let first = understood.buttons(includesOutsideTitles: viewModel.includesOutsideTitles).first {
                return .filter(.part(first))
            }
            return .filter(.add)
        }
        let scopes = SearchSection.scopes(in: viewModel.state.value ?? [])
        if scopes.count > 1, let first = scopes.first {
            return .scope(first)
        }
        if viewModel.assistant != nil { return .filter(.ask) }
        return nil
    }
    #endif

    private var fieldText: Binding<String> {
        #if os(tvOS)
        if ask != nil {
            // Offline, the search is shown again: nothing came of the words.
            return Binding(
                get: { ask?.answer?.screen == .offline ? viewModel.query : ask?.text ?? "" },
                set: { if ask?.sentence == nil { ask?.text = $0 } }
            )
        }
        if picker != nil {
            return Binding(get: { picker?.text ?? "" }, set: { picker?.text = $0 })
        }
        #endif
        return $viewModel.query
    }

    private var fieldPrompt: Text {
        #if os(tvOS)
        if ask != nil { return Text("Say or type a change") }
        switch picker?.kind {
        case .genre: return Text("Type or say a genre")
        case .topic: return Text("Type or say a topic or genre")
        case .person: return Text("Type or say a name")
        case .studio: return Text("Type or say a studio")
        case .title: return Text("Type or say a title")
        case nil: break
        }
        #endif
        return viewModel.musicLibraries.isEmpty ? Text("Movies, shows, people, and studios") : Text("Search your libraries")
    }

    @ViewBuilder
    private var editor: some View {
        #if os(tvOS)
        if let missing = viewModel.missingSeasons {
            if let picker {
                SearchNamePicker(picker: picker, current: missing.title.map(MediaSearchChoice.similar), names: showNames) { choice in
                    self.picker = nil
                    if case let .similar(title) = choice, title != missing.title {
                        Task {
                            await viewModel.showMissingSeasons(of: title)
                            let hasResults = viewModel.missingSeasons?.listedSeasons.isEmpty == false
                            let moved = hasResults ? await moveFocus(with: toResults) : false
                            if !moved {
                                focusFilter(.missingFilter)
                            }
                        }
                    } else {
                        focusCompared()
                    }
                }
            } else {
                missingSeasonsResults(missing)
            }
        } else if let episodes = viewModel.episodes {
            if let picker {
                SearchNamePicker(picker: picker, current: episodes.title.map(MediaSearchChoice.similar), names: showNames) { choice in
                    self.picker = nil
                    if case let .similar(title) = choice, title != episodes.title {
                        Task {
                            await viewModel.showEpisodes(of: title)
                            let hasResults = viewModel.episodes?.listed.isEmpty == false
                            let moved = hasResults ? await moveFocus(with: toResults) : false
                            if !moved {
                                focusFilter(.season)
                            }
                        }
                    } else {
                        focusCompared()
                    }
                }
            } else {
                episodeResults(episodes)
            }
        } else if let described = viewModel.describedEpisodes {
            if let picker {
                SearchNamePicker(picker: picker, current: described.title.map(MediaSearchChoice.similar), names: showNames) { choice in
                    self.picker = nil
                    if case let .similar(title) = choice, title != described.title {
                        Task {
                            await viewModel.showDescribedEpisodes(of: title)
                            let hasResults = viewModel.describedEpisodes?.listed.isEmpty == false
                            let moved = hasResults ? await moveFocus(with: toResults) : false
                            if !moved {
                                focusFilter(.season)
                            }
                        }
                    } else {
                        focusCompared()
                    }
                }
            } else {
                describedEpisodeResults(described)
            }
        } else if let understood = viewModel.interpretation ?? (picker == nil ? nil : viewModel.narrowable) {
            if let picker {
                SearchNamePicker(
                    picker: picker, current: picker.replacing.flatMap(understood.choice(for:)), names: viewModel.names
                ) { choice in
                    let refined = understood.applying(choice, replacing: picker.replacing)
                    self.picker = nil
                    if case .similar = choice {
                        if choice != understood.choice(for: .similar) {
                            said = nil
                            viewModel.refine(refined)
                        }
                        focusCompared()
                    } else {
                        refine(refined, from: understood, focusing: refined.parts.first { refined.choice(for: $0) == choice }.map(SearchFilterFocus.part) ?? .add)
                    }
                }
            } else {
                understoodResults(understood)
            }
        } else {
            titleResults
        }
        #else
        titleResults
        #endif
    }

    @ViewBuilder
    private var titleResults: some View {
        if query.isEmpty {
            Color.clear
        } else if showsAskWithoutResults {
            #if os(tvOS)
            // A sentence can lead to a search that finds nothing, and Undo has to be reachable.
            ScrollView {
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.medium) {
                    titleHeader(scopes: [], selected: .topResults, spacing: PlozzTheme.Spacing.medium)
                    Group {
                        if case .empty = viewModel.state {
                            PlozzEmptyStateView("No results. Try a different search.")
                        } else {
                            ContentStateView(state: viewModel.state, onRetry: { refresh &+= 1 }) { _ in EmptyView() }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
                }
            }
            .scrollClipDisabled()
            .scrollsTopNavigation()
            #endif
        } else if case .empty = viewModel.state {
            PlozzEmptyStateView("No results. Try a different search.")
        } else {
            ContentStateView(
                state: viewModel.state,
                emptyMessage: "No results. Try a different search.",
                onRetry: { refresh &+= 1 }
            ) { sections in
                results(sections)
            }
        }
    }

    private var showsAskWithoutResults: Bool {
        #if os(tvOS)
        guard viewModel.assistant != nil else { return false }
        switch viewModel.state {
        case .empty, .failed: return true
        default: return false
        }
        #else
        false
        #endif
    }

    #if os(tvOS)
    /// One mixed list under the filters. The row stays in place while a changed filter
    /// loads or finds nothing, so focus is never lost from it. A title that the list is
    /// compared to takes the left side.
    private func understoodResults(_ understood: MediaSearchInterpretation) -> some View {
        let state = viewModel.state
        let section = state.value?.first
        let missingName = section == nil ? understood.missingName : nil
        let compared = missingName == nil ? understood.filters.similarTo : nil
        let includesOutsideTitles = viewModel.includesOutsideTitles
        let button = askButton
        let lit = said.flatMap { $0.isLit ? SearchLit(serial: $0.serial, parts: $0.note.changedParts) : nil }
        let note = ask == nil ? said?.note : nil
        let unnamed = understood.unapplied.filter { said?.note.skipped.contains($0) != true }
        let loosening = missingName == nil && isSparse(section) ? understood.loosening : nil
        let offer = loosening.map { part in
            SearchLooseningOffer(understood: understood, part: part, hasResults: section != nil) { refine($0, from: understood) }
        }
        let header = headerFocus { focus, _ in
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.medium) {
                if let name = missingName {
                    VStack(spacing: PlozzTheme.Spacing.large) {
                        PlozzEmptyStateView("Couldn’t find “\(name)”.")
                        Button(understood.isMissingTitle ? "Search Without the Title" : "Search Without the Name") { refine(understood.withoutMissingName(), from: understood, focusing: .part(.ownership)) }
                            .accessibilityIdentifier("search-without-name")
                        Button(understood.isMissingTitle ? "Type or Say the Title…" : "Type or Say the Name…") {
                            picker = MediaSearchNamePicker(adding: understood.isMissingTitle ? .similar : .person, includesTopics: includesOutsideTitles)
                        }
                        .accessibilityIdentifier("search-name-again")
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    SearchFilterBar(
                        understood: understood, includesOutsideTitles: includesOutsideTitles,
                        focus: focus, person: viewModel.person,
                        alternatives: { await viewModel.alternatives(to: $0, in: understood) },
                        onSelectPerson: onSelectPerson, pick: { picker = $0 }, refine: { refine($0, from: understood) },
                        ask: button?(focus), lit: lit, fadesLeading: compared != nil,
                        found: section.map { ($0.items.count, viewModel.hasMoreTitles) }
                    )
                    .background { SearchFocusRegion(handoff: toFilters) }
                    if let note { askNote(note) }
                    if !unnamed.isEmpty { SearchFilterNote(unapplied: unnamed) }
                    if section == nil {
                        if case .failed(let error) = state {
                            ContentStateView(state: LoadState<Never>.failed(error), onRetry: { refresh &+= 1 }) { _ in EmptyView() }
                        } else if case .empty = state {
                            PlozzEmptyStateView("Nothing matches. Change or remove a filter.")
                        } else {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                        offer
                    }
                }
            }
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        }
        let footer: AnyView? = {
            if section == nil { return nil }
            if viewModel.isLoadingMoreTitles {
                return AnyView(VStack(spacing: PlozzTheme.Spacing.medium) {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, PlozzTheme.Spacing.medium)
                    offer
                }.padding(.horizontal, PlozzTheme.Metrics.screenPadding))
            }
            return offer.map { AnyView($0.padding(.horizontal, PlozzTheme.Metrics.screenPadding)) }
        }()
        let page = resultPage(
            section: section, isCompared: compared != nil,
            spacing: PlozzTheme.Spacing.medium, header: header, footer: footer,
            onNearEnd: { columns in viewModel.loadMoreResults(columns: columns) }
        )
        // Always the same stack, so the results keep their focus as the left side comes and goes.
        return ZStack(alignment: .leading) {
            if let compared { comparedSide(compared) }
            page.padding(.leading, compared == nil ? 0 : SearchComparedTitle.resultsInset)
        }
    }

    /// The show's seasons reconciled across library, catalog, and Seerr, with its show on the left.
    private func missingSeasonsResults(_ missing: MissingSeasonsAnswer) -> some View {
        let button = askButton
        let note = ask == nil ? said?.note : nil
        let columns = max(4, metrics.posterGridColumns - 2)
        let requestAction: (([Int]) -> Void)? = viewModel.canRequestMissingSeasons ? { seasons in
            Task {
                if let result = await viewModel.requestMissingSeasons(seasons) {
                    if result.failureTitle != nil, result.failureTitle?.key != "Already Requested" {
                        requestFailure = result
                    } else if result.isSuccess || result.failureTitle?.key == "Already Requested",
                              viewModel.missingSeasons?.requestableSeasonNumbers.isEmpty == true {
                        focusFilter(.missingFilter)
                    }
                }
            }
        } : nil
        let header = headerFocus { focus, _ in
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.medium) {
                SearchMissingSeasonsBar(
                    answer: missing,
                    focus: focus,
                    setFilter: viewModel.filterMissingSeasons,
                    onRequestSeasons: requestAction,
                    ask: button?(focus)
                )
                .background { SearchFocusRegion(handoff: toFilters) }
                if let note { askNote(note) }
            }
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        }
        let title = missing.title ?? .init(tmdbID: 0, name: missing.show.title, year: missing.show.productionYear, kind: .series)
        let page = ScrollView {
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.medium) {
                header
                SearchMissingSeasonsGrid(
                    answer: missing,
                    columns: columns,
                    onOpenSeason: { entry in
                        onSelect(entry.item.locallyValidatedPlayableSource ? entry.item : missing.show)
                    },
                    onRequestSeasons: requestAction,
                    onShowAll: {
                        viewModel.filterMissingSeasons(.all)
                        focusFilter(.missingFilter)
                    }
                )
                .background {
                    SearchFocusRegion(handoff: toResults)
                    NativeFocusRegionObserver(
                        isEnabled: true,
                        onFocusExited: { gridHasFocus = false },
                        onFocusEntered: { gridHasFocus = true }
                    )
                }
                .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            }
            .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
        }
        .scrollClipDisabled()
        .scrollsTopNavigation()
        .onDisappear { gridHasFocus = false }
        return ZStack(alignment: .leading) {
            comparedSide(title, item: missing.show, seasons: missing.seasons.count, canChange: missing.title != nil)
            page.padding(.leading, SearchComparedTitle.resultsInset)
        }
    }

    /// The episodes matched against a viewer's description, with their show on the left.
    private func describedEpisodeResults(_ described: DescribedEpisodesAnswer) -> some View {
        let section = viewModel.state.value?.first.flatMap { $0.items.isEmpty ? nil : $0 }
        let button = askButton
        let note = ask == nil ? said?.note : nil
        let header = headerFocus { focus, _ in
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.medium) {
                SearchDescribedEpisodesBar(
                    described: described,
                    count: section?.items.count ?? 0,
                    includesOutsideTitles: viewModel.includesOutsideTitles,
                    focus: focus,
                    selectSeason: viewModel.selectDescribedSeason,
                    filter: viewModel.filterDescribedEpisodes,
                    ask: button?(focus)
                )
                .background { SearchFocusRegion(handoff: toFilters) }
                if let note { askNote(note) }
                if described.aiFailure != nil {
                    Label {
                        Text("Couldn’t reach your AI service — showing closest matches from episode summaries.")
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.callout)
                    .plozzForeground(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("search-described-ai-note")
                }
                if section == nil {
                    if case .loading = viewModel.state {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        PlozzEmptyStateView("No matching episodes found.")
                    }
                }
            }
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        }
        let title = described.title ?? .init(tmdbID: 0, name: described.show.title, year: described.show.productionYear, kind: .series)
        return ZStack(alignment: .leading) {
            comparedSide(title, item: described.show, seasons: described.seasonCount, canChange: described.title != nil)
            resultPage(
                section: section, isCompared: true, style: .landscape, spacing: PlozzTheme.Spacing.medium, header: header, footer: nil
            )
            .padding(.leading, SearchComparedTitle.resultsInset)
        }
    }

    /// The episode asked for and the ones after it, with its show on the left.
    private func episodeResults(_ episodes: EpisodeSearchAnswer) -> some View {
        let section = viewModel.state.value?.first.flatMap { $0.items.isEmpty ? nil : $0 }
        let button = askButton
        let note = ask == nil ? said?.note : nil
        let header = headerFocus { focus, _ in
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.medium) {
                SearchEpisodeBar(
                    episodes: episodes, count: section?.items.count ?? 0, includesOutsideTitles: viewModel.includesOutsideTitles,
                    focus: focus, showSeason: { number in Task { await viewModel.showSeason(number) } },
                    filter: viewModel.filterEpisodes, ask: button?(focus)
                )
                .background { SearchFocusRegion(handoff: toFilters) }
                if let note { askNote(note) }
                if episodes.isMissing {
                    Text("Couldn’t find that episode. Here is the season.").font(.system(size: 24)).plozzForeground(.secondary)
                        .accessibilityIdentifier("search-episode-missing")
                }
                if section == nil {
                    if case .loading = viewModel.state {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        PlozzEmptyStateView("No episodes")
                    }
                }
            }
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        }
        let title = episodes.title ?? .init(tmdbID: 0, name: episodes.show.title, year: episodes.show.productionYear, kind: .series)
        return ZStack(alignment: .leading) {
            comparedSide(title, item: episodes.show, seasons: episodes.seasonCount, canChange: episodes.title != nil)
            resultPage(
                section: section, isCompared: true, style: .landscape, spacing: PlozzTheme.Spacing.medium, header: header, footer: nil
            )
            .padding(.leading, SearchComparedTitle.resultsInset)
        }
    }

    /// Only shows have episodes.
    private func showNames(_ picker: MediaSearchNamePicker) async -> MediaSearchNameList {
        var names = await viewModel.names(picker)
        names.choices.removeAll { if case let .similar(title) = $0 { title.kind != .series } else { true } }
        return names
    }

    /// An episode or season that isn't in the library has no page of its own; its show's offers the season.
    private func openResult(_ item: MediaItem) {
        if let missing = viewModel.missingSeasons, item.kind == .season, !item.locallyValidatedPlayableSource {
            onSelect(missing.show)
        } else if let episodes = viewModel.episodes, item.kind == .episode, !item.locallyValidatedPlayableSource {
            onSelect(episodes.show)
        } else if let described = viewModel.describedEpisodes, item.kind == .episode, !item.locallyValidatedPlayableSource {
            onSelect(described.show)
        } else {
            onSelect(item)
        }
    }

    @ViewBuilder
    private func comparedSide(_ title: MediaSearchFilters.Title) -> some View {
        comparedSide(title, item: viewModel.comparedItem, seasons: nil, canChange: true)
    }

    @ViewBuilder
    private func comparedSide(_ title: MediaSearchFilters.Title, item: MediaItem?, seasons: Int?, canChange: Bool) -> some View {
        SearchScenePicture(
            image: scene.title == title ? scene.image : nil, results: toFilters, titleHasFocus: comparedHasFocus,
            onReach: { comparedIsReachable = $0 }, onLeaveUp: leaveComparedUpward
        )
        .frame(width: SearchComparedTitle.pictureWidth)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        SearchComparedTitle(
            title: title, item: item, seasons: seasons, region: toCompared, onFocusChange: { comparedHasFocus = $0 },
            change: {
                guard canChange else { return item.map(onSelect) ?? () }
                var picker = MediaSearchNamePicker(replacing: .similar, includesTopics: viewModel.includesOutsideTitles)
                picker?.comparing = title
                comparedIsReachable = false
                self.picker = picker
            },
            open: onSelect
        )
        .disabled(!(comparedIsReachable || comparedHasFocus || wantsCompared || voiceOver || switchControl))
        .onChange(of: comparedHasFocus) { _, focused in
            if focused { comparedIsReachable = true }
        }
        .task(id: SceneWork(title: title, hasDetails: item != nil)) {
            await scene.load(title, item: item, artwork: artworkPolicy.forArea(.search))
        }
    }

    private struct SceneWork: Equatable {
        let title: MediaSearchFilters.Title
        let hasDetails: Bool
    }

    /// The results give up focus while it moves, so it can't settle back into them.
    private func setResultsAside() {
        toCompared.aside = { [toFilters] in toFilters.scrollView.map { [$0] } ?? [] }
    }

    /// After choosing a title, or backing out of the choice.
    private func focusCompared() {
        wantsCompared = true
        setResultsAside()
        Task {
            // New content takes a few updates to get on screen.
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                if comparedHasFocus || toCompared.moveFocus() { break }
            }
            wantsCompared = false
        }
    }

    private func leaveComparedUpward() {
        toFilters.scrollToTop()
        setResultsAside()
        Task {
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(50))
                if toCompared.returnFocusToKeyboard() { return }
            }
        }
    }

    /// The system focus effect gets the native grid. Plozz's own styles keep SwiftUI's, which
    /// draws them.
    @ViewBuilder
    private func resultPage(
        section: SearchSection?, isCompared: Bool = false, style: PosterCardView.Style = .poster, spacing: CGFloat, header: AnyView, footer: AnyView?, onNearEnd: ((Int) -> Void)? = nil
    ) -> some View {
        // Beside a compared title there are fewer across, five at the default density, their
        // artwork on the column's edges, the first row 38 pt under the filter buttons, of which
        // the row itself keeps 12.
        let columns = style == .landscape ? max(2, (metrics.posterGridColumns - 1) / 2) : isCompared ? max(4, metrics.posterGridColumns - 2) : metrics.posterGridColumns
        let nearEnd: (() -> Void)? = onNearEnd.map { callback in { callback(columns) } }
        let captions: PosterCaptionStyle = isCompared ? .leading : .standard
        let underRow = 38 - PlozzTheme.Spacing.small
        // The room around borderless artwork, which lining up the artwork leaves out.
        let outset = isCompared && cardStyle != .framed ? metrics.borderlessCardSideMargin : 0
        if focusStyle.usesSystemEffect {
            SearchResultsGrid(
                section: section, columns: columns, spoilerSettings: spoilerSettings,
                // Its cells keep their own room above the artwork.
                header: header, headerSpacing: isCompared ? underRow - PlozzTheme.Spacing.large : spacing,
                footer: footer, captions: captions, style: style,
                filters: toFilters, results: toResults, musicCard: musicCard, onSelectPerson: onSelectPerson,
                onSelect: openResult, onFocusChange: { gridHasFocus = $0 }, onNearEnd: nearEnd
            )
            .ignoresSafeArea(edges: .vertical)
            .onDisappear { gridHasFocus = false }
        } else {
            ScrollView {
                LazyVStack(
                    alignment: .leading,
                    spacing: isCompared ? max(0, underRow - metrics.sectionTitleSpacing - (cardStyle == .framed ? metrics.cardInset : 0)) : spacing,
                    pinnedViews: [.sectionHeaders]
                ) {
                    Section {
                        if let section {
                            SearchCards(
                                section: section, columns: columns, captions: captions, style: style, spoilerSettings: spoilerSettings,
                                onSelectPerson: onSelectPerson, musicCard: musicCard, onSelect: openResult,
                                onFocusChange: { gridHasFocus = $0 }, onNearEnd: nearEnd
                            )
                            .background { SearchFocusRegion(handoff: toResults) }
                            .padding(.horizontal, PlozzTheme.Metrics.screenPadding - outset)
                        }
                        footer
                    } header: {
                        header
                    }
                }
                .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
            }
            .background {
                SearchSwiftUIScrollCollapseBridge(
                    filters: toFilters,
                    results: toResults,
                    isBrowsingResults: gridHasFocus,
                    isHeaderFocused: headerHasFocus
                )
            }
            .scrollClipDisabled()
            .scrollsTopNavigation()
        }
    }

    private func headerFocus<Content: View>(
        @ViewBuilder _ content: @escaping (FocusState<SearchFilterFocus?>.Binding, FocusState<SearchSection.Kind?>.Binding) -> Content
    ) -> AnyView {
        AnyView(SearchHeaderFocus(request: filterRequest, onFocusPresence: { headerHasFocus = $0 }, content: content))
    }

    /// Back to the row, on the filter that was going to change.
    private func closePicker() {
        let part = picker?.replacing
        picker = nil
        if part == .similar {
            focusCompared()
        } else {
            focusFilter(part.map(SearchFilterFocus.part) ?? .add)
        }
    }

    /// Changing or removing a filter can take its button away, and focus would go back to the
    /// keyboard with it. It stays in the row, on the new value or the filter next to it.
    private func refine(_ refined: MediaSearchInterpretation, from old: MediaSearchInterpretation, focusing: SearchFilterFocus? = nil) {
        said = nil
        viewModel.refine(refined)
        let includesOutsideTitles = viewModel.includesOutsideTitles
        let before = old.buttons(includesOutsideTitles: includesOutsideTitles)
        let after = refined.buttons(includesOutsideTitles: includesOutsideTitles)
        if let focusing {
            focusFilter(focusing)
        } else if let gone = before.firstIndex(where: { !after.contains($0) }) {
            let next = after.first { !before.contains($0) } ?? (after.isEmpty ? nil : after[min(gone, after.count - 1)])
            focusFilter(next.map(SearchFilterFocus.part) ?? .add)
        }
    }

    private func focusFilter(_ filter: SearchFilterFocus) {
        focusHeader(.filter(filter))
    }

    private func focusHeader(_ target: SearchFocusTarget) {
        focusHeaderTask?.cancel()
        filterRequest = SearchFocusRequest(serial: (filterRequest?.serial ?? 0) + 1, target: target)
        if toFilters.moveFocus() {
            // Re-assert on the next turn in case entering the header just enabled sibling pills.
            focusHeaderTask = Task {
                await Task.yield()
                guard !Task.isCancelled else { return }
                filterRequest = SearchFocusRequest(serial: (filterRequest?.serial ?? 0) + 1, target: target)
            }
            return
        }
        focusHeaderTask = Task {
            await moveFocus(with: toFilters)
            guard !Task.isCancelled else { return }
            filterRequest = SearchFocusRequest(serial: (filterRequest?.serial ?? 0) + 1, target: target)
        }
    }

    /// New content takes a few updates to get on screen, and can't take focus before that.
    @discardableResult
    private func moveFocus(with handoff: SearchFocusHandoff) async -> Bool {
        if handoff.moveFocus() { return true }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(25))
            if Task.isCancelled { return false }
            if handoff.moveFocus() { return true }
        }
        return false
    }

    // MARK: Ask AI

    /// Built with the hosting header's focus state. Its values are read now, so a change to
    /// them updates this view and with it the header.
    private var askButton: ((FocusState<SearchFilterFocus?>.Binding) -> SearchAskButton)? {
        guard let assistant = viewModel.assistant else { return nil }
        let mood = ask.map { $0.answer?.mood ?? ($0.sentence == nil ? .ready : .thinking) } ?? said?.mood ?? .ready
        return { focus in SearchAskButton(mood: mood, focus: focus) { openAsk(host: assistant.host) } }
    }

    private func openAsk(host: String) {
        // Nothing scrolls while asking, so the row's place now is the stage's.
        if let bottom = toFilters.bottom { stageTop = bottom + PlozzTheme.Spacing.medium - editorTop }
        ask = SearchAsk(host: host)
        Task {
            // The row is disabled an update later, and until then keeps its focus.
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(50))
                if ask == nil || toFilters.returnFocusToKeyboard() { return }
            }
        }
    }

    private func askNote(_ note: MediaSearchFollowUpNote) -> some View {
        SearchAskNoteLine(note: note) {
            let before = viewModel.followedUp
            if viewModel.undoFollowUp(), let note = self.note(.undone, before: before) { remember(note) }
            returnToAsk()
        }
    }

    @ViewBuilder
    private var askStage: some View {
        if let ask {
            // Beside a compared title or TV show sub-page it covers the results only.
            let isCompared = viewModel.comparedTitle != nil || viewModel.episodes != nil
                || viewModel.missingSeasons != nil || viewModel.describedEpisodes != nil
            SearchAskStage(ask: ask, handoff: toStage, submit: submitAsk, dismiss: closeAsk)
                .padding(.leading, isCompared ? SearchComparedTitle.resultsInset : PlozzTheme.Metrics.screenPadding - 36)
                .padding(.trailing, isCompared ? 0 : PlozzTheme.Metrics.screenPadding - 36)
                .padding(.top, stageTop)
        }
    }

    private func submitAsk() {
        guard let words = ask?.text.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty, ask?.sentence == nil
        else { return }
        ask?.sentence = words
    }

    /// Back, a press, or time: a sentence still waiting is dropped, an answer stays under the row.
    private func closeAsk() {
        let answer = ask?.answer
        ask = nil
        if let answer { remember(answer) }
        returnToAsk()
    }

    /// The changes apply as the answer lands, so the new search loads behind the stage.
    private func followUp() async {
        guard let sentence = ask?.sentence, ask?.answer == nil else { return }
        guard let assistant = viewModel.assistant else { return closeAsk() }
        let before = viewModel.followedUp
        let outcome = await viewModel.followUp(sentence, answer: assistant.answer)
        guard !Task.isCancelled, ask?.sentence == sentence else { return }
        let answer = note(outcome, before: before)
        ask?.answer = answer
        guard answer?.screen != nil else { return closeAsk() }
        // Sent from the keyboard, focus is still there, where a press would type.
        await moveFocus(with: toStage)
        guard let time = answer?.screenTime else { return }
        do { try await Task.sleep(for: time) } catch { return }
        closeAsk()
    }

    private func note(_ outcome: MediaSearchFollowUpOutcome, before: MediaSearchInterpretation?) -> MediaSearchFollowUpNote? {
        MediaSearchFollowUpNote(
            outcome, before: before, after: viewModel.followedUp, canUndo: viewModel.canUndoFollowUp,
            includesOutsideTitles: viewModel.includesOutsideTitles, locale: locale
        )
    }

    private func remember(_ note: MediaSearchFollowUpNote) {
        saidSerial += 1
        said = Said(serial: saidSerial, query: query, note: note)
    }

    /// A new title search takes the row away until it has results.
    private func returnToAsk() {
        if viewModel.interpretation == nil, case .loading = viewModel.state {
            returnsToAsk = true
        } else {
            focusFilter(.ask)
        }
    }

    private func titleHeader(scopes: [SearchSection.Kind], selected: SearchSection.Kind, spacing: CGFloat) -> AnyView {
        let button = askButton
        let narrowable = viewModel.narrowable
        let includesOutsideTitles = viewModel.includesOutsideTitles
        let note = ask == nil ? said?.note : nil
        return headerFocus { focus, scopeFocus in
            VStack(spacing: spacing) {
                if !scopes.isEmpty || button != nil {
                    SearchCategoryTags(scopes: scopes, selected: selected, focus: scopeFocus, select: { scope = $0 }) {
                        button?(focus)
                        if let narrowable {
                            SearchAddFilterMenu(
                                understood: narrowable, includesOutsideTitles: includesOutsideTitles,
                                pick: { picker = $0 }, refine: { refine($0, from: narrowable, focusing: .add) }
                            )
                        }
                    }
                    .background { SearchFocusRegion(handoff: toFilters) }
                }
                if let note { askNote(note).padding(.horizontal, PlozzTheme.Metrics.screenPadding) }
            }
        }
    }

    private func isSparse(_ section: SearchSection?) -> Bool {
        if case .empty = viewModel.state { return true }
        return section.map { $0.items.count < 5 } ?? false
    }

    /// One more press opens what was asked for. Typing keeps the keyboard.
    private func focusFirstResultIfSpoken() async {
        guard let spoken = spokenQuery else { return }
        spokenQuery = nil
        guard spoken == query,
              viewModel.state.value?.first?.items.isEmpty == false else { return }
        await moveFocus(with: toResults)
    }
    #endif

    private func results(_ sections: [SearchSection]) -> some View {
        let scopes = SearchSection.scopes(in: sections)
        let selected = scopes.contains(scope) ? scope : .topResults
        let section = sections.first { $0.kind == selected }
        #if os(tvOS)
        // The spacing a scroll view puts between its own children.
        let spacing = PlozzTheme.Spacing.xSmall
        return resultPage(
            section: section, spacing: spacing,
            header: titleHeader(scopes: scopes.count > 1 ? scopes : [], selected: selected, spacing: spacing), footer: nil,
            onNearEnd: { columns in viewModel.loadMoreResults(columns: columns) }
        )
        #else
        if let section, section.items.isEmpty && section.people.isEmpty && section.music.isEmpty {
            return AnyView(PlozzEmptyStateView("No results. Try a different search."))
        }
        return AnyView(ScrollView {
            if let section {
                SearchCards(
                    section: section, columns: metrics.posterGridColumns, spoilerSettings: spoilerSettings,
                    onSelectPerson: onSelectPerson, musicCard: musicCard, onSelect: { item in
                        if let missing = viewModel.missingSeasons, item.kind == .season, !item.locallyValidatedPlayableSource {
                            onSelect(missing.show)
                        } else if let episodes = viewModel.episodes, item.kind == .episode, !item.locallyValidatedPlayableSource {
                            onSelect(episodes.show)
                        } else if let described = viewModel.describedEpisodes, item.kind == .episode, !item.locallyValidatedPlayableSource {
                            onSelect(described.show)
                        } else {
                            onSelect(item)
                        }
                    },
                    onFocusChange: { gridHasFocus = $0 },
                    onNearEnd: { viewModel.loadMoreResults(columns: metrics.posterGridColumns) }
                )
                .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
                .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
            }
        }
        .scrollClipDisabled()
        .scrollsTopNavigation())
        #endif
    }

    private struct SearchWork: Equatable {
        let query: String
        let refresh: Int
        let historyRevision: UInt64?
        let musicLibraries: [String: [String]]
        let refinement: MediaSearchInterpretation?
    }
}

#if os(tvOS)
/// A filter or scope pill for the header to focus. A new number asks again for the same one.
private enum SearchFocusTarget: Equatable {
    case filter(SearchFilterFocus)
    case scope(SearchSection.Kind)
}

private struct SearchFocusRequest: Equatable {
    let serial: Int
    let target: SearchFocusTarget
}

/// Owns the header's focus state, which has to live in the view tree that hosts the header.
private struct SearchHeaderFocus<Content: View>: View {
    let request: SearchFocusRequest?
    let onFocusPresence: (Bool) -> Void
    @ViewBuilder let content: (FocusState<SearchFilterFocus?>.Binding, FocusState<SearchSection.Kind?>.Binding) -> Content
    @FocusState private var filter: SearchFilterFocus?
    @FocusState private var scope: SearchSection.Kind?

    var body: some View {
        content($filter, $scope)
            .onChange(of: request) { _, request in
                guard let request else { return }
                switch request.target {
                case let .filter(target):
                    scope = nil
                    filter = target
                case let .scope(target):
                    filter = nil
                    scope = target
                }
            }
            .onChange(of: filter != nil || scope != nil, initial: true) { _, hasFocus in onFocusPresence(hasFocus) }
            .onDisappear { onFocusPresence(false) }
    }
}

private struct SearchCategoryTags<Trailing: View>: View {
    let scopes: [SearchSection.Kind]
    let selected: SearchSection.Kind
    let focus: FocusState<SearchSection.Kind?>.Binding
    let select: (SearchSection.Kind) -> Void
    @ViewBuilder let trailing: Trailing
    @FocusState private var trailingHasFocus: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var leadingFade: CGFloat = 0

    var body: some View {
        let enteringWithRemote = focus.wrappedValue == nil && !voiceOver && !switchControl
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: PlozzTheme.Spacing.small) {
                    ForEach(scopes, id: \.self) { kind in
                        Button { select(kind) } label: {
                            Text(kind.title)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize()
                        }
                        .buttonStyle(PlozzSeasonTabStyle(isSelected: kind == selected))
                        .focusEffectDisabled()
                        .focused(focus, equals: kind)
                        .disabled(enteringWithRemote && kind != selected)
                        .accessibilityAddTraits(kind == selected ? .isSelected : [])
                        .accessibilityIdentifier("search-scope-\(kind.rawValue)")
                        .id(kind)
                    }
                    trailing
                        .focused($trailingHasFocus)
                        // Without tags, these are the only way in.
                        .disabled(!scopes.isEmpty && enteringWithRemote && !trailingHasFocus)
                }
                .padding(PlozzTheme.Spacing.small)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.leading)
            .defaultScrollAnchor(.center, for: .alignment)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(PlozzTheme.Spacing.xLarge, max(0, geometry.contentOffset.x + geometry.contentInsets.leading))
            } action: { _, width in
                leadingFade = width
            }
            .leadingEdgeFadeMask(fadeWidth: leadingFade)
            .accessibilityIdentifier("search-category-row")
            .onChange(of: scopes, initial: true) { _, _ in
                proxy.scrollTo(selected, anchor: selected == .topResults ? .leading : nil)
            }
            .onChange(of: selected) { _, kind in
                if focus.wrappedValue != kind { proxy.scrollTo(kind, anchor: kind == .topResults ? .leading : nil) }
            }
        }
        .focusSection()
        .onChange(of: focus.wrappedValue) { _, kind in
            if let kind { select(kind) }
        }
    }
}
#endif

struct SearchPersonTile: View {
    let hit: SearchPerson
    let action: () -> Void
    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        CircularFocusTile(
            diameter: metrics.castTileDiameter, focusPadding: metrics.circleFocusPadding,
            action: action, nativeName: hit.person.name,
            avatar: { PersonSearchPortrait(person: hit.person) },
            caption: { _ in
                VStack {
                    Text(verbatim: hit.person.name)
                    if let credit = hit.distinguishingCredit {
                        Text(verbatim: credit).font(.caption).plozzForeground(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
            }
        )
        .plozzCircularFocusStyle()
    }
}

/// SwiftUI's result grid: every list on iPhone, iPad and Mac, and on Apple TV the ones shown
/// with Plozz's own focus styles.
private struct SearchCards: View {
    let section: SearchSection
    let columns: Int
    var captions = PosterCaptionStyle.standard
    var style = PosterCardView.Style.poster
    let spoilerSettings: SpoilerSettings
    let onSelectPerson: ((SearchPerson) -> Void)?
    let musicCard: ((MusicSearchHit) -> AnyView)?
    let onSelect: (MediaItem) -> Void
    let onFocusChange: (Bool) -> Void
    var onNearEnd: (() -> Void)? = nil
    @FocusState private var focusedID: String?
    @Environment(\.plozzMetrics) private var metrics
    @State private var focusedOrder = SearchFocusOrder()
    #if os(tvOS)
    @Environment(\.locale) private var locale
    @Environment(\.plozzSeerConnected) private var seerConnected
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    #endif

    /// As the native grid's: artwork 24 pt apart and close rows, beside a compared title.
    private var spacing: (columns: CGFloat, rows: CGFloat) {
        #if os(tvOS)
        if captions == .leading, cardStyle != .framed {
            // A caption rides up out of the room it drops into on focus, which is part of the gap.
            return (max(0, metrics.gridSpacing - 2 * metrics.borderlessCardSideMargin),
                    max(0, (28 * metrics.scale).rounded() - metrics.focusCaptionPush(for: focusStyle)))
        }
        #endif
        return (metrics.gridSpacing, metrics.gridSpacing)
    }

    var body: some View {
        let list = SearchResultList(
            section: section, columns: columns, heldOrder: focusedOrder.ids,
            showsMusic: musicCard != nil, showsPeople: onSelectPerson != nil
        ) { item in
            #if os(tvOS)
            SearchTileText.caption(for: item, style: style, spoilerSettings: spoilerSettings, locale: locale)
            #else
            nil
            #endif
        }
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: spacing.columns, alignment: .top), count: self.columns),
            alignment: .leading, spacing: spacing.rows
        ) {
            ForEach(Array(list.groups.enumerated()), id: \.element.id) { groupIndex, group in
                Section {
                    ForEach(Array(group.tiles.enumerated()), id: \.element) { tileIndex, tile in
                        view(for: tile, in: list)
                            .onAppear {
                                let threshold = SearchViewModel.prefetchThreshold(forColumns: columns)
                                if let onNearEnd,
                                   groupIndex == list.groups.count - 1,
                                   tileIndex >= group.tiles.count - threshold {
                                    onNearEnd()
                                }
                            }
                    }
                } header: {
                    if let title = group.title {
                        Text(title)
                            .font(PlozzRailTitle.font(sectionHeaderFontSize: metrics.sectionHeaderFontSize))
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
        }
        .padding(.vertical, metrics.sectionTitleSpacing)
        #if os(tvOS)
        .focusSection()
        .environment(\.plozzSearchPosterBadges, true)
        #endif
        .onChange(of: focusedID != nil) { _, isFocused in
            focusedOrder.update(list.titleIDs, isFocused: isFocused)
            onFocusChange(isFocused)
        }
        .onDisappear { onFocusChange(false) }
        .onChange(of: list.titleIDs) { _, ids in
            focusedOrder.update(ids, isFocused: focusedID != nil)
        }
    }

    @ViewBuilder
    private func view(for tile: SearchResultList.Tile, in list: SearchResultList) -> some View {
        switch tile {
        case let .title(id):
            if let item = list.titles[id] {
                poster(item, caption: list.captions[id]).focused($focusedID, equals: id)
            }
        case let .music(id):
            if let hit = list.music[id], let musicCard {
                musicCard(hit).focused($focusedID, equals: "music:\(id)")
            }
        case let .person(id):
            if let hit = list.people[id], let onSelectPerson {
                SearchPersonTile(hit: hit) { onSelectPerson(hit) }.focused($focusedID, equals: "person:\(id)")
            }
        }
    }

    #if os(tvOS)
    private func poster(_ item: MediaItem, caption: String?) -> some View { // l10n:content — finished caption
        let spoken = SearchTileText.spoken(
            for: item, caption: caption, spoilerSettings: spoilerSettings, seerConnected: seerConnected, locale: locale
        )
        let original = item
        var item = item
        if let heading = SearchTileText.heading(for: item, style: style, spoilerSettings: spoilerSettings, locale: locale) {
            // This card leads with the show's name, which is already on the left.
            item.parentTitle = heading
        }
        let shown = item
        return PosterCardView(
            item: shown, style: style, spoilerSettings: spoilerSettings,
            captionSubtitle: caption.map(finished), accessibilitySubtitle: spoken.map(finished),
            captionStyle: captions
        ) { onSelect(original) }
    }

    /// An already localized caption, passed through.
    private func finished(_ text: String) -> LocalizedStringResource {
        LocalizedStringResource("search.episode.caption", defaultValue: "\(text)",
            comment: "A provider episode title or season/episode code. Keep the placeholder as is.")
    }
    #else
    private func poster(_ item: MediaItem, caption: String?) -> some View { // l10n:content — finished caption
        let subtitle = subtitle(for: item)
        return PosterCardView(
            item: item, style: .poster, spoilerSettings: spoilerSettings,
            captionSubtitle: subtitle, accessibilitySubtitle: subtitle,
            statusCue: SearchSection.availabilityCue(for: item).map { Text($0) }
        ) { onSelect(item) }
        .environment(\.plozzShowsLibraryStatusText, true)
    }

    private func subtitle(for item: MediaItem) -> LocalizedStringResource? {
        guard let kind = item.kind.mediaLinkChoiceLabel else { return nil }
        if item.kind == .episode {
            if let detail = item.episodeCaptionDetail(spoilers: spoilerSettings) {
                return LocalizedStringResource("search.episode.caption", defaultValue: "\(detail)",
                    comment: "A provider episode title or season/episode code. Keep the placeholder as is.")
            }
            return kind
        }
        if let year = item.productionYear {
            return LocalizedStringResource("search.result.kindAndYear", defaultValue: "\(kind) · \(String(year))",
                comment: "Search result caption: localized media type followed by the release year.")
        }
        return kind
    }
    #endif
}
#endif

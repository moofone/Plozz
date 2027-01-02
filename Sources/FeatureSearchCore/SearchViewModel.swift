import Foundation
import Observation
import CoreModels
import CoreNetworking

@MainActor
@Observable
public final class SearchViewModel {
    public var query: String = "" {
        didSet {
            guard query != oldValue else { return }
            followUpRequest?.cancel()
            history = []
        }
    }
    @ObservationIgnored private var followUpRequest: Task<MediaSearchFollowUpOutcome, Never>?
    private struct Snapshot {
        let query: String
        let understood: Understood?
        let correction: Understood?
    }
    /// The search as it was before each sentence that changed it.
    private var history: [Snapshot] = []
    public var canUndoFollowUp: Bool { !history.isEmpty }
    private var titleState: LoadState<[SearchSection]> = .idle
    private var loadedLibraryKeys = Set<String>()
    private var loadedMusicLibraries: [String: [String]] = [:]
    private let visibleMusicLibraries: @MainActor () -> [String: [String]]
    public var musicLibraries: [String: [String]] { visibleMusicLibraries() }
    private let trackerWatchHistory: TrackerWatchHistory?
    private var loadedHistoryRevision: UInt64?
    public var watchHistoryRevision: UInt64? { trackerWatchHistory?.revision }
    public var state: LoadState<[SearchSection]> {
        if case .loaded = titleState {
            guard libraryIsCurrent(), loadedLibraryKeys == disabledLibraryKeys(), loadedHistoryRevision == watchHistoryRevision,
                  loadedMusicLibraries == musicLibraries,
                  let loadedQuery, SearchPolicy.isCurrent(requestedQuery: loadedQuery, liveQuery: query)
            else { return .loading }
        }
        return titleState
    }
    private var loadedQuery: String?
    private var generation = 0
    package private(set) var hasSourceFailures = false
    package private(set) var discoveryFailed = false
    /// More may match a request than is listed, so the number listed is only a minimum.
    public private(set) var hasMoreTitles = false
    /// True while fetching the next page of filtered search results.
    public private(set) var isLoadingMoreTitles = false
    private struct FilteredPaginationState {
        let query: String
        let generation: Int
        let scope: LibraryMatchScope
        let continuation: FilteredMediaSearch.Answer.Continuation
        let outcomes: [TitleSearchOutcome]
    }
    @ObservationIgnored private var filteredPagination: FilteredPaginationState?
    private nonisolated(unsafe) var loadMoreTask: Task<Void, Never>?
    private struct Understood {
        let query: String
        let interpretation: MediaSearchInterpretation
    }
    private var understood: Understood?
    /// The viewer's correction of ``interpretation``. Different words start over.
    private var correction: Understood?
    private var resultsAreCurrent: Bool {
        libraryIsCurrent() && loadedLibraryKeys == disabledLibraryKeys()
    }
    /// How the results were understood. `nil` when they are a plain title search.
    public var interpretation: MediaSearchInterpretation? { resultsAreCurrent ? current(understood) : nil }
    /// Changes with every correction, so the owning view can search again.
    public var refinement: MediaSearchInterpretation? { current(correction) }
    private var foundEpisodes: (query: String, answer: EpisodeSearchAnswer)?
    /// The season and episode the words asked for. Their episodes are the results.
    public var episodes: EpisodeSearchAnswer? {
        resultsAreCurrent ? foundEpisodes.flatMap { $0.query == LibrarySearchQuery(query).text ? $0.answer : nil } : nil
    }
    private var foundMissingSeasons: (query: String, answer: MissingSeasonsAnswer)?
    /// The show's seasons reconciled across library, catalog, and Seerr when asked which are missing.
    public var missingSeasons: MissingSeasonsAnswer? {
        resultsAreCurrent ? foundMissingSeasons.flatMap { $0.query == LibrarySearchQuery(query).text ? $0.answer : nil } : nil
    }
    /// Whether Seerr season requests can be submitted for the active ``missingSeasons`` answer.
    public var canRequestMissingSeasons: Bool {
        missingSeasons?.canRequest == true && seerRequestSeasons != nil
    }
    private var foundDescribedEpisodes: (query: String, answer: DescribedEpisodesAnswer)?
    /// Episodes matched against a viewer's natural-language description of what happens in them.
    public var describedEpisodes: DescribedEpisodesAnswer? {
        resultsAreCurrent ? foundDescribedEpisodes.flatMap { $0.query == LibrarySearchQuery(query).text ? $0.answer : nil } : nil
    }
    private var chosenShow: (query: String, title: MediaSearchFilters.Title)?
    @ObservationIgnored private var seasonRequest: Task<EpisodeSearchAnswer?, Never>?
    @ObservationIgnored private var missingSeasonsRequest: Task<MissingSeasonsAnswer?, Never>?
    @ObservationIgnored private var describedEpisodesRequest: Task<DescribedEpisodesAnswer?, Never>?
    private var titleReading: Understood?
    /// A title search read as a request, when its words are also a topic or a person, so
    /// it can be narrowed. "batman" can; "inception" is just that film.
    public var narrowable: MediaSearchInterpretation? { interpretation == nil ? current(titleReading) : nil }
    /// Whether results can include titles the viewer doesn't own.
    public var includesOutsideTitles: Bool { catalog?.discover != nil }
    /// The title the results are compared to, if any.
    public var comparedTitle: MediaSearchFilters.Title? { interpretation?.filters.similarTo }
    private var comparedDetails: (title: MediaSearchFilters.Title, item: MediaItem)?
    /// Its details, once ``loadComparedTitle()`` has them.
    public var comparedItem: MediaItem? { comparedDetails.flatMap { $0.title == comparedTitle ? $0.item : nil } }
    /// The AI service to offer beside the results. `nil` for an empty search box, without one
    /// saved, and on a kids profile.
    public var assistant: MediaSearchAssistant? {
        catalog != nil && !LibrarySearchQuery(query).text.isEmpty ? visibleAssistant() : nil
    }
    /// The filters a sentence starts from.
    public var followedUp: MediaSearchInterpretation? { interpretation ?? narrowable }
    private let visibleAssistant: @MainActor () -> MediaSearchAssistant?

    private let accounts: [ResolvedAccount]
    private let limit: Int
    private let debounce: Duration
    private let diagnostics: PerformanceDiagnostics
    private let searchDiagnostics: SearchDiagnosticJournal
    private let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    private let titleIndex: IdentityIndexSnapshotStore?
    private let spellingCorrection: @MainActor (SearchTitleTypo) -> String?
    private let disabledLibraryKeys: () -> Set<String>
    private let libraryIsCurrent: @MainActor () -> Bool
    private let searchesStudioCredits: Bool
    private let seerSearch: (@Sendable (String) async throws -> MediaSearchPage)?
    private let seerRequestAvailability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    /// Submits Seerr requests for specific missing season numbers of a show.
    private let seerRequestSeasons: (@Sendable (MediaItem, [Int]) async -> MediaRequestActionResult)?
    /// Reads searches as requests ("top rated nature documentaries"). `nil` keeps every
    /// search a title search.
    private let catalog: MediaSearchCatalog?
    /// Best-effort cue enrichment runs after the playable search results publish.
    /// A new query cancels it so stale availability can never mutate fresh results.
    private nonisolated(unsafe) var availabilityCueEnrichmentTask: Task<Void, Never>?

    public init(
        accounts: [ResolvedAccount],
        limit: Int = 40,
        debounceMilliseconds: Int = 350,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        titleIndex: IdentityIndexSnapshotStore? = nil,
        spellingCorrection: (@MainActor (SearchTitleTypo) -> String?)? = nil,
        disabledLibraryKeys: @escaping () -> Set<String> = { [] },
        musicLibraries: @escaping @MainActor () -> [String: [String]] = { [:] },
        libraryIsCurrent: @escaping @MainActor () -> Bool = { true },
        searchesStudioCredits: Bool = true,
        seerSearch: (@Sendable (String) async throws -> MediaSearchPage)? = nil,
        seerRequestAvailability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? = nil,
        seerRequestSeasons: (@Sendable (MediaItem, [Int]) async -> MediaRequestActionResult)? = nil,
        catalog: MediaSearchCatalog? = nil,
        assistant: @escaping @MainActor () -> MediaSearchAssistant? = { nil },
        diagnostics: PerformanceDiagnostics = .shared,
        searchDiagnostics: SearchDiagnosticJournal = .shared
    ) {
        self.accounts = accounts
        self.trackerWatchHistory = accounts.lazy.compactMap(\.provider.trackerWatchHistory).first
        self.limit = limit
        self.debounce = .milliseconds(debounceMilliseconds)
        self.identitySources = identitySources
        self.titleIndex = titleIndex
        self.spellingCorrection = spellingCorrection ?? SearchSpelling.correction
        self.disabledLibraryKeys = disabledLibraryKeys
        self.visibleMusicLibraries = musicLibraries
        self.libraryIsCurrent = libraryIsCurrent
        self.searchesStudioCredits = searchesStudioCredits
        self.seerSearch = seerSearch
        self.seerRequestAvailability = seerRequestAvailability
        self.seerRequestSeasons = seerRequestSeasons
        self.catalog = catalog
        self.visibleAssistant = assistant
        self.diagnostics = diagnostics
        self.searchDiagnostics = searchDiagnostics
    }

    private func current(_ understood: Understood?) -> MediaSearchInterpretation? {
        guard let understood, understood.query == LibrarySearchQuery(query).text else { return nil }
        return understood.interpretation
    }

    /// Replaces what was understood. Takes effect with the next ``search()``.
    public func refine(_ interpretation: MediaSearchInterpretation) {
        followUpRequest?.cancel()
        missingSeasonsRequest?.cancel()
        seasonRequest?.cancel()
        describedEpisodesRequest?.cancel()
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMoreTitles = false
        filteredPagination = nil
        foundMissingSeasons = nil
        foundEpisodes = nil
        foundDescribedEpisodes = nil
        show(interpretation)
    }

    private func show(_ interpretation: MediaSearchInterpretation) {
        let value = Understood(query: LibrarySearchQuery(query).text, interpretation: interpretation)
        correction = value
        understood = value
    }

    /// Changes the search as a sentence says, using the viewer's AI service: `answer` sends
    /// the messages there. Takes effect with the next ``search()``. A newer sentence or an edit
    /// drops an older one, and anything but a change leaves the search as it was.
    public func followUp(
        _ sentence: String, answer: @escaping @Sendable ([AIChatMessage]) async throws -> String
    ) async -> MediaSearchFollowUpOutcome {
        followUpRequest?.cancel()
        let sentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let catalog, !sentence.isEmpty, libraryIsCurrent() else { return .cannot(reason: nil, skipped: []) }
        let reader = MediaSearchFollowUp(catalog: catalog, answer: answer)
        let current = followedUp
        let request = Task { await reader.read(sentence, current: current) }
        followUpRequest = request
        let outcome = await withTaskCancellationHandler { await request.value } onCancel: { request.cancel() }
        guard !request.isCancelled, libraryIsCurrent() else { return .cancelled }
        let before = Snapshot(query: query, understood: understood, correction: correction)
        let earlier = history
        switch outcome {
        case let .changed(changed, _) where changed != current:
            missingSeasonsRequest?.cancel()
            seasonRequest?.cancel()
            describedEpisodesRequest?.cancel()
            foundMissingSeasons = nil
            foundEpisodes = nil
            foundDescribedEpisodes = nil
            // Filters need words to belong to.
            if LibrarySearchQuery(query).text.isEmpty { query = sentence }
            show(changed)
        case let .title(title):
            query = title
            (understood, correction) = (nil, nil)
        case .undone:
            return undoFollowUp() ? .undone : .nothingToUndo
        default:
            return outcome
        }
        history = earlier + [before]
        return outcome
    }

    /// Takes back the last sentence, and whatever was changed on screen after it.
    @discardableResult
    public func undoFollowUp() -> Bool {
        var earlier = history
        guard let last = earlier.popLast() else { return false }
        followUpRequest?.cancel()
        query = last.query
        (understood, correction, history) = (last.understood, last.correction, earlier)
        return true
    }

    /// Fills in ``comparedItem``. Call when ``comparedTitle`` changes, cancelling the call before.
    public func loadComparedTitle() async {
        guard let catalog, let title = comparedTitle, comparedDetails?.title != title, libraryIsCurrent() else { return }
        // Asked for before the title changed, an answer is for nobody.
        guard let item = await catalog.title(title), !Task.isCancelled, comparedTitle == title, libraryIsCurrent()
        else { return }
        comparedDetails = (title, item)
    }

    /// Fills in ``narrowable``. Call once titles are on screen, so they never wait for it.
    public func readTitleAsRequest() async {
        let requested = LibrarySearchQuery(query).text
        guard let catalog, includesOutsideTitles, interpretation == nil,
              missingSeasons == nil, episodes == nil, describedEpisodes == nil,
              titleReading?.query != requested,
              case .loaded = state, let words = MediaSearchPhrase(requested).titles.last,
              let resolution = try? await catalog.resolve([.init(words, .unspecified)], .init()),
              !Task.isCancelled, libraryIsCurrent(), requested == LibrarySearchQuery(query).text else { return }
        let filters = resolution.filters
        // Offered without being asked for, so only for a name that was spelled out.
        guard resolution.unresolved.isEmpty,
              resolution.heard.allSatisfy({ $0.compare($1, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }),
              !filters.people.isEmpty || !filters.topicKeywordIDs.isEmpty else { return }
        titleReading = .init(query: requested, interpretation: .init(
            filters: filters, topic: resolution.topic, heard: resolution.heard, nameMayBeTitle: filters.people.isEmpty
        ))
    }

    /// Names for the picker. Genres and topics are one list, because "nature" and "horror"
    /// are the same kind of word to anyone but TMDb.
    public func names(_ picker: MediaSearchNamePicker) async -> MediaSearchNameList {
        guard let catalog else { return .init() }
        return await picker.names(from: catalog)
    }

    /// Likely corrections of one filter.
    public func alternatives(to part: MediaSearchInterpretation.Part, in understood: MediaSearchInterpretation) async -> [MediaSearchChoice] {
        guard let catalog else { return [] }
        return await MediaSearchNamePicker.alternatives(
            to: part, in: understood, catalog: catalog, includesTopics: includesOutsideTitles
        )
    }

    /// A person in the filters, for showing who was understood and opening their page.
    public func person(_ person: MediaSearchFilters.Person) async -> SearchPerson {
        let url = await catalog?.portrait(person)
        return SearchPerson(person: .init(id: "tmdb:person:\(person.tmdbID)", name: person.name, imageURL: url), accountID: nil)
    }

    deinit {
        availabilityCueEnrichmentTask?.cancel()
        loadMoreTask?.cancel()
    }

    public func search() async {
        await search(knownTitles: [], onProgress: nil)
    }

    package func search(knownTitles: [MediaItem], onProgress: (@MainActor ([SearchSection]) -> Void)?) async {
        availabilityCueEnrichmentTask?.cancel()
        availabilityCueEnrichmentTask = nil
        hasSourceFailures = false
        discoveryFailed = false
        generation += 1
        missingSeasonsRequest?.cancel()
        seasonRequest?.cancel()
        describedEpisodesRequest?.cancel()
        let currentGeneration = generation
        let keys = disabledLibraryKeys()
        let musicScope = musicLibraries
        let indexedTitles = titleIndex?.titleLookup() ?? (knownTitles.isEmpty ? nil : .init(visibleItems: knownTitles))
        let requested = LibrarySearchQuery(query).text
        let historyRevision = watchHistoryRevision
        let refinement = refinement
        let isCurrent: @MainActor @Sendable () -> Bool = { [self] in
            !Task.isCancelled && generation == currentGeneration && libraryIsCurrent() && keys == disabledLibraryKeys()
                && watchHistoryRevision == historyRevision && musicScope == musicLibraries
                && SearchPolicy.isCurrent(requestedQuery: requested, liveQuery: query) && refinement == self.refinement
        }

        guard SearchPolicy.shouldSearch(requested) else {
            loadMoreTask?.cancel()
            loadMoreTask = nil
            isLoadingMoreTitles = false
            filteredPagination = nil
            understood = nil
            correction = nil
            foundMissingSeasons = nil
            foundEpisodes = nil
            foundDescribedEpisodes = nil
            titleState = .idle
            return
        }
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMoreTitles = false
        filteredPagination = nil

        let span = diagnostics.begin(.search, metrics: .init(accounts: accounts.count))
        var outcome = PerformanceDiagnostics.Outcome.cancelled
        var metrics = PerformanceDiagnostics.Metrics()
        defer { span?.finish(Task.isCancelled ? .cancelled : outcome, metrics: metrics) }
        switch titleState {
        case .loaded where loadedQuery == requested:
            break
        default:
            titleState = .loading
        }

        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: keys)
        let phrase = catalog == nil ? nil : MediaSearchPhrase(requested)
        // Picking a filter is one deliberate step; only typing needs to settle.
        let delay = refinement == nil ? debounce : .zero
        // The words as said may be a title too, so each reading is searched.
        let terms = phrase.map { Array($0.titles.suffix(2)) } ?? [requested]
        let context = TitleSearchContext(requested: requested, scope: scope, musicScope: musicScope,
                                         indexedTitles: indexedTitles, delay: delay, isCurrent: isCurrent)
        let missingSeasonsPhrase = catalog == nil || refinement != nil ? nil : MediaSearchMissingSeasonsPhrase(requested)
        let episodePhrase = catalog == nil || refinement != nil || missingSeasonsPhrase != nil ? nil : MediaSearchEpisodePhrase(requested)
        let describedPhrase = catalog == nil || refinement != nil || missingSeasonsPhrase != nil || episodePhrase != nil
            ? nil : MediaSearchEpisodeDescriptionPhrase(requested)
        let hasTVPhrase = missingSeasonsPhrase != nil || episodePhrase != nil || describedPhrase != nil
        async let missingSeasonsAnswer: MissingSeasonsAnswer? = findMissingSeasons(
            missingSeasonsPhrase, scope: scope, delay: delay, isCurrent: isCurrent
        )
        async let episodeAnswer: EpisodeSearchAnswer? = findEpisodes(episodePhrase, scope: scope, delay: delay, isCurrent: isCurrent)
        async let describedAnswer: DescribedEpisodesAnswer? = findDescribedEpisodes(
            describedPhrase, scope: scope, delay: delay, isCurrent: isCurrent
        )
        async let filteredAnswer: FilteredMediaSearch.Answer? = answer(
            hasTVPhrase ? nil : phrase, refinement: refinement, scope: scope, delay: delay, isCurrent: isCurrent
        )
        let skipBroadLiteral: Bool
        if !hasTVPhrase, let phrase, phrase.skipsBroadLiteralSearch {
            let hasIndexedExact: Bool
            if let indexedTitles {
                hasIndexedExact = (try? await indexedTitles.hasExactTitle(
                    matching: LibrarySearchQuery(requested), accounts: accounts.map(\.account.id), scope: scope
                )) == true
            } else {
                hasIndexedExact = false
            }
            skipBroadLiteral = !hasIndexedExact
        } else {
            skipBroadLiteral = false
        }
        let outcomes: [TitleSearchOutcome]
        if skipBroadLiteral {
            outcomes = [TitleSearchOutcome(
                query: LibrarySearchQuery(requested), sections: [], library: [], discovery: [],
                hasSourceFailures: false, discoveryFailed: false, libraryError: nil
            )]
        } else if terms.count > 1 {
            async let first = searchTitles(terms[0], context: context, onProgress: nil)
            async let second = searchTitles(terms[1], context: context, onProgress: nil)
            outcomes = await [first, second].compactMap { $0 }
        } else {
            let progress = phrase?.isRequest == true ? nil : onProgress
            outcomes = await [searchTitles(terms[0], context: context, onProgress: progress)].compactMap { $0 }
        }
        let foundMissingSeasons = await missingSeasonsAnswer
        let foundEpisodes = await episodeAnswer
        let foundDescribed = await describedAnswer
        guard isCurrent(), let title = Self.bestReading(outcomes) else { return }
        // Exact whole display titles still outrank TV show sub-pages (e.g. "The Missing", "Open Season 2").
        let matchesExactTitle = outcomes.contains(where: { $0.contains(where: $0.query.matchesWholeDisplayTitle) })
        if !matchesExactTitle {
            if let foundMissingSeasons {
                understood = nil
                hasMoreTitles = false
                hasSourceFailures = title.hasSourceFailures
                outcome = .succeeded
                metrics = .init(items: foundMissingSeasons.listedSeasons.count, rows: 1)
                loadedQuery = requested
                loadedLibraryKeys = keys
                loadedMusicLibraries = musicScope
                loadedHistoryRevision = historyRevision
                show(foundMissingSeasons, for: requested)
                return
            }
            if let foundEpisodes {
                understood = nil
                hasMoreTitles = false
                hasSourceFailures = title.hasSourceFailures
                outcome = .succeeded
                metrics = .init(items: foundEpisodes.listed.count, rows: 1)
                loadedQuery = requested
                loadedLibraryKeys = keys
                loadedMusicLibraries = musicScope
                loadedHistoryRevision = historyRevision
                show(foundEpisodes, for: requested)
                return
            }
            if let foundDescribed {
                understood = nil
                hasMoreTitles = false
                hasSourceFailures = title.hasSourceFailures
                outcome = .succeeded
                metrics = .init(items: foundDescribed.listed.count, rows: 1)
                loadedQuery = requested
                loadedLibraryKeys = keys
                loadedMusicLibraries = musicScope
                loadedHistoryRevision = historyRevision
                show(foundDescribed, for: requested)
                return
            }
        }
        self.foundMissingSeasons = nil
        self.foundEpisodes = nil
        self.foundDescribedEpisodes = nil
        // Words that matched a TV phrase are only read as anything else once no show was found.
        let filtered: FilteredMediaSearch.Answer? = if !hasTVPhrase { await filteredAnswer } else {
            await answer(phrase, refinement: refinement, scope: scope, delay: .zero, isCurrent: isCurrent)
        }
        guard isCurrent() else { return }

        let sections = filtered.map { SearchSection.requestSections($0, titles: outcomes) }
            ?? title.sections
        hasSourceFailures = title.hasSourceFailures || filtered?.libraryFailures.isEmpty == false
        discoveryFailed = title.discoveryFailed || filtered?.discoveryFailed == true
        hasMoreTitles = filtered?.hasMore == true
        filteredPagination = filtered?.continuation.map {
            FilteredPaginationState(
                query: requested, generation: currentGeneration, scope: scope,
                continuation: $0, outcomes: outcomes
            )
        }
        let libraryError = title.libraryError
        outcome = libraryError == nil ? .succeeded : .failed
        metrics = .init(items: (sections.first?.items.count ?? 0) + (sections.first?.music.count ?? 0), rows: sections.count)
        understood = filtered?.interpretation.map { .init(query: requested, interpretation: $0) }

        if !sections.isEmpty {
            loadedQuery = requested
            loadedLibraryKeys = keys
            loadedMusicLibraries = musicScope
            loadedHistoryRevision = historyRevision
            titleState = .loaded(sections)
            scheduleAvailabilityCueEnrichment(
                requestedQuery: requested,
                discoveryResults: title.discovery,
                libraryResults: title.library
            )
        } else if let libraryError {
            // Nothing to show and the library search failed outright — surface the
            // error (matches prior behaviour). A Seerr-only failure just reads empty.
            titleState = .failed(libraryError)
        } else {
            titleState = .empty
        }
    }

    // MARK: Missing Seasons

    private func missingSeasonsSearch(
        _ scope: LibraryMatchScope, isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> MissingSeasonsSearch? {
        catalog.map {
            .init(
                accounts: accounts,
                catalog: $0,
                scope: scope,
                requestAvailability: seerRequestAvailability,
                isCurrent: isCurrent
            )
        }
    }

    private func findMissingSeasons(
        _ phrase: MediaSearchMissingSeasonsPhrase?, scope: LibraryMatchScope, delay: Duration,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> MissingSeasonsAnswer? {
        guard let phrase, let search = missingSeasonsSearch(scope, isCurrent: isCurrent) else { return nil }
        do { try await Task.sleep(for: delay) } catch { return nil }
        guard isCurrent() else { return nil }
        let requested = LibrarySearchQuery(query).text
        return try? await search.answer(phrase, chosen: chosenShow.flatMap { $0.query == requested ? $0.title : nil })
    }

    private func show(_ answer: MissingSeasonsAnswer, for query: String) {
        foundMissingSeasons = (query, answer)
        foundEpisodes = nil
        foundDescribedEpisodes = nil
        titleState = .loaded([SearchSection(kind: .topResults, items: answer.listedSeasons.map(\.item))])
    }

    public func filterMissingSeasons(_ filter: MissingSeasonsAnswer.Filter) {
        guard var answer = missingSeasons else { return }
        answer.filter = filter
        show(answer, for: LibrarySearchQuery(query).text)
    }

    @discardableResult
    public func requestMissingSeasons(_ seasonNumbers: [Int]) async -> MediaRequestActionResult? {
        guard let seerRequestSeasons, let answer = missingSeasons, answer.canRequest, libraryIsCurrent() else { return nil }
        let targets = seasonNumbers.filter { $0 > 0 }
        guard !targets.isEmpty else { return nil }
        let requested = LibrarySearchQuery(query).text
        let currentGeneration = generation
        let keys = disabledLibraryKeys()
        var requestShow = answer.show
        if requestShow.providerID(.tmdb) == nil, let tmdbID = answer.title?.tmdbID {
            requestShow.providerIDs["Tmdb"] = String(tmdbID)
        }
        let result = await seerRequestSeasons(requestShow, targets)
        guard !Task.isCancelled, generation == currentGeneration, libraryIsCurrent(),
              keys == disabledLibraryKeys(), requested == LibrarySearchQuery(query).text,
              missingSeasons?.show.id == answer.show.id, missingSeasons?.title == answer.title else { return nil }
        if result.isSuccess || result.failureTitle?.key == "Already Requested" {
            if let current = missingSeasons {
                show(current.markingRequested(targets), for: requested)
            }
        }
        return result
    }

    /// Re-runs the missing-seasons lookup for another show sharing the same name.
    public func showMissingSeasons(of title: MediaSearchFilters.Title) async {
        missingSeasonsRequest?.cancel()
        let requested = LibrarySearchQuery(query).text
        guard let phrase = MediaSearchMissingSeasonsPhrase(requested), let current = missingSeasons else { return }
        let currentGeneration = generation
        let keys = disabledLibraryKeys()
        let isCurrent: @MainActor @Sendable () -> Bool = { [self] in
            !Task.isCancelled && generation == currentGeneration && libraryIsCurrent() && keys == disabledLibraryKeys()
                && requested == LibrarySearchQuery(query).text
        }
        guard isCurrent() else { return }
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: keys)
        guard let search = missingSeasonsSearch(scope, isCurrent: isCurrent) else { return }
        let request = Task { try? await search.answer(phrase, chosen: title) }
        missingSeasonsRequest = request
        let found = await withTaskCancellationHandler { await request.value } onCancel: { request.cancel() }
        guard !request.isCancelled, isCurrent(), var found else { return }
        found.filter = missingSeasons?.filter ?? current.filter
        show(found, for: requested)
        if found.title?.tmdbID == title.tmdbID { chosenShow = (requested, title) }
    }

    // MARK: Described Episodes

    private func episodeDescriptionSearch(
        _ scope: LibraryMatchScope, isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> EpisodeDescriptionSearch? {
        guard let catalog else { return nil }
        let aiAnswer = visibleAssistant()?.answer
        return EpisodeDescriptionSearch(accounts: accounts, catalog: catalog, scope: scope, answer: aiAnswer, isCurrent: isCurrent)
    }

    private func findDescribedEpisodes(
        _ phrase: MediaSearchEpisodeDescriptionPhrase?, scope: LibraryMatchScope, delay: Duration,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> DescribedEpisodesAnswer? {
        guard let phrase, let search = episodeDescriptionSearch(scope, isCurrent: isCurrent) else { return nil }
        do { try await Task.sleep(for: delay) } catch { return nil }
        guard isCurrent() else { return nil }
        let requested = LibrarySearchQuery(query).text
        return try? await search.search(phrase, chosen: chosenShow.flatMap { $0.query == requested ? $0.title : nil })
    }

    private func show(_ answer: DescribedEpisodesAnswer, for query: String) {
        foundDescribedEpisodes = (query, answer)
        foundEpisodes = nil
        foundMissingSeasons = nil
        titleState = .loaded([SearchSection(kind: .topResults, items: answer.listed)])
    }

    public func selectDescribedSeason(_ season: Int?) {
        guard var answer = describedEpisodes else { return }
        answer.selectedSeason = season
        show(answer, for: LibrarySearchQuery(query).text)
    }

    public func filterDescribedEpisodes(_ ownership: MediaSearchFilters.Ownership) {
        guard var answer = describedEpisodes else { return }
        answer.ownership = ownership
        show(answer, for: LibrarySearchQuery(query).text)
    }

    /// Re-runs the episode-description lookup for another show sharing the same name.
    public func showDescribedEpisodes(of title: MediaSearchFilters.Title) async {
        describedEpisodesRequest?.cancel()
        let requested = LibrarySearchQuery(query).text
        guard let phrase = MediaSearchEpisodeDescriptionPhrase(requested), let current = describedEpisodes else { return }
        let currentGeneration = generation
        let keys = disabledLibraryKeys()
        let isCurrent: @MainActor @Sendable () -> Bool = { [self] in
            !Task.isCancelled && generation == currentGeneration && libraryIsCurrent() && keys == disabledLibraryKeys()
                && requested == LibrarySearchQuery(query).text
        }
        guard isCurrent() else { return }
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: keys)
        guard let search = episodeDescriptionSearch(scope, isCurrent: isCurrent) else { return }
        let request = Task { try? await search.search(phrase, chosen: title) }
        describedEpisodesRequest = request
        let found = await withTaskCancellationHandler { await request.value } onCancel: { request.cancel() }
        guard !request.isCancelled, isCurrent(), var found else { return }
        found.ownership = describedEpisodes?.ownership ?? current.ownership
        show(found, for: requested)
        if found.title?.tmdbID == title.tmdbID { chosenShow = (requested, title) }
    }

    // MARK: Episodes

    private func episodeSearch(_ scope: LibraryMatchScope, isCurrent: @escaping @MainActor @Sendable () -> Bool) -> EpisodeSearch? {
        catalog.map { .init(accounts: accounts, catalog: $0, scope: scope, isCurrent: isCurrent) }
    }

    private func findEpisodes(
        _ phrase: MediaSearchEpisodePhrase?, scope: LibraryMatchScope, delay: Duration,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> EpisodeSearchAnswer? {
        guard let phrase, let search = episodeSearch(scope, isCurrent: isCurrent) else { return nil }
        do { try await Task.sleep(for: delay) } catch { return nil }
        guard isCurrent() else { return nil }
        let requested = LibrarySearchQuery(query).text
        return try? await search.answer(phrase, chosen: chosenShow.flatMap { $0.query == requested ? $0.title : nil })
    }

    private func show(_ answer: EpisodeSearchAnswer, for query: String) {
        foundEpisodes = (query, answer)
        foundMissingSeasons = nil
        foundDescribedEpisodes = nil
        titleState = .loaded([SearchSection(kind: .topResults, items: answer.listed)])
    }

    /// Shows a whole season of the same show. A newer choice drops an older one, and one that
    /// can't be loaded leaves the episodes as they were.
    public func showSeason(_ number: Int) async {
        await replaceEpisodes { search, answer in try await search.season(number, of: answer) }
    }

    /// The same season and episode of another show, for a name that was misheard.
    public func showEpisodes(of title: MediaSearchFilters.Title) async {
        let requested = LibrarySearchQuery(query).text
        guard let phrase = MediaSearchEpisodePhrase(requested) else { return }
        await replaceEpisodes { search, _ in try await search.answer(phrase, chosen: title) }
        if episodes?.title?.tmdbID == title.tmdbID { chosenShow = (requested, title) }
    }

    public func filterEpisodes(_ ownership: MediaSearchFilters.Ownership) {
        guard var answer = episodes else { return }
        answer.ownership = ownership
        show(answer, for: LibrarySearchQuery(query).text)
    }

    private func replaceEpisodes(
        _ find: @escaping @Sendable (EpisodeSearch, EpisodeSearchAnswer) async throws -> EpisodeSearchAnswer?
    ) async {
        seasonRequest?.cancel()
        guard let answer = episodes else { return }
        let requested = LibrarySearchQuery(query).text
        let currentGeneration = generation
        let keys = disabledLibraryKeys()
        let isCurrent: @MainActor @Sendable () -> Bool = { [self] in
            !Task.isCancelled && generation == currentGeneration && libraryIsCurrent() && keys == disabledLibraryKeys()
                && requested == LibrarySearchQuery(query).text
        }
        guard isCurrent() else { return }
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: keys)
        guard let search = episodeSearch(scope, isCurrent: isCurrent) else { return }
        let request = Task { try? await find(search, answer) }
        seasonRequest = request
        let found = await withTaskCancellationHandler { await request.value } onCancel: { request.cancel() }
        guard !request.isCancelled, isCurrent(), var found else { return }
        found.ownership = episodes?.ownership ?? .any
        show(found, for: requested)
    }

    private func answer(
        _ phrase: MediaSearchPhrase?, refinement: MediaSearchInterpretation?, scope: LibraryMatchScope, delay: Duration,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async -> FilteredMediaSearch.Answer? {
        guard let catalog, let phrase, phrase.isRequest || refinement != nil else { return nil }
        do { try await Task.sleep(for: delay) } catch { return nil }
        guard isCurrent() else { return nil }
        let search = FilteredMediaSearch(
            accounts: accounts, catalog: catalog, scope: scope, identitySources: identitySources,
            limit: limit, isCurrent: isCurrent
        )
        if let refinement { return try? await search.answer(refinement, isRefined: true) }
        return try? await search.answer(phrase)
    }

    /// Concurrent TMDb pages fetched per lookahead batch, scaled to the grid's density.
    public static func lookaheadPageCount(forColumns columns: Int) -> Int {
        FilteredMediaSearch.lookaheadPageCount(forColumns: columns)
    }

    /// Distance in items from the bottom of the grid at which background pagination triggers.
    public static func prefetchThreshold(forColumns columns: Int) -> Int {
        FilteredMediaSearch.prefetchThreshold(forColumns: columns)
    }

    /// Number of newly-arrived title tiles to warm in `ArtworkImageCache` right as a page lands.
    public static func initialArtworkPreheatCount(forColumns columns: Int) -> Int {
        FilteredMediaSearch.initialArtworkPreheatCount(forColumns: columns)
    }

    /// Short deferral before firing the 2nd-page lookahead when the initial page is at or below
    /// `prefetchThreshold`, keeping initial visible poster loads uncontested.
    public static func initialPrefetchDeferralDelay(itemCount: Int, columns: Int) -> Duration? {
        FilteredMediaSearch.initialPrefetchDeferralDelay(itemCount: itemCount, columns: columns)
    }

    /// Seamlessly fetches the next page(s) of filtered search results when the viewer enters or
    /// scrolls near the bottom of the grid. Duplicate calls while a batch is in flight are ignored.
    /// Passing `columns` scales concurrent page prefetching to the user's grid density setting.
    public func loadMoreResults(columns: Int? = nil) {
        guard hasMoreTitles, !isLoadingMoreTitles, resultsAreCurrent,
              let catalog, let pagination = filteredPagination,
              pagination.query == loadedQuery, pagination.generation == generation else { return }
        let concurrentPages = columns.map(Self.lookaheadPageCount(forColumns:)) ?? 1
        let requested = pagination.query
        let currentGeneration = pagination.generation
        let keys = disabledLibraryKeys()
        let historyRevision = watchHistoryRevision
        let musicScope = musicLibraries
        let refinement = refinement
        let isCurrent: @MainActor @Sendable () -> Bool = { [self] in
            !Task.isCancelled && generation == currentGeneration && libraryIsCurrent() && keys == disabledLibraryKeys()
                && watchHistoryRevision == historyRevision && musicScope == musicLibraries
                && SearchPolicy.isCurrent(requestedQuery: requested, liveQuery: query) && refinement == self.refinement
        }
        isLoadingMoreTitles = true
        loadMoreTask?.cancel()
        loadMoreTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingMoreTitles = false }
            let search = FilteredMediaSearch(
                accounts: self.accounts, catalog: catalog, scope: pagination.scope,
                identitySources: self.identitySources, limit: self.limit, isCurrent: isCurrent
            )
            guard let next = try? await search.nextPage(
                after: pagination.continuation, concurrentPages: concurrentPages
            ), isCurrent() else { return }
            let sections = SearchSection.requestSections(next, titles: pagination.outcomes)
            self.hasSourceFailures = self.hasSourceFailures || !next.libraryFailures.isEmpty
            self.discoveryFailed = self.discoveryFailed || next.discoveryFailed
            self.hasMoreTitles = next.hasMore
            self.filteredPagination = next.continuation.map {
                FilteredPaginationState(
                    query: requested, generation: currentGeneration, scope: pagination.scope,
                    continuation: $0, outcomes: pagination.outcomes
                )
            }
            if !sections.isEmpty {
                self.titleState = .loaded(sections)
            }
        }
    }

    /// "Find Me Guilty" is a film, "find the matrix" is a command. What was found decides.
    private static func bestReading(_ outcomes: [TitleSearchOutcome]) -> TitleSearchOutcome? {
        outcomes.first { $0.contains(where: $0.query.matchesWholeDisplayTitle) }
            ?? outcomes.first { $0.contains(where: $0.query.matchesTitleText) }
            ?? outcomes.first { !$0.sections.isEmpty } ?? outcomes.first
    }

    private struct TitleSearchContext {
        let requested: String
        let scope: LibraryMatchScope
        let musicScope: [String: [String]]
        let indexedTitles: IdentityIndexSnapshot.SearchTitles?
        let delay: Duration
        let isCurrent: @MainActor @Sendable () -> Bool
    }

    /// Searches titles, names and music for one reading of the query. `nil` when superseded.
    private func searchTitles(
        _ term: String, context: TitleSearchContext, onProgress: (@MainActor ([SearchSection]) -> Void)?
    ) async -> TitleSearchOutcome? {
        let searchQuery = LibrarySearchQuery(term)
        let (requested, scope, musicScope) = (context.requested, context.scope, context.musicScope)
        let (indexedTitles, isCurrent) = (context.indexedTitles, context.isCurrent)
        let diagnosticSearch = searchDiagnostics.beginSearch()
        let discoverySearch = seerSearch
        let delay = context.delay
        // Keep the visible portrait's route on refresh; otherwise use account order, not response time.
        let visiblePersonAccount = loadedQuery == requested ? state.value?.first?.people.first(where: {
            $0.accountID != nil && searchQuery.matchesFullPersonName($0.person.name)
        })?.accountID : nil
        let serverInfo = accounts.sourceServerInfo()
        let visibleSources = scope.scopedIndex(identitySources)
        func ranked(_ results: [AccountResults], discovery: MediaSearchPage?, correcting: Bool)
            -> (sections: [SearchSection], library: [MediaItem], discovery: [MediaItem]) {
            let hits = LibraryHits.combining(results.compactMap(\.hits), query: searchQuery, keepingFirst: visiblePersonAccount)
            let admitted = Set(zip(accounts, results).compactMap { $1.canContribute ? $0.account.id : nil })
            var library = SearchDeduplicator.deduplicate(hits.items, identitySources: { item in
                visibleSources(item).filter { admitted.contains($0.accountID) }
            }, serverInfo: { serverInfo[$0] })
            var outside = discovery?.items ?? []
            if let trackerWatchHistory, trackerWatchHistory.enabled {
                library = library.map(trackerWatchHistory.project)
                outside = outside.map(trackerWatchHistory.project)
            }
            let candidates = discovery.map { SearchPerson.candidates(in: $0, accountID: nil) } ?? []
            let sections = SearchSection.rankedSections(
                library: library, discovery: outside, query: searchQuery, limit: limit,
                totalLimit: correcting ? SearchTitleTypo.resultLimit : nil,
                people: SearchPerson.matches(hits.people + candidates, query: searchQuery, limit: limit),
                music: hits.music, knownForIDs: discovery?.knownForIDs ?? []
            )
            return (sections, library, outside)
        }
        func publish(_ results: [AccountResults], correcting: Bool) {
            guard let onProgress, isCurrent() else { return }
            onProgress(ranked(results, discovery: nil, correcting: correcting).sections)
        }
        async let discoveryItemsTask: MediaSearchPage? = { @MainActor in
            guard let discoverySearch else { return nil }
            do { try await Task.sleep(for: delay) } catch { return nil }
            guard isCurrent() else { return nil }
            return try? await discoverySearch(searchQuery.text)
        }()
        var results = await aggregatedSearch(query: searchQuery, scope: scope, musicScope: musicScope, diagnosticSearch: diagnosticSearch,
                                             current: isCurrent, progress: { publish($0, correcting: false) })
        var discovery = await discoveryItemsTask
        guard isCurrent() else { return nil }
        let literal = results.compactMap(\.hits)
        let hasPerson = literal.contains { hits in hits.people.contains { searchQuery.matchesPerson($0.person.name) } }
            || discovery?.people.contains { searchQuery.matchesPerson($0.name) } == true
        let outside = discovery?.items ?? []
        if let indexedTitles, searchQuery.compactTitleTerm != nil, !hasPerson,
           !literal.contains(where: { $0.items.contains(where: searchQuery.matchesWholeDisplayTitle) }),
           !outside.contains(where: searchQuery.matchesWholeDisplayTitle) {
            if literal.contains(where: { !$0.items.isEmpty }) { publish(results, correcting: false) }
            results = await refine(results, query: searchQuery, scope: scope, diagnosticSearch: diagnosticSearch,
                                   current: isCurrent, progress: { publish($0, correcting: false) }) { owner in
                try await indexedTitles.spacedTitle(for: searchQuery, accountID: owner, scope: scope)
            }
            guard isCurrent() else { return nil }
        }

        let typo = !results.contains(where: \.hasItems) && outside.isEmpty && !hasPerson
            ? SearchTitleTypo(searchQuery) : nil
        let canRetryDiscovery = discovery != nil
        if let typo, results.contains(where: \.canRefine) || canRetryDiscovery {
            let proposed = spellingCorrection(typo).flatMap { typo.accepts($0) ? $0 : nil }
            async let recoveredDiscovery: [MediaItem] = {
                guard canRetryDiscovery, let discoverySearch, let proposed, await isCurrent() else { return [] }
                // Only send dictionary corrections of the user's input to Seerr.
                // Library titles and identifiers stay private.
                let hits = (try? await discoverySearch(proposed))?.items ?? []
                return typo.confirmed(hits, correction: proposed)
            }()
            if proposed != nil || indexedTitles != nil {
                results = await refine(results, query: searchQuery, scope: scope, typo: typo, diagnosticSearch: diagnosticSearch,
                                       current: isCurrent, progress: { publish($0, correcting: true) }) { owner in
                    guard let indexedTitles else { return proposed }
                    return try await indexedTitles.correction(typo, accountID: owner, scope: scope, otherwise: proposed)
                }
            }
            discovery = MediaSearchPage(items: await recoveredDiscovery)
            guard isCurrent() else { return nil }
        }
        let (sections, library, outsideItems) = ranked(results, discovery: discovery, correcting: typo != nil)
        return TitleSearchOutcome(
            query: searchQuery, sections: sections, library: library, discovery: outsideItems,
            hasSourceFailures: results.contains(where: \.failed),
            discoveryFailed: discoverySearch != nil && discovery == nil,
            libraryError: results.allSatisfy(\.failed) ? results.flatMap(\.failures).first : nil
        )
    }

    public func applyWatchedState(_ mutation: MediaItemMutation) {
        guard let mutation = mutation.allowed(by: trackerWatchHistory) else { return }
        if let compared = comparedDetails { comparedDetails = (compared.title, mutation.applied(to: compared.item)) }
        if let current = foundEpisodes {
            let answer = current.answer
            var updated = EpisodeSearchAnswer(
                show: mutation.applied(to: answer.show),
                title: answer.title,
                seasons: answer.seasons,
                season: answer.season,
                episodes: answer.episodes.map { mutation.applied(to: $0) },
                requested: answer.requested.map { mutation.applied(to: $0) },
                isMissing: answer.isMissing
            )
            updated.ownership = answer.ownership
            foundEpisodes = (current.query, updated)
        }
        if let current = foundDescribedEpisodes {
            let answer = current.answer
            foundDescribedEpisodes = (current.query, DescribedEpisodesAnswer(
                show: mutation.applied(to: answer.show),
                title: answer.title,
                seasons: answer.seasons,
                selectedSeason: answer.selectedSeason,
                ownership: answer.ownership,
                matches: answer.matches.map { mutation.applied(to: $0) },
                allEpisodesBySeason: answer.allEpisodesBySeason.mapValues { $0.map { mutation.applied(to: $0) } },
                usedAI: answer.usedAI,
                aiFailure: answer.aiFailure
            ))
        }
        guard case let .loaded(sections) = titleState else { return }
        titleState = .loaded(sections.map { section in
            section.updatingItems(section.items.map { mutation.applied(to: $0) })
        })
    }

    func waitForAvailabilityCueEnrichment() async {
        await availabilityCueEnrichmentTask?.value
    }

    private func scheduleAvailabilityCueEnrichment(
        requestedQuery: String,
        discoveryResults: [MediaItem],
        libraryResults: [MediaItem]
    ) {
        guard let seerRequestAvailability else { return }
        let accounts = accounts
        availabilityCueEnrichmentTask = Task { [weak self] in
            let requestableSeriesKeys = await Self.requestablePartialSeriesKeys(
                discoveryResults: discoveryResults,
                libraryResults: libraryResults,
                accounts: accounts,
                availabilityResolver: seerRequestAvailability
            )
            guard !Task.isCancelled, !requestableSeriesKeys.isEmpty, let self else { return }
            guard SearchPolicy.isCurrent(requestedQuery: requestedQuery, liveQuery: self.query),
                  case let .loaded(currentSections) = self.titleState
            else { return }
            self.titleState = .loaded(currentSections.map { section in
                section.updatingItems(
                    SearchSection.mergingDiscoveryAvailability(
                        into: section.items,
                        discoveryResults: discoveryResults,
                        requestableSeriesKeys: requestableSeriesKeys
                    )
                )
            })
        }
    }

    private nonisolated static func requestablePartialSeriesKeys(
        discoveryResults: [MediaItem],
        libraryResults: [MediaItem],
        accounts: [ResolvedAccount],
        availabilityResolver: @escaping @Sendable (MediaItem) async -> MediaRequestAvailability?
    ) async -> Set<String> {
        let libraryKeys = libraryResults.reduce(into: Set<String>()) { keys, item in
            guard item.kind == .series else { return }
            keys.formUnion(MediaItemIdentity.overlapKeys(for: item))
        }
        let partialDiscovery = discoveryResults.filter { item in
            item.kind == .series
                && item.availability == .partiallyAvailable
                && !MediaItemIdentity.overlapKeys(for: item).isDisjoint(with: libraryKeys)
        }
        let candidates = libraryResults.compactMap {
            libraryItem -> (Set<String>, MediaItem, MediaItem)? in
            guard libraryItem.kind == .series else { return nil }
            let keys = MediaItemIdentity.overlapKeys(for: libraryItem)
            guard let discoveryItem = partialDiscovery.first(where: {
                !MediaItemIdentity.overlapKeys(for: $0).isDisjoint(with: keys)
            }) else { return nil }
            return (keys, libraryItem, discoveryItem)
        }
        return await withTaskGroup(of: Set<String>?.self) { group in
            for (keys, libraryItem, discoveryItem) in candidates {
                group.addTask {
                    guard let availability = await availabilityResolver(discoveryItem),
                          let ownedSeasonNumbers = await ownedSeasonNumbers(
                            for: libraryItem,
                            accounts: accounts
                          )
                    else { return nil }
                    let reconciled = availability.markingAvailable(Array(ownedSeasonNumbers))
                    return reconciled.requestableSeasonNumbers.isEmpty ? nil : keys
                }
            }
            var result: Set<String> = []
            for await keys in group {
                if let keys { result.formUnion(keys) }
            }
            return result
        }
    }

    /// If any source cannot confirm ownership, a season that looks requestable may already be
    /// in another library.
    private nonisolated static func ownedSeasonNumbers(
        for item: MediaItem,
        accounts: [ResolvedAccount]
    ) async -> Set<Int>? {
        var sources = item.sources
        if let sourceAccountID = item.sourceAccountID,
           !sources.contains(where: { $0.accountID == sourceAccountID && $0.itemID == item.id }) {
            sources.append(MediaSourceRef(accountID: sourceAccountID, itemID: item.id, kind: item.kind))
        }
        var seen = Set<String>()
        sources = sources.filter { seen.insert($0.id).inserted }
        guard !sources.isEmpty else { return nil }

        let providers = Dictionary(
            accounts.map { ($0.account.id, $0.provider) },
            uniquingKeysWith: { first, _ in first }
        )
        return await withTaskGroup(of: Set<Int>?.self) { group in
            for source in sources {
                guard let provider = providers[source.accountID] else { return nil }
                group.addTask {
                    do {
                        let children = try await provider.children(of: source.itemID)
                        return Set(children.compactMap { child in
                            child.kind == .season || child.kind == .episode ? child.seasonNumber : nil
                        })
                    } catch {
                        return nil
                    }
                }
            }
            var owned: Set<Int> = []
            for await sourceSeasons in group {
                guard let sourceSeasons else {
                    group.cancelAll()
                    return nil
                }
                owned.formUnion(sourceSeasons)
            }
            return owned
        }
    }

    private struct LibraryHits: Sendable {
        var items: [MediaItem] = []
        var people: [SearchPerson] = []
        var music: [MusicSearchHit] = []
        var isEmpty: Bool { items.isEmpty && people.isEmpty && music.isEmpty }

        static func combining(_ sources: [Self], query: LibrarySearchQuery, keepingFirst accountID: String?) -> Self {
            var remaining = sources
            let preferred = accountID ?? sources.lazy.compactMap { hits in
                hits.people.first { query.matchesFullPersonName($0.person.name) }?.accountID
            }.first
            let first = preferred.flatMap { id in remaining.firstIndex { $0.people.first?.accountID == id } }
                .map { remaining.remove(at: $0) } ?? Self()
            return Self(items: first.items + SearchViewModel.interleave(remaining.map(\.items)),
                        people: first.people + remaining.flatMap(\.people),
                        music: SearchViewModel.interleave(sources.map(\.music)))
        }
    }

    private enum SearchSource { case titles, studios, music }

    private struct AccountResults {
        var titles: Result<LibraryHits, AppError>?
        var studios: Result<LibraryHits, AppError>?
        var music: Result<LibraryHits, AppError>?
        var awaitingMusic = false
        var awaitingStudio = false
        var refined = false

        var canRefine: Bool {
            guard case .success = titles, !refined else { return false }
            return !failures.contains { $0.deniesLibraryAccess || $0.interruptsAccountReads }
        }

        var failures: [AppError] {
            [titles, studios, music].compactMap { if case let .failure(error) = $0 { error } else { nil } }
        }

        var canContribute: Bool {
            // Any parallel read can revoke access to the whole account, including
            // results that already succeeded.
            guard titles != nil, !awaitingStudio, !awaitingMusic, !failures.contains(where: \.deniesLibraryAccess) else { return false }
            if case .failure = music, (try? titles?.get())?.isEmpty != false, (try? studios?.get())?.isEmpty != false { return false }
            if case .success = titles { return true }
            return (try? studios?.get())?.isEmpty == false || (try? music?.get())?.isEmpty == false
        }

        var failed: Bool {
            !canContribute || failures.contains(where: \.interruptsAccountReads)
        }

        var hasItems: Bool {
            canContribute && ((try? music?.get())?.isEmpty == false || [titles, studios].contains { (try? $0?.get())?.items.isEmpty == false })
        }

        var hits: LibraryHits? {
            guard canContribute else { return nil }
            var result = (try? titles?.get()) ?? LibraryHits()
            result.music = (try? music?.get())?.music ?? []
            guard let studios = try? studios?.get(), !studios.items.isEmpty else { return result }
            var seen = Set(result.items.map(\.id))
            result.items += studios.items.filter { seen.insert($0.id).inserted }
            return result
        }
    }

    private nonisolated static func admitted(_ page: MediaSearchPage, owner: String, scope: LibraryMatchScope) -> MediaSearchPage {
        var result = page
        result.items = page.items.filter { item in
            item.belongsToHomeAccounts([owner], allowingUntagged: true)
                && scope.allows(accountID: owner, libraryID: item.libraryID)
                && item.sources.allSatisfy { scope.allows(accountID: owner, libraryID: $0.libraryID) }
        }
        if !page.people.isEmpty, result.items.count != page.items.count || !scope.disabledLibraryIDs(for: owner).isEmpty {
            let visible = Set(result.items.flatMap(\.people).map(\.id))
            result.people.removeAll { !visible.contains($0.id) && page.omittedCreditWorkIDs[$0.id]?.isEmpty != false }
        }
        return result
    }

    private func aggregatedSearch(
        query: LibrarySearchQuery, scope: LibraryMatchScope, musicScope: [String: [String]],
        diagnosticSearch: SearchDiagnosticJournal.Search?, current: @escaping @MainActor @Sendable () -> Bool,
        progress: @MainActor ([AccountResults]) -> Void
    ) async -> [AccountResults] {
        let perAccountLimit = limit
        let delay = debounce
        return await withTaskGroup(of: (index: Int, source: SearchSource, result: Result<LibraryHits, AppError>).self) { group in
            var byIndex = Array(repeating: AccountResults(), count: accounts.count)
            for (index, resolved) in accounts.enumerated() {
                let accountID = resolved.account.id
                if let provider = resolved.provider as? any MusicSearchProvider,
                   let libraries = musicScope[accountID]?.filter({ scope.allows(accountID: accountID, libraryID: $0) }),
                   !libraries.isEmpty {
                    byIndex[index].awaitingMusic = true
                    group.addTask {
                        do {
                            try await Task.sleep(for: delay)
                            guard await current() else { throw CancellationError() }
                            let page = try await provider.searchMusic(query: query.text, limit: perAccountLimit, libraryIDs: libraries)
                            try Task.checkCancellation()
                            let hits = Self.interleave([
                                page.artists.map { MusicSearchHit.artist($0.taggingSource(accountID)) },
                                page.tracks.map { MusicSearchHit.track($0.taggingSource(accountID)) },
                                page.albums.map { MusicSearchHit.album($0.taggingSource(accountID)) },
                                page.playlists.map { MusicSearchHit.playlist($0.taggingSource(accountID)) }
                            ])
                            return (index, .music, .success(LibraryHits(music: hits)))
                        } catch {
                            if !Task.isCancelled { PlozzLog.networking.debug("Music search failed on one library account.") }
                            return (index, .music, .failure(error as? AppError ?? (error is CancellationError ? .cancelled : .invalidResponse)))
                        }
                    }
                }
                if searchesStudioCredits, query.canSearchCredits, let provider = resolved.provider as? any LibraryStudioProviding {
                    byIndex[index].awaitingStudio = true
                    group.addTask {
                        do {
                            if !provider.searchesOnDevice { try await Task.sleep(for: delay) }
                            let movies = try await StudioSearch.movies(query: query, accountID: resolved.account.id,
                                provider: provider, scope: scope, limit: perAccountLimit, current: current)
                            return (index, .studios, .success(LibraryHits(items: movies)))
                        } catch {
                            if !Task.isCancelled, !(error is CancellationError) {
                                PlozzLog.networking.debug("Studio search was unavailable on one library account.")
                            }
                            return (index, .studios, .failure(error as? AppError ?? (error is CancellationError ? .cancelled : .unknown(""))))
                        }
                    }
                }
                group.addTask {
                    if !resolved.provider.searchesOnDevice {
                        do { try await Task.sleep(for: delay) } catch { return (index, .titles, .failure(.cancelled)) }
                    }
                    guard !Task.isCancelled, await current() else { return (index, .titles, .failure(.cancelled)) }
                    let disabledForAccount = scope.disabledLibraryIDs(for: accountID)
                    let diagnostic = diagnosticSearch?.source(
                        index: index, provider: resolved.provider.kind,
                        limit: perAccountLimit, disabledLibraries: disabledForAccount.count
                    )
                    do {
                        if let interactive = resolved.provider as? any InteractiveBrowseActivityReporting {
                            await interactive.noteInteractiveBrowseActivity()
                        }
                        let page = try await SearchDiagnosticJournal.$currentSource.withValue(diagnostic) {
                            try await PerformanceDiagnostics.$provider.withValue(resolved.provider.kind) {
                                guard await current() else { throw CancellationError() }
                                var literalHits = try await resolved.provider.searchIncludingCredits(query: query.text, limit: perAccountLimit,
                                                                                    excludingLibraries: disabledForAccount)
                                try Task.checkCancellation()
                                guard let refinement = query.refinementTitle(after: literalHits.items) else { return literalHits }
                                guard await current() else { throw CancellationError() }
                                let extra: [MediaItem]
                                do {
                                    extra = try await resolved.provider.search(query: refinement, limit: perAccountLimit,
                                                                               excludingLibraries: disabledForAccount)
                                } catch {
                                    if Task.isCancelled || error is CancellationError || (error as? AppError) == .cancelled
                                        || (error as? AppError)?.deniesLibraryAccess == true || literalHits.items.isEmpty { throw error }
                                    diagnostic?.noteRefinementFailure(error as? AppError ?? .unknown(""))
                                    return literalHits
                                }
                                var seen = Set(literalHits.items.map(\.id))
                                let combined = literalHits.items + extra.filter { item in
                                    query.matchesExplicitYear(item) && seen.insert(item.id).inserted
                                }
                                literalHits.items = Array(query.ranked(combined).prefix(perAccountLimit))
                                return literalHits
                            }
                        }
                        let hits = Self.admitted(page, owner: accountID, scope: scope)
                        diagnostic?.finish(resultCount: hits.items.count)
                        return (index, .titles, .success(LibraryHits(items: hits.items.map { $0.taggingSource(accountID) },
                                                            people: SearchPerson.candidates(in: hits, accountID: accountID))))
                    } catch let error as AppError {
                        diagnostic?.finish(error: error)
                        return (index, .titles, .failure(error))
                    } catch {
                        let reason: AppError = error is CancellationError ? .cancelled : .unknown("")
                        diagnostic?.finish(error: reason)
                        return (index, .titles, .failure(reason))
                    }
                }
            }
            for await (index, source, result) in group {
                guard current() else { group.cancelAll(); break }
                switch source {
                case .studios:
                    byIndex[index].studios = result
                    byIndex[index].awaitingStudio = false
                case .music:
                    byIndex[index].music = result
                    byIndex[index].awaitingMusic = false
                case .titles: byIndex[index].titles = result
                }
                if case let .failure(error) = result, error.deniesLibraryAccess {
                    if case .loaded = titleState { titleState = .loading }
                    progress(byIndex)
                } else if !group.isEmpty || (seerSearch != nil && accounts[index].provider.searchesOnDevice),
                          byIndex[index].hits?.isEmpty == false {
                    progress(byIndex)
                }
            }
            return byIndex
        }
    }

    private func refine(
        _ initial: [AccountResults], query: LibrarySearchQuery, scope: LibraryMatchScope, typo: SearchTitleTypo? = nil,
        diagnosticSearch: SearchDiagnosticJournal.Search?, current: @escaping @MainActor @Sendable () -> Bool,
        progress: @MainActor ([AccountResults]) -> Void, suggestion: @escaping @Sendable (String) async throws -> String?
    ) async -> [AccountResults] {
        let limit = limit
        return await withTaskGroup(of: (Int, Result<[MediaItem], AppError>)?.self) { group in
            for (index, account) in accounts.enumerated() where initial[index].canRefine {
                group.addTask {
                    let owner = account.account.id
                    var diagnostic: SearchDiagnosticJournal.Source?
                    do {
                        guard let term = try await suggestion(owner), await current() else { return nil }
                        let disabled = scope.disabledLibraryIDs(for: owner)
                        diagnostic = diagnosticSearch?.source(index: index, provider: account.provider.kind,
                                                              limit: limit, disabledLibraries: disabled.count)
                        let items = try await SearchDiagnosticJournal.$currentSource.withValue(diagnostic) {
                            try await PerformanceDiagnostics.$provider.withValue(account.provider.kind) {
                                try await account.provider.search(query: term, limit: limit, excludingLibraries: disabled)
                            }
                        }
                        let visible = Self.admitted(.init(items: items), owner: owner, scope: scope).items
                        let confirmed = typo?.confirmed(visible, correction: term) ?? visible.filter { item in
                            query.matchesWholeDisplayTitle(item) && (MediaItemIdentity.normalizedTitle(item.title) == term
                                || item.originalTitle.map(MediaItemIdentity.normalizedTitle) == term)
                        }
                        diagnostic?.finish(resultCount: confirmed.count)
                        return (index, .success(confirmed.map { $0.taggingSource(owner) }))
                    } catch {
                        let reason = error as? AppError ?? (error is CancellationError ? .cancelled : .unknown(""))
                        diagnostic?.finish(error: reason)
                        return (index, .failure(reason))
                    }
                }
            }
            var results = initial
            for await response in group {
                guard current() else { group.cancelAll(); break }
                guard let (index, result) = response, case var .success(hits) = initial[index].titles else { continue }
                results[index].refined = true
                switch result {
                case .success(let extra):
                    guard !extra.isEmpty else { continue }
                    var seen = Set(hits.items.map(\.id))
                    hits.items += extra.filter { seen.insert($0.id).inserted }
                    hits.items = Array(query.ranked(hits.items).prefix(limit))
                    results[index].titles = .success(hits)
                case .failure(let error):
                    guard hits.isEmpty || error.deniesLibraryAccess || error.interruptsAccountReads else { continue }
                    results[index].titles = .failure(error)
                    if error.deniesLibraryAccess, case .loaded = titleState { titleState = .loading }
                }
                progress(results)
            }
            return results
        }
    }

    nonisolated static func interleave<T>(_ groups: [[T]]) -> [T] {
        let maxCount = groups.map(\.count).max() ?? 0
        var result: [T] = []
        for offset in 0..<maxCount {
            for group in groups where offset < group.count {
                result.append(group[offset])
            }
        }
        return result
    }
}

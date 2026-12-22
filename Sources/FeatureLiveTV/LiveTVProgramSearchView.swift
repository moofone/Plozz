#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

/// Programme matches are a separate result section, never disguised as channel-name matches.
public struct LiveTVProgramSearchView: View {
    private let imports: LiveTVPrototypeImportModel
    private let model: LiveTVPrototypeModel
    private let query: String
    private let watch: @MainActor (LiveTVPrototypeChannel) -> Void
    private let showDetails: (@MainActor (LiveTVPrototypeProgram) -> Void)?
    private let excludedChannelIDs: Set<String>
    /// The time the search covers (the search page's time menu). Nil keeps the whole retained guide and shows no header.
    private let window: Binding<LiveTVSearchWindow>?
    /// Whether 24/7 channels (`LiveTVPrototypeChannel.loopTitle`) are listed (the search page's 24/7 menu).
    private let includesLoopChannels: Bool
    @State private var programs: [LiveTVPrototypeProgram] = []
    @State private var completedRequest: LiveTVProgramSearchRequest?
    @State private var fallbackDetails: LiveTVPrototypeProgram?
    @State private var loading = false
    @State private var failed = false

    public init(
        imports: LiveTVPrototypeImportModel, model: LiveTVPrototypeModel,
        query: String, watch: @escaping @MainActor (LiveTVPrototypeChannel) -> Void,
        showDetails: (@MainActor (LiveTVPrototypeProgram) -> Void)? = nil,
        excludedChannelIDs: Set<String> = [],
        window: Binding<LiveTVSearchWindow>? = nil,
        includesLoopChannels: Bool = true
    ) {
        self.imports = imports
        self.model = model
        self.query = query
        self.watch = watch
        self.showDetails = showDetails
        self.excludedChannelIDs = excludedChannelIDs
        self.window = window
        self.includesLoopChannels = includesLoopChannels
    }

    public var body: some View {
        let request = searchRequest
        let displayedPrograms = visiblePrograms(for: request)
        // Programmes named by the search first; those that only mention it in their details below every name match.
        // Channels airing a programme the search names come first (one per channel: selecting it tunes there), then
        // later airings, then programmes that only mention the search in their details.
        let sections = LiveTVProgramSearchSections(programs: displayedPrograms, query: request.query, now: model.now)
        VStack(alignment: .leading, spacing: PrototypeLayout.sectionGap) {
            if let window {
                // What it covers (Now, Next 3 hours, Tonight, Any time) and what it found ("12 channels air “news” until 8:23 PM").
                let answered = completedRequest?.answers(request) == true
                let span = window.wrappedValue.interval(at: model.now)
                PrototypeSearchGuideHeader(
                    guide: answered ? LiveTVSearchGuide(
                        programs: displayedPrograms, query: request.query, window: window.wrappedValue,
                        interval: span, now: model.now) : nil,
                    subject: LiveTVSearchPhrase.subject(of: request.query), window: window, now: model.now)
            }
            if !sections.onNow.isEmpty {
                SettingsSectionGroup("On now") {
                    // One row per channel, kept by channel, so the focused row survives its programme changing.
                    ForEach(sections.onNow, id: \.channelID) { program in onNowButton(program) }
                }
            }
            SettingsSectionGroup("Programs") {
                // Only the first search for these words shows progress; a refresh keeps the rows (and focus) in place.
                let answered = completedRequest?.answers(request) == true
                if loading, !answered { ProgressView("Searching programs") }
                ForEach(sections.named) { program in programButton(program) }
                if failed, answered {
                    Text("Program search couldn't load. Your channel results are still available.")
                } else if answered, displayedPrograms.isEmpty, !request.query.isEmpty {
                    Text("No matching programs in the retained guide.")
                } else if answered, sections.named.isEmpty, !sections.onNow.isEmpty {
                    Text("No later airings in the retained guide.")
                }
            }
            if !sections.mentioned.isEmpty {
                SettingsSectionGroup("Mentioned in details") {
                    ForEach(sections.mentioned) { program in programButton(program) }
                }
            }
        }
        .task(id: request) {
            // The channel scan, guide refreshes and the clock change the request while the viewer is in the results. For the
            // same words those refresh the shown rows in place (each is still checked against the live catalogue as it is
            // drawn and selected); only new words, or another model or importer, start over. Clearing the rows here would
            // take focus from the row the viewer is on and throw it elsewhere in the results.
            let refreshing = completedRequest?.answers(request) == true
            if !refreshing {
                programs = []
                completedRequest = nil
                failed = false
            }
            loading = false
            guard !request.query.isEmpty, !request.channelIDs.isEmpty else {
                programs = []
                failed = false
                completedRequest = request
                return
            }
            loading = true
            defer { if !Task.isCancelled, request == searchRequest { loading = false } }
            do {
                // New words search at once: a newer request cancels this task, and matching runs off the main actor. A
                // refresh waits a moment, so a burst of catalogue changes searches once.
                if refreshing { try await Task.sleep(for: .milliseconds(500)) }
                guard model.now.timeIntervalSince1970.isFinite else { throw LiveTVCacheError.invalidRange }
                // Do not use the channel-name query to narrow schedule-title results.
                let range = request.window?.interval(at: model.now)
                    ?? DateInterval(start: model.now, duration: 28 * 86_400)
                let matches = try await imports.searchPrograms(
                    query: request.query, range: range,
                    allowedChannelIDs: request.channelIDs, catalog: model
                )
                try Task.checkCancellation()
                guard request == searchRequest else { return }
                programs = matches
                completedRequest = request
                failed = false
            } catch {
                guard !Task.isCancelled, request == searchRequest else { return }
                // A refresh that fails keeps the rows it had (still checked against the catalogue); the next change retries.
                guard !refreshing else { return }
                completedRequest = request
                failed = true
            }
        }
        .plozzSheet(item: $fallbackDetails) { program in
            if let channel = model.channel(id: program.channelID),
               searchRequest.channelIDs.contains(channel.id),
               imports.isProgramSearchResultAvailable(program, catalog: model) {
                LiveTVProgramDetailsView(program: program, channelName: channel.name, now: model.now) {
                    guard searchRequest.channelIDs.contains(channel.id),
                          imports.isProgramSearchResultAvailable(program, catalog: model) else { return }
                    watch(channel)
                }
            }
        }
        .onChange(of: request) { previous, current in
            guard previous.modelIdentity == current.modelIdentity,
                  previous.importerIdentity == current.importerIdentity else {
                fallbackDetails = nil
                return
            }
            if let program = fallbackDetails,
               !current.channelIDs.contains(program.channelID)
                || !imports.isProgramSearchResultAvailable(program, catalog: model) {
                fallbackDetails = nil
            }
        }
    }

    @ViewBuilder
    private func programButton(_ program: LiveTVPrototypeProgram) -> some View {
        if let channel = model.channel(id: program.channelID) {
            Button {
                guard completedRequest?.answers(searchRequest) == true,
                      searchRequest.channelIDs.contains(program.channelID),
                      imports.isProgramSearchResultAvailable(program, catalog: model) else { return }
                if let showDetails { showDetails(program) }
                else { fallbackDetails = program }
            } label: {
                LiveTVProgramSearchRow(program: program, channelName: channel.name, now: model.now)
                    #if os(iOS)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #endif
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            .accessibilityIdentifier("live-tv-search-program-\(program.id)")
        }
    }

    /// A channel airing what was searched for: selecting it tunes there, as a channel result does.
    @ViewBuilder
    private func onNowButton(_ program: LiveTVPrototypeProgram) -> some View {
        if let channel = model.channel(id: program.channelID) {
            Button {
                guard completedRequest?.answers(searchRequest) == true,
                      searchRequest.channelIDs.contains(program.channelID),
                      imports.isProgramSearchResultAvailable(program, catalog: model) else { return }
                watch(channel)
            } label: {
                HStack(spacing: PrototypeLayout.gap) {
                    PrototypeStationMark(channel: channel, size: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(channel.name).font(.headline)
                        Text(program.title)
                        Text("Until \(program.end, format: .dateTime.hour().minute())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            .accessibilityIdentifier("live-tv-search-on-now-\(channel.id)")
        }
    }

    var searchRequest: LiveTVProgramSearchRequest {
        Self.request(
            query: query, model: model, imports: imports, excludedChannelIDs: excludedChannelIDs,
            window: window?.wrappedValue)
    }

    /// A programme search for `query` among the channels `model` lets the search look in, as the catalogue, guide and
    /// clock stand now.
    @MainActor
    static func request(
        query: String, model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel,
        excludedChannelIDs: Set<String> = [], window: LiveTVSearchWindow? = nil
    ) -> LiveTVProgramSearchRequest {
        let seconds = model.now.timeIntervalSince1970
        return LiveTVProgramSearchRequest(
            query: query.trimmingCharacters(in: .whitespacesAndNewlines),
            channelIDs: model.programmeSearchChannelIDs.subtracting(excludedChannelIDs),
            enabledGuideIDs: imports.enabledSourceIDs,
            modelIdentity: ObjectIdentifier(model), importerIdentity: ObjectIdentifier(imports),
            catalogRevision: model.catalogRevision, importRevision: imports.catalogRevision,
            guideRefresh: imports.lastGuideRefresh,
            clockMinute: seconds.isFinite ? (seconds / 60).rounded(.down) : 0,
            window: window
        )
    }

    private func visiblePrograms(for request: LiveTVProgramSearchRequest) -> [LiveTVPrototypeProgram] {
        request.filtering(programs, completedRequest: completedRequest, model: model, imports: imports)
            .filter { includesLoopChannels || model.channel(id: $0.channelID)?.loopTitle == nil }
    }
}

struct LiveTVProgramSearchRequest: Hashable {
    let query: String
    let channelIDs: Set<String>
    let enabledGuideIDs: Set<String>
    let modelIdentity: ObjectIdentifier
    let importerIdentity: ObjectIdentifier
    let catalogRevision: Int
    let importRevision: Int
    let guideRefresh: Date?
    let clockMinute: TimeInterval
    /// The time the search covers; nil searches the whole retained guide.
    var window: LiveTVSearchWindow? = nil

    /// Whether results found for this request still answer `other`: the same words and time, against the same model and importer.
    /// Catalogue, guide and clock changes only refresh them; every shown result is filtered against the live catalogue.
    func answers(_ other: Self) -> Bool {
        query == other.query && window == other.window && modelIdentity == other.modelIdentity && importerIdentity == other.importerIdentity
    }

    @MainActor
    func filtering(
        _ programs: [LiveTVPrototypeProgram], completedRequest: Self?,
        model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel
    ) -> [LiveTVPrototypeProgram] {
        guard completedRequest?.answers(self) == true, modelIdentity == ObjectIdentifier(model),
              importerIdentity == ObjectIdentifier(imports) else { return [] }
        let allowed = channelIDs.intersection(model.programmeSearchChannelIDs)
        return programs.filter {
            allowed.contains($0.channelID) && $0.end > model.now
                && imports.isProgramSearchResultAvailable($0, catalog: model)
        }
    }
}

private struct LiveTVProgramSearchRow: View {
    let program: LiveTVPrototypeProgram
    let channelName: String
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(program.title).font(.headline)
            Text(channelName)
            HStack {
                if program.start <= now, now < program.end { Text("Now") }
                else if program.start > now { Text("Upcoming") }
                else { Text("Earlier") }
                Text(program.start, format: .dateTime.weekday().month().day().hour().minute())
                Text(program.end, format: .dateTime.hour().minute())
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

public struct LiveTVProgramDetailsView: View {
    private let program: LiveTVPrototypeProgram
    private let channelName: String
    private let now: Date
    private let watch: () -> Void
    private let guideSourceName: String?
    private let isFavorite: Bool
    private let toggleFavorite: (() -> Void)?
    private let watchTitle: LocalizedStringResource
    private let openLibraryItem: ((LibraryChannelItem) -> Void)?
    private let replay: (() -> Void)?
    private let isReminded: Bool
    private let remind: (() -> Void)?

    public init(
        program: LiveTVPrototypeProgram, channelName: String, now: Date,
        guideSourceName: String? = nil, isFavorite: Bool = false,
        toggleFavorite: (() -> Void)? = nil,
        watchTitle: LocalizedStringResource = "Watch channel",
        openLibraryItem: ((LibraryChannelItem) -> Void)? = nil,
        replay: (() -> Void)? = nil,
        isReminded: Bool = false,
        remind: (() -> Void)? = nil,
        watch: @escaping () -> Void
    ) {
        self.program = program
        self.channelName = channelName
        self.now = now
        self.watch = watch
        self.guideSourceName = guideSourceName
        self.isFavorite = isFavorite
        self.toggleFavorite = toggleFavorite
        self.watchTitle = watchTitle
        self.openLibraryItem = openLibraryItem
        self.replay = replay
        self.isReminded = isReminded
        self.remind = remind
    }

    public var body: some View {
        LiveTVSettingsPage(title: "Program details") {
            SettingsSectionGroup {
                LiveTVProgramSearchRow(program: program, channelName: channelName, now: now)
                if !program.subtitle.isEmpty { Text(program.subtitle) }
                if let guideSourceName { Text("Guide: \(guideSourceName)").font(.caption) }
                if let details = program.details {
                    if let artwork = details.artworkURL {
                        AsyncImage(url: artwork) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 480, maxHeight: 270)
                        .accessibilityHidden(true)
                    }
                    if let episode = details.episode { Text(episode) }
                    if let description = details.description { Text(description) }
                    if !details.categories.isEmpty { Text(details.categories.joined(separator: " · ")) }
                    if !details.languages.isEmpty { Text(details.languages.joined(separator: " · ")) }
                    if let rating = details.rating { Text(rating) }
                    if details.endWasInferred { Text("End time estimated from the next program.").font(.caption) }
                }
                HStack {
                    Button(action: watch) { Text(watchTitle) }
                        .plozzActionButton()
                }
                .accessibilityElement(children: .contain)
                if let replay {
                    Button(action: replay) {
                        if now < program.end { Text("Watch from Start") }
                        else { Text("Replay") }
                    }
                    .plozzActionButton()
                    .accessibilityIdentifier("live-tv-replay-program")
                }
                if let item = program.libraryItem, let openLibraryItem {
                    LibraryChannelNavigationButton(item: item, action: openLibraryItem)
                        .buttonStyle(SettingsFormButtonStyle())
                }
                // A later programme can be reminded, as from the guide (G7) and the tvOS search.
                if let remind, program.start > now {
                    Button(action: remind) {
                        Label(isReminded ? LocalizedStringKey("Remove Reminder") : "Remind Me",
                              systemImage: isReminded ? "bell.slash" : "bell")
                    }
                    .buttonStyle(SettingsFormButtonStyle())
                    .accessibilityIdentifier("live-tv-program-remind")
                }
                if let toggleFavorite {
                    Button(isFavorite ? "Remove from Favorites" : "Add to Favorites", action: toggleFavorite)
                        .buttonStyle(SettingsFormButtonStyle())
                }
            } footer: {
                if replay == nil {
                    Text("Watching tunes the channel live, not this program from the beginning.")
                }
            }
        }
    }
}
#endif

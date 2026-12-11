import AppIntents
import CoreNetworking
import FeatureLiveTV
import FeatureLiveTVCore

// Siri, Shortcuts and the system's search reach Live TV through these App Intents. Each one only hands a `LiveTVLink` to
// `LiveTVLinkRouter`, the same path a `plozz://livetv/…` link takes: the Live TV screen carries it out through the
// remote's own paths, so the profile, parental and playback checks all still apply. Channel and Smart Guide names come
// from the snapshot the Live TV screen keeps (`LiveTVSiriSnapshotStore`); the screen checks every choice against the
// live lineup before acting on it.

/// One line per Siri request, so a device log shows whether Siri reached Plozz at all. Counts only: never the words said
/// or a channel name.
private func siriLog(_ message: String) {  // l10n:content — developer-facing log, never localized
    PlozzLog.boot("Siri \(message)")
}

// MARK: - Entities

struct LiveTVChannelEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Channel" }
    static var defaultQuery: LiveTVChannelQuery { LiveTVChannelQuery() }

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ item: LiveTVSiriSnapshot.Item) {
        id = item.id
        name = item.name
    }
}

struct LiveTVChannelQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LiveTVChannelEntity] {
        let wanted = Set(identifiers)
        let found = LiveTVSiriSnapshotStore.load().channels.filter { wanted.contains($0.id) }.map(LiveTVChannelEntity.init)
        siriLog("channel ids asked=\(identifiers.count) found=\(found.count)")
        return found
    }

    func entities(matching string: String) async throws -> [LiveTVChannelEntity] {
        let found = LiveTVSiriSnapshot.matching(string, in: LiveTVSiriSnapshotStore.load().channels)
            .prefix(25).map(LiveTVChannelEntity.init)
        siriLog("channel match chars=\(string.count) found=\(found.count)")
        return Array(found)
    }

    func suggestedEntities() async throws -> [LiveTVChannelEntity] {
        let channels = LiveTVSiriSnapshotStore.load().channels
        siriLog("channel suggestions count=\(channels.count)")
        return channels.map(LiveTVChannelEntity.init)
    }
}

struct LiveTVSmartGuideEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Smart Guide" }
    static var defaultQuery: LiveTVSmartGuideQuery { LiveTVSmartGuideQuery() }

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ item: LiveTVSiriSnapshot.Item) {
        id = item.id
        name = item.name
    }
}

struct LiveTVSmartGuideQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LiveTVSmartGuideEntity] {
        let wanted = Set(identifiers)
        return LiveTVSiriSnapshotStore.load().smartGuides.filter { wanted.contains($0.id) }.map(LiveTVSmartGuideEntity.init)
    }

    func entities(matching string: String) async throws -> [LiveTVSmartGuideEntity] {
        LiveTVSiriSnapshot.matching(string, in: LiveTVSiriSnapshotStore.load().smartGuides).map(LiveTVSmartGuideEntity.init)
    }

    func suggestedEntities() async throws -> [LiveTVSmartGuideEntity] {
        LiveTVSiriSnapshotStore.load().smartGuides.map(LiveTVSmartGuideEntity.init)
    }
}

// MARK: - Intents

/// "Search Plozz for the rookie": the guide's search with the words already in it, channels and programmes together.
struct SearchLiveTVIntent: ShowInAppSearchResultsIntent {
    static var title: LocalizedStringResource { "Search Live TV" }
    static var description: IntentDescription {
        IntentDescription("Searches the Live TV guide for channels and programs.")
    }
    static var searchScopes: [StringSearchScope] { [.tv, .general] }

    @Parameter(title: "Search", requestValueDialog: IntentDialog("What would you like to find?"))
    var criteria: StringSearchCriteria

    @Parameter(title: "When")
    var when: LiveTVSearchTimeAppEnum?

    @MainActor
    func perform() async throws -> some IntentResult {
        // The search reads the time from its words ("smurfs now"), as it does for typed and dictated text.
        let said = LiveTVSiriSnapshot.searchTerm(criteria.term)
        let term = [said, when?.words].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        siriLog("search said=\(criteria.term.split(separator: " ").count) words=\(term.split(separator: " ").count) when=\(when?.rawValue ?? "none")")
        LiveTVLinkRouter.shared.deliver(.search(term))
        return .result()
    }
}

/// When the programmes a search guide lists air (`LiveTVSearchWindow`).
enum LiveTVSearchTimeAppEnum: String, AppEnum {
    case now, nextFewHours, tonight, anyTime

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Time" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .now: DisplayRepresentation(title: "now", synonyms: ["on now", "right now"]),
            .nextFewHours: DisplayRepresentation(title: "in the next few hours", synonyms: ["soon", "later"]),
            .tonight: DisplayRepresentation(title: "tonight", synonyms: ["this evening"]),
            .anyTime: DisplayRepresentation(title: "any time", synonyms: ["this week", "coming up"]),
        ]
    }

    /// The words appended to the search; `LiveTVSearchPhrase` reads them as the window.
    var words: String {
        switch self {
        case .now: "now"
        case .nextFewHours: "in the next few hours"
        case .tonight: "tonight"
        case .anyTime: "any time"
        }
    }
}

/// "Watch TSN in Plozz".
struct WatchLiveTVChannelIntent: AppIntent {
    static var title: LocalizedStringResource { "Watch Channel" }
    static var description: IntentDescription { IntentDescription("Tunes a Live TV channel.") }
    static let openAppWhenRun = true

    @Parameter(title: "Channel", requestValueDialog: IntentDialog("Which channel?"))
    var channel: LiveTVChannelEntity

    static var parameterSummary: some ParameterSummary { Summary("Watch \(\.$channel)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        siriLog("watch channel")
        LiveTVLinkRouter.shared.deliver(.watch(channelID: channel.id))
        return .result()
    }
}

/// "Show Sports in Plozz": opens a saved Smart Guide.
struct OpenLiveTVSmartGuideIntent: OpenIntent {
    static var title: LocalizedStringResource { "Open Smart Guide" }
    static var description: IntentDescription { IntentDescription("Shows a saved Smart Guide in Live TV.") }

    @Parameter(title: "Smart Guide", requestValueDialog: IntentDialog("Which Smart Guide?"))
    var target: LiveTVSmartGuideEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        siriLog("smart guide")
        LiveTVLinkRouter.shared.deliver(.smartGuide(id: target.id))
        return .result()
    }
}

/// "Show my channels in Plozz".
struct ShowMyLiveTVChannelsIntent: AppIntent {
    static var title: LocalizedStringResource { "Show My Channels" }
    static var description: IntentDescription { IntentDescription("Shows the Live TV guide with all your channels.") }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        siriLog("my channels")
        LiveTVLinkRouter.shared.deliver(.myChannels)
        return .result()
    }
}

// MARK: - Siri phrases

struct PlozzShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WatchLiveTVChannelIntent(),
            phrases: [
                "Watch \(\.$channel) in \(.applicationName)",
                "Watch \(\.$channel) on \(.applicationName)",
                "Play \(\.$channel) in \(.applicationName)",
                "Put on \(\.$channel) in \(.applicationName)",
                "Tune \(.applicationName) to \(\.$channel)"
            ],
            shortTitle: "Watch Channel",
            systemImageName: "tv"
        )
        AppShortcut(
            intent: OpenLiveTVSmartGuideIntent(),
            phrases: [
                "Show \(\.$target) in \(.applicationName)",
                "Open \(\.$target) in \(.applicationName)",
                "Load \(\.$target) in \(.applicationName)"
            ],
            shortTitle: "Open Smart Guide",
            systemImageName: "line.3.horizontal.decrease.circle"
        )
        AppShortcut(
            intent: SearchLiveTVIntent(),
            phrases: [
                "Search \(.applicationName)",
                "Search in \(.applicationName)",
                "Search Live TV in \(.applicationName)",
                "Find something to watch in \(.applicationName)",
                "Find something to watch \(\.$when) in \(.applicationName)",
                "Search \(.applicationName) for what's on \(\.$when)",
                "What's on \(\.$when) in \(.applicationName)"
            ],
            shortTitle: "Search Live TV",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: ShowMyLiveTVChannelsIntent(),
            phrases: [
                "Show my channels in \(.applicationName)",
                "Open Live TV in \(.applicationName)",
                "Open the guide in \(.applicationName)"
            ],
            shortTitle: "My Channels",
            systemImageName: "list.bullet.rectangle"
        )
        AppShortcut(intent: PlayPlozzVideoIntent(), phrases: ["Play a title in \(.applicationName)"],
                    shortTitle: "Play a Title", systemImageName: "play.fill")
        AppShortcut(intent: PlayPlozzTrailerIntent(), phrases: ["Play a trailer in \(.applicationName)"],
                    shortTitle: "Play a Trailer", systemImageName: "film")
        AppShortcut(intent: AddToPlozzWatchlistIntent(), phrases: ["Add to my \(.applicationName) watchlist"],
                    shortTitle: "Add to Watchlist", systemImageName: "bookmark")
        AppShortcut(intent: RemoveFromPlozzWatchlistIntent(), phrases: ["Remove from my \(.applicationName) watchlist"],
                    shortTitle: "Remove from Watchlist", systemImageName: "bookmark.slash")
    }
}

enum LiveTVSiriPhrases {
    /// Siri learns channel and Smart Guide names from the suggested entities; tell it when they change.
    @MainActor
    static func install() {
        LiveTVSiriSnapshotStore.didSave = { PlozzShortcuts.updateAppShortcutParameters() }
        PlozzShortcuts.updateAppShortcutParameters()
    }
}

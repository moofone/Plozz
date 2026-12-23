#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI
#if DEBUG && canImport(QuartzCore)
import QuartzCore
#endif

#if DEBUG
public enum LiveTVPrototypeEntry {
    public static var isEnabled: Bool { LiveTVPrototypeLaunch.isEnabled() }
}
#endif

public struct LiveTVPrototypePlayback {
    public let paneID: UUID
    public let channel: LiveTVPrototypeChannel
    public let input: LiveChannelInput
    public let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    public let previousChannel: () -> Void
    public let nextChannel: () -> Void
    public let isFavorite: Bool
    public let canToggleFavorite: Bool
    public let onToggleFavorite: () -> Void
    public let isExpanded: Bool
    public let isPreviewVisible: Bool
    public let expandPreview: () -> Void
    public let previewReflectionHeight: CGFloat
    public let previewTopReflectionHeight: CGFloat
    public let previewLeadingReflectionWidth: CGFloat
    public let previewTrailingReflectionWidth: CGFloat
    public let returnToGuide: () -> Void
    public let playPauseRequest: Int
    public let playbackStarted: () -> Void
    public let reportingID: UUID
    public let playbackUpdate: @MainActor (LiveTVPlaybackUpdate) -> Void
    public let playbackFailed: @MainActor (LiveChannelFailureReport) -> Void
    public let videoAspectRatioChanged: @MainActor (Double?) -> Void
    /// The player's picture is on screen (its first frame presented) or is not yet.
    public let presentedFrameChanged: @MainActor (Bool) -> Void
    public let isMultiview: Bool
    public let isAudible: Bool
    public let openMultiview: () -> Bool
    public let canOpenMultiview: Bool
    public let isPlaybackActive: Bool
    public let isAuthorized: Bool
    public let countsAsWatching: Bool
    public let externalContinuationChanged: @MainActor (Bool) -> Void
    public let restorePlayer: @MainActor () async -> Bool
    public let stopPlayback: @MainActor () -> Void
    public let openLibraryItem: ((LibraryChannelItem) -> Void)?
    /// What the guide says is airing on this channel now.
    public let program: LiveChannelProgramInfo?
    /// What aired before it, for a stream whose rewind window reaches back past its start.
    public let earlierPrograms: [LiveChannelProgramInfo]
    /// What is airing across the lineup, for the player's On Now tab. A closure
    /// so the lineup is only walked when the tab is opened.
    public let onNow: @MainActor () -> [LiveChannelOnNowItem]
    public let tuneChannel: (String) -> Void
    /// The EPG grid for the player's Guide card. Built here because the grid
    /// belongs to the guide; the player only hosts it.
    public let guideOverlay: (LiveChannelGuideEmbedding) -> AnyView
}

private struct PrototypeExternalPlayback: Equatable {
    let paneID: UUID
    let preparedID: UUID
}

private struct PrototypeSearchBookmark {
    let category: String?
    /// The Smart Guide in effect when search opened: search looks in My Channels, and closing it brings this back.
    var favoriteFilterID: String?
    let row: LiveTVGuideRowID?
    let guideOffset: TimeInterval
    let timeAnchor: Date
    let timelineOffset: CGFloat
}

/// StateObject's lazy initializer runs once per installed view, not on every parent redraw.
@MainActor
private final class PrototypeGuideMount: ObservableObject {
    // A cache hit already switches the branch via isInitialCatalogLoading. Remember
    // that the guide mounted without publishing a second screen update on appearance.
    var awaitingFirstRows: Bool
    @Published var loadingDelayElapsed = false

    init(imports: LiveTVPrototypeImportModel, loadsCatalog: Bool) {
        awaitingFirstRows = loadsCatalog
        if loadsCatalog { imports.prefetchLastSeen() }
    }
}

public struct LiveTVPrototypeView<PlayerContent: View>: View {
    @StateObject private var guideMount: PrototypeGuideMount
    @State private var model: LiveTVPrototypeModel
    @State private var preview: LiveTVPreviewController
    @State private var imports: LiveTVPrototypeImportModel
    /// My Channels: which channels are loaded at all (see `LiveTVLineupState`).
    @State private var lineup: LiveTVLineupState
    /// A grown-up setting: Kids profiles have no Set Up My Channels.
    private let allowsManagingChannels: Bool
    @State private var playback: LiveTVPlaybackCoordinator
    @State private var previewActivity: LiveTVPreviewActivity?
    @State private var playbackResolvers: LiveTVPlaybackResolverContext
    @State private var sourceAuthority: LiveTVPlaybackSourceAuthority
    @State private var appliedSourceAuthorizationID: String?
    @State private var multiview: LiveTVMultiviewCoordinator
    @State private var enrollment = LiveTVServerEnrollmentCoordinator()
    @State private var sources: LiveTVSourceManagementModel?
    @State private var sourceApplicationFailed = false
    @State private var reloadRequest = 0
    @State private var hasBeenActive = false
    @State private var pendingServerRefresh = false
    @State private var sheet: PrototypeSheet?
    @State private var isPortraitCanvas = false
    @State private var needsPreviewChoice = false
    /// The guide's selection (channel, row, focused programme). Only the hero reads it in a body (`LiveTVGuideHeroSlot`): every
    /// Up/Down lands a new selection, and when the screen's own body read it each one re-rendered the whole screen and dropped a frame.
    @State private var heroSelection = LiveTVGuideHeroSelection()
    private var selectedChannelID: String? {
        get { heroSelection.channelID }
        nonmutating set { heroSelection.setChannel(newValue) }
    }
    private var selectedRowID: LiveTVGuideRowID? {
        get { heroSelection.rowID }
        nonmutating set { heroSelection.setRow(newValue) }
    }
    private var focusedProgram: LiveTVPrototypeProgram? {
        get { heroSelection.program }
        nonmutating set { heroSelection.setProgram(newValue) }
    }
    @State private var isSearching = false
    #if os(iOS)
    @State private var searchRetainsToolbar = false
    #endif
    #if os(tvOS)
    @State private var searchScope: PrototypeSearchScope = .all
    /// The time the search guide covers, when the viewer chose one; otherwise the time the words say, or the standard window.
    @State private var searchWindowChoice: LiveTVSearchWindow?
    @State private var searchOpenedFromQuickMenu = false
    #endif
    @State private var searchFocusRequest = 0
    @State private var searchOrigin: PrototypeSearchBookmark?
    @State private var pendingSearchCategory: String?
    @State private var startsWithCategories: Bool
    @State private var topRequest = 0
    @State private var nowRequest = 0
    @State private var channelSequence = LiveTVChannelSequence(channels: [])
    @State private var channelSequenceTask: Task<Void, Never>?
    @State private var channelSequenceBuilder: (@Sendable () -> LiveTVChannelSequence)?
    @State private var channelSequenceRevision = 0
    @State private var controlsActive = false
    @State private var categorySidebarCollapsed = false
    @State private var categorySidebarRevealing = false
    @State private var toolbarControlsBottom: CGFloat?
    @State private var categoryFocusRequest = 0
    @State private var sidebarRestoresCategoryFocus = false
    @State private var sidebarLastFocusedControl: PrototypeBrowseSidebar.Control?
    @State private var guideHasFocus = false
    #if os(tvOS)
    /// Keep entry focus in the guide until a row takes focus or the first load finishes.
    @State private var heroAcceptsFocus = false
    #endif
    @State private var toolbarFocusRequest = 0
    @State private var loadedRequest: Int?
    @State private var interruptedRequest: Int?
    @State private var guideOffset: TimeInterval = 0
    @State private var timelineOffset: CGFloat = 0
    @State private var timeAnchor = LiveTVGuideClock.windowStart(for: Date())
    @State private var pendingTuneID: String?
    @State private var pendingServerConnection = false
    @State private var pendingIPTVConnection = false
    @State private var pendingIPTVPlaylist: LiveTVPlaylistSource?
    @State private var pendingIPTVMode: IPTVCredential.Mode = .playlist
    @Environment(\.managedProviderSetupRouter) private var providerSetupRouter
    @Environment(ProfilesModel.self) private var profiles: ProfilesModel?
    @State private var externalPlayback: PrototypeExternalPlayback?
    @State private var multiviewSelection: LiveTVMultiviewSelection?
    @State private var multiviewEditingInsets: EdgeInsets?
    @State private var multiviewFocusPresented = false
    @State private var multiviewNativeFocusedPaneID: UUID?
    #if os(tvOS)
    @State private var multiviewFocusMemory = VideoCardFocusMemory()
    #endif
    @State private var multiviewFocusRequest = 0
    @State private var multiviewBackRequest = 0
    @State private var multiviewRequestedFocusID: UUID?
    @State private var pendingMultiviewFavorite: LiveTVMultiviewFavorite?
    @State private var multiviewFavoriteIssue: LocalizedStringResource?
    @State private var managesLibraryChannels = false
    @State private var libraryGuideIssue: LibraryChannelError?
    @State private var libraryNavigationIssue: LibraryChannelError?
    @State private var pendingLibraryNavigation: LibraryChannelItem?
    @State private var portableIdentityHold: LiveTVPlaybackIdentityHold
    @State private var pendingPortableReload = false
    @State private var scanBinding: LiveTVScanCatalogBinding
    @State private var showsScanSources = false
    @State private var pendingScanOfferSourceID: String?
    /// What the glass browse screen presents above the guide (tvOS).
    /// Changes only through `glassTransition(_:)`.
    @State private var glassPresentation = LiveTVPrototypeGlassPresentation.none
    #if os(tvOS)
    /// The Smart Guides row focus returns to (the filter just edited, saved or the New row).
    @State private var filtersPageFocusID: String?
    /// The tray row that opened a page: Back from the page returns to the tray with focus on this row.
    @State private var quickMenuReturnFocusID: String?
    /// The Smart Guide list's search words (cleared each time the list closes).
    @State private var smartGuideQuery = ""
    @Namespace private var glassFocusScope
    @State private var glassReturnsFocusToHeading = false
    /// Where the Smart Guide button sits on screen (reported by the hero): the panel drops from it.
    @State private var smartGuideFrame: CGRect?
    /// The Info panel was opened from the menu row's Info button, so closing it returns focus there (I3), not to the guide.
    @State private var infoOpenedFromButton = false
    /// The filter list's row whose options are asking "Delete …?"; nil otherwise.
    @State private var filterOptionsConfirmsDelete = false
    @Environment(\.resetFocus) private var resetFocus
    #endif
    /// The later programme the Info panel headlines, when it was opened from the menu row's Info button while one was focused (I1).
    /// Nil: the panel headlines what the channel has on now.
    @State private var infoProgramID: String?
    /// The programme the "Turn On Reminders" sheet is for (Turn On sets its reminder).
    @State private var reminderSetupProgram: LiveTVPrototypeProgram?
    /// The app's transient status toast, for "Reminder set · …". Nil where no host provides one.
    @Environment(\.transientStatusPresenter) private var statusPresenter
    @State private var topRequestMovesFocus = true
    /// Screen frame of the guide cell the context menu was opened from.
    @State private var glassCellFrame = CGRect.zero
    /// Settings → Live TV → Filter channels by: Smart Guides (default) or the provider's groups in the filter list.
    @State private var channelFilterStyle = LiveTVChannelFilterStyle.favouriteFilters
    @State private var guideDensity = LiveTVGuideDensity.dense
    /// Settings → Live TV → Show channels as: the guide (default) or the channel list.
    @State private var preferredGuideDisplay = LiveTVGuideDisplay.guide
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    /// The preparation whose picture is on screen, as the player last reported it.
    @State private var framedPreparationID: UUID?
    /// The full-screen player has been shown since Watch; channel changes in it no longer wait on the guide.
    @State private var revealedExpandedPlayer = false
    #if os(tvOS)
    /// The menu row's focused stop (heading, Multiview, Favourite, Info, Watch); nil while focus is elsewhere.
    @FocusState private var menuRowFocus: LiveTVMenuRowItem?
    /// The menu-row button focused when the guide faded for inactivity; nil when a guide cell had focus.
    @State private var idleFadeMenuRowReturn: LiveTVMenuRowItem?
    /// Opening the guide lands on the filter heading (owner's design): set when the first guide focus is requested,
    /// honoured once the guide has placed itself on its starting row.
    @State private var initialFocusGoesToHeading = false
    @State private var horizontalPlateRequest: PrototypeGuidePlateRequest?
    @Environment(\.plozzPinnedSidebarInteraction) private var pinnedSidebarInteraction
    /// Fades the guide over a playing channel after a spell without remote input (`LiveTVGuideIdleFade`).
    @State private var guideIdle = LiveTVGuideIdleFadeController()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled
    @Environment(PlaybackSettingsModel.self) private var playbackSettings: PlaybackSettingsModel?
    #endif
    @Environment(\.plozzTopNavigationContentInsets) private var topNavigationInsets
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorContrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.liveTVGlassLayout) private var glassLayout
    #if os(tvOS)
    /// The guide row's height at the current text size, the same metric the row list scales its rows by.
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    #if os(tvOS)
    @Environment(\.retainedFullscreenWorkspace) private var workspace
    #endif
    private let isActive: Bool
    /// Reads the lineup while the destination is mounted but not yet shown.
    private let preloadsCatalog: Bool
    private let catalogStorageAvailable: Bool
    private let profileID: String
    private let allowsPlayback: Bool
    private let playbackUnavailableReason: LocalizedStringResource?
    private let restoreDestination: @MainActor () async -> Bool
    private let usesNativeFullscreen: Bool
    private let viewSettingsStore: (any LiveTVViewSettingsStoring)?
    private let sourceStore: (any LiveTVSourcesStoring)?
    private let enrollmentSuppression: LiveTVServerEnrollmentSuppressionStore
    private let libraryService: LibraryChannelService?
    private let libraryHistory: LibraryChannelHistorySettings?
    private let libraryIssue: LibraryChannelError?
    private let automaticChannels: LiveTVAutomaticChannelsState?
    private let reloadLibrary: (() -> Void)?
    private let prepareLibraryChannels: (@MainActor () async throws -> Void)?
    private let libraryIsAuthorized: @MainActor @Sendable () -> Bool
    private let didConfigurePlaylist: () -> Void
    private let serverProviderResolver: LiveTVServerProviderResolver
    private let authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)?
    private let serverChoices: [LiveTVServerChoice]
    private let serverAuthorizationID: String
    private let isProfileAuthorized: @MainActor @Sendable () -> Bool
    private let homeModel: HomeLiveTVModel?
    private let homeAuthorizationID: String?
    private let connectServer: (() -> Void)?
    private let onExpandedChange: (Bool) -> Void
    private let onOpenTitle: ((MediaItem) -> Void)?
    private let onShowSettings: (() -> Void)?
    private let player: (LiveTVPrototypePlayback) -> PlayerContent

    public init(
        isActive: Bool = true,
        preloadsCatalog: Bool = false,
        catalogStorageAvailable: Bool = true,
        usesNativeFullscreen: Bool = false,
        preferencesStore: (any LiveTVPreferencesStoring)? = nil,
        viewSettingsStore: (any LiveTVViewSettingsStoring)? = nil,
        sourceStore: (any LiveTVSourcesStoring)? = nil,
        serverProviderResolver: LiveTVServerProviderResolver? = nil,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? = nil,
        isProfileAuthorized: @escaping @MainActor @Sendable () -> Bool = { true },
        serverChoices: [LiveTVServerChoice] = [],
        serverAuthorizationID: String = "",
        connectServer: (() -> Void)? = nil,
        didConfigurePlaylist: @escaping () -> Void = {},
        onExpandedChange: @escaping (Bool) -> Void = { _ in },
        allowsPlayback: Bool = true,
        playbackUnavailableReason: LocalizedStringResource? = nil,
        restoreDestination: @escaping @MainActor () async -> Bool = { false },
        catalogCache: LiveTVIndexedCache? = nil,
        lastSeenStore: (any LiveTVLastSeenStoring)? = nil,
        sourceLoader: (any LiveTVSourceLoading)? = nil,
        importModel: LiveTVPrototypeImportModel? = nil,
        profileID: String = ProfileStore.defaultProfileID,
        preferencesNamespace: String?,
        allowsManagingChannels: Bool = true,
        libraryService: LibraryChannelService? = nil,
        libraryHistory: LibraryChannelHistorySettings? = nil,
        libraryIssue: LibraryChannelError? = nil,
        automaticChannels: LiveTVAutomaticChannelsState? = nil,
        reloadLibrary: (() -> Void)? = nil,
        prepareLibraryChannels: (@MainActor () async throws -> Void)? = nil,
        libraryIsAuthorized: @escaping @MainActor @Sendable () -> Bool = { true },
        sourceApprovalContext: @escaping @MainActor @Sendable () -> LiveTVSourceApprovalContext? = { nil },
        homeModel: HomeLiveTVModel? = nil,
        homeAuthorizationID: String? = nil,
        onOpenTitle: ((MediaItem) -> Void)? = nil,
        onShowSettings: (() -> Void)? = nil,
        @ViewBuilder player: @escaping (LiveTVPrototypePlayback) -> PlayerContent
    ) {
        self.isActive = isActive
        self.preloadsCatalog = preloadsCatalog
        self.catalogStorageAvailable = catalogStorageAvailable
        self.profileID = profileID
        _portableIdentityHold = State(initialValue: LiveTVPlaybackIdentityHold(profileID: profileID))
        self.allowsPlayback = allowsPlayback
        self.playbackUnavailableReason = playbackUnavailableReason
        self.restoreDestination = restoreDestination
        self.usesNativeFullscreen = usesNativeFullscreen
        self.viewSettingsStore = viewSettingsStore
        let initialViewSettings = viewSettingsStore?.load()
        let startsWithCategories = initialViewSettings?.startsWithCategories ?? LiveTVViewSettings().startsWithCategories
        _startsWithCategories = State(initialValue: startsWithCategories)
        self.sourceStore = sourceStore
        self.enrollmentSuppression = LiveTVServerEnrollmentSuppressionStore(
            profileID: profileID, namespace: preferencesNamespace
        )
        self.libraryService = libraryService
        self.libraryHistory = libraryHistory
        self.libraryIssue = libraryIssue
        self.automaticChannels = automaticChannels
        self.reloadLibrary = reloadLibrary
        self.prepareLibraryChannels = prepareLibraryChannels
        self.libraryIsAuthorized = libraryIsAuthorized
        let sourceAuthority = LiveTVPlaybackSourceAuthority(
            profileID: profileID,
            approvals: LiveTVSourceApprovalStore(profileID: profileID, namespace: preferencesNamespace),
            sourceStore: sourceStore, context: sourceApprovalContext
        )
        _sourceAuthority = State(initialValue: sourceAuthority)
        let resolver: LiveTVServerProviderResolver = serverProviderResolver ?? { _ in nil }
        self.serverProviderResolver = resolver
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        let resolverContext = LiveTVPlaybackResolverContext(
            serverProviderResolver: resolver, authenticatedHTTPResolver: authenticatedHTTPResolver
        )
        _playbackResolvers = State(initialValue: resolverContext)
        let currentResolver: LiveTVServerProviderResolver = { resolverContext.provider(for: $0) }
        self.isProfileAuthorized = isProfileAuthorized
        self.homeModel = homeModel
        self.homeAuthorizationID = homeAuthorizationID
        self.serverChoices = serverChoices
        self.serverAuthorizationID = serverAuthorizationID
        self.connectServer = connectServer
        self.didConfigurePlaylist = didConfigurePlaylist
        let sources = sourceStore.map {
            LiveTVSourceManagementModel(store: $0, canMutate: { false })
        }
        _sources = State(initialValue: sources)
        let imports = importModel ?? LiveTVPrototypeImportModel(
            configuration: .empty, loader: sourceLoader ?? LiveTVSourceLoader(),
            serverProviderResolver: currentResolver, cache: catalogCache, lastSeen: lastSeenStore
        )
        _imports = State(initialValue: imports)
        _guideMount = StateObject(wrappedValue: PrototypeGuideMount(
            imports: imports, loadsCatalog: (isActive || preloadsCatalog) && isProfileAuthorized()
        ))
        let lineup = LiveTVLineupState(store: preferencesStore == nil ? nil : LiveTVLineupStore(namespace: preferencesNamespace))
        _lineup = State(initialValue: lineup)
        self.allowsManagingChannels = allowsManagingChannels
        // Only a profile with stored preferences has a lineup; fixtures and previews load every channel.
        if preferencesStore != nil { imports.lineupState = lineup }
        self.onExpandedChange = onExpandedChange
        self.onOpenTitle = onOpenTitle
        self.onShowSettings = onShowSettings
        self.player = player
        #if DEBUG
        let isLargeCatalog = ProcessInfo.processInfo.arguments.contains("--live-tv-5000")
        #else
        let isLargeCatalog = false
        #endif
        let model = LiveTVPrototypeModel(
            now: Date(), scenario: .noGuide,
            isLargeCatalog: isLargeCatalog,
            channels: [], preferencesStore: preferencesStore,
            logoService: LiveTVChannelLogoService.shared,
            favoriteFilterStore: preferencesStore == nil ? nil : LiveTVFavoriteFilterStore(namespace: preferencesNamespace)
        )
        _model = State(initialValue: model)
        if let initialViewSettings {
            model.deduplicateChannels = initialViewSettings.deduplicateChannels
            model.providerPriority = initialViewSettings.providerPriority
        }
        if startsWithCategories { model.category = nil }
        let scanBinding = LiveTVScanCatalogBinding(
            profileID: profileID, model: model,
            coordinator: LiveTVChannelScanCoordinator(store: LiveTVChannelHealthStore(
                namespace: profileID
            )),
            authorization: sourceAuthority.authorization,
            serverProviderResolver: currentResolver,
            serverChannelReferences: { [weak imports] in imports?.serverChannelReferences ?? [:] }
        )
        _scanBinding = State(initialValue: scanBinding)
        #if os(tvOS)
        _needsPreviewChoice = State(initialValue: initialViewSettings?.hasChosenAutoPreview == false)
        let preview = LiveTVPreviewController(model: model, followsFocus: false)
        #else
        let preview = LiveTVPreviewController(model: model, followsFocus: false)
        #endif
        _preview = State(initialValue: preview)
        let libraryResolver: @MainActor @Sendable (
            LiveTVPrototypeChannel
        ) throws -> LiveTVLibraryChannelReference? = { [weak libraryService] channel in
            guard let libraryService, channel.source == .plozz, libraryIsAuthorized(),
                  let definition = libraryService.definitions.first(where: {
                      $0.catalogID == channel.id && $0.isEnabled
                  }) else { return nil }
            let context = try libraryService.playbackCandidate(catalogID: channel.id)
            guard let schedule = context.eligibleSchedule() else {
                throw LibraryChannelError.snapshotUnavailable
            }
            let slot = try schedule.slot(at: Date())
            guard libraryService.isAuthorized(slot.item), context.channelID == definition.id,
                  let authorizationID = context.eligibilityID else {
                throw LiveTVPlaybackPreparationError.authorizationChanged
            }
            return LiveTVLibraryChannelReference(channelID: context.channelID, authorizationID: authorizationID)
        }
        let preparation = LiveTVPlaybackPreparation(
            serverProviderResolver: currentResolver, authenticatedHTTPResolver: resolverContext,
            libraryChannelResolver: libraryResolver
        )
        let authorizes: @MainActor @Sendable (
            LiveTVPrototypeChannel, LiveTVServerChannelReference?
        ) -> Bool = { channel, reference in
            isProfileAuthorized() && (sources?.hasLoaded ?? true)
                && (channel.source != .plozz || libraryIsAuthorized())
                && sourceAuthority.allows(channel, configuration: sources?.configuration ?? imports.configuration)
                && LiveTVPlaybackCatalogAuthorization.allows(
                    channel, reference: reference, model: model, imports: imports,
                    configuration: sources?.configuration ?? imports.configuration,
                    libraryService: libraryService
                )
        }
        _playback = State(initialValue: LiveTVPlaybackCoordinator(
            model: model, preview: preview,
            preparation: preparation,
            reference: { imports.serverChannelReferences[$0] },
            isAuthorized: authorizes,
            isGuideOnly: { channelID in
                guard let reference = imports.serverChannelReferences[channelID] else { return false }
                return imports.serverSourceSummaries[reference.sourceID]?.availability?.status == .unsupportedPlaybackMode
            }
        ))
        _multiview = State(initialValue: LiveTVMultiviewCoordinator(
            primary: preparation,
            makePreparation: {
                LiveTVPlaybackPreparation(
                    serverProviderResolver: currentResolver,
                    authenticatedHTTPResolver: resolverContext,
                    libraryChannelResolver: libraryResolver
                )
            },
            reference: { imports.serverChannelReferences[$0] },
            authorizes: authorizes,
            recordWatched: { _ = model.recordWatched($0) }
        ))
    }

    public var body: some View {
        lifecycleContent
    }

    /// The tablet's guide sheet stands in from the screen's sides like tvOS's (`PrototypePreviewLayout.guideLeadingInset`).
    private static var insetsGuideSheet: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    private var playerAndGuideSurface: some View {
        GeometryReader { geometry in
            let layout = PrototypePreviewLayout(
                size: geometry.size, safeAreaInsets: geometry.safeAreaInsets,
                navigationInset: isMultiviewWorkspace ? 0 : navigationInset,
                nativeNavigation: usesNativeFullscreen && !isMultiviewWorkspace,
                topNavigationInsets: isMultiviewWorkspace ? EdgeInsets() : topNavigationInsets,
                largeText: typeSize.isAccessibilitySize,
                isSearching: isSearching, hidesSidebar: Self.hidesCategorySidebar || categorySidebarCollapsed,
                insetsGuide: Self.insetsGuideSheet,
                showsVideoPreview: playback.preparation.current != nil || playback.pendingWatchChannelID != nil,
                toolbarControlsBottom: toolbarControlsBottom.map { $0 - geometry.frame(in: .global).minY },
                heroShowsDetails: !showsChannelList,
                glass: guideGlassLayout
            )
            let expanded = multiviewSelection == nil && (presentsExpandedPlayer || multiview.isEnabled)
            #if os(iOS)
            let playerTransition: Animation? = reduceMotion ? nil : .smooth(duration: 0.35)
            #else
            let playerTransition: Animation? = reduceMotion ? nil
                : (isMultiviewWorkspace ? MultiviewMotion.animation : .easeInOut(duration: 0.32))
            #endif
            ZStack(alignment: .topLeading) {
                #if !os(tvOS)
                AppBackground(palette: palette)
                #endif

                // Stable pane IDs retain renderers through single/multiple layouts and promotion.
                ForEach(multiview.panes) { pane in
                    if let prepared = pane.preparation.current ?? pane.preparation.retainedForReplacement {
                        let slotFrame = usesMultiviewLayout
                            ? LiveTVMultiviewGeometry.frame(
                                for: pane.id, panes: multiview.panes.map(\.id),
                                primary: multiview.primaryPaneID, layout: multiview.layout,
                                corner: multiview.corner, insetSize: multiview.insetSize,
                                expanded: multiview.expandedPaneID, size: layout.bounds.size,
                                isEditing: multiview.isEditingLayout,
                                aspectRatio: pane.videoAspectRatio.map { CGFloat($0) },
                                editingInsets: multiviewEditingInsets,
                                aspectRatios: LiveTVMultiviewGeometry.aspectRatios(in: multiview.panes)
                            )
                            .offsetBy(dx: layout.bounds.minX, dy: layout.bounds.minY)
                            : (expanded ? layout.bounds : layout.videoFrame)
                        #if os(tvOS)
                        let roundsPicture = usesMultiviewLayout && multiview.expandedPaneID == nil
                        let videoFrame = roundsPicture
                            ? LiveTVMultiviewGeometry.contentFrame(
                                in: slotFrame, aspectRatio: pane.videoAspectRatio.map { CGFloat($0) })
                            : slotFrame
                        let cornerRadius: CGFloat = roundsPicture ? LiveTVMultiviewGeometry.videoCornerRadius : 0
                        let focus = videoCardFocus(for: pane, frame: videoFrame)
                        let containerFrame = LiveTVMultiviewGeometry.focusContainerFrame(
                            for: videoFrame, horizontalInset: focus?.horizontalInset ?? 0, layout: multiview.layout)
                        #else
                        let videoFrame = slotFrame
                        let cornerRadius: CGFloat = showingMultiview && multiview.isEditingLayout ? 10 : 0
                        #endif
                        let reflectionHeight = !expanded && !usesMultiviewLayout && !reduceTransparency
                            ? layout.videoReflectionHeight : 0
                        let topReflectionHeight = reflectionHeight > 0 ? layout.videoTopReflectionHeight : 0
                        let leadingReflectionWidth = reflectionHeight > 0 ? layout.videoLeadingReflectionWidth : 0
                        let trailingReflectionWidth = reflectionHeight > 0 ? layout.videoTrailingReflectionWidth : 0
                        player(playbackInput(for: pane, prepared: prepared, reflectionHeight: reflectionHeight,
                                             topReflectionHeight: topReflectionHeight,
                                             leadingReflectionWidth: leadingReflectionWidth,
                                             trailingReflectionWidth: trailingReflectionWidth,
                                             isPreviewVisible: !expanded && layout.heroHeight > 0))
                    #if os(tvOS)
                    .environment(\.liveTVShowsActivityInHeader, !expanded && !multiview.isEnabled && !isSearching)
                    #endif
                    .environment(\.playbackReflectionColorScheme, palette.isLight ? .light : .dark)
                    .environment(\.themePalette, ThemePalette.dark)
                    .environment(\.colorScheme, .dark)
                    #if os(iOS)
                    .frame(width: videoFrame.width, height: videoFrame.height)
                    // Behind the guide the picture covers the screen under live glass: a loading shimmer there redraws a
                    // screen-sized offscreen layer and the glass over it every frame. The hero's Watch button says it is starting.
                    .environment(\.plozzShimmerEnabled, expanded || usesMultiviewLayout)
                    #endif
                    // The tvOS card clips its picture, leaving the native focus shadow unbounded.
                    #if !os(tvOS)
                    .clipShape(PrototypeVideoClip(
                        reflectionHeight: reflectionHeight,
                        topReflectionHeight: topReflectionHeight,
                        leftReflectionWidth: layoutDirection == .rightToLeft ? trailingReflectionWidth : leadingReflectionWidth,
                        rightReflectionWidth: layoutDirection == .rightToLeft ? leadingReflectionWidth : trailingReflectionWidth,
                        cornerRadius: cornerRadius))
                    #endif
                    .overlay {
                        #if os(iOS)
                        // The picture fills the screen behind the bar, the hero and the guide's glass: darken it where they sit.
                        PrototypeMobilePlayingScrim()
                            .opacity(expanded || usesMultiviewLayout ? 0 : 1)
                            .animation(playerTransition, value: expanded)
                        #endif
                        #if os(tvOS)
                        LinearGradient(
                            stops: [
                                .init(color: palette.backgroundBase, location: 0),
                                .init(color: .clear, location: 0.28),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .opacity(expanded || hidesGuideForPopup || usesMultiviewLayout || layout.compact
                            || usesGuideSheet ? 0 : 1)
                        .modifier(LiveTVGuideIdleFadeOpacity(isFaded: guideIdle.isFaded, reduceMotion: reduceMotion))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        #endif
                    }
                    #if os(tvOS)
                    .modifier(PrototypeVideoPlacement(frame:
                        !usesMultiviewLayout && layoutDirection == .rightToLeft
                            ? CGRect(x: geometry.size.width - videoFrame.maxX, y: videoFrame.minY,
                                     width: videoFrame.width, height: videoFrame.height)
                            : containerFrame, focus: focus))
                    .animation(nil, value: usesMultiviewLayout)
                    .animation(nil, value: multiviewFocusPresented)
                    .animation(multiview.isEditingLayout ? nil : playerTransition, value: multiview.isEditingLayout)
                    #else
                    .position(
                        x: !showingMultiview && layoutDirection == .rightToLeft
                            ? geometry.size.width - videoFrame.midX : videoFrame.midX,
                        y: videoFrame.midY
                    )
                    .animation(playerTransition, value: videoFrame)
                    #endif
                    #if os(iOS)
                    .zIndex(showingMultiview
                        ? (pane.id != multiview.primaryPaneID ? 1 : 0) : (expanded ? 1 : 0))
                    #else
                    // The full-screen HUD's transparent middle otherwise occludes native card focus.
                    // Setup reserves control space; expanded pictures stay below their controls.
                    // A standalone fullscreen player must sit above the guide for native focus.
                    .zIndex(showingMultiview && multiview.expandedPaneID == nil && pane.preparation.failure == nil
                        ? (pane.id != multiview.primaryPaneID ? 4 : 3) : (expanded && !multiview.isEnabled ? 1 : 0))
                    #endif
                    .opacity(multiviewSelection != nil && !usesMultiviewLayout
                        ? (pane.id == multiview.audiblePaneID ? 1 : 0)
                        : (multiview.expandedPaneID == nil || multiview.expandedPaneID == pane.id ? 1 : 0))
                    #if os(tvOS)
                    .disabled(multiview.isEnabled && !showingMultiview)
                    .allowsHitTesting(!multiview.isEnabled || (showingMultiview
                        && (multiview.expandedPaneID == nil || multiview.expandedPaneID == pane.id)))
                    .accessibilityHidden(multiview.isEnabled && (!showingMultiview
                        || (multiview.expandedPaneID != nil && multiview.expandedPaneID != pane.id)))
                    #else
                    .allowsHitTesting(!multiview.isEnabled)
                    .accessibilityHidden(multiview.isEnabled)
                    #endif
                    #if os(iOS)
                    .opacity(expanded || layout.heroHeight > 0 ? 1 : 0)
                    .allowsHitTesting(expanded || layout.heroHeight > 0)
                    .accessibilityHidden(!expanded && layout.heroHeight == 0)
                    #endif
                    #if os(tvOS)
                    .modifier(LiveTVMultiviewVideoEntrance(enabled: isMultiviewWorkspace, reduceMotion: reduceMotion))
                    .transition(reduceMotion ? .identity : .opacity)
                    .animation(playerTransition, value: multiview.expandedPaneID)
                    .animation(playerTransition, value: cornerRadius)
                    .animation(playerTransition, value: videoFrame)
                    .animation(playerTransition, value: preview.isExpanded)
                    #endif
                    }
                }
                #if os(tvOS)
                .animation(playerTransition, value: multiview.panes.map(\.id))
                .animation(playerTransition, value: multiview.panes.map { ($0.preparation.current ?? $0.preparation.retainedForReplacement) != nil })
                #endif

                #if os(tvOS)
                // Neither scrim is visible before the first video frame. In particular,
                // don't mount a second masked app background on an idle guide open.
                if hasPictureFrame {
                    Group {
                        if isSearching {
                            // Search's field, keyboard and results run the screen's width over the picture, past the guide's
                            // sheet: they sit on one pane of the panels' glass instead.
                            PrototypePanelGlass(shape: Rectangle(), showsRim: false)
                        } else if usesGuideSheet {
                            PrototypePlayingScrim()
                        } else {
                            PrototypePreviewScrim(layout: layout, reduceTransparency: reduceTransparency)
                        }
                    }
                    .frame(width: layout.bounds.width, height: layout.bounds.height)
                    .position(
                        x: layoutDirection == .rightToLeft
                            ? geometry.size.width - layout.bounds.midX : layout.bounds.midX,
                        y: layout.bounds.midY
                    )
                    .opacity(expanded || hidesGuideForPopup || model.channels.isEmpty ? 0 : 1)
                    .animation(isMultiviewWorkspace && expanded ? nil : playerTransition, value: expanded)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isSearching)
                    .modifier(LiveTVGuideIdleFadeOpacity(isFaded: guideIdle.isFaded, reduceMotion: reduceMotion))
                }
                #endif

                guideContent(layout, canvasWidth: geometry.size.width)
                .environment(\.prototypeGuideAnimationsPaused, expanded || hidesGuideForPopup || guideIdleFaded || !isActive)
                #if os(tvOS)
                .focusSection()
                .focusScope(glassFocusScope)
                .disabled(glassPresentation.trapsFocus)
                .onExitCommand(perform: guideBackAction.handledByGuide ? { performGuideBack(guideBackAction) } : nil)
                #else
                .environment(\.prototypeScrollTopBoundary, geometry.frame(in: .global).minY + layout.bounds.minY)
                #endif
                .frame(width: geometry.size.width, height: geometry.size.height)
                #if os(tvOS)
                // Over a playing picture the times and rows sit on glass, placed from the same layout as without one.
                .backgroundPreferenceValue(PrototypeGuideListBoundsKey.self, alignment: .topLeading) { list in
                    if showsGuideFrost, hasGuideSheetContent, !isSearching {
                        GeometryReader { proxy in
                            PrototypeGuideBacking(
                                glass: layout.glass, canvas: layout.bounds.size, origin: layout.bounds.origin,
                                rowsBottom: list.map { proxy[$0].maxY - layout.bounds.minY }, isGlass: usesGuideSheet || showsIdleBackdrop)
                        }
                        .opacity(expanded || hidesGuideForPopup ? 0 : 1)
                        .animation(isMultiviewWorkspace && expanded ? nil : playerTransition, value: expanded)
                    }
                }
                #endif
                #if os(iOS)
                // The picture fills the screen behind the hero and the guide's glass (as on tvOS): the guide takes every touch
                // over it, and Watch opens the picture.
                .contentShape(Rectangle())
                #endif
                .opacity(expanded || hidesGuideForPopup ? 0 : 1)
                #if os(tvOS)
                // Faded for inactivity the guide stays mounted and focused, so the waking press finds it as it was left.
                .modifier(LiveTVGuideIdleFadeOpacity(isFaded: guideIdle.isFaded, reduceMotion: reduceMotion))
                #endif
                #if os(iOS)
                .offset(y: expanded && !reduceMotion ? 24 : 0)
                #else
                .offset(y: expanded && !reduceMotion ? geometry.size.height * 0.55 : 0)
                #endif
                #if !os(tvOS)
                .disabled(expanded || !isActive || showsPreviewIntroduction)
                #endif
                .allowsHitTesting(!expanded && isActive && !showsPreviewIntroduction)
                .accessibilityHidden(expanded || hidesGuideForPopup || !isActive || showsPreviewIntroduction)
                .animation(isMultiviewWorkspace && expanded ? nil : playerTransition, value: expanded)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isSearching)
                #if os(tvOS)
                glassPresentationLayer(canvas: geometry.size)
                    .zIndex(1)
                #endif
                if showingMultiview {
                    LiveTVMultiviewOverlay(
                        coordinator: multiview,
                        safeAreaInsets: geometry.safeAreaInsets,
                        editingInsets: multiviewEditingInsets,
                        onEditingInsetsChange: { multiviewEditingInsets = $0 },
                        onFocusPresentationChange: { multiviewFocusPresented = $0 },
                        nativeFocusedPaneID: multiviewNativeFocusedPaneID,
                        onRestoreVideoFocus: {
                            multiviewRequestedFocusID = multiview.audiblePaneID
                            multiviewFocusRequest &+= 1
                        },
                        onRequestVideoFocus: {
                            multiviewRequestedFocusID = $0
                            multiviewFocusRequest &+= 1
                        },
                        backRequest: multiviewBackRequest,
                        exit: { leaveMultiview() },
                        returnToGuide: { leaveMultiview(); leavePlaybackForGuide() },
                        addChannel: { beginMultiviewSelection(.add) },
                        replaceChannel: { beginMultiviewSelection(.replace($0)) },
                        isFavorite: model.favoriteMultiviews.contains(where: multiview.matches),
                        toggleFavorite: toggleMultiviewFavorite
                    )
                    .frame(width: layout.bounds.width, height: layout.bounds.height)
                    .position(x: layout.bounds.midX, y: layout.bounds.midY)
                    .zIndex(2)
                }
            }
            #if os(tvOS)
            .background {
                if showsIdleBackdrop {
                    IdleGuideBackdrop()
                        .frame(width: layout.bounds.width, height: layout.bounds.height)
                        .position(x: layoutDirection == .rightToLeft
                            ? geometry.size.width - layout.bounds.midX : layout.bounds.midX,
                                  y: layout.bounds.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }
            }
            .settingsPageBackground()
            .environment(\.videoCardFocusMemory, multiviewFocusMemory)
            #elseif os(iOS)
            .background(PrototypeToolbarBottomReader {
                if !expanded, $0 > 0 { toolbarControlsBottom = $0 }
            })
            .toolbar {
                PrototypeTouchBrowseToolbar(
                    model: model, configuration: browseConfiguration,
                    isSearching: isSearching || searchRetainsToolbar,
                    hasSidebar: layout.sidebarWidth > 0,
                    isDisabled: blocksBrowseControls || !isActive || expanded,
                    selectSource: selectBrowseSource,
                    addSource: { sheet = .addSource },
                    search: openSearch,
                    sources: { sheet = .sources },
                    multiviews: multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil,
                    cancelSelection: multiviewSelection == nil ? nil : finishMultiviewSelection,
                    settings: onShowSettings
                )
            }
            .navigationTitle(Text(verbatim: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(expanded ? .hidden : .visible, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .modifier(PrototypeToolbarSearch(
                query: $model.query,
                isPresented: Binding(
                    get: { isSearching },
                    set: { presented in
                        guard presented != isSearching else { return }
                        if presented {
                            guard !blocksBrowseControls, isActive, !expanded else { return }
                            openSearch()
                        } else {
                            closeSearch()
                        }
                    }
                ),
                focusRequest: searchFocusRequest, submit: enterGuide,
                focusChanged: { if $0 { controlsActive = true } },
                dismissed: { searchRetainsToolbar = false }
            ))
            #endif
        }
        .environment(\.themePalette, palette)
        .tint(palette.accent)
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .overlay(alignment: .bottomLeading) {
            if isActive, !allowsPlayback, !model.channels.isEmpty, let playbackUnavailableReason {
                Label {
                    Text(playbackUnavailableReason)
                } icon: {
                    Image(systemName: "wifi.slash")
                }
                .font(.callout)
                .padding()
                .background(palette.backgroundBase, in: RoundedRectangle(cornerRadius: 12))
                .padding()
                .allowsHitTesting(false)
            }
        }
        #if os(tvOS)
        .onPlayPauseCommand { performPlayPause() }
        .background { LiveTVGuideRemoteInput(isEnabled: isActive, input: guideIdle.input) }
        .onChange(of: guideIdleFadeAllowed, initial: true) { _, allowed in
            #if DEBUG
            HandoffDiagnostics.emit(
                "LIVE_TV event=guideIdleFade allowed=\(allowed) faded=\(guideIdle.isFaded) blockers=\(guideIdleFadeBlockers)"
                    + " guideFocus=\(guideHasFocus) menuRow=\(menuRowFocus.map { String(describing: $0) } ?? "nil")"
                    + " focused=\(Self.debugFocusedItem)")
            #endif
            guideIdle.update(canFade: allowed)
        }
        .onChange(of: guideIdle.isFaded) { _, faded in
            if faded {
                idleFadeMenuRowReturn = menuRowFocus
            } else {
                restoreGuideFocusAfterIdleFade()
            }
        }
        #endif
    }

    private func videoCardFocus(for pane: LiveTVMultiviewPane, frame: CGRect) -> VideoCardFocus? {
        #if os(tvOS)
        guard usesMultiviewLayout,
              multiview.expandedPaneID == nil || multiview.expandedPaneID == pane.id else { return nil }
        let presentsEffect = showingMultiview && (multiview.isEditingLayout || multiviewFocusPresented)
            && multiview.expandedPaneID == nil
        return VideoCardFocus(
            identifier: "live-multiview-pane-\(pane.id.uuidString)",
            title: pane.channel?.name ?? "", audible: pane.id == multiview.audiblePaneID,
            presentsEffect: presentsEffect,
            cornerRadius: multiview.expandedPaneID == nil ? LiveTVMultiviewGeometry.videoCornerRadius : 0,
            horizontalInset: presentsEffect ? LiveTVMultiviewGeometry.focusInset(for: frame.width) : 0,
            request: multiviewFocusRequest,
            prefersFocus: showingMultiview && pane.id == (multiviewRequestedFocusID ?? multiview.audiblePaneID),
            focused: { focused in
                if focused { multiviewNativeFocusedPaneID = pane.id }
                else if multiviewNativeFocusedPaneID == pane.id { multiviewNativeFocusedPaneID = nil }
            },
            activate: {
                multiview.selectAudio(pane.id)
                multiview.promote(pane.id)
            },
            promote: { multiview.promote(pane.id) },
            replace: { beginMultiviewSelection(.replace(pane.id)) },
            remove: multiview.panes.count > 1 ? { multiview.remove(pane.id) } : nil,
            back: {
                if multiviewSelection != nil { finishMultiviewSelection() }
                else { multiviewBackRequest &+= 1 }
            },
            caption: AnyView(LiveTVMultiviewFocusCaption(
                channel: pane.channel,
                isFocused: presentsEffect && multiviewNativeFocusedPaneID == pane.id)))
        #else
        nil
        #endif
    }

    private func playbackInput(
        for pane: LiveTVMultiviewPane, prepared: LiveTVPreparedStream, reflectionHeight: CGFloat = 0,
        topReflectionHeight: CGFloat = 0, leadingReflectionWidth: CGFloat = 0,
        trailingReflectionWidth: CGFloat = 0, isPreviewVisible: Bool = false
    ) -> LiveTVPrototypePlayback {
        let presentationID = playback.presentationID
        return LiveTVPrototypePlayback(
            paneID: pane.id,
            channel: prepared.channel, input: prepared.input,
            authenticatedHTTPResolver: playbackResolvers,
            previousChannel: { changeChannel(by: -1) },
            nextChannel: { changeChannel(by: 1) },
            isFavorite: model.favoriteIDs.contains(prepared.channel.id),
            canToggleFavorite: model.preferencesIssue != .loadFailed,
            onToggleFavorite: { model.toggleFavoriteWithFeedback(prepared.channel.id) },
            isExpanded: presentsExpandedPlayer && !multiview.isEnabled,
            isPreviewVisible: isPreviewVisible && !multiview.isEnabled,
            expandPreview: {
                guard activity.acceptsInteraction, !multiview.isEnabled else { return }
                playback.expandPreview(presentationID: presentationID, preparedID: prepared.id)
            },
            previewReflectionHeight: reflectionHeight,
            previewTopReflectionHeight: topReflectionHeight,
            previewLeadingReflectionWidth: leadingReflectionWidth,
            previewTrailingReflectionWidth: trailingReflectionWidth,
            returnToGuide: {
                guard playback.ownsPlayerPresentation(presentationID) else { return }
                leavePlaybackForGuide()
            },
            playPauseRequest: pane.playPauseRequest,
            playbackStarted: {
                if multiview.isEnabled {
                    multiview.confirmWatching(pane.id, preparedID: prepared.id)
                } else {
                    playback.confirmWatching(prepared.id)
                }
            },
            reportingID: prepared.id,
            playbackUpdate: { multiview.report($0, paneID: pane.id, preparedID: prepared.id) },
            playbackFailed: { report in
                if multiview.isEnabled {
                    multiview.playbackFailed(pane.id, preparedID: prepared.id, report: report)
                } else {
                    playback.playbackFailed(prepared.id, report: report)
                }
            },
            videoAspectRatioChanged: {
                multiview.updateVideoAspectRatio($0, paneID: pane.id, preparedID: prepared.id)
            },
            presentedFrameChanged: { shown in
                if shown {
                    framedPreparationID = prepared.id
                } else if framedPreparationID == prepared.id {
                    framedPreparationID = nil
                }
            },
            isMultiview: multiview.isEnabled,
            isAudible: pane.id == multiview.audiblePaneID,
            openMultiview: {
                guard !hasAuthorizedExternalPlayback, activity.acceptsInteraction,
                      multiview.begin() else { return false }
                beginMultiviewSelection(.add)
                updatePlaybackAvailability()
                return true
            },
            canOpenMultiview: !multiview.isEnabled && !hasAuthorizedExternalPlayback,
            isPlaybackActive: activity.isPlaybackActive,
            isAuthorized: !sourceApplicationFailed
                && authorizesPlayback(prepared),
            countsAsWatching: countsAsWatching(paneID: pane.id),
            externalContinuationChanged: {
                updateExternalPlayback($0, paneID: pane.id, preparedID: prepared.id)
            },
            restorePlayer: { await restorePlayer(paneID: pane.id, preparedID: prepared.id) },
            stopPlayback: { stopPlayer(paneID: pane.id, preparedID: prepared.id) },
            openLibraryItem: onOpenTitle == nil ? nil : openLibraryItem,
            program: model.currentProgram(for: prepared.channel.id)?.playerInfo,
            earlierPrograms: model.earlierPrograms(for: prepared.channel.id).map(\.playerInfo),
            onNow: { onNowItems(around: prepared.channel.id) },
            tuneChannel: { tune($0) },
            guideOverlay: { embedding in
                AnyView(LiveTVPlayerGuideOverlay(
                    model: model, imports: imports, playingChannelID: prepared.channel.id,
                    libraryCatalog: libraryCatalogRevision, loadLibraryGuide: publishLibraryGuide,
                    embedding: embedding, tune: { tune($0) }
                ))
            }
        )
    }

    /// The order the viewer tuned from, falling back to the guide's own.
    private var tuningLineup: [LiveTVPrototypeChannel] {
        let visible = model.visibleChannels
        let visibleIDs = Set(visible.map(\.id))
        let sequence = channelSequenceBuilder?() ?? channelSequence
        let sequenced = sequence.channelIDs.filter(visibleIDs.contains).compactMap { model.channel(id: $0) }
        return sequenced.isEmpty ? visible : sequenced
    }

    /// The channels after `channelID` in the order the viewer tuned from, with
    /// what each is airing. The playing channel leads the row.
    private func onNowItems(around channelID: String) -> [LiveChannelOnNowItem] {
        let lineup = tuningLineup
        let ordered: [LiveTVPrototypeChannel]
        if let index = lineup.firstIndex(where: { $0.id == channelID }) {
            ordered = Array(lineup[index...] + lineup[..<index])
        } else {
            ordered = (model.channel(id: channelID).map { [$0] } ?? []) + lineup
        }
        return ordered.prefix(Self.onNowLimit).map { channel in
            channel.playerItem(
                program: model.currentProgram(for: channel.id)?.playerInfo,
                resolvedLogoURL: model.effectiveLogoURL(for: channel)
            )
        }
    }

    private static var onNowLimit: Int { 20 }

    private func stopPlayer(paneID: UUID, preparedID: UUID) {
        guard let pane = multiview.panes.first(where: { $0.id == paneID }),
              pane.preparation.current?.id == preparedID else { return }
        if externalPlayback == PrototypeExternalPlayback(paneID: paneID, preparedID: preparedID) {
            externalPlayback = nil
        }
        if multiview.isEnabled, multiview.panes.count > 1 {
            multiview.remove(paneID)
            finishSinglePictureMultiview()
        } else {
            playback.stop()
            multiview.stop()
        }
        updatePlaybackAvailability()
    }

    private func openLibraryItem(_ item: LibraryChannelItem) {
        guard let onOpenTitle else { return }
        guard isActive, isProfileAuthorized(), libraryIsAuthorized(),
              libraryService?.isAuthorized(item) == true else {
            libraryNavigationIssue = .authorizationChanged
            return
        }
        relinquishPlayback()
        onOpenTitle(item.navigationSubject)
    }

    private func relinquishPlayback() {
        pendingTuneID = nil
        externalPlayback = nil
        multiviewSelection = nil
        preview.stop()
        multiview.stop()
        playback.stop()
        onExpandedChange(false)
    }

    private func countsAsWatching(paneID: UUID) -> Bool {
        let isExternal = hasAuthorizedExternalPlayback && externalPlayback?.paneID == paneID
        let visible = sheet == nil && multiviewSelection == nil && (multiview.isEnabled
            ? multiview.expandedPaneID == nil || multiview.expandedPaneID == paneID
            : preview.isExpanded || !isSearching)
        return activity.countsAsWatching(
            isUserRequested: isExternal || multiview.isEnabled || preview.isExpanded || preview.isHoldingWatchedChannel,
            isPictureVisible: visible, isExternallyPresented: isExternal
        )
    }

    private func leaveMultiview() {
        multiviewSelection = nil
        if let retained = multiview.exit() { playback.adoptPreparation(retained) }
        playback.setInteractionActive(activity.acceptsInteraction)
        updatePreviewAvailability()
    }

    private func finishSinglePictureMultiview() {
        guard multiview.isEnabled, multiview.panes.count == 1 else { return }
        let remaining = multiview.panes[0]
        let pendingChannelID = remaining.preparation.current == nil ? remaining.channel?.id : nil
        leaveMultiview()
        if let pendingChannelID, activity.acceptsInteraction {
            playback.watch(pendingChannelID)
        }
    }

    private var sheetContent: some View {
        playerAndGuideSurface
        .environment(model)
        .environment(\.renameGuideChannel, allowsManagingChannels ? { channel in sheet = .renameChannel(channel.id) } : nil)
        .environment(\.changeChannelLogo, { sheet = .changeLogo($0) })
        #if os(iOS)
        .environment(\.showGuideChannelDetails, multiviewSelection == nil ? { showChannelInfo($0.id) } : nil)
        .environment(\.addGuideChannelToMultiview, multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil)
        #endif
        .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width } action: { isPortraitCanvas = $0 }
        .modifier(PrototypeSheetPresentation(selection: $sheet, onDismiss: {
            if let item = pendingLibraryNavigation {
                pendingLibraryNavigation = nil
                openLibraryItem(item)
            } else if let favorite = pendingMultiviewFavorite {
                pendingMultiviewFavorite = nil
                restoreMultiviewFavorite(favorite)
            } else if pendingIPTVConnection {
                pendingIPTVConnection = false
                providerSetupRouter?.connectIPTV(playlist: pendingIPTVPlaylist, mode: pendingIPTVMode)
                pendingIPTVPlaylist = nil
            } else if pendingServerConnection {
                pendingServerConnection = false
                connectServer?()
            } else if let id = pendingTuneID {
                pendingTuneID = nil
                #if os(iOS)
                leaveSearchForChannel(id)
                #endif
                tune(id)
            }
        }) { destination in
            #if os(iOS)
            if let mobile = mobileSheet(destination) {
                mobile
                    .environment(model)
                    .environment(\.themePalette, palette)
                    .tint(palette.accent)
            } else {
                prototypeSheetContent(destination)
            }
            #else
            prototypeSheetContent(destination)
            #endif
        })
    }

    private func prototypeSheetContent(_ destination: PrototypeSheet) -> some View {
            PrototypeSheetContent(
                model: model, imports: imports, destination: destination,
                reload: requestCatalogRefresh,
                showGuide: {
                    model.guideOnly = true
                    topRequest += 1
                },
                guideOffset: Binding(
                    get: { guideOffset },
                    set: { guideOffset = $0; timelineOffset = 0 }
                ),
                goToNow: { nowRequest += 1 },
                guideStart: timeAnchor.addingTimeInterval(guideOffset),
                tune: { pendingTuneID = $0 },
                openMultiview: { pendingMultiviewFavorite = $0; sheet = nil },
                isPortrait: isPortraitCanvas,
                channelActionTitle: multiviewSelection?.title,
                sourceManagement: sources == nil ? nil : { AnyView(sourceSetupDestination($0)) },
                openLibraryItem: onOpenTitle == nil ? nil : {
                    pendingLibraryNavigation = $0
                    sheet = nil
                },
                canMutate: { isActive && isProfileAuthorized() },
                remind: sheetRemind
            )
            .environment(model)
            .environment(\.themePalette, palette)
            .tint(palette.accent)
    }

    private var previewIntroductionContent: some View {
        sheetContent.modifier(LiveTVPreviewIntroductionPresentation(
            isPresented: showsPreviewIntroduction,
            choose: choosePreviews,
            onDismiss: {
                guard isActive, isProfileAuthorized() else { return }
                applyViewSettings()
                updatePreviewAvailability()
                focusInitialChannelIfNeeded()
            }
        ))
    }

    private var presentedContent: some View {
        previewIntroductionContent.alert("Couldn't open title", isPresented: Binding(
            get: { libraryNavigationIssue != nil },
            set: { if !$0 { libraryNavigationIssue = nil } }
        ), presenting: libraryNavigationIssue) { _ in
            Button("OK", role: .cancel) { libraryNavigationIssue = nil }
        } message: { issue in
            Text(issue.message)
        }
        .alert("Multiview", isPresented: Binding(
            get: { isActive && (multiviewFavoriteIssue != nil || (!multiview.isEnabled && multiview.issue != nil)) },
            set: {
                if !$0 {
                    multiviewFavoriteIssue = nil
                    if !multiview.isEnabled { multiview.dismissIssue() }
                }
            }
        )) {
            Button("OK", role: .cancel) {
                multiviewFavoriteIssue = nil
                if !multiview.isEnabled { multiview.dismissIssue() }
            }
        } message: {
            if let issue = multiviewFavoriteIssue ?? multiview.issue { Text(issue) }
        }
        .alert("Can't play this channel", isPresented: Binding(
            get: { isActive && playback.watchFailure != nil },
            set: { if !$0 { playback.dismissFailure() } }
        ), presenting: playback.watchFailure) { failure in
            if let report = failure.playbackFailure {
                Button("Details") { sheet = .diagnostics(.playback(report)) }
            }
            if failure.currentToStop != nil {
                Button("Stop current channel and retry", role: .destructive) {
                    playback.stopCurrentAndRetry(failure)
                }
            }
            Button("OK", role: .cancel) { playback.dismissFailure() }
        } message: { failure in
            Text(failure.message)
        }
        .alert("Live TV preferences unavailable", isPresented: Binding(
            get: { isActive && sheet == nil && model.preferencesIssue != nil },
            set: { if !$0 { model.dismissPreferencesIssue() } }
        )) {
            Button("Retry") { model.retryPreferences() }
            Button("Not now", role: .cancel) { model.dismissPreferencesIssue() }
        } message: {
            if model.preferencesIssue == .loadFailed {
                Text("Your Favorites, recently watched channels, and hidden channels could not be loaded. Retry before making changes. Your saved preferences have not been replaced.")
            } else {
                Text("The change to your Favorites, recently watched channels, or hidden channels could not be saved. Retry to keep it across sessions.")
            }
        }
    }

    private var loadingContent: some View {
        Group {
            // Avoid building the full empty guide and immediately replacing it on cache hits.
            // Slow reads still get the normal loading UI, and the catalog task stays mounted.
            if guideMount.awaitingFirstRows && !guideMount.loadingDelayElapsed && isInitialCatalogLoading && loadsCatalog {
                Color.clear.task {
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    guideMount.loadingDelayElapsed = true
                }
            } else {
                presentedContent.onAppear { guideMount.awaitingFirstRows = false }
            }
        }
        .onChange(of: isInitialCatalogLoading, initial: true) { _, loading in
            recordSourceDiagnostics(.guideState)
            HandoffDiagnostics.emit("LIVE_TV event=guideLoading loading=\(loading) channels=\(model.channels.count)")
        }
        .onChange(of: model.channels.count) { _, _ in recordSourceDiagnostics(.guideState) }
        .onChange(of: isSearching, initial: true) { _, searching in
            // Opening, a turn later: the search page is up before the guide behind it rebuilds for My Channels. Closing, at
            // once: the Smart Guide is back as the search page leaves.
            guard searching else { model.searchesMyChannels = false; return }
            Task { @MainActor in
                #if os(tvOS)
                // The native search page takes a moment to present: the guide stays as it was until it is covered.
                try? await Task.sleep(for: .milliseconds(350))
                guard isSearching else { return }
                if model.category != nil { model.category = nil }
                #endif
                model.searchesMyChannels = isSearching
            }
        }
        .onChange(of: sheet != nil) { _, _ in recordSourceDiagnostics(.sheetChanged) }
        // Opening Live TV while a hidden preload is under way joins that load; it does not
        // cancel and repeat it.
        .task(id: catalogActivation.taskID(reloadRequest: reloadRequest)) {
            await reloadCatalog()
        }
        .task(id: connectionWarmupKey) {
            await warmServerConnections()
        }
        .task(id: preview.pendingRequest) {
            await preparePendingPreview()
        }
        .task(id: playback.preparation.current?.channel.id) {
            // The guide warms only what is on and ahead; the player's timeline
            // also splits a live rewind window at what already aired.
            guard let channelID = playback.preparation.current?.channel.id else { return }
            await imports.reloadServerGuides(
                channelIDs: [channelID],
                from: model.now.addingTimeInterval(-LiveTVPrototypeImportModel.guideLookback),
                to: model.now, into: model
            )
        }
        .task(id: isActive) { await runGuideClock() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            if isActive { catchUpGuideClock() }
        }
        #if os(iOS) || os(tvOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            if isActive { catchUpGuideClock() }
        }
        #endif
    }

    private struct LiveTVConnectionWarmupKey: Equatable {
        let authorization: String
        let accounts: [String]
    }

    private var connectionWarmupKey: LiveTVConnectionWarmupKey? {
        guard LiveTVConnectionWarmupPolicy.shouldWarm(
            activation: catalogActivation,
            allowsPlayback: allowsPlayback,
            isBackground: scenePhase == .background,
            hasLoadedSources: sources?.hasLoaded != false,
            hasAppliedSources: sources == nil || appliedSourceAuthorizationID != nil,
            sourceApplicationFailed: sourceApplicationFailed
        ) else { return nil }
        let accounts = imports.configuration.warmupAccountIDs(for: serverChoices)
        guard !accounts.isEmpty else { return nil }
        return LiveTVConnectionWarmupKey(
            authorization: serverAuthorizationID,
            accounts: accounts
        )
    }

    private func warmServerConnections() async {
        guard !Task.isCancelled, let key = connectionWarmupKey else { return }
        let providers = key.accounts.compactMap { playbackResolvers.provider(for: $0)?.provider }
        guard !providers.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                group.addTaskUnlessCancelled(priority: .utility) {
                    await provider.warmLiveTVConnection()
                }
            }
        }
    }

    /// The guide's one clock. It ticks at the next programme boundary of the rows in view, at every
    /// :00/:30 and at least every 30 s, and each tick re-derives state from `model.now`; it never moves focus.
    private func runGuideClock() async {
        guard isActive else { return }
        syncGuideClock(animated: false)
        while isActive && !Task.isCancelled {
            let wait = model.nextClockDeadline(channelIDs: clockChannelIDs).timeIntervalSince(model.now)
            try? await Task.sleep(for: .seconds(max(0.25, wait)))
            guard !Task.isCancelled else { return }
            syncGuideClock(animated: true)
        }
    }

    /// The rows whose programme boundaries matter: the selection, the playing channel and the screenful around them.
    private var clockChannelIDs: [String] {
        var ids = [selectedChannelID, model.playingChannelID, heroChannel?.id].compactMap { $0 }
        let rows = model.guideRowIDs
        if let anchor = model.guideRowIndex(near: selectedRowID), rows.indices.contains(anchor) {
            ids += rows[max(0, anchor - 4)..<min(rows.count, anchor + 9)].map(\.channelID)
        }
        return ids
    }

    private func syncGuideClock(animated: Bool) {
        // A panel over the guide doesn't hold the window: the guide behind it keeps time, and the
        // guide moves focus only while it owns focus (`refocusIfProgramLeftWindow`).
        model.synchronizeClock()
        applyGuideWindow(animated: animated)
    }

    /// Back on the tab, in the foreground or from the player: everything is recomputed in one
    /// pass and the window lands on the current slot at once, without animation.
    private func catchUpGuideClock() {
        model.synchronizeClock()
        model.alignGuideWindowToNow()
        applyGuideWindow(animated: false)
    }

    /// Follows the model's window start while the guide sits on the default window; a guide the
    /// viewer moved to another time (or scrolled) stays where it is until "Now".
    private func applyGuideWindow(animated: Bool) {
        let start = model.guideWindowStart
        guard timeAnchor != start, guideOffset == 0, timelineOffset == 0 else { return }
        if animated, !reduceMotion {
            withAnimation(.easeInOut(duration: LiveTVGuideClock.shiftAnimationDuration)) { timeAnchor = start }
        } else {
            timeAnchor = start
        }
    }

    private func preparePendingPreview() async {
        guard let request = preview.pendingRequest else { return }
        do {
            try await Task.sleep(for: LiveTVPreviewController.settlingDelay)
        } catch is CancellationError {
            return
        } catch {
            assertionFailure("Unexpected preview timer failure: \(error)")
            return
        }
        guard !Task.isCancelled, !needsPreviewChoice, homeModel?.pendingRequest == nil,
              homeModel?.spokenRequest == nil else { return }
        if await playback.preparePreview(request) {
            let elapsed = request.focusedAt.duration(to: ContinuousClock.now).components
            let milliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
            HandoffDiagnostics.emit(
                "LIVE_TV event=previewCommit settleMs=\(String(format: "%.0f", milliseconds))"
            )
        }
    }

    private var homeObservedContent: some View {
        loadingContent
        // In a view of its own: read here, every listings publish (catalogRevision) re-rendered the whole screen.
        .background { LiveTVHomeSnapshotObserver(model: model, publish: publishHomeSnapshot) }
        .onChange(of: homeModel?.pendingRequest, initial: true) { _, _ in
            updatePreviewAvailability()
            handleHomeSelection()
        }
        .onChange(of: loadedRequest) { _, _ in
            publishHomeSnapshot()
            handleHomeSelection()
        }
        .onChange(of: needsPreviewChoice) { _, _ in handleHomeSelection() }
        .task(id: spokenSelectionID) {
            if let id = spokenSelectionID { await handleSpokenSelection(id) }
        }
        .onChange(of: homeModel?.spokenRequest?.id) { _, _ in updatePreviewAvailability() }
    }

    private var portableStateObservedContent: some View {
        homeObservedContent
        .onChange(of: scanBinding.coordinator.scanHiddenChannelIDs) { _, _ in
            scanBinding.synchronizeVisibility()
        }
        .onChange(of: holdsPlaybackIdentity, initial: true) { _, holding in
            portableIdentityHold.update(holding)
            if !holding, pendingPortableReload {
                pendingPortableReload = false
                loadedRequest = nil
                reloadRequest &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidApply)) { notification in
            guard notification.object as? String == profileID else { return }
            model.reloadPreferences()
            refreshSourceAuthority()
            if holdsPlaybackIdentity {
                pendingPortableReload = true
            } else {
                loadedRequest = nil
                reloadRequest &+= 1
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidChange)
                .receive(on: DispatchQueue.main)
        ) { notification in
            guard notification.object as? String == profileID else { return }
            refreshSourceAuthority()
        }
        .onChange(of: libraryCatalogRevision, initial: true) { _, revision in
            guard let revision else { return }
            publishLibraryGuide(
                channelIDs: Set(revision.channels.prefix(PrototypeGuideWindowRequest.rowLimit).map(\.id)),
                range: DateInterval(start: timeAnchor, duration: 6 * 3_600)
            )
        }
    }

    private var playerStateObservedContent: some View {
        portableStateObservedContent
        .onChange(of: playback.preparation.current?.id) { _, _ in
            playback.synchronizePlayerState()
            updatePlaybackAvailability()
        }
        .onChange(of: playback.preparation.isPreparing) { _, _ in
            playback.synchronizePlayerState()
        }
        .onChange(of: playback.canAutoPreview) { _, _ in
            updatePreviewAvailability()
        }
        .onChange(of: playback.acceptedWatchID) { _, _ in
            handleWatchAcceptance()
        }
        .onChange(of: model.channelsRevision) { _, _ in
            playback.validateAuthorization()
            multiview.validateAuthorization()
            updatePlaybackAvailability()
        }
        .onChange(of: imports.serverChannelReferencesRevision) { _, _ in
            playback.validateAuthorization()
            multiview.validateAuthorization()
            updatePlaybackAvailability()
        }
    }

    private var playbackObservedContent: some View {
        playerStateObservedContent
        .onReceive(NotificationCenter.default.publisher(for: HomeViewPlaybackHandoff.requested)) { notification in
            guard let handoff = notification.object as? HomeViewPlaybackHandoff else { return }
            relinquishPlayback()
            handoff.retainCleanup(playback.preparation.pendingCleanup())
            handoff.retainCleanup(multiview.pendingCleanup())
        }
        .onChange(of: sources?.mutationRevision) { _, _ in
            guard applySourceConfiguration() else { return }
            loadedRequest = nil
            reloadRequest &+= 1
        }
        .onChange(of: sourceAuthority.contextIdentity) { _, _ in
            scanBinding.deactivate()
            refreshSourceAuthority()
        }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVSourceApprovalsDidChange)) { _ in
            scanBinding.deactivate()
            refreshSourceAuthority()
        }
        .onChange(of: serverAuthorizationID) { _, _ in
            recordSourceDiagnostics(.authorityChanged)
            enrollment.invalidate()
            playbackResolvers.update(
                serverProviderResolver: serverProviderResolver,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            )
            playback.validateAuthorization()
            multiview.validateAuthorization()
            do {
                try imports.setServerProviderResolver(
                    { [playbackResolvers] in playbackResolvers.provider(for: $0) }, into: model
                )
                playback.validateAuthorization()
                sourceApplicationFailed = false
                loadedRequest = nil
                reloadRequest &+= 1
            } catch {
                sourceApplicationFailed = true
                playback.stop()
                multiview.stop()
            }
            updatePlaybackAvailability()
        }
    }

    private var browsingObservedContent: some View {
        playbackObservedContent
        .onAppear {
            let playback = playback
            heroSelection.channelChanged = { playback.focus($0) }
        }
        .onChange(of: model.sort) { _, _ in persistViewFilters() }
        .onChange(of: controlsActive) { _, active in
            if active { categorySidebarCollapsed = false }
            updatePreviewAvailability()
        }
        #if os(tvOS)
        .onChange(of: showsChannelList) { _, showsList in
            // The sources finished loading while a channel was focused, and the guide and the channel list traded places:
            // focus goes to the same channel in the other one.
            guard guideHasFocus, !isSearching else { return }
            if let row = selectedRowID.flatMap({ model.guideRow(for: $0.channelID, preferring: $0.section) }) {
                selectedRowID = row
                selectedChannelID = row.channelID
            }
            if showsList {
                guidePlateRequest?.wrappedValue = .lastFocusedItem
            } else {
                preview.requestBrowsingFocus()
            }
        }
        #endif
        .onChange(of: guideHasFocus) { _, focused in
            #if os(tvOS)
            if focused && !isSearching {
                categorySidebarCollapsed = true
                heroAcceptsFocus = true
            }
            #endif
            updatePreviewAvailability()
        }
        #if os(tvOS)
        .modifier(LiveTVRailExpansionObserver { expanded in
            TVBackDiagnostics.notice("page sees rail expanded=\(expanded) presentation=\(String(describing: glassPresentation)) focus=\(TVBackDiagnostics.focusSummary())")
            glassTransition(expanded ? .railOpened : .railClosed)
        })
        .onAppear { pinnedSidebarInteraction?.pageBackHandler = { performGlassPageBack(panelsOnly: $0) } }
        // Settings > Live TV > Set Up My Channels saved this profile's lineup: reload the channels from it, as Apply here does.
        .onReceive(NotificationCenter.default.publisher(for: LiveTVLineupStore.didSave)) { note in
            guard let identity = lineup.storeIdentity,
                  note.userInfo?[LiveTVLineupStore.storeKey] as? String == identity,
                  lineup.reloadSaved() else { return }
            showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true)
            reloadRequest &+= 1
        }
        .onDisappear {
            pinnedSidebarInteraction?.pageBackHandler = nil
            pinnedSidebarInteraction?.setPageHoldsFocus(false)
        }
        .onChange(of: scenePhase) { _, _ in glassTransition(.reset) }
        .onChange(of: isActive) { _, _ in
            glassTransition(.reset)
            // The shell owns the rail: a stale `.rail` never outlives the rail it mirrors.
            glassTransition(pinnedSidebarInteraction?.railIsExpanded == true ? .railOpened : .railClosed)
        }
        .onChange(of: model.playingChannelID) { _, _ in glassTransition(.reset) }
        // A republished channel list (guide import, refresh) does not close what the user just opened: a panel whose channel went
        // away closes through `glassContentIsAvailable`.
        .onChange(of: isProfileAuthorized()) { _, _ in glassTransition(.reset) }
        .onChange(of: sheet?.id) { _, id in if id != nil { glassTransition(.reset) } }
        .onChange(of: glassContentIsAvailable) { _, available in
            if !available { glassTransition(.contentUnavailable) }
        }
        #if DEBUG
        .modifier(LiveTVDebugRemoteReceiver(perform: performDebugRemote))
        .task { await churnCatalogForTesting() }
        #endif
        #endif
        // `plozz://livetv/…` links, Siri and Shortcuts, on every platform with the Live TV shell.
        .modifier(LiveTVLinkReceiver(readiness: linkReadiness, perform: performLink))
        .task(id: siriSnapshotKey) { await saveSiriSnapshot() }
        #if os(iOS)
        // On iPhone and iPad Settings opens over the guide rather than as another tab, so the guide takes its changes as they are saved.
        .onReceive(NotificationCenter.default.publisher(for: LiveTVViewSettingsStore.didChange)) { _ in
            guard isActive, isProfileAuthorized() else { return }
            applyViewSettings()
        }
        // Settings > Live TV > Set Up My Channels saved this profile's lineup: reload the channels from it, as Apply here does.
        .onReceive(NotificationCenter.default.publisher(for: LiveTVLineupStore.didSave)) { note in
            guard let identity = lineup.storeIdentity,
                  note.userInfo?[LiveTVLineupStore.storeKey] as? String == identity,
                  lineup.reloadSaved() else { return }
            showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true)
            reloadRequest &+= 1
        }
        #endif
        #if os(tvOS)
        .onChange(of: imports.catalogPhase) { old, new in
            if old == .loading, new != .loading { heroAcceptsFocus = true }
        }
        .onChange(of: isActive) { _, _ in heroAcceptsFocus = false }
        #endif
        .onChange(of: sheet?.id) { previous, _ in
            if sheet != nil { playback.cancelWatch() }
            else {
                if previous == PrototypeSheet.sources.id, isProfileAuthorized() { model.reloadPreferences() }
                managesLibraryChannels = false
                showsScanSources = false
            }
            updatePreviewAvailability()
            focusInitialChannelIfNeeded()
            handleHomeSelection()
        }
        .onChange(of: model.guideChannels.first?.id, initial: true) { _, _ in
            focusInitialChannelIfNeeded()
        }
        #if os(tvOS)
        .onChange(of: preview.isRestoringGuideFocus) { _, restoring in
            guard !restoring, initialFocusGoesToHeading else { return }
            initialFocusGoesToHeading = false
            guard isActive, glassPresentation == .none, !preview.isExpanded, !isSearching, sheet == nil else { return }
            menuRowFocus = menuRowEntryStop
        }
        .onChange(of: isActive) { _, active in if !active { initialFocusGoesToHeading = false } }
        #endif
    }

    private var lifecycleContent: some View {
        browsingObservedContent
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active, isActive { catchUpGuideClock() }
            recordSourceDiagnostics(.guideState)
            updatePlaybackAvailability()
            handleHomeSelection()
        }
        .onChange(of: isProfileAuthorized(), initial: true) { _, authorized in
            if !authorized {
                enrollment.invalidate()
                loadedRequest = nil
            }
            updatePlaybackAvailability()
        }
        .onChange(of: allowsPlayback, initial: true) { _, _ in
            updatePlaybackAvailability()
            handleHomeSelection()
        }
        .onChange(of: isActive, initial: true) { wasActive, active in
            recordSourceDiagnostics(.guideState)
            if !active {
                if wasActive {
                    homeModel?.cancelRequest()
                    // Where browsing was left is what the next open shows first.
                    if !model.channels.isEmpty { imports.saveLastSeen(from: model) }
                }
                enrollment.invalidate()
                loadedRequest = nil
                pendingServerConnection = false
                pendingIPTVConnection = false
                pendingIPTVPlaylist = nil
                pendingTuneID = nil
                pendingMultiviewFavorite = nil
                sheet = nil
                cancelChannelSequenceTask()
                if !hasAuthorizedExternalPlayback {
                    leaveMultiview()
                    multiview.setActive(false)
                    playback.stop()
                    #if os(tvOS)
                    if wasActive { preview.resetDestinationEntryFocus() }
                    #endif
                }
            }
            HandoffDiagnostics.emit("LIVE_TV event=destinationActive active=\(active) channels=\(model.channels.count)")
            if active {
                hasBeenActive = true
                // The view may have been created long before it is shown; start from now.
                catchUpGuideClock()
                model.reloadPreferences()
                applyViewSettings()
            }
            updatePlaybackAvailability()
            if active { playback.focus(selectedChannelID) }
            focusInitialChannelIfNeeded()
            handleHomeSelection()
        }
        .onChange(of: hidesAppNavigation, initial: true) { _, hidesChrome in
            onExpandedChange(hidesChrome)
        }
        .onChange(of: preview.isExpanded) { _, expanded in
            markBackPresented(expanded ? .guideToPlayer : .playerToGuide)
            if !expanded { revealedExpandedPlayer = false }
        }
        .onChange(of: presentsExpandedPlayer) { _, presented in
            if presented { revealedExpandedPlayer = true }
        }
        .onChange(of: multiview.panes.count) { previous, current in
            if previous > 1, current == 1 { finishSinglePictureMultiview() }
        }
        #if os(tvOS)
        .onChange(of: multiview.isEnabled && isActive && isProfileAuthorized(), initial: true) { _, presented in
            workspace?.isPresented = presented
        }
        #endif
        .onAppear {
            #if DEBUG && os(tvOS)
            LiveTVOpenTrace.mark("view.rootOnAppear")
            #endif
            updatePlaybackAvailability()
        }
        .onDisappear(perform: handleDisappearance)
    }

    private func handleDisappearance() {
        #if os(tvOS)
        if isActive, isProfileAuthorized(), workspace?.isTransferring == true { return }
        #endif
        let preservesFullscreen = isActive && isProfileAuthorized() && usesNativeFullscreen && preview.isExpanded
        guard !preservesFullscreen, !hasAuthorizedExternalPlayback else { return }
        cancelChannelSequenceTask()
        enrollment.invalidate()
        leaveMultiview()
        multiview.setActive(false)
        playback.setActive(false)
        scanBinding.deactivate()
        portableIdentityHold.update(false)
        onExpandedChange(false)
    }

    private var holdsPlaybackIdentity: Bool {
        multiview.panes.contains { $0.preparation.current != nil || $0.preparation.isPreparing }
            || playback.pendingWatchChannelID != nil
    }

    @ViewBuilder
    private func guideContent(_ layout: PrototypePreviewLayout, canvasWidth: CGFloat) -> some View {
        // Keep one guide mounted from loading through first focus. A disappearing
        // loading guide can otherwise clear the loaded guide's confirmed focus.
        let catalogIsEmpty = model.channels.isEmpty && !isInitialCatalogLoading && sources?.hasLoaded != false
        let showsSourceEmptyState = catalogIsEmpty && libraryIssue == nil && libraryGuideIssue == nil
        ZStack(alignment: .topLeading) {
            if let sources, (!sources.hasLoaded && sources.loadIssue != nil) || sourceApplicationFailed {
                PrototypeGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    LiveTVSourceLoadState(
                        issue: sources.loadIssue,
                        applicationFailed: sourceApplicationFailed,
                        retry: requestCatalogRefresh
                    )
                }
            } else if catalogIsEmpty, let automaticChannels,
                      automaticChannels.needsEmptyState, canManageLibraryChannels,
                      !enrollment.statuses.contains(where: { $0.failure != nil }) {
                PrototypeGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    LiveTVAutomaticChannelsEmptyView(state: automaticChannels) {
                        managesLibraryChannels = true
                        sheet = .sources
                    }
                }
            } else if showsSourceEmptyState, blockedPlaylistCount > 0 {
                PrototypeGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    ContentUnavailableView {
                        Label("Source approval needed", systemImage: "lock")
                    } description: {
                        Text("Ask a parent to approve your IPTV sources. One approval covers every channel in a source.")
                    } actions: {
                        Button("Manage sources") { sheet = .sources }
                    }
                }
            } else if showsSourceEmptyState, let sources,
                      sources.configuration.playlists.isEmpty && browseConfiguration.servers.isEmpty {
                HomeAmbientMeshBackground(isActive: isActive && isGuidePresented && sheet == nil && !showsPreviewIntroduction)
                PrototypeGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    LiveTVSetupWelcome(
                        addPlaylist: {
                            if providerSetupRouter != nil { requestIPTVConnection() }
                            else { sheet = .addPlaylist }
                        },
                        useServer: { sheet = .serverSetup },
                        issue: sources.mutationIssue?.message,
                        serverStatuses: enrollment.statuses.filter { status in
                            status.phase != .idle && serverChoices.contains { $0.id == status.id }
                        },
                        retryServers: requestCatalogRefresh,
                        createChannel: canManageLibraryChannels ? {
                            managesLibraryChannels = true
                            sheet = .sources
                        } : nil,
                        automaticChannels: automaticChannels
                    )
                }
            } else if showsSourceEmptyState, let sources,
                      !sources.configuration.playlists.contains(where: \.isEnabled),
                      !browseConfiguration.servers.contains(where: \.isEnabled) {
                PrototypeGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                    ContentUnavailableView {
                        Label("Your sources are paused", systemImage: "pause.circle")
                    } description: {
                        Text("Enable a source to bring its channels back to the guide.")
                    } actions: {
                        Button("Manage sources") { sheet = .sources }
                    }
                }
            } else {
                catalogGuideContent(layout, canvasWidth: canvasWidth)
            }
        }
    }

    @ViewBuilder
    private func catalogGuideContent(_ layout: PrototypePreviewLayout, canvasWidth: CGFloat) -> some View {
        #if os(tvOS)
        if isSearching {
            PrototypeGuidePlacement(frame: layout.bounds, canvasWidth: canvasWidth) {
                PrototypeNativeSearch(
                    query: $model.query, restoresGuideFocus: preview.isRestoringGuideFocus,
                    isPresented: isActive && isGuidePresented && sheet == nil,
                    close: closeSearch, editing: { controlsActive = true }
                ) { dismissSearch in
                    VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                        if let multiviewSelection {
                            LiveTVMultiviewGuideSelectionHeader(
                                selection: multiviewSelection, cancel: finishMultiviewSelection)
                        }
                        // One row: what it looks in, when, and (once there are words) what it found.
                        HStack(spacing: 14) {
                            searchScopePicker
                            PrototypeSearchGuideHeader(
                                guide: searchScope == .channels ? nil : model.searchGuide,
                                airingCount: model.searchGuideAiringCount,
                                subject: searchScope == .channels ? "" : LiveTVSearchPhrase.subject(of: model.query),
                                window: searchWindow, now: model.now, showsWindow: searchScope != .channels)
                        }
                        .focusSection()
                        if searchScope == .channels, !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            PrototypeSearchSummary(channelCount: model.visibleChannels.count, category: model.category)
                        }
                        searchResults(closeSearch: dismissSearch, layout: layout)
                    }
                    .ignoresSafeArea(.container, edges: [.bottom, .trailing])
                    .environment(\.themePalette, palette)
                    .environment(\.plozzReduceTransparency, reduceTransparency)
                    .environment(\.dynamicTypeSize, typeSize)
                    .environment(\.layoutDirection, layoutDirection)
                    .environment(\.locale, locale)
                }
            }
            .transition(.opacity)
        } else {
            PrototypeGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
                browsingContent(layout)
            }
            .transition(.opacity)
        }
        #else
        PrototypeGuidePlacement(frame: layout.contentFrame, canvasWidth: canvasWidth) {
            browsingContent(layout)
        }
        #endif
    }

    @ViewBuilder
    private func sourceSetupDestination(_ destination: PrototypeSheet) -> some View {
        let presentation: LiveTVSourcesView.Presentation = switch destination {
        case .addSource: .addSource
        default: .page
        }
        if let sources {
            switch destination {
            case .addPlaylist:
                LiveTVSourceAccessGate(model: sources) { _ in
                    LiveTVPlaylistEditor { input in
                        let previous = Set(sources.configuration.playlists.map(\.id))
                        try sources.savePlaylist(input: input)
                        pendingScanOfferSourceID = sources.configuration.playlists.last {
                            !previous.contains($0.id)
                        }?.id
                        didConfigurePlaylist()
                    }
                }
            case .serverSetup:
                LiveTVSourceAccessGate(model: sources) { _ in
                    LiveTVServerSetupView(
                        sources: sources, choices: serverChoices,
                        resolver: serverProviderResolver,
                        connectServer: connectServer == nil ? nil : requestServerConnection
                    )
                }
            default:
                LiveTVSourcesView(
                    model: sources, imports: imports, refresh: requestCatalogRefresh,
                    refreshSource: { try await imports.reloadSource($0, into: model) },
                    presentation: presentation,
                    serverChoices: serverChoices, serverProviderResolver: serverProviderResolver,
                    connectServer: connectServer == nil ? nil : requestServerConnection,
                    connectIPTV: providerSetupRouter == nil ? nil : requestIPTVConnection,
                    sourceFilterID: model.configuredSourceID,
                    browseSource: { sourceID in
                        selectBrowseSource(sourceID)
                        sheet = nil
                    },
                    isProfileAuthorized: { isActive && isProfileAuthorized() },
                    didConfigurePlaylist: didConfigurePlaylist,
                    createChannel: canManageLibraryChannels ? { managesLibraryChannels = true } : nil,
                    scanChannels: { showsScanSources = true },
                    scanCoordinator: scanBinding.coordinator,
                    didImportPlaylist: { pendingScanOfferSourceID = $0 }
                )
                .navigationDestination(isPresented: $managesLibraryChannels) {
                    if let libraryService, let libraryHistory {
                        LibraryChannelManagementView(
                            service: libraryService, history: libraryHistory,
                            prepareLibraries: prepareLibraryChannels, automaticChannels: automaticChannels)
                    }
                }
                .navigationDestination(isPresented: $showsScanSources) {
                    LiveTVSourceAccessGate(model: sources) { _ in
                        if scanBinding.issue != nil {
                            LiveTVSettingsPage(title: "Check channels") {
                                SettingsSectionGroup {
                                    Text("Channel checks are unavailable. Your channel preferences are unchanged.")
                                    Button("Retry", action: scanBinding.retry)
                                        .buttonStyle(PrototypeButtonStyle())
                                }
                            }
                        } else {
                            LiveTVScanSourcesView(
                                coordinator: scanBinding.coordinator,
                                sourceNames: LiveTVScanSourcesView.sourceNames(for: imports.configuration),
                                filterOptions: model.scanFilterOptions()
                            )
                        }
                    }
                }
            }

        }
    }

    private func requestServerConnection() {
        pendingTuneID = nil
        pendingServerConnection = true
        sheet = nil
    }

    private func requestIPTVConnection(
        _ playlist: LiveTVPlaylistSource? = nil, mode: IPTVCredential.Mode = .playlist
    ) {
        if sheet != nil {
            pendingIPTVConnection = true
            pendingIPTVPlaylist = playlist
            pendingIPTVMode = mode
            sheet = nil
        } else {
            providerSetupRouter?.connectIPTV(playlist: playlist, mode: mode)
        }
    }

    private var libraryCatalogRevision: PrototypeLibraryCatalogRevision? {
        libraryService.map { PrototypeLibraryCatalogRevision(service: $0, isAuthorized: libraryIsAuthorized()) }
    }

    private var canManageLibraryChannels: Bool {
        libraryService != nil && libraryHistory != nil
    }

    private var isInitialCatalogLoading: Bool {
        guard model.channels.isEmpty else { return false }
        if interruptedRequest == reloadRequest, catalogStorageAvailable { return false }
        // An empty saved source list is not final while enrollment or library
        // hydration/publication can still supply channels.
        if loadedRequest != reloadRequest || imports.catalogPhase == .loading
            || automaticChannels?.isWorking == true {
            return true
        }
        guard libraryIssue == nil, libraryGuideIssue == nil,
              let catalog = libraryCatalogRevision else { return false }
        return !catalog.isLoaded || !catalog.channels.isEmpty
    }

    private func publishLibraryGuide(channelIDs: Set<String>, range: DateInterval) {
        guard let libraryService else { return }
        installCatalogHooks()
        do {
            let channels = libraryIsAuthorized() ? libraryService.channels : []
            let allowed = Set(channels.map(\.id))
            let programs = allowed.isEmpty ? [] : try libraryService.programmes(
                channelIDs: channelIDs.intersection(allowed), from: range.start, to: range.end
            )
            try imports.setGeneratedCatalog(channels: channels, programs: programs, into: model)
            libraryGuideIssue = nil
        } catch {
            libraryGuideIssue = (error as? LibraryChannelError) ?? .storageFailed
            do {
                try imports.setGeneratedCatalog(channels: [], programs: [], into: model)
            } catch {
                sourceApplicationFailed = true
                playback.stop()
                multiview.stop()
                HandoffDiagnostics.emit("LIVE_TV event=libraryCatalogRetirementFailed")
            }
        }
        playback.validateAuthorization()
        multiview.validateAuthorization()
        updatePlaybackAvailability()
    }

    private func requestCatalogRefresh() {
        pendingServerRefresh = true
        reloadRequest &+= 1
    }

    private func publishHomeSnapshot() {
        guard let homeModel, let homeAuthorizationID, homeModel.profileID == profileID,
              isProfileAuthorized(), !sourceApplicationFailed,
              loadedRequest == reloadRequest,
              let configuration = sources?.configuration,
              let authorization = try? sourceAuthority.authorization(configuration: configuration),
              authorization.identity == appliedSourceAuthorizationID else { return }
        homeModel.publish(HomeLiveTVCatalogProjection.snapshot(
            model: model, imports: imports, profileID: profileID, authorization: authorization,
            serverAuthorizationID: homeAuthorizationID, serverProvider: serverProviderResolver
        ))
    }

    private var spokenSelectionID: UUID? {
        guard let request = homeModel?.spokenRequest, isActive, scenePhase == .active,
              loadedRequest == reloadRequest, !needsPreviewChoice, sheet == nil else { return nil }
        return request.id
    }

    private func handleSpokenSelection(_ id: UUID) async {
        guard let homeModel, let request = homeModel.spokenRequest, request.id == id else { return }
        do {
            func authorized() throws -> LiveTVSourceAuthorization {
                try Task.checkCancellation()
                guard spokenSelectionID == id, request.authorization == serverAuthorizationID,
                      homeModel.profileID == profileID, isProfileAuthorized(), activity.acceptsInteraction,
                      allowsPlayback, !sourceApplicationFailed, !multiview.isEnabled, multiviewSelection == nil,
                      model.preferencesIssue == nil, let configuration = sources?.configuration,
                      let authorization = try? sourceAuthority.authorization(configuration: configuration),
                      authorization.identity == appliedSourceAuthorizationID else { throw AppError.accessRestricted }
                return authorization
            }
            let access = try authorized()
            let revision = model.catalogRevision
            let choices = HomeLiveTVCatalogProjection.spokenChannels(
                name: request.name, source: request.source, model: model, imports: imports, profileID: profileID,
                authorization: access, serverAuthorizationID: serverAuthorizationID, serverProvider: serverProviderResolver
            )
            let selection = try await SpokenMedia.chooseMatch(choices, choose: request.choose) {
                "\($0.displayNumber) · \($0.name) · \($0.sourceName)"
            }
            let current = try authorized()
            guard revision == model.catalogRevision, HomeLiveTVCatalogProjection.accepts(
                selection.route, model: model, imports: imports, profileID: profileID, authorization: current,
                serverAuthorizationID: serverAuthorizationID, serverProvider: serverProviderResolver
            ) else { throw AppError.accessRestricted }
            try request.beforeTune()
            tune(selection.route.channelID)
            homeModel.finishChannel(id)
        } catch { homeModel.finishChannel(id, error: error) }
    }

    private func handleHomeSelection() {
        guard let homeModel, let request = homeModel.pendingRequest, isActive else { return }
        guard isProfileAuthorized(), request.route.profileID == profileID else {
            homeModel.cancelRequest()
            return
        }
        guard loadedRequest == reloadRequest, !sourceApplicationFailed,
              scenePhase == .active, activity.acceptsInteraction, !needsPreviewChoice,
              sheet == nil, allowsPlayback else { return }
        guard let homeAuthorizationID, let configuration = sources?.configuration,
              let authorization = try? sourceAuthority.authorization(configuration: configuration),
              authorization.identity == appliedSourceAuthorizationID,
              HomeLiveTVCatalogProjection.accepts(
                request.route, model: model, imports: imports, profileID: profileID,
                authorization: authorization, serverAuthorizationID: homeAuthorizationID,
                serverProvider: serverProviderResolver
              ) else {
            _ = homeModel.consume(request)
            return
        }
        guard homeModel.consume(request) else { return }
        // Reuse the coordinator's explicit watch path, including mobile network
        // policy, source approval, lease ownership and watched-only recents.
        tune(request.route.channelID)
    }

    /// Before its first visit a preloading destination reads the lineup once; after that only
    /// the visible destination loads, as before.
    private var catalogActivation: LiveTVCatalogActivation {
        LiveTVCatalogActivation(
            isActive: isActive, hasBeenActive: hasBeenActive,
            preloadsCatalog: preloadsCatalog, isAuthorized: isProfileAuthorized(),
            storageAvailable: catalogStorageAvailable
        )
    }

    private var loadsCatalog: Bool { catalogActivation.loadsCatalog }

    private func reloadCatalog() async {
        #if DEBUG && os(tvOS)
        LiveTVOpenTrace.mark("view.reloadCatalogEntry")
        #endif
        recordSourceDiagnostics(.guideReload)
        defer { recordSourceDiagnostics(.guideReloaded) }
        guard loadsCatalog, isProfileAuthorized(), loadedRequest != reloadRequest else { return }
        installCatalogHooks()
        let request = reloadRequest
        interruptedRequest = nil
        if let sources {
            sources.reload()
            guard sources.hasLoaded, applySourceConfiguration() else {
                playback.validateAuthorization()
                return
            }
        }
        async let enrolled = enrollAuthorizedServers()
        let result = await imports.reload(into: model, forceServerRefresh: pendingServerRefresh)
        let added = await enrolled
        guard !Task.isCancelled, request == reloadRequest, isProfileAuthorized() else { return }
        guard result != .cancelled else { interruptedRequest = request; return }
        if !added.isEmpty, let sources {
            sources.reload()
            guard sources.hasLoaded, applySourceConfiguration() else { return }
            let result = await imports.reloadServers(into: model, forceRefresh: false)
            guard !Task.isCancelled, request == reloadRequest, isProfileAuthorized() else { return }
            guard result != .cancelled else { interruptedRequest = request; return }
        }
        if !Task.isCancelled, request == reloadRequest {
            loadedRequest = request
            pendingServerRefresh = false
            imports.saveLastSeen(from: model)
        }
    }

    private func enrollAuthorizedServers() async -> [String] {
        guard let sourceStore, sources?.hasLoaded == true, isProfileAuthorized(),
              !serverChoices.isEmpty else { return [] }
        return await enrollment.refresh(
            choices: serverChoices, resolver: serverProviderResolver,
            store: sourceStore,
            suppressedAccountIDs: { try enrollmentSuppression.suppressedAccountIDs() },
            isAuthorized: isProfileAuthorized, diagnosticProfileID: profileID
        )
    }

    private func recordSourceDiagnostics(_ event: LiveTVSourceDiagnostics.Event) {
        LiveTVSourceDiagnostics.shared.record(
            event, identities: [.profile: profileID],
            counts: [
                .channels: model.channels.count, .playlists: sources?.configuration.playlists.count ?? 0,
                .servers: sources?.configuration.servers.count ?? 0, .choices: serverChoices.count
            ],
            flags: [
                .active: isActive, .authorized: isProfileAuthorized(), .loading: isInitialCatalogLoading,
                .failed: sourceApplicationFailed, .present: sources?.hasLoaded == true,
                .current: loadedRequest == reloadRequest, .cancelled: Task.isCancelled,
                .sheet: sheet != nil, .sceneActive: scenePhase == .active
            ]
        )
    }

    @discardableResult
    private func applySourceConfiguration() -> Bool {
        guard let sources, sources.hasLoaded else { return false }
        do {
            let authorization = try sourceAuthority.authorization(configuration: sources.configuration)
            try imports.applyConfiguration(authorization.filtering(sources.configuration), into: model)
            appliedSourceAuthorizationID = authorization.identity
            playback.validateAuthorization()
            multiview.validateAuthorization()
            sourceApplicationFailed = false
            updatePlaybackAvailability()
            return true
        } catch {
            sourceApplicationFailed = true
            externalPlayback = nil
            multiview.setActive(false)
            playback.stop()
            updatePlaybackAvailability()
            return false
        }
    }

    private func refreshSourceAuthority() {
        guard let sources else { return }
        let previousConfiguration = sources.configuration
        sources.reload()
        guard sources.hasLoaded else {
            sourceApplicationFailed = true
            updatePlaybackAvailability()
            return
        }
        let previous = appliedSourceAuthorizationID
        guard applySourceConfiguration() else { return }
        if previous != appliedSourceAuthorizationID || previousConfiguration != sources.configuration {
            loadedRequest = nil
            reloadRequest &+= 1
        }
    }

    private func browseToolbar(_ layout: PrototypePreviewLayout) -> some View {
        PrototypeBrowseToolbar(
            model: model, active: $controlsActive,
            focusRequest: toolbarFocusRequest,
            compact: layout.contentFrame.width < 650,
            isSearching: isSearching,
            search: { if isSearching { closeSearch() } else { openSearch() } },
            filters: { sheet = .filters },
            multiviews: multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil
        )
        .modifier(LiveTVMultiviewGuideExit(
            cancel: multiviewSelection == nil ? nil : finishMultiviewSelection))
        .prototypeFocusGate(blocksBrowseControls)
    }

    private func browsingContent(_ layout: PrototypePreviewLayout) -> some View {
        browsingLayout(layout)
            .environment(\.liveTVGlassLayout, layout.glass)
    }

    private func browsingLayout(_ layout: PrototypePreviewLayout) -> some View {
        PrototypeBrowseLayout(
            layout: layout, extendsGuideToEdges: !isSearching
        ) {
            browsingHeader(layout)
        } sidebar: {
            // The glass guide never reveals the category pane. Avoid mounting its menus,
            // focus controls and category list; a temporarily collapsed pane still stays live.
            if !Self.hidesCategorySidebar {
                browsingSidebar
            }
        } guide: {
            VStack(spacing: PrototypeLayout.toolbarGuideGap) {
                #if os(tvOS)
                if layout.availableSidebarWidth == 0 {
                    browseToolbar(layout)
                }
                #endif
                if isSearching {
                    #if os(tvOS)
                    searchScopePicker
                    #endif
                    searchResults(closeSearch: closeSearch, layout: layout)
                } else if showsChannelList {
                    #if os(tvOS)
                    channelList(layout)
                    #else
                    mobileChannelList
                        .environment(\.liveTVGuideHeadingTitle, smartGuideTitle)
                        .modifier(PrototypeMobileGuideSheet(
                            overPicture: hasPictureFrame, closed: UIDevice.current.userInterfaceIdiom == .pad))
                    #endif
                } else {
                    guideBrowser(
                        closeSearch: closeSearch,
                        leadingExit: !Self.hidesCategorySidebar && layout.availableSidebarWidth > 0
                            && categorySidebarCollapsed ? revealCategories : nil
                    )
                    #if os(iOS)
                    .modifier(PrototypeMobileGuideSheet(
                        overPicture: hasPictureFrame, closed: UIDevice.current.userInterfaceIdiom == .pad))
                    #endif
                    .prototypeFocusGate(usesNativeFullscreen && controlsActive && !categorySidebarCollapsed)
                }
            }
        }
    }

    @ViewBuilder
    private var browsingSidebar: some View {
        Group {
            if isInitialCatalogLoading {
                PrototypeLoadingSidebar()
            } else {
                PrototypeBrowseSidebar(
                    model: model, configuration: browseConfiguration, active: $controlsActive,
                    lastFocusedControl: $sidebarLastFocusedControl,
                    focusRequest: toolbarFocusRequest, isSearching: isSearching,
                    categoryFocusRequest: categoryFocusRequest,
                    restoresCategoryFocus: sidebarRestoresCategoryFocus,
                    isRevealing: categorySidebarRevealing,
                    search: { if isSearching { closeSearch() } else { openSearch() } },
                    enterGuide: enterGuide,
                    selectSource: selectBrowseSource,
                    addSource: { sheet = .addSource },
                    selectCategory: { showCategory($0, enteringGuide: false) },
                    multiviews: multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil,
                    manageChannels: multiviewSelection == nil ? { sheet = .organization } : nil
                )
                .modifier(LiveTVMultiviewGuideExit(
                    cancel: multiviewSelection == nil ? nil : finishMultiviewSelection))
            }
        }
        .prototypeFocusGate(blocksBrowseControls)
        #if os(tvOS)
        .prototypeFocusGate(!controlsActive && !model.guideChannels.isEmpty)
        #endif
    }

    @ViewBuilder
    private func browsingHeader(_ layout: PrototypePreviewLayout) -> some View {
        #if os(iOS)
        if layout.heroHeight > 0 {
            // The tvOS glass hero over the picture: what the selected cell (or the playing channel) has on, and its buttons.
            LiveTVGuideHeroSlot(selection: heroSelection) {
                let channel = heroChannel, program = heroProgram
                return PrototypePreviewHero(
                    channel: channel, program: program, layout: layout,
                    watch: { if let id = heroChannel?.id { tune(id) } },
                    watchTitle: multiviewSelection?.title,
                    isLoading: isInitialCatalogLoading,
                    glass: mobileGlassHeroInputs(channel: channel, program: program, layout: layout)
                )
            }
            .disabled(blocksBrowseControls)
        }
        #else
        ZStack(alignment: .bottomLeading) {
            LiveTVGuideHeroSlot(selection: heroSelection) {
                let channel = heroChannel, program = heroProgram
                return PrototypePreviewHero(
                    channel: channel, program: program, layout: layout,
                    watch: { if let id = heroChannel?.id { tune(id) } },
                    watchTitle: multiviewSelection?.title,
                    isLoading: isInitialCatalogLoading,
                    activityLabel: previewActivity?.channelID == channel?.id ? previewActivity?.label : nil,
                    glass: glassHeroInputs(channel: channel, program: program)
                )
            }
            .opacity(isSearching ? 0 : 1)
            .allowsHitTesting(!isSearching)
            .accessibilityHidden(isSearching)
            // The guide, not the heading, takes entry focus (the first programme cell).
            .disabled(blocksBrowseControls || heroHoldsBackFocus)
        }
        .frame(height: layout.heroHeight, alignment: layout.heroAlignment)
        #endif
        if let multiviewSelection {
            LiveTVMultiviewGuideSelectionHeader(
                selection: multiviewSelection, cancel: finishMultiviewSelection)
        }
        if !isSearching {
            LiveTVGuideHeroSlot(selection: heroSelection) {
                Group {
                    if heroIsGuideOnly {
                        Text("Guide only · This server's Live TV playback mode isn't supported yet.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
        if blockedPlaylistCount > 0 && !isSearching {
            Text("Some IPTV sources need parental approval in Sources.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }
        if let issue = libraryGuideIssue ?? libraryIssue, !isSearching {
            HStack {
                Text(issue.message)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                if let reloadLibrary {
                    Button("Retry Plozz channels", action: reloadLibrary)
                        .buttonStyle(PrototypeButtonStyle())
                }
            }
            if let pendingScanOfferSourceID, !isSearching {
                LiveTVScanImportOffer(
                    coordinator: scanBinding.coordinator, sourceID: pendingScanOfferSourceID,
                    skip: { self.pendingScanOfferSourceID = nil }
                )
            }
        }
    }

    private func guideBrowser(
        closeSearch: @escaping () -> Void, leadingExit: (() -> Void)? = nil
    ) -> some View {
        PrototypeBrowser(
            model: model, imports: imports,
            lineupNotice: model.favoriteFilters.selectedFilter.flatMap { lineup.missingCountryNoticeResource(forTagIDs: $0.tagIDs) },
            selection: heroSelection,
            railActive: $controlsActive, hasFocus: $guideHasFocus,
            topRequest: topRequest, topRequestMovesFocus: topRequestMovesFocus, nowRequest: nowRequest, guideOffset: $guideOffset,
            timeAnchor: $timeAnchor, timelineOffset: $timelineOffset,
            restoreFocusRequest: preview.focusRestoreRequest,
            isPresented: isActive && isGuidePresented && sheet == nil,
            isRestoringFocus: preview.isRestoringGuideFocus,
            restoresPlaybackFocus: preview.restoresPlaybackFocus, guideFocusMayScroll: preview.guideFocusMayScroll,
            watchOrigin: preview.watchOrigin,
            focusRestored: {
                preview.completeGuideFocusRestore($0, focusedChannelID: selectedChannelID)
            },
            tune: { tune($0.channelID, origin: $0) },
            details: { sheet = .program($0) }, openControls: openSearch,
            openSources: { sheet = .sources }, openGuideTime: { sheet = .guideTime },
            openToolbar: usesNativeFullscreen && !isSearching && multiviewSelection == nil
                && !hasPendingWatch ? nil : {
                #if os(tvOS)
                let toHeading = guideLeadingExit(fallback: nil)
                #else
                let toHeading: (() -> Void)? = nil
                #endif
                switch LiveTVPrototypeGuideBrowseBack.resolve(
                    hasPendingWatch: hasPendingWatch,
                    isRestoringFocus: preview.isRestoringGuideFocus, isSearching: isSearching,
                    isSelectingMultiview: multiviewSelection != nil, headingAvailable: toHeading != nil
                ) {
                case .cancelWatch: cancelPendingWatch()
                case .ignore: break
                case .closeSearch: closeSearch()
                case .finishMultiviewSelection: finishMultiviewSelection()
                case .focusHeading:
                    TVBackDiagnostics.notice("guide back: guide -> heading")
                    toHeading?()
                case .focusToolbar:
                    controlsActive = true
                    sidebarRestoresCategoryFocus = false
                    categorySidebarCollapsed = false
                    toolbarFocusRequest &+= 1
                }
            },
            isLoading: isInitialCatalogLoading,
            loadFailed: interruptedRequest == reloadRequest || imports.catalogPhase == .failed || libraryIssue != nil || libraryGuideIssue != nil,
            reload: { reloadLibrary?(); requestCatalogRefresh() },
            openChannelManagement: { sheet = .organization },
            hideChannel: hideChannel,
            selectionAction: multiviewSelection?.title,
            selectedChannelIDs: multiviewSelection == nil ? [] : Set(multiview.panes.compactMap { $0.channel?.id }),
            libraryCatalog: libraryCatalogRevision,
            loadLibraryGuide: publishLibraryGuide,
            openLibraryItem: onOpenTitle == nil ? nil : openLibraryItem,
            leadingExit: guideLeadingExit(fallback: leadingExit),
            topExit: guideTopExit,
            plateRequest: guidePlateRequest,
            previewChannel: previewChannelSelection,
            onChannelSelect: glassChannelSelect,
            onProgramHold: glassProgramHold,
            onProgramRemind: guideProgramRemind
        )
        .environment(\.liveTVGuideDensity, guideDensity)
        #if os(tvOS)
        // The first time (5:00) shows in search, and beside a Smart Guide name short enough to leave room for it.
        .environment(\.liveTVRulerShowsLeadingTime,
                     isSearching || PrototypeGlassHeading.captionLeavesFirstTime(glassHeadingTitle, glass: glassLayout))
        #else
        .environment(\.liveTVRulerShowsLeadingTime, isSearching)
        .environment(\.liveTVGuideHeadingTitle, isSearching ? nil : smartGuideTitle)
        #endif
    }

    /// G7: Select on a later programme (tvOS), or Remind Me in its menu (iOS), is a reminder, not its details.
    private var guideProgramRemind: ((LiveTVPrototypeChannel, LiveTVPrototypeProgram) -> Void)? {
        { _, program in remind(program) }
    }

    /// Remind Me in Program details (iPhone and iPad search). tvOS reminds from the glass search and guide instead.
    private var sheetRemind: ((LiveTVPrototypeProgram) -> Void)? {
        #if os(iOS)
        { remind($0) }
        #else
        nil
        #endif
    }

    /// G7 and I1: the first reminder of the session opens "Turn On Reminders"; afterwards Select toggles the programme's reminder
    /// (one per start time: another at the same time is moved here). UI and session state only: nothing is scheduled.
    private func remind(_ program: LiveTVPrototypeProgram) {
        guard LiveTVProgramPhase(program: program, now: model.now) == .upcoming else { return }
        switch model.reminders.select(program) {
        case .needsSetup:
            reminderSetupProgram = program
            #if os(tvOS)
            glassTransition(.openReminderSetup(channelID: program.channelID, programID: program.id))
            #else
            // Replaces the channel info sheet when it was opened from there.
            sheet = .reminderSetup(program)
            #endif
        case let .changed(change):
            announceReminder(change, for: program)
        }
    }

    /// S4: Turn On turns reminders on, sets this programme's reminder and closes the sheet onto the cell it came from.
    private func turnOnReminders() {
        guard let program = reminderSetupProgram else {
            closeReminderSetup()
            return
        }
        let change = model.reminders.turnOn(setting: program)
        closeReminderSetup()
        announceReminder(change, for: program)
    }

    private func closeReminderSetup() {
        #if os(tvOS)
        glassTransition(.back)
        #else
        reminderSetupProgram = nil
        sheet = nil
        #endif
    }

    private func announceReminder(_ change: LiveTVReminders.Change, for program: LiveTVPrototypeProgram) {
        let toast = LiveTVReminderToast.make(for: change, entry: .init(program), locale: locale)
        statusPresenter?.present(icon: toast.icon, text: toast.text)
    }

    #if os(tvOS)
    private var glassChannelSelect: ((LiveTVPrototypeChannel) -> Void)? {
        { channel in
            infoOpenedFromButton = false
            infoProgramID = nil
            glassTransition(.openRightPanel(channelID: channel.id))
        }
    }

    /// Hold Select on any programme, plate or channel-list card: that channel's menu at the held item (Watch, Add to Multiview,
    /// Add to / Remove from Favorites, Channel Details, Change Logo). The Smart Guide list is the menu row's Smart Guide button.
    private var glassProgramHold: ((LiveTVPrototypeChannel, LiveTVPrototypeProgram?, CGRect) -> Void)? {
        { channel, program, frame in
            glassCellFrame = frame
            glassTransition(.openContext(channelID: channel.id, programID: program?.id))
        }
    }
    #else
    private var glassChannelSelect: ((LiveTVPrototypeChannel) -> Void)? { nil }
    private var glassProgramHold: ((LiveTVPrototypeChannel, LiveTVPrototypeProgram?, CGRect) -> Void)? { nil }
    #endif

    private var previewChannelSelection: ((LiveTVGuideRowID) -> Void)? {
        #if os(iOS)
        { row in
            leaveSearchForChannel(row.channelID)
            tune(row.channelID, origin: row, expandsPlayer: false)
        }
        #else
        nil
        #endif
    }

    private var guidePlateRequest: Binding<PrototypeGuidePlateRequest?>? {
        #if os(tvOS)
        if isSearching || glassPresentation.trapsFocus { return nil }
        return $horizontalPlateRequest
        #else
        return nil
        #endif
    }

    private func guideLeadingExit(fallback: (() -> Void)?) -> (() -> Void)? {
        #if os(tvOS)
        guard LiveTVPrototypeBackAction.canReachHeading(
            guideFocused: guideHasFocus, hasPlate: guidePlateRequest != nil,
            holdingEntryFocus: heroHoldsBackFocus, blocked: blocksBrowseControls || isSearching || glassPresentation.trapsFocus
        ) else { return nil }
        return { menuRowFocus = menuRowEntryStop }
        #else
        return fallback
        #endif
    }

    /// Up from the guide's first row: the menu row's heading (G4), under the same conditions as Left from a plate.
    private var guideTopExit: (() -> Void)? {
        #if os(tvOS)
        guideLeadingExit(fallback: nil)
        #else
        nil
        #endif
    }

    private func revealCategories() {
        guard activity.acceptsInteraction, !isSearching, !preview.isRestoringGuideFocus,
              sheet == nil, !needsPreviewChoice else { return }
        sidebarRestoresCategoryFocus = true
        categoryFocusRequest &+= 1
        let request = categoryFocusRequest
        categorySidebarRevealing = true
        withAnimation(reduceMotion ? nil : PrototypeLayout.sidebarAnimation, completionCriteria: .removed) {
            categorySidebarCollapsed = false
            controlsActive = true
        } completion: {
            guard categoryFocusRequest == request, controlsActive, !categorySidebarCollapsed,
                  sidebarRestoresCategoryFocus, activity.acceptsInteraction,
                  !isSearching, sheet == nil, !needsPreviewChoice else { return }
            categorySidebarRevealing = false
        }
    }

    #if os(tvOS)
    private var searchScopePicker: some View {
        HStack(spacing: 14) {
            PrototypeSearchMenu(
                items: [(value: .all, title: "All"), (value: .channels, title: "Channels"), (value: .programs, title: "Programs")],
                selection: $searchScope, accessibilityIdentifier: "live-tv-search-scope")
            // 24/7 channels (one show all day) in the answer, or not. The guide's answer only: Channels lists name matches.
            if searchScope != .channels {
                PrototypeSearchMenu(
                    items: [(value: true, title: "Include 24/7"), (value: false, title: "Hide 24/7")],
                    selection: Binding(get: { model.searchIncludesLoopChannels }, set: { model.searchIncludesLoopChannels = $0 }),
                    accessibilityIdentifier: "live-tv-search-loops")
            }
        }
        .onChange(of: searchScope) { _, scope in
            focusedProgram = nil
            playback.focus(nil)
            if scope == .channels { model.setSearchGuide(nil) }
        }
    }

    /// The time the search guide covers: the viewer's choice, else the time the words say ("smurfs now"), else now and
    /// the next three hours.
    private var searchWindow: Binding<LiveTVSearchWindow> {
        Binding(
            get: { searchWindowChoice ?? LiveTVSearchPhrase(model.query).window ?? .standard },
            set: { searchWindowChoice = $0 }
        )
    }

    /// The guide answering the search: channels airing a programme it names in `searchWindow`, then (for All) channel-name
    /// matches.
    private func searchGuide(includesNamedChannels: Bool, closeSearch: @escaping () -> Void) -> some View {
        guideBrowser(closeSearch: closeSearch)
        .searchGuideUpdates(
            model: model, imports: imports, query: model.query, window: searchWindow.wrappedValue,
            includesNamedChannels: includesNamedChannels)
        .onChange(of: LiveTVSearchPhrase(model.query).window) { _, _ in
            // Saying a time in the words ("… tonight") overrides the one picked before.
            searchWindowChoice = nil
        }
    }
    #endif

    #if os(tvOS)
    /// The channel list (`LiveTVGlassChannelList`): the channels the guide would show, Select watching one.
    private func channelList(_ layout: PrototypePreviewLayout) -> some View {
        LiveTVGlassChannelList(
            channels: model.visibleChannels, model: model, layout: layout, selection: heroSelection,
            hasFocus: $guideHasFocus, plateRequest: guidePlateRequest, exit: guideTopExit, hasCaptionBand: !isSearching,
            watch: { tune($0.id, origin: LiveTVGuideRowID(channelID: $0.id)) },
            hold: glassProgramHold.map { hold in { channel, frame in hold(channel, nil, frame) } }
        )
    }
    #endif

    @ViewBuilder
    private func searchResults(closeSearch: @escaping () -> Void, layout: PrototypePreviewLayout) -> some View {
        #if os(iOS)
        if isInitialCatalogLoading || model.channels.isEmpty {
            guideBrowser(closeSearch: closeSearch)
        } else {
            PrototypeMobileSearchResults(
                model: model, imports: imports,
                selectCategory: { category in
                    guard model.matchingCategories.contains(category) else { return }
                    showCategory(category)
                },
                watch: { channel in
                    guard model.programmeSearchChannelIDs.contains(channel.id) else { return }
                    leaveSearchForChannel(channel.id)
                    tune(channel.id, expandsPlayer: false)
                },
                details: { sheet = .program($0) }
            )
        }
        #else
        if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Nothing to answer yet: no guide until there are words.
            Color.clear
        } else if searchScope != .channels {
            // All and Programs: the guide of channels airing a match; All adds the channels whose name matches. The channel
            // list searches the same way, so a match looks the same whichever way the guide is shown.
            searchGuide(includesNamedChannels: searchScope == .all, closeSearch: closeSearch)
        } else {
            VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
                if !model.matchingCategories.isEmpty {
                    PrototypeCategorySearchResults(categories: model.matchingCategoryResults) { category in
                        guard model.matchingCategories.contains(category) else { return }
                        pendingSearchCategory = category
                        closeSearch()
                    }
                }
                guideBrowser(closeSearch: closeSearch)
            }
        }
        #endif
    }

    private var hidesAppNavigation: Bool {
        #if os(tvOS)
        if multiview.isEnabled { return isActive }
        // A tray or context menu over playback, and the guide's own pages (Smart Guides, the filter editor, Set Up My Channels)
        // always, leave only the picture (or the plain background) and the popup: the shell rail hides through the same
        // `onExpandedChange` path as full-screen playback and returns when the popup closes.
        if isActive, glassPresentation.hidesAppSidebar(isPlaying: isPlayingBehindGuide) { return true }
        // Faded for inactivity, only the picture remains: the rail goes with the guide and returns with it.
        if isActive, guideIdle.isFaded { return true }
        return preview.suppressesNavigation(isActive: isActive, isSearching: isSearching)
        #else
        if showingMultiview { return isActive }
        return preview.suppressesNavigation(isActive: isActive)
        #endif
    }

    private var showingMultiview: Bool { multiview.isEnabled && multiviewSelection == nil }
    private var usesMultiviewLayout: Bool {
        showingMultiview || (isMultiviewWorkspace && multiview.panes.count > 1)
    }
    private var isMultiviewWorkspace: Bool {
        #if os(tvOS)
        multiview.isEnabled
        #else
        false
        #endif
    }
    private var isGuidePresented: Bool { !showingMultiview && !presentsExpandedPlayer }

    /// Watch from the guide leaves the guide up, with the channel starting under it, until the channel's first frame
    /// is on screen; the full-screen player then takes over. Otherwise the player stood empty and black for the
    /// seconds a stream takes to start. Back meanwhile cancels the channel. Channel changes inside the full-screen
    /// player, multiview and other platforms are unchanged.
    private var holdsGuideForFirstFrame: Bool {
        #if os(tvOS)
        LiveTVFirstFrameHold.holdsGuide(
            isExpanded: preview.isExpanded, isMultiview: multiview.isEnabled,
            playerRevealed: revealedExpandedPlayer,
            preparationID: playback.preparation.current?.id, framedPreparationID: framedPreparationID)
        #else
        false
        #endif
    }

    /// The full-screen player is what the viewer sees (`preview.isExpanded` once the first frame allows it).
    private var presentsExpandedPlayer: Bool { preview.isExpanded && !holdsGuideForFirstFrame }

    /// Back while a channel is starting from the guide: a Watch still being prepared, or one held for its first frame.
    private var hasPendingWatch: Bool { playback.pendingWatchChannelID != nil || holdsGuideForFirstFrame }

    private func cancelPendingWatch() {
        if holdsGuideForFirstFrame {
            leavePlaybackForGuide()
        } else {
            playback.cancelWatch()
        }
    }

    private func beginMultiviewSelection(_ selection: LiveTVMultiviewSelection) {
        guard activity.acceptsInteraction, multiview.isEnabled else { return }
        multiviewSelection = selection
        returnToGuide()
        if !preview.isRestoringGuideFocus { enterGuide() }
    }

    private func finishMultiviewSelection() {
        preview.completeGuideFocusRestore(preview.focusRestoreRequest, focusedChannelID: selectedChannelID)
        controlsActive = false
        multiviewSelection = nil
        finishSinglePictureMultiview()
    }

    private func toggleMultiviewFavorite() {
        if let favorite = model.favoriteMultiviews.first(where: multiview.matches) {
            if model.removeMultiviewFavorite(favorite.id) { TouchFeedback.shared.emit(.confirmation) }
        } else if let favorite = multiview.favoriteSnapshot() {
            if model.saveMultiviewFavorite(favorite) { TouchFeedback.shared.emit(.confirmation) }
        } else {
            multiviewFavoriteIssue = "Wait for the channels to load before saving this Multiview."
        }
    }

    private func restoreMultiviewFavorite(_ favorite: LiveTVMultiviewFavorite) {
        guard activity.acceptsInteraction else { return }
        guard multiview.restore(favorite, from: model.channels),
              let first = favorite.channelIDs.first else { return }
        updatePlaybackAvailability()
        preview.watch(first)
        finishSinglePictureMultiview()
    }

    private var blocksBrowseControls: Bool {
        #if os(tvOS)
        if !preview.hasRequestedInitialGuideFocus, !guideHasFocus, menuRowFocus == nil,
           model.guideChannels.first != nil || imports.catalogPhase == .idle || imports.catalogPhase == .loading {
            return true
        }
        #endif
        return preview.isRestoringGuideFocus
    }

    #if os(tvOS)
    /// A pending provider refresh must not trap Back on a focused row.
    private var heroHoldsBackFocus: Bool {
        !heroAcceptsFocus && imports.catalogPhase == .loading && !model.guideChannels.isEmpty
    }
    #endif

    private func focusInitialChannelIfNeeded() {
        #if os(tvOS)
        if startsWithCategories && preview.requestInitialCategoryFocus(
            isActive: isActive, hasOverlay: isSearching || sheet != nil || needsPreviewChoice
        ) {
            controlsActive = true
            sidebarRestoresCategoryFocus = true
            categoryFocusRequest &+= 1
            return
        }
        guard let row = preview.requestInitialGuideFocus(
            isActive: isActive, hasOverlay: isSearching || sheet != nil || needsPreviewChoice,
            preferredRow: selectedRowID ?? imports.restoredGuideViewport.map { $0.focus ?? $0.anchor }
        ) else { return }
        selectedRowID = row
        selectedChannelID = row.channelID
        focusedProgram = nil
        controlsActive = false
        initialFocusGoesToHeading = true
        #endif
    }

    /// The category sidebar has no place on the tvOS glass screen: the guide takes the full width.
    private static var hidesCategorySidebar: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    /// A video picture is mounted under the guide (a preview, a pending Watch or multiview).
    private var hasMountedPicture: Bool {
        playback.preparation.current != nil || playback.pendingWatchChannelID != nil
            || multiview.panes.contains { $0.preparation.current != nil }
    }

    /// A picture is actually on screen under the guide: its first frame has been shown. While a channel is still starting
    /// (Watch holds the guide for the first frame) there is only black behind the guide, so it keeps the look it has
    /// without a picture rather than turning to clear glass and scrims over nothing.
    private var hasPictureFrame: Bool {
        guard let framedPreparationID else { return false }
        return playback.preparation.current?.id == framedPreparationID
            || multiview.panes.contains { $0.preparation.current?.id == framedPreparationID }
    }

    /// The layout the guide is placed with. The same with or without a picture playing: the guide has no sheet to sit on, so
    /// starting playback must not move, resize or re-row it.
    private var guideGlassLayout: LiveTVGlassLayout {
        #if os(tvOS)
        showsChannelList && !isSearching ? glassLayout.withChannelList() : glassLayout
        #else
        glassLayout
        #endif
    }

    /// The channel list in place of the guide: chosen in Settings, or the lineup has no guide at all. Choosing channels for
    /// Multiview keeps the guide, which marks the channels already chosen.
    private var showsChannelList: Bool {
        guard multiviewSelection == nil else { return false }
        return LiveTVGuideDisplay.shown(
            preferred: preferredGuideDisplay, hasNoGuide: imports.guideAvailability == .none) == .channelList
    }

    /// The guide has rows to put on its sheet: the channel list's cards, or the guide's rows.
    private var hasGuideSheetContent: Bool {
        showsChannelList ? !model.visibleChannels.isEmpty : !model.guideRowIDs.isEmpty
    }

    #if os(tvOS)
    /// A picture plays under the guide and the system glass can carry it: the times and rows sit on one glass sheet and the dark edge
    /// scrims give way to Plozz's own. Reduce Transparency, increased contrast and tvOS before 26 keep the scrims.
    private var usesGuideSheet: Bool {
        var sdkHasLiquidGlass = false
        if #available(tvOS 26.0, *) { sdkHasLiquidGlass = true }
        return PrototypePlayingGlass.usesSDKGlass(
            hasPicture: hasPictureFrame, isMultiview: multiview.isEnabled, reduceTransparency: reduceTransparency,
            increasedContrast: colorContrast == .increased, sdkHasLiquidGlass: sdkHasLiquidGlass)
    }

    private var showsIdleBackdrop: Bool {
        PrototypePlayingGlass.showsIdleBackdrop(
            guideVisible: isGuidePresented && showsGuideFrost && !isSearching && hasGuideSheetContent,
            hasMountedPicture: hasMountedPicture,
            retainingPicture: multiview.panes.contains { $0.preparation.retainedForReplacement != nil })
    }

    /// The rows sit on the frosted sheet, with or without a picture (see `PrototypePlayingGlass.showsGuideFrost`).
    private var showsGuideFrost: Bool {
        PrototypePlayingGlass.showsGuideFrost(
            isMultiview: multiview.isEnabled, reduceTransparency: reduceTransparency,
            increasedContrast: colorContrast == .increased)
    }

    private func requestPlateFromMenuRow(_ request: PrototypeGuidePlateRequest) {
        guard isActive, isGuidePresented, sheet == nil, !preview.isRestoringGuideFocus,
              guidePlateRequest != nil, pinnedSidebarInteraction?.railIsExpanded != true else { return }
        // Native menu-row focus can coexist with the legacy category/toolbar gate.
        // Release it before the browser consumes Down's plate request.
        controlsActive = false
        horizontalPlateRequest = request
    }

    /// Up from the guide's first row, and Back from it, land on the menu row's first stop: Watch (else the first button there is).
    private var menuRowEntryStop: LiveTVMenuRowItem {
        let actions = LiveTVHeroActions(
            program: heroProgram, isPlayingChannel: heroChannel?.id != nil && heroChannel?.id == model.playingChannelID,
            now: model.now)
        return LiveTVMenuRowNavigation.items(
            hasChannel: heroChannel != nil,
            showsMultiview: actions.showsMultiview && multiviewSelection == nil,
            primary: actions.primary,
            watchIsEnabled: heroChannel?.eventSlot?.isIdle != true
        ).first ?? .smartGuide
    }

    private func glassHeroInputs(
        channel: LiveTVPrototypeChannel?, program heroProgram: LiveTVPrototypeProgram?
    ) -> PrototypeGlassHeroInputs {
        let channelID = channel?.id
        return PrototypeGlassHeroInputs(
            headingTitle: glassHeadingTitle,
            isFiltered: model.selectedFavoriteFilterID != nil || model.category != nil,
            isHeadingOpen: glassPresentation.showsFilterList || glassPresentation == .favouriteFilters || glassPresentation == .lineup,
            openHeading: { glassTransition(.toggleQuickMenu) },
            openSearch: { openSearch() },
            reportSmartGuideFrame: { smartGuideFrame = $0 },
            focusScope: glassFocusScope,
            prefersFocus: glassReturnsFocusToHeading,
            navigation: .init(
                focus: $menuRowFocus,
                openSidebar: pinnedSidebarInteraction.map { interaction in { interaction.requestOpen() } },
                requestPlate: requestPlateFromMenuRow
            ),
            isPlaying: channelID != nil && channelID == model.playingChannelID,
            now: model.now,
            isFavorite: channelID.map { model.favoriteIDs.contains($0) } ?? false,
            toggleFavorite: { if let channelID { model.toggleFavoriteWithFeedback(channelID) } },
            multiview: multiviewSelection == nil ? { presentSheetAfterGlassCloses(.multiviewFavorites) } : nil,
            info: {
                if let channelID {
                    infoOpenedFromButton = true
                    // I1: the panel headlines the focused programme when it starts later (its Select is a reminder).
                    infoProgramID = heroProgram.flatMap {
                        $0.channelID == channelID && LiveTVProgramPhase(program: $0, now: model.now) == .upcoming ? $0.id : nil
                    }
                    glassTransition(.openRightPanel(channelID: channelID))
                }
            },
            hasReminder: heroProgram.map { model.reminders.contains(channelID: $0.channelID, programID: $0.id) } ?? false,
            glassBacking: usesGuideSheet,
            hidesDetails: showsChannelList,
            awaitsListings: heroProgram == nil && channel.map {
                let state = imports.gapState(for: $0)
                return state == .loading || state == .unrequested
            } ?? false
        )
    }

    /// The panels above the guide: tray, right channel panel and context menu.
    /// Pure views; this screen owns what they present and what their entries do.
    @ViewBuilder
    private func glassPresentationLayer(canvas: CGSize) -> some View {
        ZStack {
            LiveTVPrototypeGlassScrim(dimming: glassPresentation.dimming, reduceTransparency: reduceTransparency)
            glassPanel(canvas: canvas)
        }
        .frame(width: canvas.width, height: canvas.height)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: glassPresentation.dimming)
    }

    @ViewBuilder
    private func glassPanel(canvas: CGSize) -> some View {
        switch glassPresentation {
        case .none, .rail:
            EmptyView()
        case .favouriteFilters:
            // Laid out in 1080p units and drawn scaled, like the tray. It opens where the tray's heading was: its "‹ title" row takes
            // the heading's place, 14 pt (1080p) above the pill (mockup `y = head.top − 14`), at the tray's top.
            let scale = glassLayout.uiScale
            let top = (PrototypeGlassHeading.centerY(glassLayout) - glassLayout.ui(54.5 - PrototypeGlassHeading.height / 2)) / scale
            let size = LiveTVGlassFavouriteFiltersPlan.size(rowCount: model.favoriteFilterList.count, maxHeight: canvas.height / scale - top - 30)
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassFavouriteFiltersPage(
                    model: model, top: top, canvasHeight: canvas.height / scale, preferredFocusID: filtersPageFocusID,
                    onNew: {
                        filtersPageFocusID = LiveTVGlassFavouriteFiltersPlan.newRowID
                        glassTransition(.openTagPicker(editing: nil))
                    },
                    onEdit: { id in
                        filtersPageFocusID = id
                        glassTransition(.openTagPicker(editing: id))
                    },
                    onBack: { glassTransition(.back) })
            }
            .position(x: glassLayout.headingLeadingX - glassLayout.ui(16) + size.width * scale / 2, y: top * scale + size.height * scale / 2)
            .frame(width: canvas.width, height: canvas.height)
        case .lineup:
            // The whole screen with the same margin all round, as the tag sheet: each section's name beside its chips.
            let scale = glassLayout.uiScale
            let margin = LiveTVGlassTagSheetMetrics.margin
            let size = LiveTVGlassTagSheetMetrics.size(canvas: canvas, scale: scale)
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassLineupSheet(state: lineup, size: size, onApply: applyGlassLineup, onBack: backFromGlassLineup)
            }
            .position(x: margin + size.width * scale / 2, y: margin + size.height * scale / 2)
            .frame(width: canvas.width, height: canvas.height)
        case let .tagPicker(editing, _):
            // The whole screen with the same margin all round (mockup `tagLayout`), in 1080p units drawn scaled.
            let scale = glassLayout.uiScale
            let margin = LiveTVGlassTagSheetMetrics.margin
            let size = LiveTVGlassTagSheetMetrics.size(canvas: canvas, scale: scale)
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassTagPicker(
                    model: model, size: size, editingID: editing,
                    onSave: { saveGlassFilter($0, name: $1, editing: editing) },
                    onDelete: editing.map { id in { deleteGlassFilter(id) } },
                    onBack: { glassTransition(.back) })
            }
            .position(x: margin + size.width * scale / 2, y: margin + size.height * scale / 2)
            .frame(width: canvas.width, height: canvas.height)
        case .quickMenu, .filterOptions, .filterMove:
            filterListPanel(canvas: canvas)
        case let .rightPanel(channelID):
            if let content = glassChannelPanelContent(channelID) {
                LiveTVGlassChannelPanel(
                    content: content,
                    canvasHeight: canvas.height,
                    onWatch: { glassTransition(.close); tune(channelID) },
                    onMultiview: { presentSheetAfterGlassCloses(.multiviewFavorites) },
                    onToggleFavorite: { model.toggleFavoriteWithFeedback(channelID) },
                    onChangeLogo: content.canChangeLogo ? {
                        guard let channel = model.channel(id: channelID) else { return }
                        presentSheetAfterGlassCloses(.changeLogo(channel))
                    } : nil,
                    onRemind: content.reminder == nil ? nil : {
                        if let program = glassInfoPrograms(channelID).headline { remind(program) }
                    },
                    onClose: { glassTransition(.back) }
                )
                .padding(.trailing, glassLayout.panelMargin)
                // As in the mockup: the panel is as tall as its content and centred between the screen's margins.
                .frame(width: canvas.width, height: canvas.height, alignment: .trailing)
            }
        case .reminderSetup:
            // Centred over the dimmed guide (mockup `.sheet`), laid out in 1080p units and drawn scaled.
            let scale = glassLayout.uiScale
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassReminderSetupSheet(
                    lead: model.reminders.lead, action: model.reminders.action,
                    onCycleLead: { model.reminders.cycleLead() }, onCycleAction: { model.reminders.cycleAction() },
                    onTurnOn: turnOnReminders, onNotNow: { glassTransition(.back) })
            }
            .frame(width: canvas.width, height: canvas.height, alignment: .center)
        case let .context(channelID, programID):
            let entries = glassContextEntries(channelID, programID: programID)
            // Placed in 1080p units and drawn scaled, like the tray.
            let scale = glassLayout.uiScale
            let origin = LiveTVGlassContextMenuGeometry.origin(
                forCellFrame: CGRect(
                    x: glassCellFrame.minX / scale, y: glassCellFrame.minY / scale,
                    width: glassCellFrame.width / scale, height: glassCellFrame.height / scale),
                canvas: CGSize(width: canvas.width / scale, height: canvas.height / scale), entryCount: entries.count)
            LiveTVGlassUnitScale(scale: scale) {
                LiveTVGlassContextMenu(
                    entries: entries,
                    onSelect: { selectGlassContextEntry($0, channelID: channelID, programID: programID) },
                    onClose: { glassTransition(.back) }
                )
                .fixedSize()
            }
            .position(x: (origin.x + LiveTVGlassListMetrics.contextMenu.width / 2) * scale,
                      y: (origin.y + LiveTVGlassContextMenuGeometry.height(entryCount: entries.count) / 2) * scale)
            .frame(width: canvas.width, height: canvas.height)
        }
    }

    /// The only writer of `glassPresentation`. An event that is invalid for the current
    /// presentation is dropped (and logged in DEBUG); focus returns to the anchor when a
    /// presentation closes, because the guide behind it was out of the focus chain.
    private func glassTransition(_ event: LiveTVPrototypeGlassEvent) {
        #if os(tvOS)
        // A `.rail` the shell no longer shows would refuse every open: the shell's live state decides.
        if let interaction = pinnedSidebarInteraction, glassPresentation == .rail, event != .railOpened, event != .railClosed,
           !interaction.railIsExpanded {
            TVBackDiagnostics.notice("glass stale rail cleared before \(String(describing: event))")
            glassPresentation = .none
        }
        #endif
        let previous = glassPresentation
        guard let next = previous.applying(event, canPresent: glassCanPresent) else {
            if let reason = previous.dropReason(of: event, canPresent: glassCanPresent) {
                TVBackDiagnostics.notice("event=glassInputDropped reason=\(reason) input=\(String(describing: event)) state=\(String(describing: previous)) active=\(isActive) sheet=\(sheet != nil) expandedPicture=\(preview.isExpanded) multiview=\(multiview.isEnabled) intro=\(showsPreviewIntroduction)")
            }
            return
        }
        glassPresentation = next
        // The tray remembers its opener only while it is being returned to; a fresh opening starts at the top.
        if next == .none {
            quickMenuReturnFocusID = nil
            filterOptionsConfirmsDelete = false
            infoProgramID = nil
            reminderSetupProgram = nil
        }
        TVBackDiagnostics.notice("glass event=\(String(describing: event)) \(String(describing: previous)) -> \(String(describing: next))")
        // The rail stays out of the focus chain while a panel is open and until focus is back in the page, so removing the panel's
        // focused view cannot hand focus to the sidebar (which then expands).
        if next.trapsFocus { pinnedSidebarInteraction?.setPageHoldsFocus(true) }
        if next == .none, previous.focusReturn != nil {
            let returnsToHeading = previous.focusReturn == .heading
            glassReturnsFocusToHeading = returnsToHeading
            // I3: the Info panel closes onto the Info button when it was opened from it. A sheet that follows takes focus itself.
            let returnsToInfoButton: Bool = if case .rightPanel = previous { infoOpenedFromButton } else { false }
            infoOpenedFromButton = false
            // S5/S4: the reminder sheet gives focus back to the programme cell that asked (the guide's own "last focused item"
            // return, as Back from the menu row uses), not to whatever the scope's default is.
            let returnsToCell: Bool = if case .reminderSetup(_, _, .guide) = previous { true } else { false }
            Task { @MainActor in
                await Task.yield()
                if returnsToCell { requestPlateFromMenuRow(.lastFocusedItem) } else { resetFocus(in: glassFocusScope) }
                glassReturnsFocusToHeading = false
                if returnsToInfoButton, sheet == nil { menuRowFocus = .info }
                // The Smart Guide panel (and what opens from it) closes onto the Smart Guide button.
                if returnsToHeading, !returnsToInfoButton, !returnsToCell, sheet == nil { menuRowFocus = .smartGuide }
                await Task.yield()
                TVBackDiagnostics.notice("glass closed: focus after reset = \(TVBackDiagnostics.focusSummary()) expectedReturn=\(String(describing: previous.focusReturn))")
                // A panel opened again meanwhile keeps its hold; only a closed page releases the sidebar.
                if !glassPresentation.trapsFocus { pinnedSidebarInteraction?.setPageHoldsFocus(false) }
            }
        } else if !next.trapsFocus {
            pinnedSidebarInteraction?.setPageHoldsFocus(false)
        }
    }

    /// The shell asks before it treats Back as its own: with search or a panel open the press closes it (and only it).
    private func performGlassPageBack(panelsOnly: Bool = false) -> Bool {
        if isSearching {
            TVBackConsumption.closePanel("search") { closeSearch() }
            return true
        }
        if panelsOnly {
            guard glassPresentation.handlesBack else { return false }
            TVBackConsumption.closePanel("page:\(String(describing: glassPresentation))") { glassBack() }
            return true
        }
        // Back on the menu row opens the rail (R6).
        if glassPresentation == .none, menuRowFocus != nil {
            performMenuRowBack()
            return true
        }
        // The shell may see the press before the guide's own exit command: Back in the guide still steps to the heading.
        if guideHasFocus, guideBackAction == .focusHeading {
            performGuideBack(.focusHeading)
            return true
        }
        guard glassPresentation.handlesBack else {
            TVBackDiagnostics.notice("page back: no panel open (presentation=\(String(describing: glassPresentation)))")
            return false
        }
        TVBackConsumption.closePanel("page:\(String(describing: glassPresentation))") { glassBack() }
        return true
    }

    /// Back on a panel. On the delete question (O2) it returns to the options, not to the list.
    private func glassBack() {
        if filterOptionsConfirmsDelete, case .filterOptions = glassPresentation {
            filterOptionsConfirmsDelete = false
        } else {
            glassTransition(.back)
        }
    }

    /// R6: Back on the menu row opens the rail, as Left from the heading does; whatever plays under the guide keeps playing.
    /// Without a rail it returns to the guide item focus came from (the same destination as Down, R4).
    private func performMenuRowBack() {
        TVBackConsumption.closePanel("menuRow") {
            if let interaction = pinnedSidebarInteraction {
                TVBackDiagnostics.notice("guide back: heading -> rail")
                interaction.requestOpen()
            } else {
                requestPlateFromMenuRow(.lastFocusedItem)
            }
        }
    }

    /// Play/Pause is the Watch action for the focused channel wherever the guide owns the press (G8, R7, I2); full-screen
    /// playback, Multiview, search and sheets keep their own (X1).
    private func performPlayPause() {
        let infoChannelID: String? = if case let .rightPanel(channelID) = glassPresentation { channelID } else { nil }
        let channel = infoChannelID.flatMap { model.channel(id: $0) } ?? heroChannel
        let program = infoChannelID != nil && channel?.id != heroChannel?.id
            ? channel.flatMap { model.currentProgram(for: $0.id) } : heroProgram
        let actions = LiveTVHeroActions(
            program: program, isPlayingChannel: channel?.id != nil && channel?.id == model.playingChannelID, now: model.now)
        let route = LiveTVPlayPauseRoute.resolve(
            isActive: isActive, showsPreviewIntroduction: showsPreviewIntroduction,
            isFullScreenPicture: preview.isExpanded, isMultiview: multiview.isEnabled,
            ownsGuide: sheet == nil && !isSearching && !blocksBrowseControls && !heroHoldsBackFocus,
            presentation: glassPresentation,
            hasWatchAction: channel != nil && actions.primary != .none)
        switch route {
        case .ignore: break
        case .multiviewPlayPause: multiview.requestPlayPause()
        case .watch:
            guard let id = channel?.id else { return }
            if infoChannelID != nil { glassTransition(.close) }
            tune(id)
        }
    }

    /// Search and sheets present only after the presentation has closed, never in its transaction.
    private func presentSheetAfterGlassCloses(_ presented: PrototypeSheet) {
        afterGlassCloses { sheet = presented }
    }

    private func afterGlassCloses(_ action: @escaping @MainActor () -> Void) {
        glassTransition(.closeForSheet)
        Task { @MainActor in
            await Task.yield()
            guard glassPresentation == .none else { return }
            action()
        }
    }

    /// Whether a presentation may open: the screen is live and nothing else owns the picture or a sheet.
    private var glassCanPresent: Bool {
        isActive && sheet == nil && !preview.isExpanded && !multiview.isEnabled && !showsPreviewIntroduction
    }

    /// The presentation's content still exists; otherwise it resets at once.
    private var glassContentIsAvailable: Bool {
        switch glassPresentation {
        // The Smart Guide list always has a row (My Channels, or a Kids profile's one list): building it here to ask would count
        // every Smart Guide on each redraw.
        case .none, .rail, .favouriteFilters, .filterOptions, .filterMove, .quickMenu: true
        case .lineup: allowsManagingChannels
        case let .tagPicker(editing, _): editing.map { id in model.favoriteFilterList.contains { $0.id == id } } ?? true
        case let .rightPanel(id), let .context(id, _), let .reminderSetup(id, _, _): model.channel(id: id) != nil
        }
    }

    /// The panel has its own width (it no longer opens over a heading pill the width of the Smart Guide's name).
    private var glassQuickMenuHeadingWidth: CGFloat { 0 }

    /// Screen point of the panel's top-left corner: the Smart Guide button's leading edge (less the panel's own inset, mockup
    /// `left - 8`) and the mockup's 236 against the button's 243 (7 above its top). Until the hero has reported the button, where the
    /// hero's row would put it.
    private var smartGuidePanelOrigin: CGPoint {
        if let frame = smartGuideFrame {
            return CGPoint(x: frame.minX - glassLayout.ui(8), y: frame.minY - glassLayout.ui(7))
        }
        return CGPoint(
            x: glassLayout.headingLeadingX + glassLayout.ui(PrototypeGlassHeading.horizontalPadding) - glassLayout.ui(8),
            y: glassLayout.heroBlockBottom - glassLayout.ui(PrototypeGlassHero.buttonHeight) - glassLayout.ui(7))
    }

    private func glassQuickMenuLayout(entries: [LiveTVGlassQuickMenuEntry]) -> LiveTVGlassQuickMenuLayout {
        LiveTVGlassQuickMenuLayout(
            entries: entries, headingWidth: glassQuickMenuHeadingWidth,
            caption: LiveTVGlassQuickMenuCaption.updated(imports.lastGuideRefresh, locale: locale))
    }

    /// L1: the search field, My Channels, the saved Smart Guides (1 to 50, scrolling), New Smart Guide, then Set Up My Channels;
    /// `query` narrows them to the names that match. A Kids profile has one list (the channels a grown-up approved). Search and
    /// Multiview are on the menu row; Set Up My Channels is also My Channels' hold option, and Edit is a filter's. There is no
    /// Events row: Live Events is a tag of a Smart Guide.
    private var glassQuickMenuEntries: [LiveTVGlassQuickMenuEntry] { glassQuickMenuEntries(query: "") }
    /// The list, and beside it the held row's options (OPTIONS) or its move mode (MOVE). Laid out at 1080p and drawn scaled
    /// (`LiveTVGlassUnitScale`). The list opens over the heading: the ticked row is centred on the heading pill (as a pop-up opens on
    /// its current choice), so the pill itself is not drawn while it is open.
    @ViewBuilder
    private func filterListPanel(canvas: CGSize) -> some View {
        let menuScale = glassLayout.uiScale
        let entries = glassQuickMenuEntries(query: smartGuideQuery)
        let layout = glassQuickMenuLayout(entries: entries)
        // The panel drops from the Smart Guide button: its leading edge on the button's, its top just above the button's (it covers the
        // button while open). Placed by the button, so the sheet keeps its place while the search words narrow it.
        let anchor = smartGuidePanelOrigin
        let left = anchor.x
        let top = anchor.y / menuScale
        let height = layout.height(available: canvas.height / menuScale - top - LiveTVGlassQuickMenuLayout.bottomMargin)
        let optionsRowID: String? = if case let .filterOptions(rowID) = glassPresentation { rowID } else { nil }
        let movingRowID: String? = if case let .filterMove(rowID) = glassPresentation { rowID } else { nil }
        let moveGap = LiveTVGlassFavouriteFiltersPlan.holdMenuGap
        LiveTVGlassUnitScale(scale: menuScale) {
            ZStack(alignment: .topLeading) {
                LiveTVGlassQuickMenu(
                    entries: entries,
                    headingWidth: glassQuickMenuHeadingWidth,
                    maxHeight: height,
                    initialFocusID: quickMenuReturnFocusID,
                    onSelect: selectGlassQuickMenuEntry,
                    onHold: holdGlassQuickMenuEntry,
                    movingID: movingRowID,
                    onMoveRow: moveGlassFilter,
                    onEndMove: { glassTransition(.back) },
                    onClose: { glassTransition(.back) },
                    query: $smartGuideQuery
                )
                // The list keeps its place while the options are up; only they take focus.
                .disabled(optionsRowID != nil)
                if let optionsRowID, let row = LiveTVFilterListRow(entryID: optionsRowID),
                   let frame = layout.frames[optionsRowID] {
                    let rowTop = frame.minY - layout.scrollOffset(focusedID: optionsRowID, height: height)
                    filterOptionsMenu(row: row)
                        .offset(x: layout.width + moveGap, y: LiveTVGlassFilterHoldMenu.top(
                            rowTop: top + rowTop, content: filterOptionsContent(row), canvasHeight: canvas.height / menuScale) - top)
                }
            }
            .frame(
                width: layout.width + (optionsRowID == nil ? 0 : moveGap + LiveTVGlassFilterHoldMenu.metrics.width),
                height: height, alignment: .topLeading)
        }
        .position(
            x: left + (layout.width
                + (optionsRowID == nil ? 0 : moveGap + LiveTVGlassFilterHoldMenu.metrics.width)) * menuScale / 2,
            y: top * menuScale + height * menuScale / 2)
        .frame(width: canvas.width, height: canvas.height)
    }

    private func filterOptionsContent(_ row: LiveTVFilterListRow) -> LiveTVGlassFilterHoldMenu.Content {
        if filterOptionsConfirmsDelete, case let .filter(id) = row,
           let filter = model.favoriteFilterList.first(where: { $0.id == id }) {
            return LiveTVGlassFilterHoldMenu.confirmation(name: model.favoriteFilterName(filter), locale: locale)
        }
        let options = LiveTVFilterOptions.options(for: row, allowsManaging: allowsManagingChannels)
        return .init(title: nil, entries: options.map(\.entry), initialFocusID: options.first?.rawValue ?? "")
    }

    private func filterOptionsMenu(row: LiveTVFilterListRow) -> some View {
        let content = filterOptionsContent(row)
        return LiveTVGlassContextMenu(
            entries: content.entries, title: content.title, metrics: LiveTVGlassFilterHoldMenu.metrics,
            initialFocusID: content.initialFocusID,
            onSelect: { selectFilterOption($0, row: row) },
            // O2: Back or Left on the options returns to the list, same row; on the delete question, to the options.
            onClose: {
                if filterOptionsConfirmsDelete { filterOptionsConfirmsDelete = false } else { glassTransition(.back) }
            })
        .id(filterOptionsConfirmsDelete)
    }

    /// L6: Hold Select on a row. Rows with no options (New Smart Guide, Search) do nothing.
    private func holdGlassQuickMenuEntry(_ id: String) {
        guard let row = LiveTVFilterListRow(entryID: id),
              !LiveTVFilterOptions.options(for: row, allowsManaging: allowsManagingChannels).isEmpty else { return }
        quickMenuReturnFocusID = id
        filterOptionsConfirmsDelete = false
        glassTransition(.openFilterOptions(rowID: id))
    }

    /// O1: Edit, Move, Delete (after its question) or Set Up My Channels.
    private func selectFilterOption(_ id: String, row: LiveTVFilterListRow) {
        if id == LiveTVGlassFilterHoldMenu.confirmDeleteID {
            guard case let .filter(filterID) = row else { return }
            let ids = model.favoriteFilterList.map(\.id)
            guard model.deleteFavoriteFilter(id: filterID) else { return }
            quickMenuReturnFocusID = LiveTVFilterList.focusEntryID(afterDeleting: filterID, filterIDs: ids)
            filterOptionsConfirmsDelete = false
            glassTransition(.back)
            return
        }
        if id == LiveTVGlassFilterHoldMenu.cancelID {
            filterOptionsConfirmsDelete = false
            return
        }
        guard let option = LiveTVFilterOption(rawValue: id) else { return }
        switch (option, row) {
        case let (.edit, .filter(filterID)): glassTransition(.openTagPicker(editing: filterID))
        case (.move, .filter): glassTransition(.beginFilterMove)
        case (.delete, .filter): filterOptionsConfirmsDelete = true
        case (.setUp, .myChannels):
            lineup.beginEditing()
            glassTransition(.openLineup)
        default: break
        }
    }

    /// M1: Up or Down swaps the row with its neighbour; the first filter does not go above My Channels. The ticked filter stays ticked.
    private func moveGlassFilter(_ direction: LiveTVFavoriteFilterState.Direction) {
        guard case let .filterMove(rowID) = glassPresentation, case let .filter(filterID)? = LiveTVFilterListRow(entryID: rowID),
              LiveTVFilterMove.canMove(direction, filterID: filterID, order: model.favoriteFilterList.map(\.id)) else { return }
        model.moveFavoriteFilter(id: filterID, direction)
    }

    /// A row of the list was chosen. Choosing a filter or My Channels applies it and closes the list with focus on the heading (L2);
    /// Down then enters the new guide.
    private func selectGlassQuickMenuEntry(_ id: String) {
        guard let row = LiveTVFilterListRow(entryID: id) else { glassTransition(.close); return }
        quickMenuReturnFocusID = LiveTVFilterList.returnFocusID(afterOpening: row)
        switch row {
        case .newFilter: glassTransition(.openTagPicker(editing: nil))
        case .setUpMyChannels:
            lineup.beginEditing()
            glassTransition(.openLineup)
        case let .filter(filterID):
            glassTransition(.close)
            showFavoriteFilter(filterID, leavesFocus: true)
        case let .providerGroup(name):
            glassTransition(.close)
            showCategory(name, enteringGuide: false, leavesFocus: true)
        case .myChannels:
            glassTransition(.close)
            showCategory(nil, enteringGuide: false, leavesFocus: true)
        case .search: afterGlassCloses { openSearch(fromQuickMenu: true) }
        }
    }

    /// Apply on Set Up My Channels: saves it and, when it changed, reloads the catalogue (the existing progress UI) with the guide back at its
    /// first row. Back to the tray either way.
    private func applyGlassLineup() {
        let changed = lineup.apply()
        glassTransition(.back)
        guard changed else { return }
        showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true)
        reloadRequest &+= 1
    }

    /// Back on Set Up My Channels drops what was changed.
    private func backFromGlassLineup() {
        lineup.discard()
        glassTransition(.back)
    }

    /// Save from the tag picker: a new filter, or the edit of one. Back to where the picker was opened from on success.
    private func saveGlassFilter(_ tagIDs: [String], name: String?, editing: String?) -> Bool {
        if let editing {
            guard model.updateFavoriteFilter(id: editing, tagIDs: tagIDs, name: name) else { return false }
        } else {
            guard let created = model.createFavoriteFilter(tagIDs: tagIDs, name: name) else { return false }
            filtersPageFocusID = created.id
            // The mockup returns to the menu with the new filter in effect.
            if model.selectFavoriteFilter(created.id) { showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true) }
        }
        glassTransition(.back)
        return true
    }

    private func deleteGlassFilter(_ id: String) {
        let rows = model.favoriteFilterList.map { LiveTVGlassFilterRow(id: $0.id, name: "", count: 0) }
        guard model.deleteFavoriteFilter(id: id) else { return }
        filtersPageFocusID = LiveTVGlassFavouriteFiltersPlan.focusID(afterDeleting: id, rows: rows)
        glassTransition(.back)
    }

    private func glassContextEntries(_ channelID: String, programID: String?) -> [LiveTVGlassContextEntry] {
        let program = programID.flatMap { id in
            model.programs(for: channelID, from: model.now.addingTimeInterval(-6 * 3_600), hours: 36).first { $0.id == id }
        }
        let ended = program.map { LiveTVProgramPhase(program: $0, now: model.now) == .ended } ?? false
        let channel = model.channel(id: channelID)
        return LiveTVGlassContextEntry.entries(
            // An idle event slot and an ended programme have nothing to watch.
            offersWatch: channel?.eventSlot?.isIdle != true && !ended,
            isPlayingChannel: channelID == model.playingChannelID,
            offersMultiview: multiviewSelection == nil,
            isFavorite: model.favoriteIDs.contains(channelID),
            canChangeLogo: channel.map { model.canChangeLogo(of: $0) } ?? false)
    }

    private func selectGlassContextEntry(_ id: String, channelID: String, programID: String?) {
        switch id {
        case "watch": glassTransition(.close); tune(channelID, origin: model.guideRow(for: channelID))
        case "multiview": presentSheetAfterGlassCloses(.multiviewFavorites)
        case "favorite": glassTransition(.close); model.toggleFavoriteWithFeedback(channelID)
        case "logo":
            if let channel = model.channel(id: channelID) { presentSheetAfterGlassCloses(.changeLogo(channel)) }
        case "details":
            if let program = programID.flatMap({ id in
                model.programs(for: channelID, from: model.now.addingTimeInterval(-6 * 3_600), hours: 36)
                    .first { $0.id == id }
            }) {
                presentSheetAfterGlassCloses(.program(program))
            } else {
                afterGlassCloses { glassTransition(.openRightPanel(channelID: channelID)) }
            }
        default: glassTransition(.close)
        }
    }

    /// The guide's heading: the category (or My Channels) and the filters in effect.
    private var glassHeadingTitle: String {
        // Width measurement and VoiceOver use the same joined heading as the visible label.
        var parts = [model.showsEvents ? LiveTVDisplayText.resolve("Events", locale: locale)
                     : model.favoriteFilterHeadingTitle ?? model.category ?? LiveTVDisplayText.resolve("My Channels", locale: locale)]
        if let source = model.source {
            switch source {
            case .iptv: parts.append("IPTV")
            case .jellyfin: parts.append("Jellyfin")
            case .plex: parts.append("Plex")
            case .emby: parts.append("Emby")
            case .plozz: parts.append(LiveTVDisplayText.resolve("Plozz channels", locale: locale))
            }
        }
        if let language = model.language { parts.append(language) }
        if let country = model.country { parts.append(country) }
        return parts.joined(separator: " · ")
    }
    #endif

    /// The rows of the Smart Guide list (tvOS) and the Smart Guide picker (iPhone, iPad): My Channels, the Smart Guides with their counts
    /// and New Smart Guide, or the provider's groups (Settings → Filter channels by), narrowed to `query`.
    private func glassQuickMenuEntries(query: String) -> [LiveTVGlassQuickMenuEntry] {
        LiveTVFilterList.entries(
            allowsManaging: allowsManagingChannels,
            myChannelsCount: model.myChannelsLineupCount, mergedTotal: lineup.totalCount, showsTotal: model.source == nil,
            filters: model.favoriteFilterList.map {
                LiveTVFilterListFilter(id: $0.id, name: model.favoriteFilterName($0), channelCount: model.favoriteFilterCount($0))
            },
            selectedFilterID: model.selectedFavoriteFilterID, categoryIsSelected: model.category != nil,
            providerGroups: channelFilterStyle == .providerGroups
                ? model.browsingCategories
                    .filter { $0.name != LiveTVEventSlotClassifier.filterName }
                    .map { LiveTVFilterListGroup(name: $0.name, channelCount: $0.channelCount) }
                : nil,
            selectedCategory: model.category, query: query, locale: locale)
    }

    #if os(iOS)
    /// The touch hero's inputs: the tvOS menu row's Watch, Multiview, Favourite, Channel Details and Smart Guide buttons (the
    /// guide's corner names the Smart Guide, as on tvOS). Search stays in the navigation bar; there is no focus to route.
    private func mobileGlassHeroInputs(
        channel: LiveTVPrototypeChannel?, program: LiveTVPrototypeProgram?, layout: PrototypePreviewLayout
    ) -> PrototypeGlassHeroInputs {
        let channelID = channel?.id
        return PrototypeGlassHeroInputs(
            headingTitle: smartGuideTitle,
            isFiltered: model.selectedFavoriteFilterID != nil || model.category != nil,
            isHeadingOpen: false,
            openHeading: { sheet = .smartGuides },
            focusScope: nil,
            isPlaying: channelID != nil && channelID == model.playingChannelID,
            now: model.now,
            isFavorite: channelID.map { model.favoriteIDs.contains($0) } ?? false,
            toggleFavorite: { if let channelID { model.toggleFavoriteWithFeedback(channelID) } },
            multiview: multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil,
            // I1: the panel headlines the hero's programme when it starts later (as the tvOS hero's Info does).
            info: { if let channelID { showChannelInfo(channelID, headlining: program) } },
            hasReminder: program.map { model.reminders.contains(channelID: $0.channelID, programID: $0.id) } ?? false,
            glassBacking: hasPictureFrame,
            hidesDetails: showsChannelList,
            awaitsListings: program == nil && channel.map {
                let state = imports.gapState(for: $0)
                return state == .loading || state == .unrequested
            } ?? false,
            showsSmartGuide: multiviewSelection == nil,
            showsDescription: !layout.short
        )
    }

    /// The title button over the guide (the tvOS heading): the Smart Guide, group or Events in effect, else My Channels.
    private var smartGuideTitle: String {
        if model.showsEvents { return LiveTVDisplayText.resolve("Events", locale: locale) }
        if !allowsManagingChannels, model.category == nil { return LiveTVDisplayText.resolve("Kids' Channels", locale: locale) }
        return model.favoriteFilterHeadingTitle ?? model.category ?? LiveTVDisplayText.resolve("My Channels", locale: locale)
    }

    /// The iPhone and iPad sheets `LiveTVPrototypeView` presents itself, because it owns what they change; nil for the shared ones.
    private func mobileSheet(_ destination: PrototypeSheet) -> AnyView? {
        switch destination {
        case .smartGuides: AnyView(smartGuidesSheet(start: nil))
        case let .smartGuideEditor(id): AnyView(smartGuidesSheet(start: .editor(id)))
        case .myChannelsLineup: AnyView(smartGuidesSheet(start: .lineup))
        case let .channelInfo(channelID): AnyView(channelInfoSheet(channelID))
        case let .reminderSetup(program):
            AnyView(LiveTVMobileReminderSetupSheet(
                reminders: model.reminders, program: program, onTurnOn: turnOnReminders, onNotNow: closeReminderSetup))
        default: nil
        }
    }

    private func smartGuidesSheet(start: LiveTVMobileSmartGuidesRoute?) -> some View {
        LiveTVMobileSmartGuidesSheet(
            model: model, lineup: lineup, allowsManaging: allowsManagingChannels, start: start,
            actions: LiveTVMobileSmartGuideActions(
                entries: { glassQuickMenuEntries(query: $0) },
                select: selectSmartGuideRow,
                save: saveSmartGuide,
                delete: { _ = model.deleteFavoriteFilter(id: $0) },
                applyLineup: applyMobileLineup))
    }

    /// A row of the Smart Guide picker was chosen: the guide narrows to it, from its first row, and the sheet closes.
    private func selectSmartGuideRow(_ row: LiveTVFilterListRow) {
        switch row {
        case let .filter(filterID): showFavoriteFilter(filterID, leavesFocus: true)
        case let .providerGroup(name): showCategory(name, enteringGuide: false, leavesFocus: true)
        case .myChannels: showCategory(nil, enteringGuide: false, leavesFocus: true)
        case .newFilter, .setUpMyChannels, .search: return
        }
        sheet = nil
    }

    /// Save in the editor: a new Smart Guide is put in effect (as on tvOS); an edit keeps the one in effect, now changed.
    private func saveSmartGuide(_ tagIDs: [String], name: String?, editing: String?) -> Bool {
        if let editing {
            guard model.updateFavoriteFilter(id: editing, tagIDs: tagIDs, name: name) else { return false }
            if model.selectedFavoriteFilterID == editing {
                showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true, leavesFocus: true)
            }
        } else {
            guard let created = model.createFavoriteFilter(tagIDs: tagIDs, name: name) else { return false }
            showFavoriteFilter(created.id, leavesFocus: true)
        }
        return true
    }

    /// Apply on Set Up My Channels: saves it and, when it changed, reloads the catalogue with the guide back at its first row.
    private func applyMobileLineup() {
        guard lineup.apply() else { return }
        showCategory(model.category, enteringGuide: false, keepsFavoriteFilter: true, leavesFocus: true)
        reloadRequest &+= 1
    }

    /// Channel Details: the info sheet, headlining what the channel has on now, or `program` when it is this channel's
    /// and starts later (I1: its Remind Me is offered).
    private func showChannelInfo(_ channelID: String, headlining program: LiveTVPrototypeProgram? = nil) {
        infoProgramID = program.flatMap {
            $0.channelID == channelID && LiveTVProgramPhase(program: $0, now: model.now) == .upcoming ? $0.id : nil
        }
        sheet = .channelInfo(channelID)
    }

    private func channelInfoSheet(_ channelID: String) -> some View {
        LiveTVMobileChannelInfoSheet(
            content: { glassChannelPanelContent(channelID) },
            actions: LiveTVMobileChannelInfoActions(
                watch: {
                    pendingTuneID = channelID
                    sheet = nil
                },
                multiview: multiviewSelection == nil ? { sheet = .multiviewFavorites } : nil,
                toggleFavorite: { model.toggleFavoriteWithFeedback(channelID) },
                changeLogo: {
                    guard let channel = model.channel(id: channelID) else { return }
                    sheet = .changeLogo(channel)
                },
                remind: {
                    if let program = glassInfoPrograms(channelID).headline { remind(program) }
                },
                remindUpcoming: { programID in
                    if let program = glassInfoPrograms(channelID).upcoming.first(where: { $0.id == programID }) { remind(program) }
                },
                isUpcomingReminded: { model.reminders.contains(channelID: channelID, programID: $0) }))
    }

    /// Show channels as: Channel List.
    private var mobileChannelList: some View {
        LiveTVMobileChannelList(
            model: model, offersMultiview: multiviewSelection == nil,
            select: { id in
                leaveSearchForChannel(id)
                tune(id, origin: model.guideRow(for: id), expandsPlayer: false)
            },
            perform: performChannelListEntry)
    }

    /// A channel-list row's menu entry (`LiveTVGlassContextEntry.entries`).
    private func performChannelListEntry(_ entryID: String, channelID: String) {
        switch entryID {
        case "watch":
            leaveSearchForChannel(channelID)
            tune(channelID, origin: model.guideRow(for: channelID))
        case "multiview": sheet = .multiviewFavorites
        case "favorite": model.toggleFavoriteWithFeedback(channelID)
        case "details": showChannelInfo(channelID)
        case "logo":
            if let channel = model.channel(id: channelID) { sheet = .changeLogo(channel) }
        default: break
        }
    }
    #endif

    /// What the Info panel headlines and lists: the programme on now (or, none airing, the next), or the later programme the menu row's
    /// Info button was pressed on (I1), and what follows it.
    private struct GlassInfoPrograms {
        var current: LiveTVPrototypeProgram?
        var upcoming: [LiveTVPrototypeProgram]
        var headline: LiveTVPrototypeProgram?
        var later: [LiveTVPrototypeProgram]
    }

    private func glassInfoPrograms(_ channelID: String) -> GlassInfoPrograms {
        let now = model.now
        let current = model.currentProgram(for: channelID)
        let upcoming = model.programs(for: channelID, from: now, hours: 72)
            .filter { $0.start > now }
            .sorted { $0.start < $1.start }
        if let infoProgramID, infoProgramID != current?.id, let focused = upcoming.first(where: { $0.id == infoProgramID }) {
            return GlassInfoPrograms(
                current: current, upcoming: upcoming, headline: focused, later: upcoming.filter { $0.start > focused.start })
        }
        // The mockup's panel: the programme on now, or (none airing) the next one as "Starts 7:00"; Upcoming is what follows it.
        let split = LiveTVGlassChannelPanelLayout.headlineAndLater(current: current, next: upcoming)
        return GlassInfoPrograms(current: current, upcoming: upcoming, headline: split.headline, later: split.later)
    }

    /// "Starts 6:00", and "Starts 6:00 · Reminder set" once the viewer has asked to be reminded.
    private func startsMeta(_ program: LiveTVPrototypeProgram) -> String {
        let starts = LiveTVDisplayText.resolve("Starts \(LiveTVGlassFormatting.clock(program.start))", locale: locale)
        guard model.reminders.contains(channelID: program.channelID, programID: program.id) else { return starts }
        return "\(starts) · \(LiveTVDisplayText.resolve("Reminder set", locale: locale))"
    }

    private func glassChannelPanelContent(_ channelID: String) -> LiveTVGlassChannelPanelContent? {
        guard let channel = model.channel(id: channelID) else { return nil }
        let now = model.now
        let infoPrograms = glassInfoPrograms(channelID)
        let current = infoPrograms.current
        let upcoming = infoPrograms.upcoming
        let calendar = Calendar.current
        let split = (headline: infoPrograms.headline, later: infoPrograms.later)
        let headlineIsLater = split.headline.map { LiveTVProgramPhase(program: $0, now: now) == .upcoming } ?? false
        let nowContent = split.headline.map { program -> LiveTVGlassChannelPanelContent.Now in
            let isAiring = program.id == current?.id
            return LiveTVGlassChannelPanelContent.Now(
                title: program.title,
                meta: !isAiring ? startsMeta(program)
                    : program.isContinuousLoop ? LiveTVPrototypeProgram.loopTag
                    : LiveTVGlassFormatting.leftLong(remaining: program.end.timeIntervalSince(now))
                        .map { LiveTVDisplayText.resolve($0, locale: locale) } ?? "",
                progress: isAiring && program.end > program.start && !program.isContinuousLoop
                    ? now.timeIntervalSince(program.start) / program.end.timeIntervalSince(program.start) : nil,
                description: program.details?.description)
        }
        let matchup = model.sportsMatchup(for: channel).map { matchup in
            LiveTVGlassMatchup(
                leftTeam: matchup.leftTeam, rightTeam: matchup.rightTeam, crests: model.sportsCrests(for: channel),
                leagueBadgeURL: model.effectiveLogoURL(for: channel), glyphSymbol: matchup.league.glyphSymbolName,
                hasAwayHome: matchup.hasAwayHome, isLive: current != nil,
                startText: current == nil ? upcoming.first.map { $0.start.formatted(date: .omitted, time: .shortened) } : nil)
        }
        let isEvent = channel.eventSlot != nil
        return LiveTVGlassChannelPanelContent(
            // An event slot's name is the whole playlist line (title, date, service): the panel shows the service, and the title once.
            channelName: isEvent ? (LiveTVEventSlotClassifier.service(in: channel.name) ?? "") : channel.name,
            matchup: matchup, logoURL: isEvent ? nil : model.effectiveLogoURL(for: channel),
            logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
            placeholderScreeningKey: model.placeholderScreeningKey(for: channel),
            qualityBadge: channel.guideQualityBadgeText(),
            isEvent: isEvent,
            numberText: LiveTVGlassChannelPanelContent.numberText(forChannelNumber: channel.number, isEvent: isEvent),
            sourceNames: LiveTVGlassChannelPanelContent.sourceNames(
                playlistSourceID: channel.playlistSourceID,
                playlists: imports.configuration.playlists.map { (id: $0.id, name: $0.name) }),
            now: nowContent,
            isFavorite: model.favoriteIDs.contains(channelID),
            canChangeLogo: model.canChangeLogo(of: channel),
            reminder: headlineIsLater ? split.headline.map {
                .init(isSet: model.reminders.contains(channelID: channelID, programID: $0.id))
            } : nil,
            watchTitle: headlineIsLater ? "Watch Live" : channelID == model.playingChannelID ? "Resume" : "Watch",
            canWatch: channel.eventSlot?.isIdle != true,
            upcoming: LiveTVGlassChannelPanelLayout.mergingConsecutiveTitles(split.later.map { program in
                LiveTVGlassUpcomingProgram(
                    id: program.id, title: program.title,
                    timeText: LiveTVGlassFormatting.clock(program.start),
                    startsTomorrow: !calendar.isDate(program.start, inSameDayAs: now))
            }).prefix(LiveTVGlassChannelPanelLayout.maxUpcoming).map { $0 })
    }

    private var heroChannel: LiveTVPrototypeChannel? {
        (selectedChannelID ?? model.playingChannelID).flatMap { model.channel(id: $0) }
            ?? model.visibleChannels.first
    }

    private var blockedPlaylistCount: Int {
        guard let sources, sources.hasLoaded, !sourceApplicationFailed else { return 0 }
        let enabled = Set(sources.configuration.playlists.filter(\.isEnabled).map(\.id))
        return enabled.subtracting(imports.configuration.playlists.map(\.id)).count
    }

    private var heroProgram: LiveTVPrototypeProgram? {
        if let focusedProgram, focusedProgram.channelID == heroChannel?.id { return focusedProgram }
        return heroChannel.flatMap { model.currentProgram(for: $0.id) }
    }

    private var heroIsGuideOnly: Bool {
        guard let channel = heroChannel, let reference = imports.serverChannelReferences[channel.id] else {
            return false
        }
        return imports.serverSourceSummaries[reference.sourceID]?.availability?.status == .unsupportedPlaybackMode
    }

    private func updatePreviewAvailability() {
        #if os(tvOS)
        let canFollowFocus = guideHasFocus
        #else
        let canFollowFocus = true
        #endif
        preview.setBrowsingActive(
            activity.acceptsInteraction && playback.canAutoPreview
                && sheet == nil && !needsPreviewChoice && !controlsActive && canFollowFocus && !multiview.isEnabled
                && homeModel?.pendingRequest == nil && homeModel?.spokenRequest == nil
        )
    }

    private func updatePlaybackAvailability() {
        if externalPlayback != nil && !hasAuthorizedExternalPlayback { externalPlayback = nil }
        let active = activity.isPlaybackActive
        scanBinding.setActive(
            isActive && scenePhase == .active && isProfileAuthorized()
                && !sourceApplicationFailed && allowsPlayback && (sources?.hasLoaded ?? true)
        )
        if !active && multiview.isEnabled { leaveMultiview() }
        multiview.setActive(active)
        playback.setActive(active)
        playback.setInteractionActive(activity.acceptsInteraction && !multiview.isEnabled)
        updatePreviewAvailability()
        if activity.acceptsInteraction { playback.focus(selectedChannelID) }
    }

    private func installCatalogHooks() {
        imports.beforeCatalogPublication = { [weak scanBinding] configuration, channels in
            scanBinding?.updateCatalog(configuration, channels: channels)
        }
        imports.beforeSourceRefresh = { [weak scanBinding] in scanBinding?.invalidate($0) }
        imports.generatedProgramLoader = LibraryChannelService.programSearchLoader(
            service: libraryService, isAuthorized: libraryIsAuthorized
        )
    }

    private func authorizesPlayback(_ prepared: LiveTVPreparedStream) -> Bool {
        // Parent updates can discard new init candidates; use the installed State owners.
        let channel = prepared.channel
        guard isProfileAuthorized(), sources?.hasLoaded ?? true,
              channel.source != .plozz || libraryIsAuthorized(),
              sourceAuthority.allows(channel, configuration: sources?.configuration ?? imports.configuration),
              LiveTVPlaybackCatalogAuthorization.allows(
                channel, reference: prepared.serverReference, model: model, imports: imports,
                configuration: sources?.configuration ?? imports.configuration,
                libraryService: libraryService
              ) else { return false }
        if case .libraryChannel(let id, let authorizationID) = prepared.input {
            return prepared.authorizationID == authorizationID
                && libraryService?.playbackEligibilityID(channelID: id) == authorizationID
        }
        return true
    }

    private var activity: LiveTVPlaybackActivity {
        LiveTVPlaybackActivity(
            isDestinationActive: isActive, isSceneActive: scenePhase == .active,
            isInBackground: scenePhase == .background,
            isAuthorized: isProfileAuthorized() && !sourceApplicationFailed && (sources?.hasLoaded ?? true),
            allowsPlayback: allowsPlayback,
            hasAuthorizedExternalPresentation: hasAuthorizedExternalPlayback
        )
    }

    private var hasAuthorizedExternalPlayback: Bool {
        guard allowsPlayback, !sourceApplicationFailed, !multiview.isEnabled, multiview.panes.count == 1,
              let externalPlayback,
              let pane = multiview.panes.first(where: { $0.id == externalPlayback.paneID }),
              let prepared = pane.preparation.current, prepared.id == externalPlayback.preparedID else {
            return false
        }
        return authorizesPlayback(prepared)
    }

    private func updateExternalPlayback(_ continuing: Bool, paneID: UUID, preparedID: UUID) {
        let identity = PrototypeExternalPlayback(paneID: paneID, preparedID: preparedID)
        if !continuing {
            if externalPlayback == identity { externalPlayback = nil }
            updatePlaybackAvailability()
            return
        }
        guard allowsPlayback, !sourceApplicationFailed, !multiview.isEnabled,
              let pane = multiview.panes.first(where: { $0.id == paneID }),
              let prepared = pane.preparation.current, prepared.id == preparedID,
              authorizesPlayback(prepared) else { return }
        externalPlayback = identity
        updatePlaybackAvailability()
    }

    private func restorePlayer(paneID: UUID, preparedID: UUID) async -> Bool {
        guard allowsPlayback, !sourceApplicationFailed,
              let pane = multiview.panes.first(where: { $0.id == paneID }),
              let prepared = pane.preparation.current, prepared.id == preparedID,
              authorizesPlayback(prepared) else { return false }
        if !isActive, !(await restoreDestination()) { return false }
        guard pane.preparation.current?.id == preparedID, allowsPlayback, !sourceApplicationFailed,
              authorizesPlayback(prepared) else { return false }
        preview.watch(prepared.channel.id)
        return true
    }

    /// A popup stands alone (`showsGuideChrome`): the guide chrome is not drawn (it stays mounted, so closing restores its focus).
    private var hidesGuideForPopup: Bool {
        #if os(tvOS)
        !glassPresentation.showsGuideChrome(isPlaying: isPlayingBehindGuide)
        #else
        false
        #endif
    }

    /// The guide is faded over a playing channel for inactivity (tvOS; never elsewhere).
    private var guideIdleFaded: Bool {
        #if os(tvOS)
        guideIdle.isFaded
        #else
        false
        #endif
    }

    #if os(tvOS)
    /// Whether the guide may fade for inactivity now (`LiveTVGuideIdleFade.Conditions`).
    private var guideIdleFadeAllowed: Bool { guideIdleFadeConditions.allowsFading(isFaded: guideIdle.isFaded) }

    /// The waking press was swallowed, so focus goes back to the cell or menu-row button that had it before the fade. Waits two
    /// frames for the guide's opacity to start rising: UIKit refuses focus to a view that is still transparent.
    private func restoreGuideFocusAfterIdleFade() {
        let menuRowReturn = idleFadeMenuRowReturn
        idleFadeMenuRowReturn = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            // Woken by a panel, an alert, full screen or search rather than a press: that owns focus now.
            let conditions = guideIdleFadeConditions
            guard !guideIdle.isFaded, !guideHasFocus, menuRowFocus == nil, conditions.isActive, !conditions.hasPresentation,
                  !conditions.isFullScreen, !conditions.isSearching, !conditions.isMultiview else { return }
            if let menuRowReturn {
                menuRowFocus = menuRowReturn
            } else {
                preview.requestBrowsingFocus(mayScroll: false)
            }
        }
    }

    private var guideIdleFadeConditions: LiveTVGuideIdleFade.Conditions {
        LiveTVGuideIdleFade.Conditions(
            isActive: isActive && scenePhase == .active && isProfileAuthorized(),
            hasPictureUnderGuide: isPlayingBehindGuide && hasPictureFrame && !holdsGuideForFirstFrame,
            guideHasFocus: guideHasFocus || menuRowFocus != nil,
            isFullScreen: preview.isExpanded,
            isMultiview: multiview.isEnabled || multiviewSelection != nil,
            isSearching: isSearching,
            hasPresentation: glassPresentation != .none || sheet != nil || reminderSetupProgram != nil
                || showsPreviewIntroduction || needsPreviewChoice || externalPlayback != nil
                || libraryNavigationIssue != nil || multiviewFavoriteIssue != nil || multiview.issue != nil
                || playback.watchFailure != nil || model.preferencesIssue != nil
                || pinnedSidebarInteraction?.railIsExpanded == true || preview.isRestoringGuideFocus,
            usesAssistiveTechnology: voiceOverEnabled || switchControlEnabled,
            autoHide: playbackSettings?.settings.controlsAutoHide ?? PlaybackSettings.default.controlsAutoHide
        )
    }

    #if DEBUG
    /// The window's focused item, for the fade log: where focus went when the guide lost it.
    private static var debugFocusedItem: String {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        guard let window, let item = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return "none" }
        let frame = (item as? UIView).map { $0.convert($0.bounds, to: window) }
            ?? item.parentFocusEnvironment?.focusItemContainer.map { $0.coordinateSpace.convert(item.frame, to: window) }
            ?? item.frame
        return "\(type(of: item))@\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width))x\(Int(frame.height))"
    }

    /// The conditions that stop the guide fading, for the log when fading is allowed or stops being allowed.
    private var guideIdleFadeBlockers: String {
        let c = guideIdleFadeConditions
        let blockers = [
            c.isActive ? nil : "inactive", c.hasPictureUnderGuide ? nil : "noPicture",
            c.guideHasFocus ? nil : "noGuideFocus", c.isFullScreen ? "fullScreen" : nil, c.isMultiview ? "multiview" : nil,
            c.isSearching ? "searching" : nil, c.hasPresentation ? "presentation" : nil,
            c.usesAssistiveTechnology ? "assistive" : nil
        ].compactMap { $0 }
        return blockers.isEmpty ? "none" : blockers.joined(separator: ",")
    }
    #endif

    /// Something plays in the picture under the guide (not multiview, which owns its own Back).
    private var isPlayingBehindGuide: Bool {
        !multiview.isEnabled && playback.preparation.current != nil && model.playingChannelID != nil
    }

    private var guideBackAction: LiveTVPrototypeBackAction {
        .resolve(
            presentation: glassPresentation, isStartingWatch: holdsGuideForFirstFrame,
            isFullScreen: presentsExpandedPlayer || multiview.isEnabled,
            isSearching: isSearching, headingAvailable: guideLeadingExit(fallback: nil) != nil,
            isOnHeading: menuRowFocus != nil)
    }

    /// Back on the guide: a presentation closes first, then focus steps to the Smart Guide heading, and from the
    /// heading to the rail (R6). A picture playing under the guide is never stopped or taken full-screen.
    private func performGuideBack(_ action: LiveTVPrototypeBackAction) {
        guard !TVBackConsumption.wasJustConsumed() else {
            TVBackDiagnostics.notice("guide back ignored: a panel spent this press")
            return
        }
        if glassPresentation == .none, menuRowFocus != nil {
            performMenuRowBack()
            return
        }
        TVBackDiagnostics.notice("guide back entered action=\(String(describing: action)) presentation=\(String(describing: glassPresentation))")
        switch action {
        case .closeSearch:
            TVBackConsumption.closePanel("search") { closeSearch() }
        case .closePresentation:
            glassBack()
        case .cancelStartingWatch:
            TVBackDiagnostics.notice("guide back: cancel the channel starting under the guide")
            leavePlaybackForGuide()
        case .focusHeading:
            TVBackDiagnostics.notice("guide back: guide -> heading")
            TVBackConsumption.closePanel("guideToHeading") { guideLeadingExit(fallback: nil)?() }
        case .shell, .player:
            break
        }
    }
    #endif

    /// What a waiting outside request (`LiveTVLinkRouter`) needs before it can be carried out; a change tries it again.
    private struct LinkReadiness: Equatable {
        let isActive: Bool
        let isAuthorized: Bool
        let isLoading: Bool
        let catalogRevision: Int
        let smartGuideIDs: [String]
    }

    private var linkReadiness: LinkReadiness {
        LinkReadiness(
            isActive: isActive && activity.acceptsInteraction, isAuthorized: isProfileAuthorized(),
            isLoading: isInitialCatalogLoading, catalogRevision: model.catalogRevision,
            smartGuideIDs: model.favoriteFilterList.map(\.id)
        )
    }

    /// Carries out a `plozz://livetv/…` link, a Siri request or a Shortcut through the same paths as the remote: the activity,
    /// profile and playback checks all still apply. Waits (`retry`) while Live TV is off screen or its catalogue is loading.
    private func performLink(_ link: LiveTVLink) -> LiveTVLinkReceiver<LinkReadiness>.Outcome {
        guard isActive, activity.acceptsInteraction else { return .retry }
        guard isProfileAuthorized() else { return .refused("profile-not-authorized") }
        if case .open = link { return .done }
        if isInitialCatalogLoading { return .retry }
        guard !multiview.isEnabled else { return .refused("multiview") }
        // From full-screen playback, the guide comes back with the picture behind it, as Back does.
        func showGuide() {
            #if os(tvOS)
            glassTransition(.close)
            #endif
            sheet = nil
            if presentsExpandedPlayer, playback.ownsPlayerPresentation(playback.presentationID) {
                leavePlaybackForGuide()
            }
        }
        switch link {
        case .open:
            return .done
        case let .search(query):
            showGuide()
            openSearch()
            #if os(tvOS)
            searchScope = .all
            searchWindowChoice = nil
            #endif
            model.query = query
            return .done
        case let .watch(channelID):
            guard model.unhiddenCatalogChannels.contains(where: { $0.id == channelID }) else {
                return .refused("channel-not-available")
            }
            if isSearching { closeSearch() }
            #if os(tvOS)
            glassTransition(.close)
            #endif
            sheet = nil
            tune(channelID)
            return .done
        case let .smartGuide(id):
            guard model.favoriteFilterList.contains(where: { $0.id == id }) else { return .refused("smart-guide-not-found") }
            showGuide()
            if isSearching { closeSearch() }
            showFavoriteFilter(id)
            return .done
        case .myChannels:
            showGuide()
            if isSearching { closeSearch() }
            showCategory(nil)
            return .done
        }
    }

    /// What Siri can name changes with the lineup and the Smart Guides; the snapshot is rewritten after a pause.
    private var siriSnapshotKey: String {
        "\(profileID)|\(model.catalogRevision)|\(model.favoriteFilterList.map { "\($0.id)=\(model.favoriteFilters.name(of: $0))" })"
    }

    private func saveSiriSnapshot() async {
        guard isProfileAuthorized(), !isInitialCatalogLoading, !model.channels.isEmpty else { return }
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, isProfileAuthorized() else { return }
        let snapshot = LiveTVSiriSnapshot(
            channels: model.unhiddenCatalogChannels.map { (id: $0.id, name: $0.name) },
            favoriteIDs: model.favoriteIDs,
            smartGuides: model.favoriteFilterList.map { (id: $0.id, name: model.favoriteFilters.name(of: $0)) }
        )
        do {
            if try LiveTVSiriSnapshotStore.save(snapshot) { LiveTVSiriSnapshotStore.didSave?() }
        } catch {
            LiveTVLinkRouter.logSnapshotFailure()
        }
    }

    #if DEBUG && os(tvOS)
    /// DEBUG, launch argument `-PlozzLiveTVCatalogChurn`: while search is open, hides and shows again, once a second, a channel
    /// the search doesn't name, and moves the clock on, as the channel scan, a guide refresh and programme boundaries do on a
    /// real lineup. Remote tests use it to check results keep focus while the catalogue changes under them.
    private func churnCatalogForTesting() async {
        guard ProcessInfo.processInfo.arguments.contains("-PlozzLiveTVCatalogChurn") else { return }
        var hidden = false
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard isSearching else { continue }
            let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !query.isEmpty,
                  let bystander = model.channels.last(where: { !$0.name.lowercased().contains(query) }) else { continue }
            hidden.toggle()
            model.setScanHiddenChannelIDs(hidden ? [bystander.id] : [])
            // A new minute, but never past the half-hour, so the same programmes stay on now.
            let later = model.now.addingTimeInterval(61)
            if LiveTVGuideClock.windowStart(for: later) == LiveTVGuideClock.windowStart(for: model.now) {
                model.synchronizeClock(to: later)
            }
        }
    }

    /// The DEBUG URL channel (`plozz-debug://livetv/…`, see `LiveTVDebugRemote`). Each command goes through the same paths as the
    /// matching remote press; nothing here bypasses the activity, profile or playback authorization checks.
    private func performDebugRemote(_ command: LiveTVDebugRemoteCommand) -> LiveTVDebugRemoteOutcome {
        guard isActive else { return .ignored("live-tv-inactive") }
        guard isProfileAuthorized() else { return .ignored("profile-not-authorized") }
        switch command {
        case .open:
            return .ok
        case let .tune(name, group):
            switch debugRemoteChannel(name: name, group: group) {
            case let .failure(refusal): return .ignored(refusal.reason)
            case let .success(id):
                glassTransition(.close)
                tune(id)
                return .ok
            }
        case .guide:
            guard preview.isExpanded, !multiview.isEnabled else { return .ignored("not-full-screen") }
            guard playback.ownsPlayerPresentation(playback.presentationID) else { return .ignored("player-not-presented") }
            leavePlaybackForGuide()
            return .ok
        case .quickMenu:
            guard glassPresentation != .quickMenu else { return .ignored("already-open") }
            return debugRemoteGlass(.toggleQuickMenu)
        case .context:
            guard guideHasFocus, let channelID = selectedRowID?.channelID else { return .ignored("no-focused-row") }
            let program = focusedProgram?.channelID == channelID ? focusedProgram : nil
            glassCellFrame = LiveTVDebugRemote.focusedFrame() ?? glassCellFrame
            return debugRemoteGlass(.openContext(channelID: channelID, programID: program?.id))
        case .panel:
            guard guideHasFocus, let channelID = selectedRowID?.channelID else { return .ignored("no-focused-row") }
            return debugRemoteGlass(.openRightPanel(channelID: channelID))
        case let .focus(name, group):
            guard !preview.isExpanded, !multiview.isEnabled else { return .ignored("full-screen") }
            guard glassPresentation == .none else { return .ignored("presentation-open") }
            switch debugRemoteChannel(name: name, group: group) {
            case let .failure(refusal): return .ignored(refusal.reason)
            case let .success(id):
                guard let row = model.guideRow(for: id) else { return .ignored("not-in-guide") }
                selectedChannelID = id
                selectedRowID = row
                focusedProgram = nil
                preview.requestBrowsingFocus()
                return .ok
            }
        case .back:
            if multiview.isEnabled { return .ignored("multiview") }
            if preview.isExpanded {
                guard playback.ownsPlayerPresentation(playback.presentationID) else { return .ignored("player-not-presented") }
                leavePlaybackForGuide()
                return .ok
            }
            let action = guideBackAction
            guard action.handledByGuide else { return .ignored("back-belongs-to-shell") }
            performGuideBack(action)
            return .ok
        case let .display(channelList):
            preferredGuideDisplay = channelList ? .channelList : .guide
            return .ok
        case .wake:
            guard guideIdle.isFaded else { return .ignored("not-faded") }
            _ = guideIdle.input()
            return .ok
        case let .select(row):
            guard !preview.isExpanded, !multiview.isEnabled else { return .ignored("full-screen") }
            guard glassPresentation == .none else { return .ignored("presentation-open") }
            let rows = model.guideChannels
            guard rows.indices.contains(row) else { return .ignored("no-row") }
            tune(rows[row].id.channelID, origin: rows[row].id)
            return .ok
        case let .search(query):
            guard !preview.isExpanded, !multiview.isEnabled else { return .ignored("full-screen") }
            guard glassPresentation == .none else { return .ignored("presentation-open") }
            openSearch()
            Task { @MainActor in
                model.query = ""
                var typed = ""
                for letter in query {
                    try? await Task.sleep(for: .milliseconds(220))
                    typed.append(letter)
                    model.query = typed
                }
            }
            return .ok
        case .stop:
            glassTransition(.reset)
            pendingTuneID = nil
            externalPlayback = nil
            multiviewSelection = nil
            preview.stop()
            multiview.stop()
            playback.stop()
            onExpandedChange(false)
            updatePlaybackAvailability()
            return .ok
        }
    }

    private func debugRemoteChannel(name: String, group: String?) -> Result<String, LiveTVDebugRemoteRefusal> {
        let keys = model.visibleChannels.map {
            LiveTVDebugRemoteChannelKey(id: $0.id, name: $0.name, groups: $0.categories)
        }
        switch LiveTVDebugRemoteParser.resolve(name: name, group: group, in: keys) {
        case let .match(id): return .success(id)
        case .missing: return .failure(LiveTVDebugRemoteRefusal("channel-not-found"))
        case .ambiguous: return .failure(LiveTVDebugRemoteRefusal("channel-ambiguous"))
        }
    }

    private func debugRemoteGlass(_ event: LiveTVPrototypeGlassEvent) -> LiveTVDebugRemoteOutcome {
        let before = glassPresentation
        glassTransition(event)
        return glassPresentation == before ? .ignored("presentation-refused") : .ok
    }
    #endif

    /// Ends a Back timing at the next Core Animation commit, once the destination is on screen.
    private func markBackPresented(_ transition: BackLatencyProbe.Transition) {
        #if DEBUG && canImport(QuartzCore)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated { _ = BackLatencyProbe.shared.presented(transition) }
        }
        #endif
    }

    /// Leaving fullscreen for the guide: the channel keeps playing behind it. Back never stops the video.
    private func leavePlaybackForGuide() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { returnToGuide() }
    }

    private func returnToGuide() {
        playback.cancelWatch()
        // The guide stays mounted behind the picture, so Back only changes presentation. A clock
        // that is fresh catches up one turn later instead of ahead of the first frame.
        switch model.returnCatchUp() {
        case .immediate:
            catchUpGuideClock()
        case .deferred:
            Task { @MainActor in
                await Task.yield()
                catchUpGuideClock()
            }
        }
        controlsActive = false
        #if os(tvOS)
        preview.returnToGuide()
        #else
        preview.returnToGuide(restoresFocus: false)
        #endif
    }

    private func openSearch() {
        openSearch(fromQuickMenu: false)
    }

    private func openSearch(fromQuickMenu: Bool) {
        playback.cancelWatch()
        guard !isSearching else {
            searchFocusRequest &+= 1
            return
        }
        #if os(tvOS)
        searchScope = .all
        searchWindowChoice = nil
        searchOpenedFromQuickMenu = fromQuickMenu
        // Exclude both native and custom shell navigation before UIKit presents
        // its keyboard and claims focus.
        onExpandedChange(true)
        #endif
        searchOrigin = PrototypeSearchBookmark(
            category: model.category, favoriteFilterID: model.selectedFavoriteFilterID, row: selectedRowID,
            guideOffset: guideOffset, timeAnchor: timeAnchor, timelineOffset: timelineOffset
        )
        // tvOS: search looks in My Channels, never in the Smart Guide or group that is open. Both change once the search page
        // covers the guide (`onChange(of: isSearching)`), or the guide behind it flashes the other channels; a group is
        // restored when search closes.
        #if os(iOS)
        searchRetainsToolbar = true
        model.category = nil
        #endif
        guideOffset = 0
        timelineOffset = 0
        model.alignGuideWindowToNow()
        timeAnchor = model.guideWindowStart
        #if os(tvOS)
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        #endif
        controlsActive = true
        isSearching = true
        searchFocusRequest &+= 1
    }

    private func closeSearch() {
        playback.cancelWatch()
        guard isSearching else {
            #if os(iOS)
            model.query = ""
            #endif
            return
        }
        let selectedCategory = pendingSearchCategory.flatMap {
            model.matchingCategories.contains($0) ? $0 : nil
        }
        pendingSearchCategory = nil
        model.setSearchGuide(nil)
        if let selectedCategory {
            showCategory(selectedCategory)
            return
        }
        model.query = ""
        if let bookmark = searchOrigin {
            #if os(tvOS)
            if bookmark.favoriteFilterID == nil {
                model.category = bookmark.category.flatMap { category in
                    model.browsingCategories.contains(where: { $0.name == category }) ? category : nil
                }
            }
            #endif
            #if os(iOS)
            model.category = bookmark.category.flatMap { category in
                model.browsingCategories.contains(where: { $0.name == category }) ? category : nil
            }
            #endif
            guideOffset = bookmark.guideOffset
            timeAnchor = bookmark.timeAnchor
            timelineOffset = bookmark.timelineOffset
            if let origin = bookmark.row, let row = model.guideRow(for: origin.channelID, preferring: origin.section) {
                selectedRowID = row
                selectedChannelID = row.channelID
            }
        }
        searchOrigin = nil
        isSearching = false
        #if os(tvOS)
        let destination = LiveTVSearchCloseDestination.resolve(
            openedFromQuickMenu: searchOpenedFromQuickMenu,
            canPresentQuickMenu: glassCanPresent && !glassQuickMenuEntries.isEmpty
        )
        searchOpenedFromQuickMenu = false
        switch destination {
        case let .quickMenu(focusEntryID):
            quickMenuReturnFocusID = focusEntryID
            glassTransition(.toggleQuickMenu)
        case .guide:
            sidebarLastFocusedControl = .search
            revealCategories()
        }
        #else
        enterGuide()
        #endif
    }

    /// Narrows the guide to a saved Smart Guide (`nil`: all channels), starting the guide at its top.
    private func showFavoriteFilter(_ id: String?, leavesFocus: Bool = false) {
        guard model.selectFavoriteFilter(id) else { return }
        showCategory(model.category, enteringGuide: !leavesFocus, keepsFavoriteFilter: true, leavesFocus: leavesFocus)
    }

    /// `leavesFocus`: the guide goes to its first row but focus stays where it is (the heading, after a choice in the filter list).
    private func showCategory(
        _ category: String?, enteringGuide: Bool = true, keepsFavoriteFilter: Bool = false, leavesFocus: Bool = false
    ) {
        playback.cancelWatch()
        model.setSearchGuide(nil)
        model.query = ""
        // A provider group or Events and a Smart Guide are separate ways to narrow the guide.
        if !keepsFavoriteFilter { model.selectFavoriteFilter(nil) }
        model.category = category
        isSearching = false
        #if os(tvOS)
        searchOpenedFromQuickMenu = false
        #endif
        searchOrigin = nil
        guideOffset = 0
        timelineOffset = 0
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        topRequestMovesFocus = !leavesFocus
        topRequest &+= 1
        if enteringGuide { enterGuide() }
    }

    #if os(iOS)
    private func leaveSearchForChannel(_ id: String) {
        guard isSearching else { return }
        closeSearch()
        // A result outside the previous category needs a guide sequence containing that channel.
        if !model.visibleChannels.contains(where: { $0.id == id }) {
            model.category = nil
        }
    }
    #endif

    private var browseConfiguration: LiveTVSourcesConfiguration {
        guard isProfileAuthorized(), !sourceApplicationFailed else { return .empty }
        return imports.configuration.presented(for: serverChoices, names: profiles?.activeProfile.sourceNames)
    }

    private func selectBrowseSource(_ sourceID: String?) {
        guard isActive, scenePhase == .active, isProfileAuthorized(), !sourceApplicationFailed,
              sources == nil || applySourceConfiguration(),
              sourceID == nil || browseConfiguration.playlists.contains(where: { $0.id == sourceID && $0.isEnabled })
                || browseConfiguration.servers.contains(where: { $0.id == sourceID && $0.isEnabled }) else { return }
        model.source = nil
        model.configuredSourceID = sourceID
        if let category = model.category, !model.browsingCategories.contains(where: { $0.name == category }) {
            model.category = nil
        }
        searchOrigin = nil
        guideOffset = 0
        timelineOffset = 0
        selectedRowID = model.guideChannels.first?.id
        selectedChannelID = selectedRowID?.channelID
        focusedProgram = nil
        topRequest &+= 1
    }

    private func enterGuide() {
        controlsActive = false
        guard isActive else { return }
        #if os(tvOS)
        preview.requestBrowsingFocus()
        #endif
    }

    private func hideChannel(_ channel: LiveTVPrototypeChannel, from row: LiveTVGuideRowID) {
        let replacement = LiveTVGuideFocusTarget.rowAfterHiding(row, in: model.guideChannels)
        guard model.hideChannel(channel) else { return }
        selectedRowID = replacement
        selectedChannelID = replacement?.channelID
        focusedProgram = nil
        if replacement != nil {
            enterGuide()
        } else {
            controlsActive = true
            if !multiview.isEnabled && preview.followsFocus && !preview.isHoldingWatchedChannel { playback.stop() }
            toolbarFocusRequest &+= 1
        }
    }

    private func applyViewSettings() {
        guard let settings = viewSettingsStore?.load() else { return }
        if startsWithCategories != settings.startsWithCategories {
            startsWithCategories = settings.startsWithCategories
            if settings.startsWithCategories { model.category = nil }
        }
        model.sort = settings.sortByName ? .name : .channelNumber
        model.deduplicateChannels = settings.deduplicateChannels
        model.providerPriority = settings.providerPriority
        // The tvOS glass guide has no pinned Recently watched row or section labels.
        #if os(tvOS)
        model.showsRecentChannels = false
        #else
        model.showsRecentChannels = settings.showsRecentChannels
        #endif
        if channelFilterStyle != settings.channelFilterStyle {
            channelFilterStyle = settings.channelFilterStyle
            // The list no longer offers what is applied (a Smart Guide, or a provider group): back to My Channels.
            if model.selectedFavoriteFilterID != nil || model.category != nil { showCategory(nil, enteringGuide: false) }
        }
        preview.setKeepWatchingWhileBrowsing(settings.keepWatchingWhileBrowsing)
        if guideDensity != settings.guideDensity { guideDensity = settings.guideDensity }
        if preferredGuideDisplay != settings.guideDisplay { preferredGuideDisplay = settings.guideDisplay }
        #if os(tvOS)
        needsPreviewChoice = !settings.hasChosenAutoPreview
        // The glass guide is the flat guide until Watch: nothing connects, and no picture is
        // mounted behind it, because focus no longer starts a preview.
        preview.setFollowsFocus(false)
        #endif
    }

    private var showsPreviewIntroduction: Bool {
        #if os(tvOS)
        needsPreviewChoice && isActive && scenePhase == .active && isProfileAuthorized()
            && !sourceApplicationFailed && (sources?.hasLoaded ?? true)
            && !model.channels.isEmpty && sheet == nil && !preview.isExpanded && !multiview.isEnabled
        #else
        false
        #endif
    }

    private func choosePreviews(_ enabled: Bool) {
        guard isActive, scenePhase == .active, isProfileAuthorized(),
              needsPreviewChoice, let viewSettingsStore else { return }
        var settings = viewSettingsStore.load()
        settings.chooseAutoPreview(enabled)
        viewSettingsStore.save(settings)
        needsPreviewChoice = false
    }

    private func persistViewFilters() {
        guard let viewSettingsStore else { return }
        let current = viewSettingsStore.load()
        var settings = current
        settings.sortByName = model.sort == .name
        if settings != current { viewSettingsStore.save(settings) }
    }

    private func tune(_ id: String, origin: LiveTVGuideRowID? = nil, expandsPlayer: Bool = true) {
        guard activity.acceptsInteraction else {
            let phase = scenePhase == .active ? "active" : scenePhase == .background ? "background" : "inactive"
            HandoffDiagnostics.emit(
                "LIVE_TV event=watchIgnored reason=interactionInactive"
                    + " destination=\(isActive) scene=\(phase) authorized=\(isProfileAuthorized())"
                    + " sourcesReady=\(sources?.hasLoaded ?? true) sourcesFailed=\(sourceApplicationFailed)"
                    + " playbackAllowed=\(allowsPlayback) coordinatorActive=\(playback.isActive)"
                    + " coordinatorInteractive=\(playback.isInteractionActive)"
            )
            return
        }
        guard model.channel(id: id)?.eventSlot?.isIdle != true else { return }
        if let selection = multiviewSelection {
            guard let channel = model.channel(id: id) else {
                multiviewFavoriteIssue = "This channel is no longer available."
                return
            }
            selection.apply(channel, to: multiview)
            finishMultiviewSelection()
            return
        }
        let selectedOrigin = !presentsExpandedPlayer && selectedRowID?.channelID == id ? selectedRowID : nil
        let shouldUpdateSequence = !presentsExpandedPlayer
        // Kick off playback preparation immediately; compute large channel-up/down sequences off
        // @MainActor so scanning thousands of channels never delays player launch or load.
        playback.watch(id, origin: origin ?? selectedOrigin, expandsPlayer: expandsPlayer)
        if shouldUpdateSequence {
            cancelChannelSequenceTask()
            let revision = channelSequenceRevision
            #if os(tvOS)
            // Every search scope answers as a guide: its rows are the sequence.
            let guideSnapshot = model.guideChannels
            let rowCount = guideSnapshot.count
            let builder: @Sendable () -> LiveTVChannelSequence = {
                LiveTVChannelSequence(channels: guideSnapshot.map(\.channel))
            }
            #else
            let guideSnapshot = model.guideChannels
            let rowCount = guideSnapshot.count
            let builder: @Sendable () -> LiveTVChannelSequence = {
                LiveTVChannelSequence(channels: guideSnapshot.map(\.channel))
            }
            #endif
            if rowCount <= 512 {
                channelSequence = builder()
            } else {
                channelSequenceBuilder = builder
                channelSequenceTask = Task.detached(priority: .userInitiated) {
                    guard !Task.isCancelled else { return }
                    let sequence = builder()
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard !Task.isCancelled, channelSequenceRevision == revision else { return }
                        channelSequence = sequence
                        channelSequenceTask = nil
                        channelSequenceBuilder = nil
                    }
                }
            }
        }
    }

    private func cancelChannelSequenceTask() {
        channelSequenceTask?.cancel()
        channelSequenceTask = nil
        channelSequenceBuilder = nil
        channelSequenceRevision &+= 1
    }

    private func resolvedChannelSequence() -> LiveTVChannelSequence {
        if let builder = channelSequenceBuilder {
            cancelChannelSequenceTask()
            let sequence = builder()
            channelSequence = sequence
            return sequence
        }
        return channelSequence
    }

    private func handleWatchAcceptance() {
        guard isActive, let current = playback.preparation.current else { return }
        if preview.isWatchingInline {
            selectedChannelID = current.channel.id
            if selectedRowID?.channelID != current.channel.id { selectedRowID = preview.watchOrigin }
            return
        }
        guard preview.isExpanded else { return }
        #if os(tvOS)
        onExpandedChange(true)
        #endif
        selectedChannelID = current.channel.id
        selectedRowID = preview.watchOrigin
        focusedProgram = nil
        controlsActive = false
    }

    private func changeChannel(by offset: Int) {
        guard let id = resolvedChannelSequence().neighbor(
            of: playback.pendingWatchChannelID ?? playback.preparation.current?.channel.id,
            offset: offset, visibleChannels: model.visibleChannels
        ) else { return }
        #if os(iOS)
        tune(id, expandsPlayer: preview.isExpanded)
        #else
        tune(id)
        #endif
    }
}

struct PrototypeImportStatus: View {
    let imports: LiveTVPrototypeImportModel
    let listedChannels: Int

    var body: some View {
        if imports.playlistPhase == .loading || imports.playlistPhase == .idle {
            Label("Loading playlist", systemImage: "arrow.down.circle")
        } else if imports.playlistPhase == .failed {
            Label("Playlist update failed · Open Sources", systemImage: "wifi.exclamationmark")
        } else {
            VStack(alignment: .trailing, spacing: 4) {
                if imports.enabledSourceIDs.isEmpty {
                    Text("Guide sources off · Channels ready")
                } else {
                    switch imports.guidePhase {
                    case .idle:
                        Label("Guide not loaded · Open Sources", systemImage: "calendar")
                    case .loading:
                        Text("Loading guides · \(imports.completedSourceCount) of \(imports.enabledSourceIDs.count) sources")
                        Text("\(listedChannels) channels with listings so far")
                    case .failed:
                        Label("Guide update failed · Channels ready", systemImage: "wifi.exclamationmark")
                    case .loaded:
                        if let end = imports.coverageEnd, end < Date() {
                            Label("Guide listings are out of date", systemImage: "clock.badge.exclamationmark")
                        } else {
                            Text("Guide listings for \(listedChannels) channels")
                        }
                    }
                    if imports.failedSourceCount > 0 {
                        Text("\(imports.failedSourceCount) guide sources unavailable · Open Sources")
                    }
                }
            }
        }
    }
}

#if os(tvOS)
/// Reports the shell's rail opening and closing so the page's presentation follows it.
private struct LiveTVRailExpansionObserver: ViewModifier {
    @Environment(\.plozzPinnedSidebarInteraction) private var interaction
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        content.background {
            if let interaction {
                RailObserver(interaction: interaction, onChange: onChange)
            }
        }
    }

    private struct RailObserver: View {
        @ObservedObject var interaction: PlozzPinnedSidebarInteraction
        let onChange: (Bool) -> Void
        var body: some View {
            Color.clear.frame(width: 0, height: 0)
                .onChange(of: interaction.railIsExpanded) { _, expanded in onChange(expanded) }
        }
    }
}
#endif

/// Quick-menu entry ids of the saved Smart Guides are this prefix and the filter's id.
private let glassFilterEntryPrefix = "filter:"

/// Republishes the Home screen's Live TV snapshot when the catalogue it shows changes. Its own body reads the model, so
/// listings arriving (each one a new `catalogRevision`) re-run only this, not the screen.
private struct LiveTVHomeSnapshotObserver: View {
    let model: LiveTVPrototypeModel
    let publish: () -> Void

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: model.catalogRevision) { _, _ in publish() }
            .onChange(of: model.recentChannelIDs) { _, _ in publish() }
            .onChange(of: model.favoriteOrder) { _, _ in publish() }
            .onChange(of: model.hiddenChannels) { _, _ in publish() }
            .onChange(of: model.preferencesIssue) { _, _ in publish() }
            .onChange(of: model.logoRevision) { _, _ in publish() }
    }
}
#endif

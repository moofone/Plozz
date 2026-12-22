import Foundation

/// How often a saved programme guide is brought up to date while the app is open.
/// `off` updates it only when Live TV asks for listings.
public enum LiveTVGuideUpdateInterval: Int, CaseIterable, Sendable {
    case off = 0
    case hourly = 1
    case threeHours = 3
    case sixHours = 6
    case twelveHours = 12
    case daily = 24

    /// The longest a saved guide is reused; nil leaves that to the guide's own lifetime.
    public var seconds: TimeInterval? { self == .off ? nil : TimeInterval(rawValue) * 3_600 }
}

public enum LiveTVPreviewStyle: String, CaseIterable, Sendable {
    case behindGuide, topRight, off
}

/// What the guide's filter list offers under My Channels.
public enum LiveTVChannelFilterStyle: String, CaseIterable, Sendable {
    /// Plozz's Smart Guides, built from the tags Plozz reads from each channel (country, language, genre, 4K…).
    case favouriteFilters
    /// The provider's own groups, as the playlist names them.
    case providerGroups
}

/// How much the Apple TV guide fits into its programme cells.
public enum LiveTVGuideDensity: String, CaseIterable, Sendable {
    /// One line per programme, cut with "…" when its slot is too short.
    case normal
    /// Slightly smaller titles that take a second line in a short slot instead of being cut.
    case dense
}

/// How the Apple TV Live TV page lays out the lineup.
public enum LiveTVGuideDisplay: String, CaseIterable, Sendable {
    /// The programme guide: channels down the side, what's on across a timeline.
    case guide
    /// A grid of channel cards (logo, name, number, quality, country), for lineups without guide data or people who don't want it.
    case channelList

    /// What Live TV shows: the channel list when the person chose it, and also when the lineup has no guide at all (an empty
    /// guide would be nothing but "No program guide available" rows). `hasNoGuide` must be settled, not "still loading".
    public static func shown(preferred: LiveTVGuideDisplay, hasNoGuide: Bool) -> LiveTVGuideDisplay {
        hasNoGuide ? .channelList : preferred
    }
}

/// Profile-scoped preferences that control how Live TV channels are presented.
public struct LiveTVViewSettings: Equatable, Sendable {
    public var startsWithCategories: Bool
    public var sortByName: Bool
    public var cleanChannelNames: Bool
    public private(set) var previewStyle: LiveTVPreviewStyle
    public var autoPreview: Bool {
        get { previewStyle != .off }
        set { previewStyle = newValue ? .behindGuide : .off }
    }
    public var hasChosenAutoPreview: Bool
    public var keepWatchingWhileBrowsing: Bool
    public var favoritesOnly: Bool
    public var guideOnly: Bool
    public var wifiOnly: Bool
    /// Keep the channel playing in the guide after leaving fullscreen.
    public var previewAfterWatching: Bool
    /// Show the Recently watched row at the top of the guide.
    public var showsRecentChannels: Bool
    public var guideUpdateInterval: LiveTVGuideUpdateInterval
    /// What the guide's filter list offers: Smart Guides (the default) or the provider's groups.
    public var channelFilterStyle: LiveTVChannelFilterStyle
    /// How the Apple TV guide draws programme titles: Dense (the default: a short slot's title takes a second line) or Normal.
    public var guideDensity: LiveTVGuideDensity
    /// How the Apple TV Live TV page lays out the lineup: the guide (the default) or the channel list. With no guide data at all
    /// the channel list shows either way (`LiveTVGuideDisplay.shown`).
    public var guideDisplay: LiveTVGuideDisplay
    /// Collapse duplicate channels across providers and within-provider quality/backup variants into one guide row.
    public var deduplicateChannels: Bool
    /// Preferred provider source IDs in priority order for breaking quality ties when deduplicating channels.
    public var providerPriority: [String]

    public init(
        sortByName: Bool = false,
        autoPreview: Bool = true,
        keepWatchingWhileBrowsing: Bool = false,
        favoritesOnly: Bool = false,
        guideOnly: Bool = false,
        wifiOnly: Bool = false,
        previewAfterWatching: Bool = true,
        showsRecentChannels: Bool = true,
        hasChosenAutoPreview: Bool = false,
        startsWithCategories: Bool = true,
        cleanChannelNames: Bool = true,
        guideUpdateInterval: LiveTVGuideUpdateInterval = .twelveHours,
        previewStyle: LiveTVPreviewStyle? = nil,
        channelFilterStyle: LiveTVChannelFilterStyle = .favouriteFilters,
        guideDensity: LiveTVGuideDensity = .dense,
        guideDisplay: LiveTVGuideDisplay = .guide,
        deduplicateChannels: Bool = true,
        providerPriority: [String] = []
    ) {
        self.channelFilterStyle = channelFilterStyle
        self.guideDensity = guideDensity
        self.guideDisplay = guideDisplay
        self.startsWithCategories = startsWithCategories
        self.sortByName = sortByName
        self.cleanChannelNames = cleanChannelNames
        self.previewStyle = previewStyle ?? (autoPreview ? .behindGuide : .off)
        self.hasChosenAutoPreview = hasChosenAutoPreview
        self.keepWatchingWhileBrowsing = keepWatchingWhileBrowsing
        self.favoritesOnly = favoritesOnly
        self.guideOnly = guideOnly
        self.wifiOnly = wifiOnly
        self.previewAfterWatching = previewAfterWatching
        self.showsRecentChannels = showsRecentChannels
        self.guideUpdateInterval = guideUpdateInterval
        self.deduplicateChannels = deduplicateChannels
        self.providerPriority = Self.sanitizedProviderPriority(providerPriority)
    }

    public static func sanitizedProviderPriority(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.compactMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
            return trimmed
        }
    }

    public var allowsAutomaticPreview: Bool { hasChosenAutoPreview && autoPreview }

    public mutating func choosePreviewStyle(_ style: LiveTVPreviewStyle) {
        previewStyle = style
        hasChosenAutoPreview = true
    }

    public mutating func chooseAutoPreview(_ enabled: Bool) {
        choosePreviewStyle(enabled ? .behindGuide : .off)
    }
}

public protocol LiveTVViewSettingsStoring: Sendable {
    func load() -> LiveTVViewSettings
    func save(_ settings: LiveTVViewSettings)
}

/// Persists Live TV view preferences as independent typed values.
///
/// Each key is profile-scoped so changing channel presentation for one household
/// profile does not affect another profile.
public final class LiveTVViewSettingsStore: LiveTVViewSettingsStoring, @unchecked Sendable {
    public static let didChange = Notification.Name("com.plozz.liveTV.view.didChange")
    static let sortByNameKey = "com.plozz.liveTV.view.sortByName"
    static let cleanChannelNamesKey = "com.plozz.liveTV.view.cleanChannelNames"
    static let autoPreviewKey = "com.plozz.liveTV.view.autoPreview"
    static let previewStyleKey = "com.plozz.liveTV.view.previewStyle"
    static let hasChosenPreviewStyleKey = "com.plozz.liveTV.view.hasChosenPreviewStyle"
    static let hasChosenAutoPreviewKey = "com.plozz.liveTV.view.hasChosenAutoPreview"
    static let keepWatchingWhileBrowsingKey = "com.plozz.liveTV.view.keepWatchingWhileBrowsing"
    static let favoritesOnlyKey = "com.plozz.liveTV.view.favoritesOnly"
    static let guideOnlyKey = "com.plozz.liveTV.view.guideOnly"
    static let wifiOnlyKey = "com.plozz.liveTV.view.wifiOnly"
    static let previewAfterWatchingKey = "com.plozz.liveTV.view.previewAfterWatching"
    static let showsRecentChannelsKey = "com.plozz.liveTV.view.showsRecentChannels"
    static let startsWithCategoriesKey = "com.plozz.liveTV.view.startsWithCategories"
    static let guideUpdateIntervalKey = "com.plozz.liveTV.view.guideUpdateHours"
    static let channelFilterStyleKey = "com.plozz.liveTV.view.channelFilterStyle"
    static let guideDensityKey = "com.plozz.liveTV.view.guideDensity"
    static let guideDisplayKey = "com.plozz.liveTV.view.guideDisplay"
    static let deduplicateChannelsKey = "com.plozz.liveTV.view.deduplicateChannels"
    static let providerPriorityKey = "com.plozz.liveTV.view.providerPriority"

    private let defaults: UserDefaults
    private let sortByNameKey: String
    private let cleanChannelNamesKey: String
    private let autoPreviewKey: String
    private let previewStyleKey: String
    private let hasChosenPreviewStyleKey: String
    private let hasChosenAutoPreviewKey: String
    private let keepWatchingWhileBrowsingKey: String
    private let favoritesOnlyKey: String
    private let guideOnlyKey: String
    private let wifiOnlyKey: String
    private let previewAfterWatchingKey: String
    private let showsRecentChannelsKey: String
    private let startsWithCategoriesKey: String
    private let guideUpdateIntervalKey: String
    private let channelFilterStyleKey: String
    private let guideDensityKey: String
    private let guideDisplayKey: String
    private let deduplicateChannelsKey: String
    private let providerPriorityKey: String

    /// - Parameter namespace: per-profile scope. `nil` (the default/primary
    ///   profile) uses un-suffixed keys; other profiles pass their `Profile.id`.
    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.sortByNameKey = SettingsKey.scoped(Self.sortByNameKey, namespace: namespace)
        self.cleanChannelNamesKey = SettingsKey.scoped(Self.cleanChannelNamesKey, namespace: namespace)
        self.autoPreviewKey = SettingsKey.scoped(Self.autoPreviewKey, namespace: namespace)
        self.previewStyleKey = SettingsKey.scoped(Self.previewStyleKey, namespace: namespace)
        self.hasChosenPreviewStyleKey = SettingsKey.scoped(Self.hasChosenPreviewStyleKey, namespace: namespace)
        self.hasChosenAutoPreviewKey = SettingsKey.scoped(Self.hasChosenAutoPreviewKey, namespace: namespace)
        self.keepWatchingWhileBrowsingKey = SettingsKey.scoped(
            Self.keepWatchingWhileBrowsingKey, namespace: namespace
        )
        self.favoritesOnlyKey = SettingsKey.scoped(Self.favoritesOnlyKey, namespace: namespace)
        self.guideOnlyKey = SettingsKey.scoped(Self.guideOnlyKey, namespace: namespace)
        self.wifiOnlyKey = SettingsKey.scoped(Self.wifiOnlyKey, namespace: namespace)
        self.previewAfterWatchingKey = SettingsKey.scoped(Self.previewAfterWatchingKey, namespace: namespace)
        self.showsRecentChannelsKey = SettingsKey.scoped(Self.showsRecentChannelsKey, namespace: namespace)
        self.startsWithCategoriesKey = SettingsKey.scoped(Self.startsWithCategoriesKey, namespace: namespace)
        self.guideUpdateIntervalKey = SettingsKey.scoped(Self.guideUpdateIntervalKey, namespace: namespace)
        self.channelFilterStyleKey = SettingsKey.scoped(Self.channelFilterStyleKey, namespace: namespace)
        self.guideDensityKey = SettingsKey.scoped(Self.guideDensityKey, namespace: namespace)
        self.guideDisplayKey = SettingsKey.scoped(Self.guideDisplayKey, namespace: namespace)
        self.deduplicateChannelsKey = SettingsKey.scoped(Self.deduplicateChannelsKey, namespace: namespace)
        self.providerPriorityKey = SettingsKey.scoped(Self.providerPriorityKey, namespace: namespace)
    }

    public func load() -> LiveTVViewSettings {
        let fallback = LiveTVViewSettings()
        let hasChosen = value(forKey: hasChosenPreviewStyleKey, default: false)
            || value(forKey: hasChosenAutoPreviewKey, default: fallback.hasChosenAutoPreview)
        return LiveTVViewSettings(
            sortByName: value(forKey: sortByNameKey, default: fallback.sortByName),
            autoPreview: value(forKey: autoPreviewKey, default: fallback.autoPreview),
            keepWatchingWhileBrowsing: value(
                forKey: keepWatchingWhileBrowsingKey, default: fallback.keepWatchingWhileBrowsing
            ),
            favoritesOnly: value(forKey: favoritesOnlyKey, default: fallback.favoritesOnly),
            guideOnly: value(forKey: guideOnlyKey, default: fallback.guideOnly),
            wifiOnly: value(forKey: wifiOnlyKey, default: fallback.wifiOnly),
            previewAfterWatching: value(forKey: previewAfterWatchingKey, default: fallback.previewAfterWatching),
            showsRecentChannels: value(forKey: showsRecentChannelsKey, default: fallback.showsRecentChannels),
            hasChosenAutoPreview: hasChosen,
            startsWithCategories: value(forKey: startsWithCategoriesKey, default: fallback.startsWithCategories),
            cleanChannelNames: value(forKey: cleanChannelNamesKey, default: fallback.cleanChannelNames),
            guideUpdateInterval: (defaults.object(forKey: guideUpdateIntervalKey) as? Int)
                .flatMap(LiveTVGuideUpdateInterval.init) ?? fallback.guideUpdateInterval,
            previewStyle: defaults.string(forKey: previewStyleKey).flatMap(LiveTVPreviewStyle.init(rawValue:)),
            channelFilterStyle: defaults.string(forKey: channelFilterStyleKey)
                .flatMap(LiveTVChannelFilterStyle.init(rawValue:)) ?? fallback.channelFilterStyle,
            guideDensity: defaults.string(forKey: guideDensityKey)
                .flatMap(LiveTVGuideDensity.init(rawValue:)) ?? fallback.guideDensity,
            guideDisplay: defaults.string(forKey: guideDisplayKey)
                .flatMap(LiveTVGuideDisplay.init(rawValue:)) ?? fallback.guideDisplay,
            deduplicateChannels: value(forKey: deduplicateChannelsKey, default: fallback.deduplicateChannels),
            providerPriority: (defaults.object(forKey: providerPriorityKey) as? [String]) ?? fallback.providerPriority
        )
    }

    public func save(_ settings: LiveTVViewSettings) {
        defaults.set(settings.sortByName, forKey: sortByNameKey)
        defaults.set(settings.cleanChannelNames, forKey: cleanChannelNamesKey)
        defaults.set(settings.autoPreview, forKey: autoPreviewKey)
        defaults.set(settings.hasChosenAutoPreview, forKey: hasChosenAutoPreviewKey)
        if settings.hasChosenAutoPreview {
            defaults.set(settings.previewStyle.rawValue, forKey: previewStyleKey)
            defaults.set(true, forKey: hasChosenPreviewStyleKey)
        }
        defaults.set(settings.keepWatchingWhileBrowsing, forKey: keepWatchingWhileBrowsingKey)
        defaults.set(settings.favoritesOnly, forKey: favoritesOnlyKey)
        defaults.set(settings.guideOnly, forKey: guideOnlyKey)
        defaults.set(settings.wifiOnly, forKey: wifiOnlyKey)
        defaults.set(settings.previewAfterWatching, forKey: previewAfterWatchingKey)
        defaults.set(settings.showsRecentChannels, forKey: showsRecentChannelsKey)
        defaults.set(settings.startsWithCategories, forKey: startsWithCategoriesKey)
        defaults.set(settings.guideUpdateInterval.rawValue, forKey: guideUpdateIntervalKey)
        defaults.set(settings.channelFilterStyle.rawValue, forKey: channelFilterStyleKey)
        defaults.set(settings.guideDensity.rawValue, forKey: guideDensityKey)
        defaults.set(settings.guideDisplay.rawValue, forKey: guideDisplayKey)
        defaults.set(settings.deduplicateChannels, forKey: deduplicateChannelsKey)
        defaults.set(LiveTVViewSettings.sanitizedProviderPriority(settings.providerPriority), forKey: providerPriorityKey)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func value(forKey key: String, default fallback: Bool) -> Bool {
        guard let stored = defaults.object(forKey: key) else { return fallback }
        return stored as? Bool ?? fallback
    }
}

import CoreModels
import Foundation

/// Logo Sources and Guide Sources on Set Up My Channels: the sources in the order a channel asks them, each on or off.
///
/// The saved setting and the page's draft rules. Logo resolution reads it through `LiveTVLogoSourceOrder` (`LiveTVChannelLogoService`)
/// and the guide fetch through `LiveTVGuideSourceOrder` (`IPTVProvider.retrieveGuide`); the default order is today's fixed behaviour.
public struct LiveTVSourcePriority: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public var isOn: Bool

        public init(id: String, isOn: Bool = true) {
            self.id = id
            self.isOn = isOn
        }
    }

    /// Saved order, including sources that are not available now (a removed provider keeps its place if it comes back).
    public var entries: [Entry]

    public init(entries: [Entry] = []) { self.entries = entries }

    /// The sources the page lists, in the saved order; available sources the setting has not seen follow in `defaultOrder`.
    public func shown(defaultOrder: [String]) -> [Entry] {
        let available = Set(defaultOrder)
        var seen = Set<String>()
        var shown = entries.filter { available.contains($0.id) && seen.insert($0.id).inserted }
        shown += defaultOrder.filter { seen.insert($0).inserted }.map { Entry(id: $0) }
        return shown
    }

    /// Whether the shown order is the default one (Reset to Default Order is then dim).
    public func isDefaultOrder(defaultOrder: [String]) -> Bool {
        shown(defaultOrder: defaultOrder).map(\.id) == defaultOrder
    }

    public mutating func toggle(_ id: String, defaultOrder: [String]) {
        var shown = shown(defaultOrder: defaultOrder)
        guard let index = shown.firstIndex(where: { $0.id == id }) else { return }
        shown[index].isOn.toggle()
        merge(shown)
    }

    /// Moves a source one place (`offset` ±1) among the shown ones; false at either end.
    @discardableResult
    public mutating func move(_ id: String, by offset: Int, defaultOrder: [String]) -> Bool {
        var shown = shown(defaultOrder: defaultOrder)
        guard let index = shown.firstIndex(where: { $0.id == id }), shown.indices.contains(index + offset) else { return false }
        shown.swapAt(index, index + offset)
        merge(shown)
        return true
    }

    /// The default order, keeping each source on or off as it is.
    public mutating func resetOrder(defaultOrder: [String]) {
        let current = Dictionary(uniqueKeysWithValues: shown(defaultOrder: defaultOrder).map { ($0.id, $0.isOn) })
        merge(defaultOrder.map { Entry(id: $0, isOn: current[$0] ?? true) })
    }

    /// Writes `shown` back, keeping the places of saved sources that are not available now.
    private mutating func merge(_ shown: [Entry]) {
        let shownIDs = Set(shown.map(\.id))
        var replacement = shown[...]
        entries = entries.map { entry in
            guard shownIDs.contains(entry.id), let next = replacement.popFirst() else { return entry }
            return next
        }
        entries += replacement
    }
}

/// The two ordered lists and the Plays First choice that My Channels saves with the lineup. They wait for Apply like the lineup does.
public struct LiveTVLineupPreferences: Codable, Equatable, Sendable {
    public var playsFirst: LiveTVPlaysFirst
    public var logoSources: LiveTVSourcePriority
    public var guideSources: LiveTVSourcePriority

    public init(
        playsFirst: LiveTVPlaysFirst = LiveTVPlaysFirst(), logoSources: LiveTVSourcePriority = LiveTVSourcePriority(),
        guideSources: LiveTVSourcePriority = LiveTVSourcePriority()
    ) {
        self.playsFirst = playsFirst
        self.logoSources = logoSources
        self.guideSources = guideSources
    }

    /// Guide Sources is device-wide (`LiveTVGuideSourceSettings`), so it is not part of the saved profile value.
    private enum CodingKeys: String, CodingKey { case playsFirst, logoSources }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        playsFirst = try container.decodeIfPresent(LiveTVPlaysFirst.self, forKey: .playsFirst) ?? LiveTVPlaysFirst()
        logoSources = try container.decodeIfPresent(LiveTVSourcePriority.self, forKey: .logoSources) ?? LiveTVSourcePriority()
        guideSources = LiveTVSourcePriority()
    }
}

/// A provider (a playlist or a server) as My Channels lists it.
public struct LiveTVLineupProvider: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isEnabled: Bool

    public init(id: String, name: String, isEnabled: Bool) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
    }
}

/// The two ordered lists of Set Up My Channels and the ids of their sources.
public enum LiveTVSourcePriorityKind: String, CaseIterable, Sendable {
    case logo, guide

    public static let tmdbID = "tmdb"
    public static let wikidataID = "wikidata"
    public static let guideIconsID = "guideIcons"
    public static let extraGuidesID = "extraGuides"
    public static let providerGuidesID = "providerGuides"

    /// Today's fixed order. Logos: TMDB, then Wikidata/Commons, then the guide's own icons (`LiveTVLogoSource`; a provider's own
    /// logo is never a source). Guides: the provider's own listings, then the extra guides that fill the gaps. Schedules Direct is
    /// not a Live TV guide source today and is not listed.
    public var defaultOrder: [String] {
        switch self {
        case .logo: [Self.tmdbID, Self.wikidataID, Self.guideIconsID]
        case .guide: [Self.providerGuidesID, Self.extraGuidesID]
        }
    }
}

/// The logo sources a channel asks, in the user's order. The standard value is today's behaviour and takes the unchanged resolution
/// path (`LiveTVChannelLogoService.displayedLogo`). A user's own override is not a source: it always wins.
public struct LiveTVLogoSourceOrder: Equatable, Sendable {
    public var order: [LiveTVLogoSource]
    public var enabled: Set<LiveTVLogoSource>

    public static let standardOrder: [LiveTVLogoSource] = [.tmdb, .wikidata, .xmltv]
    public static let standard = LiveTVLogoSourceOrder(order: standardOrder, enabled: Set(standardOrder))

    public init(order: [LiveTVLogoSource], enabled: Set<LiveTVLogoSource>) {
        self.order = order
        self.enabled = enabled
    }

    /// The order the setting's logo entries describe; the three sources exist always, so `shown` lists them all.
    public init(_ priority: LiveTVSourcePriority) {
        let shown = priority.shown(defaultOrder: LiveTVSourcePriorityKind.logo.defaultOrder)
        let sources = shown.compactMap { entry in Self.source(forID: entry.id).map { ($0, entry.isOn) } }
        order = sources.map(\.0)
        enabled = Set(sources.filter(\.1).map(\.0))
    }

    public var isStandard: Bool { self == .standard }
    /// The order is today's; only some sources are off, so the quality rules of `LiveTVLogoQuality.choose` still decide among those on.
    public var keepsStandardOrder: Bool { order == Self.standardOrder }

    static func source(forID id: String) -> LiveTVLogoSource? {
        switch id {
        case LiveTVSourcePriorityKind.tmdbID: .tmdb
        case LiveTVSourcePriorityKind.wikidataID: .wikidata
        case LiveTVSourcePriorityKind.guideIconsID: .xmltv
        default: nil
        }
    }
}

extension LiveTVGuideSourceOrder {
    /// The guide fetch order the setting's guide entries describe.
    public init(_ priority: LiveTVSourcePriority) {
        let shown = priority.shown(defaultOrder: LiveTVSourcePriorityKind.guide.defaultOrder)
        let sources = shown.compactMap { entry -> (Source, Bool)? in
            switch entry.id {
            case LiveTVSourcePriorityKind.providerGuidesID: (.provider, entry.isOn)
            case LiveTVSourcePriorityKind.extraGuidesID: (.extra, entry.isOn)
            default: nil
            }
        }
        self.init(order: sources.map(\.0), enabled: Set(sources.filter(\.1).map(\.0)))
    }
}

extension LiveTVSourcePriority {
    /// The entries a guide fetch order describes.
    public init(_ order: LiveTVGuideSourceOrder) {
        entries = order.order.map { source in
            Entry(id: source == .provider ? LiveTVSourcePriorityKind.providerGuidesID : LiveTVSourcePriorityKind.extraGuidesID,
                  isOn: order.enabled.contains(source))
        }
    }
}

/// The per-source counts My Channels shows on Logo Sources ("N logos") and Guide Sources ("N channels with listings"), by source id.
/// Computed off the main thread once per lineup or guide change (`LiveTVPrototypeModel.sourceCounts`), never while drawing.
public struct LiveTVSourceCounts: Equatable, Sendable {
    public var logos: [String: Int]
    /// Provider Listings and the extra guide; a source without a known count has no entry.
    public var guides: [String: Int]

    public init(logos: [String: Int] = [:], guides: [String: Int] = [:]) {
        self.logos = logos
        self.guides = guides
    }

    public func count(_ kind: LiveTVSourcePriorityKind, id: String) -> Int? {
        switch kind {
        case .logo: logos[id]
        case .guide: guides[id]
        }
    }
}

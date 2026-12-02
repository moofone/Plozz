import CoreModels
import Foundation
import Observation

public enum LiveTVLineupStoreError: Error, Equatable, Sendable {
    case invalidStoredValue
    case encodingFailed
}

public protocol LiveTVLineupStoring: Sendable {
    func load() throws -> (lineup: LiveTVLineup, inventory: LiveTVLineupInventory)?
    func save(lineup: LiveTVLineup) throws
    func save(inventory: LiveTVLineupInventory) throws
    /// Plays First and the Logo Sources order of the profile; `nil` when none was saved.
    func loadPreferences() throws -> LiveTVLineupPreferences?
    func save(preferences: LiveTVLineupPreferences) throws
}

extension LiveTVLineupStoring {
    public func loadPreferences() throws -> LiveTVLineupPreferences? { nil }
    public func save(preferences: LiveTVLineupPreferences) throws {}
}

/// One profile's lineup and the last inventory of the provider's list, in `UserDefaults` under the profile's namespace like the
/// other Live TV preferences. Device-local. An unreadable stored value is reported and never overwritten.
public final class LiveTVLineupStore: LiveTVLineupStoring, @unchecked Sendable {
    static let baseKey = "com.plozz.liveTV.lineup"
    private let defaults: UserDefaults
    private let lineupKey: String
    private let inventoryKey: String
    private let preferencesKey: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        lineupKey = SettingsKey.scoped(Self.baseKey, namespace: namespace)
        inventoryKey = SettingsKey.scoped(Self.baseKey + ".inventory", namespace: namespace)
        preferencesKey = SettingsKey.scoped(Self.baseKey + ".preferences", namespace: namespace)
    }

    public func load() throws -> (lineup: LiveTVLineup, inventory: LiveTVLineupInventory)? {
        lock.lock()
        defer { lock.unlock() }
        guard let stored = defaults.object(forKey: lineupKey) else { return nil }
        guard let data = stored as? Data, let lineup = try? JSONDecoder().decode(LiveTVLineup.self, from: data) else {
            throw LiveTVLineupStoreError.invalidStoredValue
        }
        // The inventory is a cache of the provider's list: an unreadable one is only a missing one.
        let inventory = (defaults.data(forKey: inventoryKey)).flatMap { try? JSONDecoder().decode(LiveTVLineupInventory.self, from: $0) }
        return (lineup, inventory ?? .empty)
    }

    public func save(lineup: LiveTVLineup) throws {
        guard let data = try? JSONEncoder().encode(lineup) else { throw LiveTVLineupStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        if let stored = defaults.object(forKey: lineupKey),
           !(stored is Data && (try? JSONDecoder().decode(LiveTVLineup.self, from: stored as! Data)) != nil) {
            throw LiveTVLineupStoreError.invalidStoredValue
        }
        defaults.set(data, forKey: lineupKey)
    }

    public func save(inventory: LiveTVLineupInventory) throws {
        guard let data = try? JSONEncoder().encode(inventory) else { throw LiveTVLineupStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        defaults.set(data, forKey: inventoryKey)
    }

    public func loadPreferences() throws -> LiveTVLineupPreferences? {
        lock.lock()
        defer { lock.unlock() }
        guard let stored = defaults.object(forKey: preferencesKey) else { return nil }
        guard let data = stored as? Data, let preferences = try? JSONDecoder().decode(LiveTVLineupPreferences.self, from: data) else {
            throw LiveTVLineupStoreError.invalidStoredValue
        }
        return preferences
    }

    public func save(preferences: LiveTVLineupPreferences) throws {
        guard let data = try? JSONEncoder().encode(preferences) else { throw LiveTVLineupStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        if let stored = defaults.object(forKey: preferencesKey),
           !(stored is Data && (try? JSONDecoder().decode(LiveTVLineupPreferences.self, from: stored as! Data)) != nil) {
            throw LiveTVLineupStoreError.invalidStoredValue
        }
        defaults.set(data, forKey: preferencesKey)
    }
}

/// The chips of one sheet section.
public struct LiveTVLineupChip: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable { case place, group, adult }
    public let id: String
    public let kind: Kind
    public let title: String
    public let count: Int
    public let isOn: Bool
}

public struct LiveTVLineupSection: Equatable, Identifiable, Sendable {
    public enum Kind: String, Equatable, Sendable { case countries, regions, withoutCountry, adult }
    public var id: String { kind.rawValue }
    public let kind: Kind
    public let title: String
    public let chips: [LiveTVLineupChip]
}

public enum LiveTVLineupKeep: String, CaseIterable, Sendable {
    case favouritesAndRecents, liveEvents, searchLeftOut
}

/// What one Apply changed.
public struct LiveTVLineupApplyOutcome: Equatable, Sendable {
    public var lineupChanged = false
    public var logoSourcesChanged = false
    public var guideSourcesChanged = false
    public var playsFirstChanged = false
}

/// My Channels: the saved lineup, the sheet's draft of it, and the inventory the sheet counts from.
/// Nothing changes until `apply()`; `discard()` (Back) drops the draft.
@MainActor @Observable
public final class LiveTVLineupState {
    public private(set) var applied: LiveTVLineup
    public private(set) var inventory: LiveTVLineupInventory
    public private(set) var draft: LiveTVLineup
    /// Channels the lineup left out of the last import, by name, for Search.
    public private(set) var leftOut: [LiveTVLeftOutChannel] = []
    /// Set when the saved lineup could not be read or written; the standard lineup stays in force and is not saved over it.
    public private(set) var storeFailed = false
    /// Plays First, Logo Sources and Guide Sources: what is in force and the sheet's draft of it. They wait for Apply with the lineup.
    public private(set) var appliedPreferences: LiveTVLineupPreferences
    public private(set) var draftPreferences: LiveTVLineupPreferences
    /// The providers My Channels lists (set by the host from the Live TV sources).
    public private(set) var providers: [LiveTVLineupProvider] = []
    /// What the last `apply()` changed, for the host to act on (a new import, a logo redraw, a guide rebuild).
    public private(set) var lastApplyOutcome = LiveTVLineupApplyOutcome()
    /// The per-source counts shown on the Logo Sources and Guide Sources pages; empty until the host sets them (`setSourceCounts`).
    public private(set) var sourceCounts = LiveTVSourceCounts()
    /// A Kids profile never sees Logo Sources and Guide Sources and cannot change them, least of all the device-wide guide order.
    public let isKidsProfile: Bool
    @ObservationIgnored private let store: (any LiveTVLineupStoring)?
    @ObservationIgnored private let guideSettings: LiveTVGuideSourceSettings
    @ObservationIgnored private var lowercasedLeftOut: [String] = []

    /// `guideSettings` defaults to the device-wide one for a profile with a store, and to an in-memory one without a store.
    public init(store: (any LiveTVLineupStoring)?, guideSettings: LiveTVGuideSourceSettings? = nil, isKidsProfile: Bool = false) {
        self.store = store
        self.isKidsProfile = isKidsProfile
        let guide = guideSettings ?? (store == nil ? LiveTVGuideSourceSettings(defaults: nil) : .shared)
        self.guideSettings = guide
        var lineup = LiveTVLineup.standard
        var inventory = LiveTVLineupInventory.empty
        var failed = false
        if let store {
            do {
                if let stored = try store.load() { (lineup, inventory) = stored }
            } catch {
                failed = true
            }
        }
        var preferences = LiveTVLineupPreferences()
        if let store {
            do {
                if let stored = try store.loadPreferences() { preferences = stored }
            } catch {
                failed = true
            }
        }
        preferences.guideSources = LiveTVSourcePriority(guide.current)
        appliedPreferences = preferences
        draftPreferences = preferences
        #if DEBUG
        if let override = Self.debugOverride { lineup = override }
        #endif
        applied = lineup
        draft = lineup
        self.inventory = inventory
        storeFailed = failed
    }

    #if DEBUG
    /// `-PlozzLiveTVDebugCountryPrefixes CA,US` loads only those countries (the earlier design-test filter, now a lineup).
    private static var debugOverride: LiveTVLineup? {
        debugLineup(from: UserDefaults.standard.string(forKey: "PlozzLiveTVDebugCountryPrefixes") ?? "")
    }

    /// The lineup of a comma-separated country list; "UK" is the United Kingdom (ISO "GB").
    nonisolated static func debugLineup(from raw: String) -> LiveTVLineup? {
        let codes = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { !$0.isEmpty }.map { $0 == "UK" ? "GB" : $0 }
        return codes.isEmpty ? nil : LiveTVLineup(placeIDs: Set(codes), removedGroupIDs: [], keepsLiveEvents: false)
    }
    #endif

    // MARK: The sheet

    /// Whether the draft differs from what is saved. Compared as the sheet shows it, so turning a source off and on again, or stepping
    /// Plays First round to where it started, is not a change.
    public var hasChanges: Bool { draft != applied || preferencesChange.any }

    private struct PreferencesChange {
        var logoSources = false
        var guideSources = false
        var playsFirst = false
        var any: Bool { logoSources || guideSources || playsFirst }
    }

    private var preferencesChange: PreferencesChange {
        let enabled = enabledProviderIDs
        return PreferencesChange(
            logoSources: sourceList(.logo, in: draftPreferences) != sourceList(.logo, in: appliedPreferences),
            guideSources: sourceList(.guide, in: draftPreferences) != sourceList(.guide, in: appliedPreferences),
            playsFirst: draftPreferences.playsFirst.mode != appliedPreferences.playsFirst.mode
                || draftPreferences.playsFirst.orderedProviders(enabled: enabled) != appliedPreferences.playsFirst.orderedProviders(enabled: enabled))
    }

    private func sourceList(_ kind: LiveTVSourcePriorityKind, in preferences: LiveTVLineupPreferences) -> [LiveTVSourcePriority.Entry] {
        (kind == .logo ? preferences.logoSources : preferences.guideSources).shown(defaultOrder: kind.defaultOrder)
    }

    /// The Logo Sources order in force, for the model of a profile (`LiveTVPrototypeModel.init(logoSourceOrder:)`).
    public var appliedLogoSourceOrder: LiveTVLogoSourceOrder { LiveTVLogoSourceOrder(appliedPreferences.logoSources) }

    public func setSourceCounts(_ counts: LiveTVSourceCounts) {
        if sourceCounts != counts { sourceCounts = counts }
    }
    public var draftCount: Int { inventory.keptCount(by: draft) }
    public var totalCount: Int { inventory.total }

    public func beginEditing() { discard() }
    public func discard() {
        draft = applied
        draftPreferences = appliedPreferences
    }

    public func togglePlace(_ id: String) {
        if draft.placeIDs.contains(id) { draft.placeIDs.remove(id) } else { draft.placeIDs.insert(id) }
    }

    public func toggleGroup(_ id: String) {
        if draft.removedGroupIDs.contains(id) { draft.removedGroupIDs.remove(id) } else { draft.removedGroupIDs.insert(id) }
    }

    public func toggleKeep(_ keep: LiveTVLineupKeep) {
        switch keep {
        case .favouritesAndRecents: draft.keepsFavouritesAndRecents.toggle()
        case .liveEvents: draft.keepsLiveEvents.toggle()
        case .searchLeftOut: draft.searchesLeftOut.toggle()
        }
    }

    public func isOn(_ keep: LiveTVLineupKeep) -> Bool {
        switch keep {
        case .favouritesAndRecents: draft.keepsFavouritesAndRecents
        case .liveEvents: draft.keepsLiveEvents
        case .searchLeftOut: draft.searchesLeftOut
        }
    }

    /// The sections for a search text, as the mockup's `lineupLayout`: countries and regions sorted by count, then (without a
    /// search) the groups without a country, then Adult. Adult is shown but cannot be switched on: no Parental PIN prompt is
    /// wired into this page yet, and Adult stays off (see `isAdultAvailable`).
    public func sections(query: String = "") -> [LiveTVLineupSection] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ title: String) -> Bool { needle.isEmpty || title.lowercased().contains(needle) }
        let countries = inventory.codeCounts.map { (code: $0.key, count: $0.value, title: LiveTVLineupPlace.title(ofCode: $0.key)) }
            .filter { matches($0.title) }
            .sorted { ($0.count, $1.title) > ($1.count, $0.title) }
            .map { LiveTVLineupChip(id: $0.code, kind: .place, title: $0.title, count: $0.count, isOn: draft.placeIDs.contains($0.code)) }
        let regions = LiveTVLineupPlace.regions.compactMap { region -> LiveTVLineupChip? in
            let count = inventory.count(ofRegion: region)
            guard count > 0, matches(region.title) else { return nil }
            return LiveTVLineupChip(id: region.id, kind: .place, title: region.title, count: count, isOn: draft.placeIDs.contains(region.id))
        }.sorted { ($0.count, $1.title) > ($1.count, $0.title) }
        let groups = needle.isEmpty ? inventory.groups.map {
            LiveTVLineupChip(id: $0.id, kind: .group, title: $0.id.isEmpty ? String(localized: "Everything Else") : $0.title, count: $0.count, isOn: draft.keepsGroup($0.id))
        } : []
        let adult = needle.isEmpty && inventory.adultCount > 0 ? [
            LiveTVLineupChip(id: "adult", kind: .adult, title: "Adult", count: inventory.adultCount, isOn: draft.includesAdult)
        ] : []
        return [
            LiveTVLineupSection(kind: .countries, title: "Countries", chips: countries),
            LiveTVLineupSection(kind: .regions, title: "Regions", chips: regions),
            LiveTVLineupSection(kind: .withoutCountry, title: "Without a Country", chips: groups),
            LiveTVLineupSection(kind: .adult, title: "Adult", chips: adult)
        ].filter { !$0.chips.isEmpty }
    }

    /// Adult can be listed but not turned on until a Parental PIN prompt guards it.
    public var isAdultAvailable: Bool { false }

    public func toggle(_ chip: LiveTVLineupChip) {
        switch chip.kind {
        case .place: togglePlace(chip.id)
        case .group: toggleGroup(chip.id)
        case .adult: break
        }
    }

    /// What the host does for what an Apply changed.
    public struct ApplyActions {
        /// The Logo Sources order to use from now on.
        public var applyLogoSourceOrder: (LiveTVLogoSourceOrder) -> Void = { _ in }
        /// One user-initiated guide rebuild (the Sync Now path), asked at most once per Apply and only when Guide Sources changed.
        public var syncNow: () -> Void = {}

        public init(applyLogoSourceOrder: @escaping (LiveTVLogoSourceOrder) -> Void = { _ in }, syncNow: @escaping () -> Void = {}) {
            self.applyLogoSourceOrder = applyLogoSourceOrder
            self.syncNow = syncNow
        }
    }

    /// Saves the draft. Returns whether the lineup changed (a new import is then due); `lastApplyOutcome` says what else changed.
    ///
    /// All or nothing: the preferences are saved first and the lineup second; when the lineup cannot be saved the preferences on disk
    /// go back to what they were, and nothing in memory changes. A failed Apply sets `storeFailed`, changes no setting (the device-wide
    /// guide order included), and runs none of `actions`.
    @discardableResult
    public func apply(actions: ApplyActions = ApplyActions()) -> Bool {
        lastApplyOutcome = LiveTVLineupApplyOutcome()
        guard hasChanges else { return false }
        let lineupChanged = draft != applied
        let change = preferencesChange
        if let store {
            let savedPreferences = change.any
            do {
                if savedPreferences { try store.save(preferences: draftPreferences) }
                if lineupChanged {
                    do { try store.save(lineup: draft) } catch {
                        if savedPreferences { try? store.save(preferences: appliedPreferences) }
                        throw error
                    }
                }
            } catch {
                storeFailed = true
                return false
            }
        }
        let outcome = LiveTVLineupApplyOutcome(
            lineupChanged: lineupChanged, logoSourcesChanged: change.logoSources, guideSourcesChanged: change.guideSources,
            playsFirstChanged: change.playsFirst)
        if outcome.guideSourcesChanged { guideSettings.update(LiveTVGuideSourceOrder(draftPreferences.guideSources)) }
        applied = draft
        appliedPreferences = draftPreferences
        lastApplyOutcome = outcome
        if outcome.logoSourcesChanged { actions.applyLogoSourceOrder(appliedLogoSourceOrder) }
        if outcome.guideSourcesChanged { actions.syncNow() }
        return lineupChanged
    }

    // MARK: Providers, Plays First and the source pages

    public func setProviders(_ providers: [LiveTVLineupProvider]) {
        if self.providers != providers { self.providers = providers }
    }

    public var enabledProviderIDs: [String] { providers.filter(\.isEnabled).map(\.id) }

    /// Plays First matters only when two providers can both have a channel.
    public var showsPlaysFirst: Bool { enabledProviderIDs.count > 1 }

    public var playsFirstChoice: LiveTVPlaysFirst.Choice? { draftPreferences.playsFirst.choice(enabled: enabledProviderIDs) }

    /// Select on the Plays First row.
    public func advancePlaysFirst() { draftPreferences.playsFirst.advance(enabled: enabledProviderIDs) }

    public func sourceEntries(_ kind: LiveTVSourcePriorityKind) -> [LiveTVSourcePriority.Entry] {
        priority(kind).shown(defaultOrder: kind.defaultOrder)
    }

    public func isDefaultSourceOrder(_ kind: LiveTVSourcePriorityKind) -> Bool {
        priority(kind).isDefaultOrder(defaultOrder: kind.defaultOrder)
    }

    public func toggleSource(_ kind: LiveTVSourcePriorityKind, id: String) {
        update(kind) { $0.toggle(id, defaultOrder: kind.defaultOrder) }
    }

    @discardableResult
    public func moveSource(_ kind: LiveTVSourcePriorityKind, id: String, by offset: Int) -> Bool {
        var moved = false
        update(kind) { moved = $0.move(id, by: offset, defaultOrder: kind.defaultOrder) }
        return moved
    }

    /// Back while a source is picked up: the order as it was when it was picked up.
    public func restoreSources(_ kind: LiveTVSourcePriorityKind, to entries: [LiveTVSourcePriority.Entry]) {
        update(kind) { $0.entries = entries }
    }

    public func resetSourceOrder(_ kind: LiveTVSourcePriorityKind) {
        update(kind) { $0.resetOrder(defaultOrder: kind.defaultOrder) }
    }

    private func priority(_ kind: LiveTVSourcePriorityKind) -> LiveTVSourcePriority {
        kind == .logo ? draftPreferences.logoSources : draftPreferences.guideSources
    }

    private func update(_ kind: LiveTVSourcePriorityKind, _ change: (inout LiveTVSourcePriority) -> Void) {
        guard !isKidsProfile else { return }
        switch kind {
        case .logo: change(&draftPreferences.logoSources)
        case .guide: change(&draftPreferences.guideSources)
        }
    }

    // MARK: The import

    /// Records what the last import found. Counts every row of the provider's list, loaded or not.
    public func record(inventory: LiveTVLineupInventory, leftOut: [LiveTVLeftOutChannel]) {
        self.inventory = inventory
        self.leftOut = leftOut
        lowercasedLeftOut = leftOut.map { $0.name.lowercased() }
        try? store?.save(inventory: inventory)
    }

    /// Left-out channels whose name contains the text (name index only; at most `limit`).
    public func leftOutChannels(matching query: String, limit: Int = 30) -> [LiveTVLeftOutChannel] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard applied.searchesLeftOut, needle.count >= 2 else { return [] }
        var found: [LiveTVLeftOutChannel] = []
        for index in lowercasedLeftOut.indices where lowercasedLeftOut[index].contains(needle) {
            found.append(leftOut[index])
            if found.count == limit { break }
        }
        return found
    }

    /// A saved favourite filter whose country is no longer in the lineup, as the mockup words it.
    public func missingCountryNotice(forTagIDs tagIDs: [String]) -> String? {
        for id in tagIDs {
            guard let code = Self.countryCode(forTagID: id), !applied.keeps(code: code) else { continue }
            return String(localized: "\(LiveTVLineupPlace.shortTitle(ofCode: code)) isn’t in My Channels — add it with Set Up My Channels")
        }
        return nil
    }

    private static func countryCode(forTagID id: String) -> String? {
        LiveTVChannelTagging.countryTitleByCode.first { LiveTVFilterTagCatalog.tagID($0.value) == id }?.key
    }
}

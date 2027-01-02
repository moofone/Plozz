import CoreModels
import Foundation
import Observation

/// Holds per-IPTV-provider Movies & TV Shows (VOD) filter access for Live TV source settings.
/// Injected through SwiftUI environment alongside `LiveTVAlternateAddressesModel` and `LiveTVExtraGuidesModel`.
@MainActor
@Observable
public final class LiveTVVODFilterModel {
    public typealias IsSupported = @MainActor (_ accountID: String) -> Bool
    public typealias LoadFilter = @MainActor (_ accountID: String) -> IPTVVODFilter
    public typealias LoadCachedInventory = @MainActor (_ accountID: String) -> IPTVVODInventory
    public typealias FetchInventory = @Sendable (_ accountID: String) async throws -> IPTVVODInventory
    public typealias SaveFilter = @MainActor (_ accountID: String, _ filter: IPTVVODFilter) throws -> Void
    public typealias AdultAccessProvider = @MainActor () -> LiveTVAdultAccess?

    private var revision = 0
    @ObservationIgnored private let isSupportedCheck: IsSupported
    @ObservationIgnored private let loadFilterClosure: LoadFilter
    @ObservationIgnored private let loadCachedInventoryClosure: LoadCachedInventory
    @ObservationIgnored private let fetchInventoryClosure: FetchInventory
    @ObservationIgnored private let saveFilterClosure: SaveFilter
    @ObservationIgnored private let adultAccessClosure: AdultAccessProvider

    public init(
        isSupported: @escaping IsSupported,
        loadFilter: @escaping LoadFilter,
        loadCachedInventory: @escaping LoadCachedInventory,
        fetchInventory: @escaping FetchInventory,
        saveFilter: @escaping SaveFilter,
        adultAccess: @escaping AdultAccessProvider = { nil }
    ) {
        self.isSupportedCheck = isSupported
        self.loadFilterClosure = loadFilter
        self.loadCachedInventoryClosure = loadCachedInventory
        self.fetchInventoryClosure = fetchInventory
        self.saveFilterClosure = saveFilter
        self.adultAccessClosure = adultAccess
    }

    public func isSupported(accountID: String) -> Bool {
        _ = revision
        return isSupportedCheck(accountID)
    }

    public func filter(for accountID: String) -> IPTVVODFilter {
        _ = revision
        return loadFilterClosure(accountID)
    }

    public func cachedInventory(for accountID: String) -> IPTVVODInventory {
        _ = revision
        return loadCachedInventoryClosure(accountID)
    }

    public func summary(for accountID: String, locale: Locale = .current) -> String {
        _ = revision
        let filter = loadFilterClosure(accountID)
        let inventory = loadCachedInventoryClosure(accountID)
        return Self.summaryText(filter: filter, inventory: inventory, locale: locale)
    }

    public static func summaryText(
        filter: IPTVVODFilter, inventory: IPTVVODInventory, locale: Locale = .current
    ) -> String {
        if !filter.isFiltering {
            if inventory.total > 0 {
                return "\(inventory.total.formatted(.number.locale(locale))) titles"
            }
            return "All movies and TV shows"
        }
        var names: [String] = []
        if !filter.includesEveryPlace {
            let countryNames = filter.placeIDs
                .filter { !$0.hasPrefix("region.") }
                .map { IPTVVODPlace.shortTitle(ofCode: $0, locale: locale) }
                .sorted()
            let regionNames = IPTVVODPlace.regions
                .filter { filter.placeIDs.contains($0.id) }
                .map(\.title)
            names = countryNames + regionNames
        }
        let countPart: String? = inventory.total > 0
            ? "\(inventory.keptCount(by: filter).formatted(.number.locale(locale))) of \(inventory.total.formatted(.number.locale(locale))) titles"
            : nil
        if !names.isEmpty {
            let shown = names.prefix(3)
            let extra = names.count - shown.count
            let joined = shown.formatted(.list(type: .and, width: .narrow).locale(locale))
            let placePart = extra > 0 ? "\(joined) +\(extra) more" : joined
            if let countPart { return "\(placePart) · \(countPart)" }
            return placePart
        }
        return countPart ?? "Filtered"
    }

    public func makeState(accountID: String, sourceName: String) -> LiveTVVODFilterState {
        let initialFilter = loadFilterClosure(accountID)
        let initialInventory = loadCachedInventoryClosure(accountID)
        return LiveTVVODFilterState(
            accountID: accountID,
            sourceName: sourceName,
            filter: initialFilter,
            inventory: initialInventory,
            adultAccess: adultAccessClosure,
            fetchInventory: { [fetchInventoryClosure] in
                try await fetchInventoryClosure(accountID)
            },
            saveFilter: { [weak self, saveFilterClosure] updated in
                try saveFilterClosure(accountID, updated)
                self?.revision += 1
            },
            onInventoryLoaded: { [weak self] in
                self?.revision += 1
            }
        )
    }

    public func refresh() {
        revision += 1
    }
}

/// Interactive My Channels–style chip-picker state for filtering one IPTV provider's VOD catalog.
@MainActor
@Observable
public final class LiveTVVODFilterState {
    public let accountID: String
    public let sourceName: String
    public private(set) var applied: IPTVVODFilter
    public private(set) var draft: IPTVVODFilter
    public private(set) var inventory: IPTVVODInventory
    public private(set) var isLoadingInventory = false
    public private(set) var inventoryFailed = false
    public private(set) var storeFailed = false

    @ObservationIgnored public var adultAccess: @MainActor () -> LiveTVAdultAccess?
    @ObservationIgnored private let fetchInventoryClosure: @Sendable () async throws -> IPTVVODInventory
    @ObservationIgnored private let saveFilterClosure: @MainActor (IPTVVODFilter) throws -> Void
    @ObservationIgnored private let onInventoryLoaded: @MainActor () -> Void

    public init(
        accountID: String,
        sourceName: String,
        filter: IPTVVODFilter = .standard,
        inventory: IPTVVODInventory = .empty,
        adultAccess: @escaping @MainActor () -> LiveTVAdultAccess? = { nil },
        fetchInventory: @escaping @Sendable () async throws -> IPTVVODInventory,
        saveFilter: @escaping @MainActor (IPTVVODFilter) throws -> Void,
        onInventoryLoaded: @escaping @MainActor () -> Void = {}
    ) {
        self.accountID = accountID
        self.sourceName = sourceName
        self.applied = filter
        self.draft = filter
        self.inventory = inventory
        self.adultAccess = adultAccess
        self.fetchInventoryClosure = fetchInventory
        self.saveFilterClosure = saveFilter
        self.onInventoryLoaded = onInventoryLoaded
    }

    public var hasChanges: Bool { draft != applied }
    public var draftCount: Int { inventory.keptCount(by: allowed(draft)) }
    public var totalCount: Int { inventory.total }
    public var isAdultOn: Bool { allowed(draft).includesAdult }

    public func beginEditing() {
        draft = applied
        storeFailed = false
    }

    public func discard() {
        draft = applied
    }

    public func loadInventory() async {
        guard !isLoadingInventory else { return }
        isLoadingInventory = true
        inventoryFailed = false
        defer { isLoadingInventory = false }
        do {
            let loaded = try await fetchInventoryClosure()
            guard !Task.isCancelled else { return }
            inventory = loaded
            onInventoryLoaded()
        } catch is CancellationError {
            return
        } catch {
            inventoryFailed = true
        }
    }

    public func togglePlace(_ id: String) {
        if draft.placeIDs.contains(id) { draft.placeIDs.remove(id) }
        else { draft.placeIDs.insert(id) }
        draft.includesEveryPlace = draft.placeIDs.isEmpty
    }

    public func selectEveryPlace() {
        draft.placeIDs = []
        draft.includesEveryPlace = true
    }

    public func toggleGroup(_ id: String) {
        if draft.removedGroupIDs.contains(id) { draft.removedGroupIDs.remove(id) }
        else { draft.removedGroupIDs.insert(id) }
    }

    public func toggle(_ chip: LiveTVLineupChip) {
        switch chip.kind {
        case .everyPlace:
            selectEveryPlace()
        case .place:
            togglePlace(chip.id)
        case .group:
            toggleGroup(chip.id)
        case .adult:
            if isAdultOn {
                draft.includesAdult = false
                draft.adultApproval = nil
            } else if adultAccess() == nil {
                draft.includesAdult = true
            }
        }
    }

    public func turnOnAdult(parentalPIN pin: String) -> Bool {
        guard let approval = adultAccess()?.approval(parentalPIN: pin) else { return false }
        draft.includesAdult = true
        draft.adultApproval = approval
        return true
    }

    public func sections(query: String = "", locale: Locale = .current) -> [LiveTVLineupSection] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ title: String) -> Bool { needle.isEmpty || title.lowercased().contains(needle) }

        let countries = inventory.codeCounts
            .map { (code: $0.key, count: $0.value, title: IPTVVODPlace.title(ofCode: $0.key, locale: locale)) }
            .filter { matches($0.title) }
            .sorted { ($0.count, $1.title) > ($1.count, $0.title) }
            .map {
                LiveTVLineupChip(
                    id: $0.code, kind: .place, title: $0.title, count: $0.count,
                    isOn: draft.placeIDs.contains($0.code)
                )
            }

        let placedCount = inventory.codeCounts.values.reduce(0, +) + inventory.regionCounts.values.reduce(0, +)
        let everyPlace = needle.isEmpty && placedCount > 0 ? [
            LiveTVLineupChip(
                id: "every-place", kind: .everyPlace, title: "All countries",
                count: placedCount, isOn: draft.includesEveryPlace
            )
        ] : []

        let regions = IPTVVODPlace.regions.compactMap { region -> LiveTVLineupChip? in
            let count = inventory.count(ofRegion: region)
            guard count > 0, matches(region.title) else { return nil }
            return LiveTVLineupChip(
                id: region.id, kind: .place, title: region.title, count: count,
                isOn: draft.placeIDs.contains(region.id)
            )
        }.sorted { ($0.count, $1.title) > ($1.count, $0.title) }

        let groups: [LiveTVLineupChip] = needle.isEmpty ? inventory.groups.map {
            let title = $0.id.isEmpty ? "Everything Else" : $0.title
            return LiveTVLineupChip(
                id: $0.id, kind: .group, title: title, count: $0.count,
                isOn: draft.keepsGroup($0.id)
            )
        } : []

        let access = adultAccess()
        let adultVisible = needle.isEmpty && inventory.adultCount > 0 && access?.status != .kidsProfile
        let adult = adultVisible ? [
            LiveTVLineupChip(id: "adult", kind: .adult, title: "Adult", count: inventory.adultCount, isOn: isAdultOn)
        ] : []

        return [
            LiveTVLineupSection(kind: .countries, title: "Countries & Languages", chips: everyPlace + countries),
            LiveTVLineupSection(kind: .regions, title: "Regions", chips: regions),
            LiveTVLineupSection(kind: .withoutCountry, title: "Without a Country", chips: groups),
            LiveTVLineupSection(kind: .adult, title: "Adult", chips: adult)
        ].filter { !$0.chips.isEmpty }
    }

    @discardableResult
    public func apply() -> Bool {
        draft = allowed(draft)
        guard draft != applied else { return false }
        do {
            try saveFilterClosure(draft)
            applied = draft
            storeFailed = false
            return true
        } catch {
            storeFailed = true
            return false
        }
    }

    private func allowed(_ filter: IPTVVODFilter) -> IPTVVODFilter {
        guard let access = adultAccess() else { return filter }
        if access.status == .kidsProfile {
            var copy = filter
            copy.includesAdult = false
            copy.adultApproval = nil
            return copy
        }
        return filter
    }
}

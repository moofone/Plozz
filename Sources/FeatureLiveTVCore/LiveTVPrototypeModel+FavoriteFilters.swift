import CoreModels
import Foundation

/// One tag in the picker with the number of channels that carry it.
public struct LiveTVFilterTagChoice: Hashable, Sendable {
    public let tag: LiveTVFilterTag
    public let count: Int
}

/// A picker section: Suggested, or one of the tag sections.
public struct LiveTVFilterTagSection: Identifiable, Equatable, Sendable {
    public static let suggestedID = "suggested"
    public let id: String
    public let title: String
    public let tags: [LiveTVFilterTagChoice]
}

extension LiveTVPrototypeModel {
    public var favoriteFilterList: [LiveTVFavoriteFilter] { favoriteFilters.filters }
    public var selectedFavoriteFilterID: String? { favoriteFilters.selectedFilterID }
    /// What the guide's heading pill shows instead of "My Channels", or `nil` when no filter is selected.
    public var favoriteFilterHeadingTitle: String? { favoriteFilters.selectedName }

    public func favoriteFilterName(_ filter: LiveTVFavoriteFilter) -> String { favoriteFilters.name(of: filter) }

    public func checkFavoriteFilter(tagIDs: [String], name: String? = nil, editing: String? = nil) -> LiveTVFavoriteFilterState.SaveCheck {
        favoriteFilters.check(tagIDs, name: name, editing: editing)
    }

    /// The tags a new Smart Guide starts with (none until the person uses "Save as Default").
    public var favoriteFilterDefaultTagIDs: [String] { favoriteFilters.defaultTagIDs }
    public func canSaveFavoriteFilterDefault(_ tagIDs: [String]) -> Bool { favoriteFilters.canSaveDefault(tagIDs) }
    public func canRestoreFavoriteFilterDefault(_ tagIDs: [String]) -> Bool { favoriteFilters.canRestoreDefault(tagIDs) }
    @discardableResult
    public func saveFavoriteFilterDefault(tagIDs: [String]) -> Bool { favoriteFilters.saveDefault(tagIDs: tagIDs) }

    /// The live favourites and recents the two live tags are checked against.
    var liveTagMembers: LiveTVLiveTagMembers {
        LiveTVLiveTagMembers(favouriteIDs: favoriteIDs, recentIDs: Set(recentChannelIDs))
    }

    // MARK: Selecting

    /// Narrows the guide to a saved filter's channels, or back to My Channels with `nil`. A provider group (category)
    /// does not combine with a filter, so selecting one clears it, as the mockup does.
    @discardableResult
    public func selectFavoriteFilter(_ id: String?) -> Bool {
        guard favoriteFilters.select(id) else { return false }
        isBatchingFilterChanges = true
        category = nil
        isBatchingFilterChanges = false
        refreshVisibleChannels()
        return true
    }

    // MARK: Editing

    @discardableResult
    public func createFavoriteFilter(tagIDs: [String], name: String? = nil) -> LiveTVFavoriteFilter? {
        favoriteFilters.create(tagIDs: tagIDs, name: name)
    }

    /// Saves new tags for a filter; when it is the one selected, the guide follows the edit.
    @discardableResult
    public func updateFavoriteFilter(id: String, tagIDs: [String], name: String? = nil) -> Bool {
        guard favoriteFilters.update(id: id, tagIDs: tagIDs, name: name) else { return false }
        if id == favoriteFilters.selectedFilterID { refreshVisibleChannels() }
        return true
    }

    @discardableResult
    public func moveFavoriteFilter(id: String, _ direction: LiveTVFavoriteFilterState.Direction) -> Bool {
        favoriteFilters.move(id: id, direction)
    }

    /// Deletes a filter; when it was selected the guide returns to My Channels.
    @discardableResult
    public func deleteFavoriteFilter(id: String) -> Bool {
        let wasSelected = favoriteFilters.selectedFilterID == id
        guard favoriteFilters.delete(id: id) else { return false }
        if wasSelected { refreshVisibleChannels() }
        return true
    }

    // MARK: Counts and the picker's tags

    /// Whether a channel counts toward tags: not hidden, and an event only where Live Events is required.
    private func countsToward(_ channel: LiveTVPrototypeChannel, requiresEvents: Bool, hidden: Set<String>) -> Bool {
        (channel.eventSlot != nil) == requiresEvents && !hidden.contains(channel.id)
    }

    /// The channels a filter with these tags would show now (live tags included).
    public func matchingChannelCount(tagIDs: [String]) -> Int {
        guard !tagIDs.isEmpty else { return 0 }
        let hidden = effectiveHiddenChannelIDs
        let live = liveTagMembers
        return favoriteFilters.filterCount(tagIDs: tagIDs, live: live, hidden: hidden, catalogRevision: catalogRevision) {
            let index = favoriteFilters.resolvedTagIndex(for: channels)
            let requiresEvents = tagIDs.contains(LiveTVFilterTagCatalog.liveEventsID)
            return index.positions(matching: tagIDs, channels: channels, live: live)
                .reduce(0) { $0 + (countsToward(channels[$1], requiresEvents: requiresEvents, hidden: hidden) ? 1 : 0) }
        }
    }

    /// Counts the filter sheet's tags in the background once the lineup or guide has been quiet for a second, so opening the sheet
    /// reads them (an O(1) cache hit) instead of counting 43,000 channels on the main actor.
    func scheduleFilterCountPrewarm() {
        filterCountTask?.cancel()
        filterCountTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, !channels.isEmpty, let snapshot = favoriteFilters.chipCountSnapshot() else { return }
            let (channels, live, hidden, revision) = (channels, liveTagMembers, effectiveHiddenChannelIDs, catalogRevision)
            let counts = await Task.detached(priority: .utility) {
                LiveTVFavoriteFilterState.countTags(index: snapshot.index, channels: channels, live: live) { channel, tag in
                    (channel.eventSlot != nil) == (tag == LiveTVFilterTagCatalog.liveEventsID) && !hidden.contains(channel.id)
                }
            }.value
            guard !Task.isCancelled, revision == catalogRevision else { return }
            favoriteFilters.storeChipCounts(
                counts, indexRevision: snapshot.indexRevision, live: live, hidden: hidden, catalogRevision: revision)
        }
    }

    public func favoriteFilterCount(_ filter: LiveTVFavoriteFilter) -> Int { matchingChannelCount(tagIDs: filter.tagIDs) }

    /// Returns the IDs of channels matching `tagIDs`. Includes scan-hidden channels when `includeHidden` is true
    /// so rescanning a filter can also recheck previously hidden channels.
    public func matchingChannelIDs(tagIDs: [String], includeHidden: Bool = true) -> Set<String> {
        guard !tagIDs.isEmpty else { return [] }
        let index = favoriteFilters.resolvedTagIndex(for: channels)
        let hidden = includeHidden ? Set<String>() : effectiveHiddenChannelIDs
        let requiresEvents = tagIDs.contains(LiveTVFilterTagCatalog.liveEventsID)
        return Set(index.positions(matching: tagIDs, channels: channels, live: liveTagMembers).compactMap { pos in
            let channel = channels[pos]
            guard (channel.eventSlot != nil) == requiresEvents, !hidden.contains(channel.id) else { return nil }
            return channel.id
        })
    }

    /// Filter options for scoping a channel scan: every saved Smart Guide, plus a built-in "Canada" option
    /// if no saved filter is named Canada and Canadian channels are present.
    public func scanFilterOptions() -> [LiveTVScanFilterOption] {
        var options: [LiveTVScanFilterOption] = favoriteFilterList.compactMap { filter in
            let ids = matchingChannelIDs(tagIDs: filter.tagIDs, includeHidden: true)
            guard !ids.isEmpty else { return nil }
            return LiveTVScanFilterOption(id: filter.id, name: favoriteFilterName(filter), channelIDs: ids)
        }
        let canadaTagID = LiveTVFilterTagCatalog.tagID("Canada")
        if !options.contains(where: { $0.name.caseInsensitiveCompare("Canada") == .orderedSame }) {
            let canadaIDs = matchingChannelIDs(tagIDs: [canadaTagID], includeHidden: true)
            if !canadaIDs.isEmpty {
                options.insert(LiveTVScanFilterOption(id: canadaTagID, name: "Canada", channelIDs: canadaIDs), at: 0)
            }
        }
        return options
    }

    /// The tag picker's sections for a search text: Suggested (when not searching), then each section. Only tags at least one
    /// channel of the lineup carries are offered, except the two live tags when no draft tags narrow them. When `selectedTagIDs`
    /// is non-empty, every section narrows to tags that still match at least one channel alongside the tags picked in *other*
    /// sections (same-section tags widen with OR; already-selected tags always remain visible so they can be toggled off).
    public func filterTagSections(
        query: String = "", region: String? = Locale.current.region?.identifier, selectedTagIDs: [String] = []
    ) -> [LiveTVFilterTagSection] {
        let hiddenForCounts = effectiveHiddenChannelIDs
        let live = liveTagMembers
        let counts = favoriteFilters.chipCounts(
            channels: channels, live: live, hidden: hiddenForCounts, catalogRevision: catalogRevision
        ) { [self] channel, tag in
            countsToward(channel, requiresEvents: tag == LiveTVFilterTagCatalog.liveEventsID, hidden: hiddenForCounts)
        }
        let selectedSet = Set(selectedTagIDs)
        let index = favoriteFilters.resolvedTagIndex(for: channels)
        let hasSelection = !selectedTagIDs.isEmpty

        // Cache constrained candidate positions per target section so cross-section narrowing computes
        // at most one posting-list intersection per section instead of per chip.
        var constrainedBySection: [LiveTVFilterTag.Section: [Int]?] = [:]
        func constrainedPositions(for section: LiveTVFilterTag.Section) -> [Int]? {
            guard hasSelection else { return nil }
            if let cached = constrainedBySection[section] { return cached }
            let others = selectedTagIDs.filter { LiveTVFilterTagCatalog.section(forMatching: $0) != section }
            guard !others.isEmpty else {
                constrainedBySection[section] = .some(nil)
                return nil
            }
            let requiresEvents = others.contains(LiveTVFilterTagCatalog.liveEventsID)
            let positions = index.positions(matching: others, channels: channels, live: live).filter {
                countsToward(channels[$0], requiresEvents: requiresEvents, hidden: hiddenForCounts)
            }
            constrainedBySection[section] = .some(positions)
            return positions
        }

        func constrainedCount(for tag: LiveTVFilterTag, in section: LiveTVFilterTag.Section) -> Int {
            // `24/7` and `No 24/7` replace each other, so each is counted as if the other were not picked.
            if hasSelection, let opposite = LiveTVFilterTagCatalog.opposite(of: tag.id), selectedSet.contains(opposite) {
                let others = selectedTagIDs.filter {
                    $0 != opposite && LiveTVFilterTagCatalog.section(forMatching: $0) != section
                }
                return matchingChannelCount(tagIDs: others + [tag.id])
            }
            if let excluded = LiveTVFilterTagCatalog.excludedTagID(for: tag.id) {
                guard let candidates = constrainedPositions(for: section) else { return counts[tag.id] ?? 0 }
                return candidates.reduce(0) { $0 + (index.has(excluded, at: $1) ? 0 : 1) }
            }
            guard let candidates = constrainedPositions(for: section) else {
                return counts[tag.id] ?? 0
            }
            if tag.id == LiveTVFilterTagCatalog.liveEventsID {
                let others = selectedTagIDs.filter { LiveTVFilterTagCatalog.section(forMatching: $0) != section }
                return matchingChannelCount(tagIDs: others + [tag.id])
            }
            if LiveTVFilterTagCatalog.liveTagIDs.contains(tag.id) {
                return candidates.reduce(0) { $0 + (live.contains(channels[$1].id, tag: tag.id) ? 1 : 0) }
            }
            return candidates.reduce(0) { $0 + (index.has(tag.id, at: $1) ? 1 : 0) }
        }

        func offered(_ tag: LiveTVFilterTag, in section: LiveTVFilterTag.Section? = nil) -> LiveTVFilterTagChoice? {
            let effectiveSection = section ?? LiveTVFilterTagCatalog.section(forMatching: tag.id) ?? tag.section
            let count = constrainedCount(for: tag, in: effectiveSection)
            if count > 0 || selectedSet.contains(tag.id) {
                return LiveTVFilterTagChoice(tag: tag, count: count)
            }
            if !hasSelection, LiveTVFilterTagCatalog.liveTagIDs.contains(tag.id) {
                return LiveTVFilterTagChoice(tag: tag, count: 0)
            }
            return nil
        }

        let search = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func matches(_ choice: LiveTVFilterTagChoice) -> Bool { search.isEmpty || choice.tag.title.lowercased().contains(search) }

        var sections: [LiveTVFilterTagSection] = []
        if search.isEmpty {
            var suggested = LiveTVFilterTagCatalog.suggestedTitles.compactMap { title in
                LiveTVFilterTagCatalog.all.first { $0.title == title }.flatMap { offered($0) }
            }
            if let region, let home = LiveTVChannelTagging.countryTag(forRegion: region).flatMap({ offered($0) }) {
                suggested.removeAll { $0.tag == home.tag }
                suggested.insert(home, at: 0)
            }
            if !suggested.isEmpty { sections.append(.init(id: LiveTVFilterTagSection.suggestedID, title: "Suggested", tags: suggested)) }
        }
        for section in LiveTVFilterTag.Section.allCases {
            let tags: [LiveTVFilterTagChoice]
            if section == .region {
                let candidates = regionTags(selectedTagIDs: selectedTagIDs, counts: counts)
                tags = candidates.compactMap { offered($0, in: .region) }.filter(matches)
            } else {
                tags = LiveTVFilterTagCatalog.tags(in: section).compactMap { offered($0, in: section) }.filter(matches)
            }
            if !tags.isEmpty { sections.append(.init(id: section.rawValue, title: section.title, tags: tags)) }
        }
        return sections
    }

    /// The Region tags the picker offers for the draft's countries.
    private func regionTags(selectedTagIDs: [String], counts: [String: Int]) -> [LiveTVFilterTag] {
        let carried = LiveTVFilterTagCatalog.tags(in: .region).filter { (counts[$0.id] ?? 0) > 0 }
        let index = favoriteFilters.resolvedTagIndex(for: channels)
        let live = liveTagMembers
        return LiveTVRegionTagScope.offeredRegionTags(carriedRegionTags: carried, selectedTagIDs: selectedTagIDs) { country in
            Set(carried.filter { !index.positions(matching: [country, $0.id], channels: channels, live: live).isEmpty }.map(\.id))
        }
    }
}


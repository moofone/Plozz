import CoreModels
import Foundation

/// One result section as both Apple TV grids draw it: sections, order and captions.
public struct SearchResultList: Equatable {
    public enum Tile: Hashable, Sendable {
        case title(String), music(String), person(String)
    }

    public struct Group: Equatable, Identifiable {
        public let id: SearchSection.ResultGroup.ID
        public let title: LocalizedStringResource?
        public let tiles: [Tile]
    }

    public private(set) var groups: [Group] = []
    /// Titles by `stablePresentationID`, which keys their tiles.
    public private(set) var titles: [String: MediaItem] = [:]
    public private(set) var captions: [String: String] = [:]
    public private(set) var music: [String: MusicSearchHit] = [:]
    public private(set) var people: [String: SearchPerson] = [:]
    /// Every title once, in the order shown.
    public private(set) var titleIDs: [String] = []

    public init() {}

    /// `heldOrder` is what ``SearchFocusOrder`` is holding still. A repeated result keeps its
    /// first place, since a grid can't show one identity twice.
    public init(
        section: SearchSection?, columns: Int, heldOrder: [String] = [],
        showsMusic: Bool, showsPeople: Bool, caption: (MediaItem) -> String?
    ) {
        guard let section else { return }
        var ids: [String] = []
        for item in section.items where titles[item.stablePresentationID] == nil {
            titles[item.stablePresentationID] = item
            ids.append(item.stablePresentationID)
        }
        if !heldOrder.isEmpty {
            var remaining = Set(ids)
            let held = heldOrder.filter { remaining.remove($0) != nil }
            ids = held + ids.filter(remaining.contains)
        }
        titleIDs = ids
        captions = titles.compactMapValues(caption)

        let ordered = section.updatingItems(ids.compactMap { titles[$0] })
        var seen = Set<Tile>()
        groups = ordered.resultGroups(columns: columns).compactMap { group in
            var tiles = ids[group.itemRange].map(Tile.title)
            if showsMusic {
                for hit in group.music where seen.insert(.music(hit.id)).inserted {
                    music[hit.id] = hit
                    tiles.append(.music(hit.id))
                }
            }
            if showsPeople {
                for hit in group.people where seen.insert(.person(hit.id)).inserted {
                    people[hit.id] = hit
                    tiles.append(.person(hit.id))
                }
            }
            return tiles.isEmpty ? nil : Group(id: group.id, title: group.title, tiles: tiles)
        }
    }

    /// An episode among others of its show, by number and name: "S2 E6 · The Sound of Thunder".
    public static func episodeHeading(_ item: MediaItem, name: String) -> String { // l10n:content — episode code and title
        let code = [item.seasonNumber.map { "S\($0)" }, item.episodeNumber.map { start in
            item.episodeNumberEnd.map { $0 > start ? "E\(start)–\($0)" : "E\(start)" } ?? "E\(start)"
        }].compactMap(\.self).joined(separator: " ")
        return [code, name].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// When it aired and how long it is.
    public static func episodeDetails(_ item: MediaItem, locale: Locale, now: Date = Date()) -> String? { // l10n:content — finished caption
        let date = item.releaseDate.map {
            $0.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: .gmt))
        }
        var parts = [date, item.runtime?.runtimeBadgeText].compactMap(\.self)
        if !item.locallyValidatedPlayableSource, SeasonEpisodeAvailability.scheduled(airDate: item.releaseDate, now: now) == .unaired {
            var unaired = SeasonEpisodeAvailability.unaired.title
            unaired.locale = locale
            parts.append(String(localized: unaired)) // l10n:content — finished caption, in the view's locale
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Kind and year or episode detail, then the availability cue. Watch state is the corner
    /// mark's to show, as the viewer has set it. `nil` leaves the card's own subtitle.
    public static func caption( // l10n:content — finished caption for a UIKit cell, resolved in the view's locale
        for item: MediaItem, episodeDetail: String?, locale: Locale  // l10n:content — provider episode title or code
    ) -> String? {
        func resolved(_ resource: LocalizedStringResource) -> String {
            var resource = resource
            resource.locale = locale
            return String(localized: resource) // l10n:content — finished caption for a UIKit cell, in the view's locale
        }
        var parts: [String] = []
        if var kind = item.kind.mediaLinkChoiceLabel {
            kind.locale = locale
            if item.kind == .episode {
                parts.append(episodeDetail ?? resolved(kind))
            } else if let year = item.productionYear {
                parts.append(resolved(LocalizedStringResource(
                    "search.result.kindAndYear", defaultValue: "\(kind) · \(String(year))",
                    comment: "Search result caption: localized media type followed by the release year.")))
            } else {
                parts.append(resolved(kind))
            }
        }
        if let cue = SearchSection.availabilityCue(for: item) { parts.append(resolved(cue)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// While focus is in the results, known titles hold their place and new ones follow them.
public struct SearchFocusOrder: Equatable, Sendable {
    public private(set) var ids: [String] = []

    public init() {}

    public mutating func update(_ current: [String], isFocused: Bool) {
        guard isFocused else { return ids = [] }
        guard !ids.isEmpty else { return ids = current }
        var known = Set(ids)
        ids.append(contentsOf: current.filter { known.insert($0).inserted })
    }
}

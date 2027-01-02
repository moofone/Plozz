import CoreModels
import Foundation

extension PlexProvider: LibrarySearchFiltering {
    public func libraryItems(
        matching filters: MediaSearchFilters, in libraryID: String, kind: MediaItemKind, page: PageRequest
    ) async throws -> LibrarySearchPage {
        try filters.requireLibraryFilters(kind: kind)
        guard filters.ownership != .notOwned else { return .empty }

        // Plex reads a comma as "any of" and a repeated field as "all of".
        var query: [URLQueryItem] = []
        func add(_ name: String, anyOf values: [String]) {
            query.append(.init(name: name, value: values.joined(separator: ",")))
        }
        let groups = filters.libraryGenreGroups(kind: kind)
        let excluded = filters.libraryExcludedGenres
        if !groups.isEmpty || !excluded.isEmpty {
            let genres = try await libraryGenres(in: libraryID, kind: kind)
            for group in groups {
                let keys = Self.keys(of: group, in: genres)
                guard !keys.isEmpty else { return .empty }
                add("genre", anyOf: keys)
            }
            // List records carry only a title's first genres, so the server has to exclude.
            for key in Self.keys(of: excluded, in: genres) { add("genre!", anyOf: [key]) }
        }
        for person in filters.people.sorted(by: { $0.name < $1.name }) {
            let field = switch person.role {
            case .cast: "actor"
            case .director: "director"
            case .writer: "writer"
            }
            let ids = try await personTagIDs(named: person.name, field: field)
            guard !ids.isEmpty else { return .empty }
            add(field, anyOf: ids)
        }
        if let studio = filters.studio {
            let names = try await movieStudios(matching: studio.name, in: libraryID).map(\.id)
            guard !names.isEmpty else { return .empty }
            // `==` is exact; the last `=` separates the query item's value.
            add("studio=", anyOf: names)
        }
        if let years = filters.releaseYears { add("year", anyOf: years.map(String.init)) }
        if filters.is4K { add("resolution", anyOf: ["4k"]) }
        if filters.isForKids || filters.ageRatings != nil {
            add("contentRating", anyOf: filters.ageRatings == nil ? Self.kidsRatings(kind: kind) : filters.ageRatingLabels)
        }
        let trackerOwnsHistory = trackerWatchHistory?.enabled == true
        if !trackerOwnsHistory {
            switch filters.watchState {
            case .any: break
            case .unwatched: add("unwatched", anyOf: ["1"])
            case .watched: add("unwatched", anyOf: ["0"])
            case .inProgress: add("inProgress", anyOf: ["1"])
            }
        }

        let container = try await client.sectionItems(
            sectionID: libraryID, type: Self.sectionType(forContainerKind: kind),
            start: page.startIndex, size: page.limit, sort: filters.librarySort,
            includeStreams: false, searchFilters: query
        )
        let records = container.Metadata ?? []
        guard let total = container.totalSize ?? container.size else { throw AppError.invalidResponse }
        let items = records.map { map(metadata: $0, libraryID: libraryID) }.filter(filters.acceptsLibraryItem)
        return LibrarySearchPage(items: items, page: page, received: records.count, total: total)
    }

    private static func keys(of labels: [String], in genres: [PlexDirectory]) -> [String] {
        genres.filter { genre in
            labels.contains { $0.caseInsensitiveCompare(genre.title ?? "") == .orderedSame }
        }.compactMap(\.key)
    }

    private func personTagIDs(named name: String, field: String) async throws -> [String] {
        // Older servers have no hub search, so they can't name the person's tag.
        guard let hubs = try await client.searchHubs(query: name, limitPerHub: 10) else {
            throw MediaSearchFilterError.unsupportedFilter
        }
        var ids: [String] = []
        for hub in hubs where hub.type == field {
            for tag in (hub.Directory ?? []).compactMap(\.personTag) {
                guard let id = tag.id, id > 0,
                      tag.tag?.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                else { continue }
                ids.append(String(id))
            }
        }
        return ids
    }

    /// Plex has no maximum rating, only exact labels. Other countries carry a prefix.
    private static func kidsRatings(kind: MediaItemKind) -> [String] {
        kind == .movie
            ? ["G", "PG", "ca/G", "ca/PG", "gb/U", "gb/PG"]
            : ["TV-Y", "TV-Y7", "TV-Y7-FV", "TV-G", "TV-PG"]
    }
}

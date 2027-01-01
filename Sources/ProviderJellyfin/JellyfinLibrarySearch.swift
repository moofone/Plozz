import CoreModels
import Foundation

extension JellyfinProvider: LibrarySearchFiltering {
    public func libraryItems(
        matching filters: MediaSearchFilters, in libraryID: String, kind: MediaItemKind, page: PageRequest
    ) async throws -> LibrarySearchPage {
        try filters.requireLibraryFilters(kind: kind)
        // Emby has no resolution filter and would ignore the parameter.
        guard !filters.is4K || self.kind == .jellyfin else { throw MediaSearchFilterError.unsupportedFilter }
        guard filters.ownership != .notOwned else { return .empty }

        var query: [URLQueryItem] = []
        func add(_ name: String, _ value: String) { query.append(.init(name: name, value: value)) }
        let genreGroups = filters.libraryGenreGroups(kind: kind)
        // The server matches ANY listed genre, so one group narrows the request and
        // the rest are checked on the returned records.
        if let group = genreGroups.first { add("Genres", group.joined(separator: "|")) }
        if let years = filters.releaseYears { add("Years", years.map(String.init).joined(separator: ",")) }
        if let person = filters.people.min(by: { $0.name < $1.name }) { add("Person", person.name) }
        if let score = filters.minimumScore { add("MinCommunityRating", String(score)) }
        if filters.ageRatings != nil { add("OfficialRatings", filters.ageRatingLabels.joined(separator: "|")) }
        if filters.is4K { add("Is4K", "true") }
        if filters.isForKids, filters.ageRatings == nil {
            add("MaxOfficialRating", kind == .movie ? "PG" : "TV-PG")
            // The maximum alone also returns unrated titles.
            add("HasOfficialRating", "true")
        }
        let trackerOwnsHistory = trackerWatchHistory?.enabled == true
        if !trackerOwnsHistory {
            switch filters.watchState {
            case .any: break
            case .unwatched: add("IsPlayed", "false")
            case .watched: add("IsPlayed", "true")
            case .inProgress:
                // Series have no PlaybackPositionTicks on Jellyfin, so IsResumable returns 0 shows.
                if kind == .movie { add("Filters", "IsResumable") } else { add("IsPlayed", "false") }
            }
        }
        if let studio = filters.studio {
            // An unknown name in `Studios` removes the filter and returns the whole library.
            let ids = try await movieStudios(matching: studio.name, in: libraryID).map(\.id)
            guard !ids.isEmpty else { return .empty }
            add("StudioIds", ids.joined(separator: "|"))
        }

        let response = try await client.items(
            userID: session.userID, parentID: libraryID,
            includeItemTypes: [kind == .movie ? "Movie" : "Series"], recursive: true,
            startIndex: page.startIndex, limit: page.limit, sort: filters.librarySort,
            fields: "PrimaryImageAspectRatio,ProviderIds,Genres"
                + (kind == .series ? ",ChildCount" : "")
                + (filters.people.isEmpty ? "" : ",People"),
            searchFilters: query
        )
        guard let total = response.TotalRecordCount, total >= 0 else { throw AppError.invalidResponse }
        let items = response.Items.map(map(item:)).filter { item in
            guard filters.acceptsLibraryItem(item) else { return false }
            guard !filters.isForKids || item.officialRating?.isEmpty == false else { return false }
            return genreGroups.allSatisfy { group in item.genres.contains { Self.names(group, contain: $0) } }
                && filters.people.allSatisfy { person in
                    item.people.contains { credit in
                        guard Self.names([person.name], contain: credit.name) else { return false }
                        let creditKind = credit.kind?.lowercased() ?? ""
                        return switch person.role {
                        case .cast: credit.isCast
                        case .director: creditKind == "director"
                        case .writer: ["writer", "creator"].contains(creditKind)
                        }
                    }
                }
        }
        return LibrarySearchPage(items: items, page: page, received: response.Items.count, total: total)
    }

    private static func names(_ names: [String], contain name: String) -> Bool {
        names.contains { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }
}

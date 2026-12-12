import CoreModels
import CoreNetworking
import Foundation
import os

extension IPTVMatchQuery {
    /// Identifies the search, so a renamed listing entry is searched again.
    var storageKey: String {
        [title, nativeTitle ?? "", year.map(String.init) ?? ""].joined(separator: "\u{1F}")
    }
}

/// Gives movies and series the panel lists without a TMDB, TheTVDB or IMDb id the TMDB id of the one title that
/// matches exactly. Found ids are saved in the catalogue and added to every page, so the artwork chain and details
/// use TMDB; a title with no exact match keeps the panel's poster.
extension IPTVClient {
    /// A title TMDB had no exact match for is searched again after this long.
    static let titleMatchRetryInterval: TimeInterval = 30 * 86_400
    /// The pass runs at most this often per provider (a listing refresh adds titles).
    static let titleMatchPassInterval: TimeInterval = 6 * 3_600

    /// Starts a pass in the background unless one ran recently. Returns at once.
    func startTitleMatching(_ matcher: any CatalogTitleMatching, pause: Duration = .milliseconds(120)) {
        guard titleMatching == nil, credential.mode == .xtream else { return }
        if let started = titleMatchingStartedAt, Date().timeIntervalSince(started) < Self.titleMatchPassInterval { return }
        titleMatchingStartedAt = Date()
        titleMatching = Task(priority: .background) { [weak self] in
            do {
                try await self?.matchTitles(matcher, pause: pause)
            } catch is CancellationError {
            } catch {
                PlozzLog.networking.error("IPTV title matching stopped: \(String(describing: type(of: error)))")
            }
            await self?.finishTitleMatching()
        }
    }

    func waitForTitleMatching() async { await titleMatching?.value }

    private func finishTitleMatching() { titleMatching = nil }

    /// One pass over the movie and series listings. Each distinct search is sent once; a failed request ends the
    /// pass without saving anything for the titles left, so they are searched next time.
    func matchTitles(
        _ matcher: any CatalogTitleMatching, pause: Duration = .zero, pageSize: Int = 2_000,
        now: @Sendable () -> Date = Date.init
    ) async throws {
        for library in ["movies", "series"] { try await ensureCatalog(library) }
        let saved = try catalog.titleMatches()
        var pending: [String: (query: IPTVMatchQuery, isSeries: Bool, ids: [String])] = [:]
        var order: [String] = []
        var after = ""
        while true {
            try Task.checkCancellation()
            // Keyset paging walks the primary key (`+live` keeps the planner off the live index); an OFFSET
            // re-sorted every payload per page and held this actor for minutes on a large panel.
            let page = try catalog.records(
                where: "kind IN ('movie','series') AND +live = 0 AND id > ?", values: [after], order: "id",
                limit: pageSize
            )
            after = page.last?.item.id ?? after
            for record in page {
                let item = record.item
                guard ["tmdb", "tvdb", "imdb"].allSatisfy({ item.providerIDs[$0]?.isEmpty != false }),
                      let name = record.listingName, let query = IPTVTitleParser.matchQuery(name) else { continue }
                let key = "\(item.kind == .series ? "tv" : "movie")\u{1F}\(query.storageKey)"
                if let previous = saved[item.id], previous.query == key,
                   previous.tmdb != nil || now().timeIntervalSince(previous.checked) < Self.titleMatchRetryInterval {
                    continue
                }
                if pending[key] == nil {
                    pending[key] = (query, item.kind == .series, [])
                    order.append(key)
                }
                pending[key]?.ids.append(item.id)
            }
            if page.count < pageSize { break }
            // Live TV and browsing share this actor; let them run between pages of a background pass.
            await Task.yield()
        }
        var matched = 0
        for key in order {
            try Task.checkCancellation()
            guard let entry = pending[key] else { continue }
            let answer = await matcher.match(CatalogTitleQuery(
                title: entry.query.title, alternateTitle: entry.query.nativeTitle,
                year: entry.query.year, isSeries: entry.isSeries
            ))
            let tmdb: String?
            switch answer {
            case .matched(let id): tmdb = id; matched += 1
            case .notFound: tmdb = nil
            case .unavailable:
                PlozzLog.networking.info("IPTV title matching paused: TMDB unavailable")
                return
            }
            let checked = now()
            for id in entry.ids { try catalog.storeTitleMatch(id: id, query: key, tmdb: tmdb, checked: checked) }
            if pause > .zero { try await Task.sleep(for: pause) }
        }
        PlozzLog.networking.info("IPTV title matching searched=\(order.count) matched=\(matched)")
    }

    /// TMDB ids the pass found, by item id.
    func matchedTMDBIDs(for items: [MediaItem]) throws -> [String: String] {
        let titles = items.filter {
            ($0.kind == .movie || $0.kind == .series) && $0.providerIDs["tmdb"]?.isEmpty != false
        }
        guard !titles.isEmpty else { return [:] }
        return try catalog.matchedTMDBIDs(ids: titles.map(\.id))
    }
}

import FeatureLiveTVCore
import Foundation

struct PrototypeServerGuideRequest: Equatable {
    struct Channel: Equatable {
        let id: String
        let reference: LiveTVServerChannelReference
        // A lineup reload can retire a pending guide even when every channel ID survives.
        let catalogRefresh: Date?
    }

    /// Guide rows a full screen shows (at most 11.3 at the tvOS row height). The anchor is the top visible row and the window
    /// starts 3 rows above it, so the request reaches one row past the bottom of the screen.
    static let rowsOnScreen = 12
    #if os(tvOS)
    static let rowLimit = 3 + rowsOnScreen + 1
    #else
    static let rowLimit = 12
    #endif
    let channels: [Channel]
    let from: Date
    let to: Date

    fileprivate struct Authority: Hashable {
        let source: String
        let account: String
        let authorization: String
    }

    fileprivate var authorities: Set<Authority> {
        Set(channels.map { .init(source: $0.reference.sourceID, account: $0.reference.accountID,
                                 authorization: $0.reference.authorizationID) })
    }

    init?(
        rows: [LiveTVGuideRowID],
        anchorIndex: Int?,
        references: [String: LiveTVServerChannelReference],
        enabledSourceIDs: Set<String>,
        from: Date,
        to: Date,
        catalogRefreshes: [String: Date] = [:],
        feeds: (String) -> [String] = { [$0] }
    ) {
        let channels = Self.nearbyChannelIDs(rows: rows, anchorIndex: anchorIndex, limit: Self.rowLimit, feeds: feeds)
            .compactMap { id -> Channel? in
                guard let reference = references[id], enabledSourceIDs.contains(reference.sourceID) else { return nil }
                return Channel(id: id, reference: reference, catalogRefresh: catalogRefreshes[reference.sourceID])
            }

        guard !channels.isEmpty else { return nil }
        self.channels = channels
        self.from = from
        self.to = to
    }

    /// Channels fetched together once the screen's rows are in: small, so each request lands quickly and a move that
    /// restarts the load loses little.
    static let prefetchBatchSize = 40

    /// Every other server channel in the guide, nearest the rows already requested first, so the whole guide is filled
    /// before it is scrolled to.
    static func remainingChannelIDs(
        rows: [LiveTVGuideRowID], requested: [String],
        references: [String: LiveTVServerChannelReference], enabledSourceIDs: Set<String>,
        feeds: (String) -> [String] = { [$0] }
    ) -> [String] {
        let done = Set(requested)
        let center = requested.first.flatMap { first in rows.firstIndex { $0.channelID == first } } ?? 0
        var seen = done
        return rows.indices
            .sorted { abs($0 - center) == abs($1 - center) ? $0 < $1 : abs($0 - center) < abs($1 - center) }
            .flatMap { feeds(rows[$0].channelID) }
            .compactMap { id -> String? in
                guard let reference = references[id], enabledSourceIDs.contains(reference.sourceID),
                      seen.insert(id).inserted else { return nil }
                return id
            }
    }

    /// `feeds`: the channels a row's listings can come from. A combined channel shows whichever of its sources has listings,
    /// so all of them are asked for.
    static func nearbyChannelIDs(
        rows: [LiveTVGuideRowID], anchorIndex: Int?, limit: Int, feeds: (String) -> [String] = { [$0] }
    ) -> [String] {
        guard !rows.isEmpty, limit > 0 else { return [] }
        let center = anchorIndex.flatMap { rows.indices.contains($0) ? $0 : nil } ?? 0
        let lower = max(0, min(center - 3, rows.count - limit))
        let upper = min(rows.count, lower + limit)
        var seen = Set<String>()
        return rows[lower..<upper].flatMap { feeds($0.channelID) }.filter { seen.insert($0).inserted }
    }
}

/// A row change replaces pending work, not a same-scope guide download already serving the grid.
struct PrototypeServerGuideWork {
    struct Request: Equatable {
        let window: PrototypeServerGuideRequest
        let preparationRevision: Int
    }

    private(set) var scheduled: Request?
    private(set) var latest: Request?
    private var started = false

    mutating func update(_ request: Request?) {
        latest = request
        if started, let scheduled, let request,
           scheduled.preparationRevision == request.preparationRevision,
           scheduled.window.from == request.window.from, scheduled.window.to == request.window.to,
           scheduled.window.authorities == request.window.authorities { return }
        scheduled = request
        started = false
    }

    mutating func begin(_ request: Request) -> Bool {
        guard scheduled == request else { return false }
        started = true
        return true
    }

    mutating func finish(_ request: Request) {
        guard scheduled == request else { return }
        scheduled = latest == request ? nil : latest
        started = false
    }
}

import Foundation
import Observation
import os

/// Provider catalogue imports in flight (an IPTV portal's channel list, say), published so screens above the provider layer
/// can say what they are waiting for. An import that starts without a setup screen — after a pairing transfer or a cache
/// loss — otherwise leaves the guide on placeholder rows with no sign of progress.
@MainActor
@Observable
public final class ServerCatalogImportActivity {
    public struct Import: Equatable, Sendable {
        public enum Stage: Equatable, Sendable {
            case connecting, playlist, channels, movies, series, saving
        }

        public var stage: Stage
        /// Entries read (or saved, while `saving`) in the current stage. Measured, never an estimate.
        public var entries: Int
        public let startedAt: Date
    }

    public static let shared = ServerCatalogImportActivity()

    /// The import a waiting screen should describe: live channels first, then the longest running.
    public private(set) var current: Import?
    private var imports: [UUID: Import] = [:]
    /// The sequence of each source's last `finish`; reports issued before it are stale.
    private var finishedAt: [UUID: UInt64] = [:]
    nonisolated private static let sequence = OSAllocatedUnfairLock(initialState: UInt64(0))

    init() {}

    /// Called from any context, as often as the importer likes; the latest report wins.
    public nonisolated static func report(source: UUID, stage: Import.Stage, entries: Int, now: Date = Date()) {
        let order = next()
        Task { @MainActor in shared.apply(source: source, order: order, update: (stage, entries), now: now) }
    }

    /// Ends `source`'s import, whether it succeeded, failed or was cancelled.
    public nonisolated static func finish(source: UUID) {
        let order = next()
        Task { @MainActor in shared.apply(source: source, order: order, update: nil, now: Date()) }
    }

    nonisolated private static func next() -> UInt64 {
        sequence.withLock { value in
            value &+= 1
            return value
        }
    }

    func apply(source: UUID, order: UInt64, update: (stage: Import.Stage, entries: Int)?, now: Date) {
        if let update {
            guard order > finishedAt[source] ?? 0 else { return }
            let startedAt = imports[source]?.startedAt ?? now
            imports[source] = Import(stage: update.stage, entries: max(0, update.entries), startedAt: startedAt)
        } else {
            finishedAt[source] = max(order, finishedAt[source] ?? 0)
            imports[source] = nil
        }
        let next = imports.values.min { lhs, rhs in
            (lhs.stage.priority, lhs.startedAt) < (rhs.stage.priority, rhs.startedAt)
        }
        if current != next { current = next }
    }
}

private extension ServerCatalogImportActivity.Import.Stage {
    /// Live TV waits on channels, so those stages lead; on-demand libraries follow.
    var priority: Int {
        switch self {
        case .channels, .playlist: 0
        case .saving: 1
        case .connecting: 2
        case .movies: 3
        case .series: 4
        }
    }
}

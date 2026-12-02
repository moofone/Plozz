#if DEBUG
import CoreModels
import Foundation
import Observation

/// One Live TV step the capture rig can ask for through `.plozz-shots-request`
/// (`livetv?tune=5813`, `livetv?back`, …). Each runs through the screen's own
/// transitions, not a side channel. DEBUG only.
public enum LiveTVAutomationCommand: Equatable, Sendable {
    public enum ChannelQuery: Equatable, Sendable {
        case number(Int)
        case name(String)
    }

    /// Watch a channel full screen.
    case tune(ChannelQuery)
    /// One Back press.
    case back
    /// Return to the guide from whatever is up: full-screen picture, search, panel.
    case guide
    /// Move guide focus to a channel row without tuning.
    case focus(number: Int)
    /// Open Live TV search with this query.
    case search(String)
    /// Select a collection or filter by name (All Channels, Events, a favourite filter, a provider group).
    case filter(String)

    /// The request is `livetv?<key>[=<value>]`. `name:` before a tune value selects by name; a bare
    /// number selects by channel number. The first recognised key wins. A tune/focus/search/filter
    /// without a usable value is not a command.
    public init?(queryItems: [(name: String, value: String?)]) {
        for item in queryItems {
            let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            switch item.name {
            case "back": self = .back
            case "guide": self = .guide
            case "tune":
                guard let value, !value.isEmpty else { return nil }
                if value.lowercased().hasPrefix("name:") {
                    let name = value.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return nil }
                    self = .tune(.name(name))
                } else if let number = Int(value) {
                    self = .tune(.number(number))
                } else {
                    return nil
                }
            case "focus":
                guard let value, let number = Int(value) else { return nil }
                self = .focus(number: number)
            case "search":
                guard let value, !value.isEmpty else { return nil }
                self = .search(value)
            case "filter":
                guard let value, !value.isEmpty else { return nil }
                self = .filter(value)
            default:
                continue
            }
            return
        }
        return nil
    }

    /// The `cmd=` field of the `PLZXHAND LIVE_TV event=automation` line.
    public var logDescription: String {
        switch self {
        case .tune(.number(let number)): "tune=\(number)"
        case .tune(.name(let name)): "tune=name:\(name)"
        case .back: "back"
        case .guide: "guide"
        case .focus(let number): "focus=\(number)"
        case .search(let query): "search=\(query)"
        case .filter(let name): "filter=\(name)"
        }
    }
}

/// How a command ended; the ack text and the `result=` field.
public enum LiveTVAutomationResult: String, Sendable {
    case ok, notFound, error
}

/// Hands a command from the shell's request poller to the mounted Live TV screen.
///
/// The screen owns all the state a command changes, so it consumes `pending` and reports back through
/// ``complete(id:result:detail:)``. A command nobody consumes (Live TV not mounted or not the active
/// destination) ends as `error` after ``timeout``.
@MainActor
@Observable
public final class LiveTVAutomation {
    public static let shared = LiveTVAutomation()
    public static let timeout: Duration = .seconds(15)

    public struct Pending: Equatable, Sendable {
        public let id: Int
        public let command: LiveTVAutomationCommand
        let submittedAt: Date
    }

    public private(set) var pending: Pending?
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var finish: (@MainActor (String) -> Void)?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    public init() {}

    /// Queues `command`; `finish` receives the ack text. A command still pending is superseded and
    /// reported as `error`.
    public func submit(_ command: LiveTVAutomationCommand, finish: @escaping @MainActor (String) -> Void) {
        if let pending { complete(id: pending.id, result: .error, detail: "superseded") }
        nextID += 1
        let id = nextID
        pending = Pending(id: id, command: command, submittedAt: Date())
        self.finish = finish
        expiry = Task { [weak self] in
            try? await Task.sleep(for: Self.timeout)
            guard !Task.isCancelled else { return }
            self?.complete(id: id, result: .error, detail: "noActiveLiveTV")
        }
    }

    /// Logs and acknowledges the command. Ignored when `id` is no longer the pending one.
    public func complete(id: Int, result: LiveTVAutomationResult, detail: String? = nil) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        expiry?.cancel()
        expiry = nil
        let ms = Int(Date().timeIntervalSince(pending.submittedAt) * 1_000)
        let suffix = detail.map { " detail=\($0)" } ?? ""
        HandoffDiagnostics.emit(
            "LIVE_TV event=automation cmd=\(pending.command.logDescription) result=\(result.rawValue) ms=\(ms)\(suffix)")
        let finish = self.finish
        self.finish = nil
        finish?(result.rawValue)
    }
}

/// How a `filter=` name is matched, kept apart from the screen so it is testable.
public enum LiveTVAutomationFilterTarget: Equatable, Sendable {
    case allChannels
    case events
    case favoriteFilter(id: String)
    case category(String)

    /// All Channels and Events first, then saved favourite filters, then provider groups; each by
    /// case-insensitive equality before prefix.
    public static func resolve(
        _ requested: String,
        eventsName: String,
        favoriteFilters: [(id: String, name: String)],
        categories: [String]
    ) -> LiveTVAutomationFilterTarget? {
        let wanted = requested.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return nil }
        if wanted == "all" || wanted == "all channels" { return .allChannels }
        if wanted == eventsName.lowercased() { return .events }
        let filters = favoriteFilters.map { (key: $0.name.lowercased(), id: $0.id) }
        if let match = filters.first(where: { $0.key == wanted }) ?? filters.first(where: { $0.key.hasPrefix(wanted) }) {
            return .favoriteFilter(id: match.id)
        }
        let groups = categories.map { (key: $0.lowercased(), name: $0) }
        if let match = groups.first(where: { $0.key == wanted }) ?? groups.first(where: { $0.key.hasPrefix(wanted) }) {
            return .category(match.name)
        }
        return nil
    }
}

extension LiveTVAutomationCommand.ChannelQuery {
    /// The first channel that matches: by number, or by case-insensitive name containment.
    public func firstMatch<S: Sequence>(
        in channels: S, number: (S.Element) -> Int, name: (S.Element) -> String
    ) -> S.Element? {
        switch self {
        case .number(let wanted):
            return channels.first { number($0) == wanted }
        case .name(let wanted):
            let needle = wanted.lowercased()
            return channels.first { name($0).lowercased().contains(needle) }
        }
    }
}
#endif

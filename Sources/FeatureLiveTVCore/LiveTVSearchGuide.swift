import Foundation

/// What a Live TV search shows as the guide: the channels airing a programme the search names within its time window,
/// with those programmes marked. Channels whose name matches follow them in the guide (`LiveTVPrototypeModel`).
///
/// Only names count (title or episode title, `LiveTVProgramSearchMatcher.matchesName`): a channel is never listed because a
/// description mentions the words.
public struct LiveTVSearchGuide: Equatable, Sendable {
    /// The search as typed or said.
    public let query: String
    public let window: LiveTVSearchWindow
    /// The span `window` covered when the programmes were found.
    public let interval: DateInterval
    /// Channels airing a match in `interval`: those on air now first, then by the start of their first match, then in
    /// result order (`ordered(byLineup:)` breaks that tie by the lineup instead).
    public let channelIDs: [String]
    /// When each listed channel's first match starts; `distantPast` for one on air now.
    private let firstMatch: [String: Date]
    /// The matching programmes on each listed channel.
    public let programIDsByChannel: [String: Set<String>]
    /// The programmes have been found (false while the first search for these words runs).
    public let isComplete: Bool
    /// The guide lists the channels whose name matches after those airing a match (search scope All); false lists only
    /// the channels airing one (Programs).
    public var includesNamedChannels = true
    /// The channels whose name matched when the programmes were found, in guide order. Held with the answer, so the rows
    /// change once, when an answer lands, not again with each word typed while it is searched.
    public var namedChannelIDs: [String] = []

    /// Waiting for the first search for `query` in `window`.
    public init(pending query: String, window: LiveTVSearchWindow, interval: DateInterval) {
        self.query = query
        self.window = window
        self.interval = interval
        channelIDs = []
        programIDsByChannel = [:]
        firstMatch = [:]
        isComplete = false
    }

    /// `programs` as found for `query` (in result order); those outside `interval`, already ended at `now`, or matching
    /// only in their details are left out.
    public init(
        programs: [LiveTVPrototypeProgram], query: String, window: LiveTVSearchWindow, interval: DateInterval, now: Date
    ) {
        self.query = query
        self.window = window
        self.interval = interval
        isComplete = true
        let matchers = LiveTVSearchPhrase(query).readings.map(LiveTVProgramSearchMatcher.init)
        var firstStart: [String: Date] = [:]
        var airingNow = Set<String>()
        var order: [String] = []
        var marked: [String: Set<String>] = [:]
        for program in programs
        where program.start < interval.end && program.end > interval.start && program.end > now
            && matchers.contains(where: { $0.matchesName(program) }) {
            if marked[program.channelID] == nil { order.append(program.channelID) }
            marked[program.channelID, default: []].insert(program.id)
            if program.start <= now { airingNow.insert(program.channelID) }
            firstStart[program.channelID] = min(firstStart[program.channelID] ?? program.start, program.start)
        }
        var firstMatch = firstStart
        for id in airingNow { firstMatch[id] = .distantPast }
        self.firstMatch = firstMatch
        let position = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        channelIDs = Self.sorted(order, firstMatch: firstMatch) { position[$0] }
        programIDsByChannel = marked
    }

    /// `channelIDs` with channels that start a match together (all those on now, say) in lineup order: `position` is a
    /// channel's place in the lineup.
    public func ordered(byLineup position: (String) -> Int?) -> [String] {
        Self.sorted(channelIDs, firstMatch: firstMatch, position: position)
    }

    private static func sorted(
        _ ids: [String], firstMatch: [String: Date], position: (String) -> Int?
    ) -> [String] {
        ids.sorted { lhs, rhs in
            let left = firstMatch[lhs] ?? .distantFuture, right = firstMatch[rhs] ?? .distantFuture
            if left != right { return left < right }
            return (position(lhs) ?? .max, lhs) < (position(rhs) ?? .max, rhs)
        }
    }

    /// The marked programmes on `channelID`.
    public func programIDs(on channelID: String) -> Set<String> {
        programIDsByChannel[channelID] ?? []
    }
}

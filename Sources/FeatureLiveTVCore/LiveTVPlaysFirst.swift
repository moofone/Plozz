import CoreModels
import Foundation

/// "Plays First": which provider's stream plays when two or more providers have the same channel.
///
/// This is only the policy. It knows providers by their opaque ID, never by name, and it does not know which channels are "the same":
/// the app has no cross-provider channel identity yet, so the caller supplies the candidates of one group. Nothing in tune or playback
/// calls it today; the setting is saved with the lineup and has no playback effect until a channel identity exists.
public struct LiveTVPlaysFirst: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        /// The first provider in `providerOrder` plays.
        case providerOrder
        /// The providers take turns, once per tune of the channel.
        case roundRobin
        /// The sharper measured stream plays; an unmeasured or equal pair takes turns.
        case bestQuality
    }

    /// One step of the Select cycle: each enabled provider in turn, then Round Robin, then Best Quality, then round again.
    public enum Choice: Equatable, Sendable {
        case provider(String)
        case roundRobin
        case bestQuality
    }

    public var mode: Mode
    /// Provider IDs, the one that plays first at the front. Providers missing here follow in their configured order.
    public var providerOrder: [String]

    public init(mode: Mode = .providerOrder, providerOrder: [String] = []) {
        self.mode = mode
        self.providerOrder = providerOrder
    }

    /// The enabled providers in play order: the saved order first (without providers no longer enabled), then the rest as configured.
    public func orderedProviders(enabled: [String]) -> [String] {
        let enabledSet = Set(enabled)
        var seen = Set<String>()
        var ordered = providerOrder.filter { enabledSet.contains($0) && seen.insert($0).inserted }
        ordered += enabled.filter { seen.insert($0).inserted }
        return ordered
    }

    /// What the row shows now. With a provider mode it is the provider that plays first.
    public func choice(enabled: [String]) -> Choice? {
        switch mode {
        case .roundRobin: .roundRobin
        case .bestQuality: .bestQuality
        case .providerOrder: orderedProviders(enabled: enabled).first.map(Choice.provider)
        }
    }

    /// Select: the next choice after the current one. Providers step in their configured order, not play order, so choosing one
    /// (which moves it to the front) does not make the next step land back on the first.
    public mutating func advance(enabled: [String]) {
        guard !enabled.isEmpty else { return }
        let steps: [Choice] = enabled.map(Choice.provider) + [.roundRobin, .bestQuality]
        let current = choice(enabled: enabled)
        let next = current.flatMap { steps.firstIndex(of: $0) }.map { steps[($0 + 1) % steps.count] } ?? steps[0]
        select(next, enabled: enabled)
    }

    /// Makes `choice` the setting. A provider moves to the front of the play order and the mode becomes `providerOrder`.
    public mutating func select(_ choice: Choice, enabled: [String]) {
        switch choice {
        case .roundRobin: mode = .roundRobin
        case .bestQuality: mode = .bestQuality
        case .provider(let id):
            guard enabled.contains(id) else { return }
            providerOrder = [id] + orderedProviders(enabled: enabled).filter { $0 != id }
            mode = .providerOrder
        }
    }
}

/// One provider's stream of a channel the caller knows to be the same channel as the others in its group.
public struct LiveTVPlaysFirstCandidate: Equatable, Sendable {
    public let providerID: String
    /// Identifies the stream to the caller (for example the channel ID); carried through untouched.
    public let streamID: String
    /// The decoded height measured while this stream played (`LiveChannelMeasuredQualityStore`); `nil` when it was never measured.
    public let measuredHeight: Int?

    public init(providerID: String, streamID: String, measuredHeight: Int?) {
        self.providerID = providerID
        self.streamID = streamID
        self.measuredHeight = measuredHeight
    }
}

public enum LiveTVPlaysFirstOrdering {
    /// The candidates in the order to try them: the first plays, the rest are the fallbacks in provider order.
    ///
    /// - Provider order: the candidates sorted by the setting's provider order.
    /// - Round Robin: the provider after `lastPlayedProviderID` in provider order goes first, wrapping around.
    /// - Best Quality: when every candidate has a measurement and one resolution class is strictly the sharpest, that candidate goes
    ///   first. Equal best candidates take turns as in Round Robin. When any candidate is unmeasured nothing can be ranked, so
    ///   the candidates take turns (which is also how an unmeasured stream gets measured). Ranking uses only measured decoded
    ///   height, as a resolution class (`LiveChannelResolutionLabel`), never a name or label.
    ///
    /// A provider with several streams of the group keeps them together in the order given. A provider not in `enabled` is dropped.
    public static func order(
        _ candidates: [LiveTVPlaysFirstCandidate], setting: LiveTVPlaysFirst, enabledProviders: [String], lastPlayedProviderID: String?
    ) -> [LiveTVPlaysFirstCandidate] {
        let providers = setting.orderedProviders(enabled: enabledProviders)
        let rank = Dictionary(uniqueKeysWithValues: providers.enumerated().map { ($1, $0) })
        let usable = candidates.enumerated().filter { rank[$1.providerID] != nil }
            .sorted { (rank[$0.element.providerID]!, $0.offset) < (rank[$1.element.providerID]!, $1.offset) }
            .map(\.element)
        guard usable.count > 1 else { return usable }

        switch setting.mode {
        case .providerOrder:
            return usable
        case .roundRobin:
            return rotated(usable, after: lastPlayedProviderID)
        case .bestQuality:
            let classes = usable.map { $0.measuredHeight.map(qualityClass) }
            guard !classes.contains(where: { $0 == nil }), let best = classes.compactMap({ $0 }).max() else {
                return rotated(usable, after: lastPlayedProviderID)
            }
            let top = usable.enumerated().filter { classes[$0.offset] == best }.map(\.element)
            let rest = usable.enumerated().filter { classes[$0.offset] != best }.map(\.element)
            return rotated(top, after: lastPlayedProviderID) + rest
        }
    }

    /// The list starting at the first candidate whose provider comes after `providerID` in the list's provider order; unchanged when
    /// `providerID` is unknown or not in the list.
    private static func rotated(_ list: [LiveTVPlaysFirstCandidate], after providerID: String?) -> [LiveTVPlaysFirstCandidate] {
        guard let providerID, let last = list.lastIndex(where: { $0.providerID == providerID }) else { return list }
        let start = list.index(after: last) == list.endIndex ? 0 : list.index(after: last)
        return Array(list[start...] + list[..<start])
    }

    private static func qualityClass(_ height: Int) -> Int {
        switch LiveChannelResolutionLabel(height: height) {
        case .sd: 0
        case .hd: 1
        case .fullHD: 2
        case .ultraHD: 3
        }
    }
}

/// The provider that played each channel group last, per profile, so Round Robin survives a relaunch. Written once per tune (no timers
/// and no network) and kept to the most recent groups.
public final class LiveTVPlaysFirstHistory: @unchecked Sendable {
    static let baseKey = "com.plozz.liveTV.playsFirstHistory"
    public static let capacity = 500

    private struct Stored: Codable {
        var groups: [String]
        var providers: [String]
    }

    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        key = SettingsKey.scoped(Self.baseKey, namespace: namespace)
    }

    public func lastPlayedProvider(group: String) -> String? {
        lock.withLock {
            let stored = read()
            return stored.groups.lastIndex(of: group).map { stored.providers[$0] }
        }
    }

    public func record(provider: String, group: String) {
        lock.withLock {
            var stored = read()
            if let index = stored.groups.firstIndex(of: group) {
                stored.groups.remove(at: index)
                stored.providers.remove(at: index)
            }
            stored.groups.append(group)
            stored.providers.append(provider)
            if stored.groups.count > Self.capacity {
                stored.groups.removeFirst(stored.groups.count - Self.capacity)
                stored.providers.removeFirst(stored.providers.count - Self.capacity)
            }
            if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: key) }
        }
    }

    private func read() -> Stored {
        guard let data = defaults.data(forKey: key), let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.groups.count == stored.providers.count else { return Stored(groups: [], providers: []) }
        return stored
    }
}

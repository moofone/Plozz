import Foundation
import Observation

/// Prototype: the tags a Live TV channel search is narrowed by, and the ones worth offering next.
@MainActor
@Observable
public final class LiveTVTagSearch {
    public private(set) var selected: [LiveTVChannelTag] = []
    /// Most used first, each counted within the channels the search already leaves.
    public internal(set) var suggestions: [LiveTVChannelSearchIndex.Suggestion] = []

    /// Called after the selection changes.
    @ObservationIgnored var changed: () -> Void = {}

    public func add(_ tag: LiveTVChannelTag) {
        guard !selected.contains(tag) else { return }
        selected.append(tag)
        changed()
    }

    public func remove(_ tag: LiveTVChannelTag) {
        guard selected.contains(tag) else { return }
        selected.removeAll { $0 == tag }
        changed()
    }

    public func clear() {
        guard !selected.isEmpty else { return }
        selected = []
        changed()
    }
}

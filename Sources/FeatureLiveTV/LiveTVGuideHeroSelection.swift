#if os(tvOS)
import FeatureLiveTVCore
import SwiftUI

/// The guide's selection: the focused channel and row, and the focused programme. The screen owns it but never reads it
/// in its own body; only `LiveTVGuideHeroSlot`s do, so a focus move redraws the hero and nothing else. Every Up/Down
/// lands a new selection: when the screen's body read it, each one re-rendered the whole screen and dropped a frame.
@MainActor
@Observable
final class LiveTVGuideHeroSelection {
    var channelID: String? {
        didSet { if oldValue != channelID { channelChanged?(channelID) } }
    }
    var rowID: LiveTVGuideRowID?
    var program: LiveTVPrototypeProgram?
    /// The focused channel changed (the screen points playback's preview at it).
    @ObservationIgnored var channelChanged: (@MainActor (String?) -> Void)?

    init(channelID: String? = nil, rowID: LiveTVGuideRowID? = nil) {
        self.channelID = channelID
        self.rowID = rowID
    }

    /// The selection read without observation, for bookkeeping that must not redraw anything when it changes.
    var untracked: (channelID: String?, rowID: LiveTVGuideRowID?, program: LiveTVPrototypeProgram?) {
        (_channelID, _rowID, _program)
    }

    func setChannel(_ id: String?) {
        if channelID != id { channelID = id }
    }

    func setRow(_ row: LiveTVGuideRowID?) {
        if rowID != row { rowID = row }
    }

    func setProgram(_ program: LiveTVPrototypeProgram?) {
        if self.program != program { self.program = program }
    }
}

/// Draws `content` in a body of its own, so what it reads from the selection (through the screen's accessors) is tracked
/// here and a change redraws only this slot.
struct LiveTVGuideHeroSlot<Content: View>: View {
    let selection: LiveTVGuideHeroSelection
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
    }
}
#endif

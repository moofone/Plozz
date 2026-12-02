import SwiftUI

/// What the Live TV browse screen is presenting above the guide. Focus movement
/// stays with the tvOS focus engine; only the presentation is custom, and it is
/// one value so the dimming and the Back behaviour cannot disagree with it.
enum LiveTVPrototypeGlassPresentation: Equatable {
    case none
    case rail
    case quickMenu
    case rightPanel(channelID: String)
    case context(channelID: String, programID: String?)

    /// How the guide behind the presentation is dimmed.
    enum Dimming: Equatable {
        case none
        /// The page recedes: a flat black wash, no blur.
        case recede
        /// The quick menu's scrim: blurred, darker and dimmer.
        case menuScrim
    }

    var dimming: Dimming {
        switch self {
        case .none, .context: .none
        case .rail, .rightPanel: .recede
        case .quickMenu: .menuScrim
        }
    }

    /// Where focus goes when the presentation closes.
    enum FocusReturn: Equatable {
        case heading
        case plate(channelID: String)
        case cell(channelID: String, programID: String?)
    }

    /// What Back does: every custom presentation closes to `.none`, and the rail
    /// is the app's own (Back there is the shell's, not ours).
    var backResult: LiveTVPrototypeGlassPresentation { .none }

    /// Whether Back is ours to handle.
    var handlesBack: Bool {
        switch self {
        case .none, .rail: false
        case .quickMenu, .rightPanel, .context: true
        }
    }

    var focusReturn: FocusReturn? {
        switch self {
        case .none, .rail: nil
        case .quickMenu: .heading
        case let .rightPanel(channelID): .plate(channelID: channelID)
        case let .context(channelID, programID): .cell(channelID: channelID, programID: programID)
        }
    }
}

/// What can happen to a presentation. `LiveTVPrototypeView` is the only owner of the
/// state and changes it only through `applying(_:canPresent:)`, so an impossible
/// transition cannot be reached from a view callback.
enum LiveTVPrototypeGlassEvent: Equatable {
    case toggleQuickMenu
    case openRightPanel(channelID: String)
    case openContext(channelID: String, programID: String?)
    /// Back / Menu.
    case back
    /// An entry or button of the presentation closed it.
    case close
    /// A sheet or inline search is about to present: the presentation closes first.
    case closeForSheet
    /// Scene phase, tab, playback start, catalog or profile changed.
    case reset
    /// The content the presentation shows is gone (channel removed, no entries).
    case contentUnavailable
    /// The shell's rail expanded: focus left the page by any route (←, Back), so whatever
    /// was presented closes and the page recedes behind the rail.
    case railOpened
    /// The shell's rail collapsed again (→, reselecting Live TV, focus entering content).
    case railClosed
}

extension LiveTVPrototypeGlassPresentation {
    /// The presentation after `event`, or nil when the event is invalid here (a no-op).
    /// Presentations never replace one another: opening needs `.none` and a screen that
    /// can present (`canPresent`: active, no sheet, no expanded picture, no multiview).
    func applying(_ event: LiveTVPrototypeGlassEvent, canPresent: Bool) -> LiveTVPrototypeGlassPresentation? {
        // `.none` alone would read as `Optional.none`, a no-op.
        let closed = LiveTVPrototypeGlassPresentation.none
        switch event {
        case .railOpened:
            return self == .rail ? nil : .rail
        case .railClosed:
            return self == .rail ? closed : nil
        case .reset, .contentUnavailable, .close, .closeForSheet:
            // The rail belongs to the shell: only `railClosed` ends it.
            return self == closed || self == .rail ? nil : closed
        case .back:
            return handlesBack ? backResult : nil
        case .toggleQuickMenu:
            switch self {
            case .none: return canPresent ? .quickMenu : nil
            case .quickMenu: return closed
            case .rail, .rightPanel, .context: return nil
            }
        case let .openRightPanel(channelID):
            return self == .none && canPresent ? .rightPanel(channelID: channelID) : nil
        case let .openContext(channelID, programID):
            return self == .none && canPresent ? .context(channelID: channelID, programID: programID) : nil
        }
    }

    /// Whether the guide behind is out of the focus chain, so focus stays in the panel.
    var trapsFocus: Bool {
        switch self {
        case .none, .rail: false
        case .quickMenu, .rightPanel, .context: true
        }
    }
}

/// What Back does on the guide page, in the mockup's order: an open presentation closes first,
/// then (playing) the picture goes full-screen, and only with nothing playing is Back the app's own
/// (the rail, then Home). In the full-screen picture Back belongs to the player, which reopens the guide.
enum LiveTVPrototypeBackAction: Equatable {
    case closePresentation
    case showVideoFullScreen
    case shell
    case player

    static func resolve(
        presentation: LiveTVPrototypeGlassPresentation, isPlaying: Bool, isFullScreen: Bool
    ) -> LiveTVPrototypeBackAction {
        if isFullScreen { return .player }
        if presentation.handlesBack { return .closePresentation }
        if presentation == .none, isPlaying { return .showVideoFullScreen }
        return .shell
    }

    /// Whether the guide page claims the press; otherwise it passes through to the shell or player.
    var handledByGuide: Bool { self == .closePresentation || self == .showVideoFullScreen }
}

#if os(tvOS)
/// The full-screen scrim behind a presentation, drawn above the guide and any
/// mounted picture and below the panels. Reduce Transparency drops the blur and
/// keeps the opacity.
struct LiveTVPrototypeGlassScrim: View {
    let dimming: LiveTVPrototypeGlassPresentation.Dimming
    let reduceTransparency: Bool

    var body: some View {
        ZStack {
            if dimming == .menuScrim, !reduceTransparency {
                Rectangle().fill(.ultraThinMaterial)
            }
            Color.black.opacity(dimming == .recede ? 0.40 : (dimming == .menuScrim ? 0.42 : 0))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif

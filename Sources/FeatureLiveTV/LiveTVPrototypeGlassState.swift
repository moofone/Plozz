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

#if os(tvOS)
/// Dims the guide behind a presentation. Panels are drawn above this, so they
/// are never dimmed themselves. Reduce Transparency drops the blur and keeps
/// the opacity.
struct LiveTVPrototypeGlassDimmingModifier: ViewModifier {
    let dimming: LiveTVPrototypeGlassPresentation.Dimming
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        let scrimmed = dimming == .menuScrim
        content
            .blur(radius: scrimmed && !reduceTransparency ? 12 : 0)
            .colorMultiply(scrimmed ? Color(white: 0.72) : .white)
            .overlay {
                Color.black
                    .opacity(dimming == .recede ? 0.40 : (scrimmed ? 0.42 : 0))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .animation(.easeInOut(duration: 0.2), value: dimming)
    }
}
#endif

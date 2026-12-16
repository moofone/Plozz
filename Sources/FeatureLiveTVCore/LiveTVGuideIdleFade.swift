import CoreModels
import Foundation

/// The Live TV guide over a playing channel fades out after a spell without remote input, leaving only the picture.
///
/// Invariants:
/// - The guide fades only while `Conditions.allowsFading` holds; losing a condition brings it straight back. Guide focus is the
///   exception once faded: UIKit takes focus from the transparent guide, and the screen gives it back when the guide wakes.
/// - While faded, the first remote input only brings the guide back and is swallowed (`input(at:)` returns true).
///   Focus never moves while faded, so the guide returns exactly as it was left.
/// - Every input, and every regain of the conditions, restarts the wait.
///
/// Times are monotonic seconds (`ProcessInfo.systemUptime` in the app; a fake clock in tests).
public struct LiveTVGuideIdleFade: Equatable, Sendable {
    /// Long enough to read a guide row and its programme details; the player HUD's few seconds would hide the guide mid-read.
    public static let idleDelay: TimeInterval = 15

    /// What the screen shows right now, for deciding whether the guide may fade at all.
    public struct Conditions: Equatable, Sendable {
        /// The screen is the visible one and the app is in the foreground.
        public var isActive: Bool
        /// A channel's picture is on screen under the guide (not a channel still starting).
        public var hasPictureUnderGuide: Bool
        /// Focus is in the guide (its rows or its menu row), not the app's navigation.
        public var guideHasFocus: Bool
        /// The player is already full screen.
        public var isFullScreen: Bool
        public var isMultiview: Bool
        public var isSearching: Bool
        /// A glass panel, list, menu, context menu, sheet, alert or the expanded app rail is open.
        public var hasPresentation: Bool
        /// VoiceOver or Switch Control: the guide stays readable and reachable.
        public var usesAssistiveTechnology: Bool
        /// Settings → Playback → auto-hide controls. Live pictures under the guide are never paused.
        public var autoHide: PlaybackControlsAutoHide

        public init(
            isActive: Bool, hasPictureUnderGuide: Bool, guideHasFocus: Bool, isFullScreen: Bool, isMultiview: Bool,
            isSearching: Bool, hasPresentation: Bool, usesAssistiveTechnology: Bool, autoHide: PlaybackControlsAutoHide
        ) {
            self.isActive = isActive
            self.hasPictureUnderGuide = hasPictureUnderGuide
            self.guideHasFocus = guideHasFocus
            self.isFullScreen = isFullScreen
            self.isMultiview = isMultiview
            self.isSearching = isSearching
            self.hasPresentation = hasPresentation
            self.usesAssistiveTechnology = usesAssistiveTechnology
            self.autoHide = autoHide
        }

        public var allowsFading: Bool { allowsFading(isFaded: false) }

        /// Whether the guide may fade, or stay faded. Faded, it has lost focus to UIKit, so that loss is not a reason to wake.
        public func allowsFading(isFaded: Bool) -> Bool {
            isActive && hasPictureUnderGuide && (guideHasFocus || isFaded) && !isFullScreen && !isMultiview && !isSearching
                && !hasPresentation && !usesAssistiveTechnology && autoHide.allowsHiding(paused: false)
        }
    }

    public private(set) var isFaded = false
    public private(set) var canFade = false
    /// The start of the current quiet spell: the last input, or when the conditions were last regained.
    private var idleSince: TimeInterval?

    public init() {}

    /// The conditions changed. Gaining them starts the wait from now; losing them shows the guide again.
    public mutating func update(canFade: Bool, at time: TimeInterval) {
        guard canFade != self.canFade else { return }
        self.canFade = canFade
        if canFade {
            idleSince = max(idleSince ?? time, time)
        } else {
            isFaded = false
        }
    }

    /// Any remote press or touch. Returns true when it only brought the faded guide back and must not act.
    public mutating func input(at time: TimeInterval) -> Bool {
        idleSince = max(idleSince ?? time, time)
        guard isFaded else { return false }
        isFaded = false
        return true
    }

    /// When the guide fades if nothing else happens; nil while it cannot fade or already has.
    public func fadeDeadline(delay: TimeInterval = idleDelay) -> TimeInterval? {
        guard canFade, !isFaded, let idleSince else { return nil }
        return idleSince + delay
    }

    /// The wait ended. Fades, and returns true, only when the whole delay passed without input.
    public mutating func fadeIfIdle(at now: TimeInterval, delay: TimeInterval = idleDelay) -> Bool {
        guard let deadline = fadeDeadline(delay: delay), now >= deadline else { return false }
        isFaded = true
        return true
    }
}

import CoreModels
import Foundation
import Observation

/// Observable state for post-play and on-demand "Better Version" discovery,
/// the non-intrusive countdown banner, and the grouped selection/request dialog.
///
/// Split out as a dedicated facet on `PlayerControlsModel` so the transport
/// surface does not widen its tracked-mutable observation budget.
@MainActor
@Observable
public final class PlayerBetterVersionModel {
    public enum Phase: Equatable, Sendable {
        case idle
        case searching
        case ready
    }

    public var phase: Phase = .idle
    public var result: BetterVersionDiscoveryResult?
    public var isPromptVisible: Bool = false
    public var isDialogPresented: Bool = false
    public var remainingCountdownSeconds: Int?
    public var totalCountdownSeconds: Int = 12
    public var wasDismissed: Bool = false
    public var submittingCandidateID: String?
    public var statusMessage: LocalizedStringResource?
    public var isAvailable: Bool = false
    /// Tracks whether tvOS Siri Remote focus has been handed to the countdown banner.
    public var isBannerFocused: Bool = false

    @ObservationIgnored public var onSelectCandidate: ((BetterVersionCandidate) -> Void)?
    @ObservationIgnored public var onRequestManualSearch: (() -> Void)?
    @ObservationIgnored public var onDismissPrompt: (() -> Void)?
    @ObservationIgnored public var onPauseCountdown: (() -> Void)?

    public init() {}

    public var hasBetterOptions: Bool {
        result?.hasBetterOptions == true
    }

    public var topCandidates: [BetterVersionCandidate] {
        result?.candidates ?? []
    }

    public func openDialog() {
        pauseCountdown()
        isBannerFocused = false
        isPromptVisible = false
        isDialogPresented = true
        if phase == .idle {
            onRequestManualSearch?()
        }
    }

    public func closeDialog() {
        isDialogPresented = false
    }

    public func dismissAutomaticPrompt() {
        isBannerFocused = false
        isPromptVisible = false
        remainingCountdownSeconds = nil
        wasDismissed = true
        onDismissPrompt?()
    }

    public func pauseCountdown() {
        remainingCountdownSeconds = nil
        onPauseCountdown?()
    }

    public func reset() {
        phase = .idle
        result = nil
        isPromptVisible = false
        isDialogPresented = false
        remainingCountdownSeconds = nil
        wasDismissed = false
        submittingCandidateID = nil
        statusMessage = nil
        isBannerFocused = false
        isAvailable = false
    }
}

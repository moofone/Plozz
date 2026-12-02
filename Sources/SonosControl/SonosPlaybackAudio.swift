import Foundation

/// What Plozz's own player is doing to the audio it sends, as the app shell
/// reports it. Read-only context: SonosControl never asks the player to change
/// anything, and nothing here is a measurement of what the speaker receives.
public struct SonosPlaybackAudio: Equatable, Sendable {
    public enum Delivery: Equatable, Sendable {
        /// The source's audio is sent on exactly as authored.
        case unchanged
        /// The audio is decoded and re-encoded before it leaves the Apple TV.
        case reencoded
        /// The audio is decoded to PCM.
        case decoded
        /// The system player picks and delivers the audio itself.
        case systemPlayer
        /// Nothing is being sent: the source has no audio, or it couldn't be delivered.
        case silent
    }

    /// How two settings that do the same job are both in force.
    public enum Stacking: Hashable, Sendable {
        /// The player's Audio Delay and the speaker's TV Dialog Sync both delay audio.
        case delay
        /// The player's Dialogue Enhancement and the speaker's Speech enhancement both lift dialogue.
        case dialogue
    }

    public var delivery: Delivery?
    /// The player's own Audio Delay, in seconds. 0 is off.
    public var playerDelaySeconds: Double
    public var playerDialogueEnhancement: Bool

    public init(delivery: Delivery? = nil, playerDelaySeconds: Double = 0, playerDialogueEnhancement: Bool = false) {
        self.delivery = delivery
        self.playerDelaySeconds = playerDelaySeconds
        self.playerDialogueEnhancement = playerDialogueEnhancement
    }

    /// Player settings that double up with what a profile set on the speaker.
    /// Only values Plozz itself applied count; the speaker's own standing
    /// settings are the user's business.
    public func stacking(with record: SonosSoundRestoreRecord?) -> Set<Stacking> {
        guard let record else { return [] }
        var result: Set<Stacking> = []
        if playerDelaySeconds != 0, (record.controls[.dialogSync]?.applied ?? 0) > 0 {
            result.insert(.delay)
        }
        let speech = record.controls[.speechEnhancement]?.applied == 1
            || (record.controls[.speechEnhancementBasic]?.applied ?? 0) > 0
        if playerDialogueEnhancement, speech { result.insert(.dialogue) }
        return result
    }
}

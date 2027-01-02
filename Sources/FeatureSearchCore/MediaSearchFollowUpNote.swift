import CoreModels
import Foundation

/// What the light of the viewer's AI service is doing.
public enum MediaSearchAskMood: Equatable, Sendable {
    case ready, thinking, done, cannot, unreachable

    /// How long Ask AI keeps the mood of the last answer.
    public static let briefly = Duration.milliseconds(1_500)
}

/// The one line shown after a sentence: what changed, or what couldn't be done.
public struct MediaSearchFollowUpNote: Equatable, Sendable {
    /// How the large screen shows the answer before it closes.
    public enum Screen: Equatable, Sendable { case applied, cannot, offline }

    public enum Change: Equatable, Sendable {
        case added(MediaSearchChoice), removed(MediaSearchChoice)
        case replaced(MediaSearchChoice, with: MediaSearchChoice)
    }

    public private(set) var changes: [Change] = []
    /// Follows the changes.
    public private(set) var message: LocalizedStringResource?
    /// Words the message names as left out.
    public private(set) var skipped: [String] = []
    public private(set) var isWarning = false
    public private(set) var offersUndo = false
    public private(set) var mood = MediaSearchAskMood.ready
    /// `nil` when there is nothing to show, so the screen closes at once.
    public private(set) var screen: Screen?
    /// How long the screen closes by itself after. `nil` stays until dismissed.
    public private(set) var screenTime: Duration?
    /// The filters to light up.
    public private(set) var changedParts: Set<MediaSearchInterpretation.Part> = []

    /// `before` and `after` are the filters either side of the sentence. `nil` when it was
    /// cancelled, which says nothing.
    public init?(
        _ outcome: MediaSearchFollowUpOutcome, before: MediaSearchInterpretation?, after: MediaSearchInterpretation?,
        canUndo: Bool, includesOutsideTitles: Bool, locale: Locale
    ) {
        func quoted(_ words: [String]) -> String {
            words.map { "\u{201C}\($0)\u{201D}" }.formatted(.list(type: .and).locale(locale))
        }
        switch outcome {
        case .cancelled:
            return nil
        case let .changed(_, skipped):
            compare(before, after, includesOwnership: includesOutsideTitles)
            self.skipped = skipped
            if !skipped.isEmpty {
                message = LocalizedStringResource("Can’t filter by \(quoted(skipped)).", comment: "Words of a spoken search change that were left out.")
                isWarning = true
            } else if changes.isEmpty {
                message = LocalizedStringResource("Already set that way.", comment: "A spoken search change asked for what is already applied.")
            }
            offersUndo = canUndo && !changes.isEmpty
            if !skipped.isEmpty {
                show(.cannot, mood: .cannot)
            } else if !changes.isEmpty {
                show(.applied, mood: .done)
            }
        case let .title(title):
            message = LocalizedStringResource("Searched for “\(title)”.", comment: "A spoken description was turned into a title search.")
            offersUndo = canUndo
            show(.applied, mood: .done)
        case .undone:
            compare(before, after, includesOwnership: includesOutsideTitles)
            changes = []
            message = LocalizedStringResource("Back to how it was.", comment: "A search change was undone.")
            offersUndo = canUndo
            show(.applied, mood: .done)
        case .nothingToUndo:
            warn("Nothing to undo.")
            show(.cannot, mood: .cannot)
        case let .cannot(_, skipped):
            self.skipped = skipped
            warn(skipped.isEmpty
                ? LocalizedStringResource("The search filters don’t cover that. Nothing changed.", comment: "A spoken search change that the filters can't make.")
                : LocalizedStringResource("Can’t filter by \(quoted(skipped)). Nothing changed.", comment: "A spoken search change that the filters can't make."))
            show(.cannot, mood: .cannot)
        case let .failed(check):
            switch check {
            case .keyRejected: warn("Your AI service rejected the key. Check it in Settings.")
            case .unknownModel: warn("Your AI service doesn’t have that model. Check it in Settings.")
            case .notCompatible: warn("Your AI service didn’t answer as expected. Check its address in Settings.")
            case .limitReached: warn("Your AI service is out of credit or asked for a pause.")
            case .unreachable, .working: warn("Couldn’t reach your AI service.")
            }
            // A failure waits to be read.
            let isUnreachable = check == .unreachable || check == .working
            (screen, mood, screenTime) = isUnreachable ? (.offline, .unreachable, nil) : (.cannot, .cannot, nil)
        }
    }

    /// An answer's screen closes by itself. Something that couldn't be done takes longer to read.
    private mutating func show(_ screen: Screen, mood: MediaSearchAskMood) {
        self.screen = screen
        self.mood = mood
        screenTime = screen == .applied ? .seconds(1) : .milliseconds(1_650)
    }

    private mutating func warn(_ message: LocalizedStringResource) {
        self.message = message
        isWarning = true
    }

    private mutating func compare(
        _ before: MediaSearchInterpretation?, _ after: MediaSearchInterpretation?, includesOwnership: Bool
    ) {
        guard let after else { return }
        // A title search had no filters, so whatever differs from none was added.
        let old = before ?? MediaSearchInterpretation(filters: .init())
        var removed = old.parts.filter { !after.parts.contains($0) }
        for part in after.parts where includesOwnership || part != .ownership {
            guard let now = after.choice(for: part) else { continue }
            if old.parts.contains(part) {
                guard let was = old.choice(for: part), was != now else { continue }
                changes.append(before == nil ? .added(now) : .replaced(was, with: now))
            } else if let index = removed.firstIndex(where: { Self.slot($0) == Self.slot(part) }), before != nil,
                      let was = old.choice(for: removed[index]) {
                removed.remove(at: index)
                changes.append(.replaced(was, with: now))
            } else {
                changes.append(.added(now))
            }
            changedParts.insert(part)
        }
        if before != nil { changes += removed.compactMap { old.choice(for: $0).map(Change.removed) } }
    }

    /// Parts that can take each other's place.
    private static func slot(_ part: MediaSearchInterpretation.Part) -> String {
        switch part {
        case .genre: "genre"
        case .excludedGenre: "excludedGenre"
        case .excluded: "excluded"
        case .person: "person"
        case .kinds, .similar: "kinds"
        default: "\(part)"
        }
    }
}

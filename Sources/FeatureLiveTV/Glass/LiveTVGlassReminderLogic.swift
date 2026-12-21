#if os(tvOS)
import Foundation
import FeatureLiveTVCore

// Pure logic for the reminders UI: the setup sheet's focus table, its words, and the toasts. No SwiftUI or UIKit, so it compiles and is
// tested on every platform; the views that use it are tvOS-only (`LiveTVGlassReminderSetupSheet.swift`, the guide cell's capsule).
// Reminders are UI and session state only (`LiveTVReminders`): nothing here schedules a notification or switches a channel.

/// The "Turn On Reminders" sheet's four stops and where each press goes (remote map S1–S3).
enum LiveTVReminderSetupControl: Hashable, CaseIterable, Sendable {
    case when, then, turnOn, notNow

    enum Direction: Equatable, Sendable { case up, down, left, right }

    /// Where focus goes, or the same stop when the press has nowhere to go (a stop at an edge stays).
    /// S1 Up/Down: When, Then, then the buttons: Down from Then lands on Turn On, Up from either button goes to Then.
    /// S2 Left/Right: Turn On, Not Now. Left and Right on When and Then stay.
    func move(_ direction: Direction) -> Self {
        switch (self, direction) {
        case (.then, .up): .when
        case (.turnOn, .up), (.notNow, .up): .then
        case (.when, .down): .then
        case (.then, .down): .turnOn
        case (.turnOn, .right): .notNow
        case (.notNow, .left): .turnOn
        default: self
        }
    }

    /// The control focus starts on.
    static let initial = Self.turnOn

    var accessibilityIdentifier: String {
        switch self {
        case .when: "live-tv-reminder-when"
        case .then: "live-tv-reminder-then"
        case .turnOn: "live-tv-reminder-turn-on"
        case .notNow: "live-tv-reminder-not-now"
        }
    }
}

/// The words of the setup sheet's two choices.
enum LiveTVReminderText {
    static func leadResource(_ lead: LiveTVReminders.Lead) -> LocalizedStringResource {
        switch lead {
        case .atStart: "When it starts"
        case .oneMinute: "1 min before"
        case .twoMinutes: "2 min before"
        case .fiveMinutes: "5 min before"
        case .tenMinutes: "10 min before"
        }
    }

    static func actionResource(_ action: LiveTVReminders.Action) -> LocalizedStringResource {
        switch action {
        case .showBanner: "Show a banner"
        case .switchToChannel: "Switch to the channel"
        }
    }

    static func lead(_ lead: LiveTVReminders.Lead) -> String {
        LiveTVDisplayText.resolve(leadResource(lead), locale: .current)
    }

    static func action(_ action: LiveTVReminders.Action) -> String {
        LiveTVDisplayText.resolve(actionResource(action), locale: .current)
    }
}

/// The toast after a reminder changes: "Reminder set · <title> · <time>", "Reminder moved · <title> · <time>",
/// "Reminder removed · <title>". Shown through the existing transient status path.
struct LiveTVReminderToast: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case set, moved, removed }
    var kind: Kind
    var title: String
    /// The start time as the viewer's clock writes it ("9:30 PM"); nil for a removal.
    var time: String?

    static func make(for change: LiveTVReminders.Change, entry: LiveTVReminders.Entry, locale: Locale = .current) -> Self {
        let time = entry.start.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        switch change {
        case .set: return Self(kind: .set, title: entry.title, time: time)
        case .moved: return Self(kind: .moved, title: entry.title, time: time)
        case .removed: return Self(kind: .removed, title: entry.title, time: nil)
        }
    }

    var icon: String { kind == .removed ? "bell.slash" : "bell.fill" }

    var text: LocalizedStringResource {
        switch kind {
        case .set: "Reminder set · \(title) · \(time ?? "")"
        case .moved: "Reminder moved · \(title) · \(time ?? "")"
        case .removed: "Reminder removed · \(title)"
        }
    }

    /// The same words as a plain string (for a probe or a log).
    var plainText: String { LiveTVDisplayText.resolve(text, locale: .current) }
}
#endif

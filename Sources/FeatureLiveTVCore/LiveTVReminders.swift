import Foundation
import Observation

/// The guide's reminders: what the viewer asked to be reminded of, and how, for this session.
///
/// This is a UI state and nothing else. It lives in memory only: nothing is persisted, no notification is scheduled
/// (`UNUserNotificationCenter` is never called) and no channel is switched. "Turn On Reminders" records the viewer's two choices
/// (when, then what) so the setup sheet is not asked again in the session.
///
/// One reminder per start time: setting a reminder where another has the same start minute replaces it ("moved"); reminders at
/// different start times coexist; selecting a programme that has the reminder removes it.
public struct LiveTVReminders: Equatable, Sendable {
    /// One programme the viewer asked to be reminded of.
    public struct Entry: Equatable, Hashable, Sendable {
        public let channelID: String
        public let programID: String
        public let title: String
        public let start: Date

        public init(channelID: String, programID: String, title: String, start: Date) {
            self.channelID = channelID
            self.programID = programID
            self.title = title
            self.start = start
        }

        public init(_ program: LiveTVPrototypeProgram) {
            self.init(channelID: program.channelID, programID: program.id, title: program.title, start: program.start)
        }

        /// The start time, in whole minutes: two programmes that start in the same minute share one reminder.
        var startMinute: Int { Int((start.timeIntervalSinceReferenceDate / 60).rounded(.down)) }
    }

    /// How long before a programme starts the reminder fires (the setup sheet's "When", cycled by Select).
    public enum Lead: Int, CaseIterable, Sendable {
        case atStart = 0, oneMinute = 1, twoMinutes = 2, fiveMinutes = 5, tenMinutes = 10

        public var minutes: Int { rawValue }
        public var next: Lead {
            let all = Lead.allCases
            return all[(all.firstIndex(of: self)! + 1) % all.count]
        }
    }

    /// What the reminder does (the sheet's "Then", cycled by Select). Recorded only: nothing here switches a channel.
    public enum Action: CaseIterable, Sendable {
        case showBanner, switchToChannel

        public var next: Action { self == .showBanner ? .switchToChannel : .showBanner }
    }

    /// What toggling a programme's reminder did.
    public enum Change: Equatable, Sendable {
        /// A new reminder.
        case set
        /// It took the place of another reminder at the same start time.
        case moved(replacing: Entry)
        /// The programme had it, so it is gone.
        case removed
    }

    /// What Select on a later programme does.
    public enum Selection: Equatable, Sendable {
        /// Reminders are not on yet: the "Turn On Reminders" sheet comes first.
        case needsSetup
        case changed(Change)
    }

    /// Whether the viewer has turned reminders on this session.
    public private(set) var isOn = false
    public private(set) var lead: Lead = .twoMinutes
    public private(set) var action: Action = .showBanner
    public private(set) var entries: [Entry] = []

    public init() {}

    public func contains(channelID: String, programID: String) -> Bool {
        entries.contains { $0.channelID == channelID && $0.programID == programID }
    }

    /// The programmes of `channelID` that have a reminder: what its guide row draws bells on.
    public func programIDs(on channelID: String) -> Set<String> {
        Set(entries.lazy.filter { $0.channelID == channelID }.map(\.programID))
    }

    /// Select on a later programme (G7, I1): the first time of the session asks to turn reminders on; afterwards it toggles.
    public mutating func select(_ entry: Entry) -> Selection {
        guard isOn else { return .needsSetup }
        return .changed(toggle(entry))
    }

    /// "Turn On" in the setup sheet: reminders are on from now, and this programme's reminder is set.
    public mutating func turnOn(setting entry: Entry) -> Change {
        isOn = true
        return toggle(entry)
    }

    public mutating func cycleLead() { lead = lead.next }
    public mutating func cycleAction() { action = action.next }
    /// A touch picker chooses the value directly instead of cycling to it.
    public mutating func setLead(_ lead: Lead) { self.lead = lead }
    public mutating func setAction(_ action: Action) { self.action = action }

    private mutating func toggle(_ entry: Entry) -> Change {
        if contains(channelID: entry.channelID, programID: entry.programID) {
            entries.removeAll { $0.channelID == entry.channelID && $0.programID == entry.programID }
            return .removed
        }
        let replaced = entries.first { $0.startMinute == entry.startMinute }
        entries.removeAll { $0.startMinute == entry.startMinute }
        entries.append(entry)
        return replaced.map { .moved(replacing: $0) } ?? .set
    }
}

/// The session's reminders as an observable object the guide reads and the view mutates (a facet of `LiveTVPrototypeModel`, which
/// owns one `let`). Wraps the pure `LiveTVReminders` rules; nothing here persists, schedules or switches a channel.
@MainActor
@Observable
public final class LiveTVReminderSession {
    public private(set) var state = LiveTVReminders()

    public init() {}

    public var lead: LiveTVReminders.Lead { state.lead }
    public var action: LiveTVReminders.Action { state.action }

    public func contains(channelID: String, programID: String) -> Bool {
        state.contains(channelID: channelID, programID: programID)
    }

    public func programIDs(on channelID: String) -> Set<String> { state.programIDs(on: channelID) }

    /// Select on a later programme (G7, I1): needs setup the first time, then toggles.
    public func select(_ program: LiveTVPrototypeProgram) -> LiveTVReminders.Selection { state.select(.init(program)) }

    /// "Turn On" in the setup sheet: reminders are on from now, and this programme's reminder is set.
    public func turnOn(setting program: LiveTVPrototypeProgram) -> LiveTVReminders.Change { state.turnOn(setting: .init(program)) }

    public func cycleLead() { state.cycleLead() }
    public func cycleAction() { state.cycleAction() }
    public func setLead(_ lead: LiveTVReminders.Lead) { state.setLead(lead) }
    public func setAction(_ action: LiveTVReminders.Action) { state.setAction(action) }
}

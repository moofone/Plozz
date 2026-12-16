import Foundation

/// The time a Live TV search covers: the guide it opens lists only channels airing a match inside it.
///
/// Read from the search words ("smurfs now", "hockey in the next 2 hours", "news tonight") by `LiveTVSearchPhrase`, or
/// chosen on the search page; `standard` when neither says.
public enum LiveTVSearchWindow: Hashable, Sendable {
    /// On air now, or starting before the guide's next half-hour mark.
    case now
    /// From now until this many hours (1–24) after the half hour the guide starts at.
    case hours(Int)
    /// This evening: 6 PM to midnight, or from now once that has begun.
    case tonight
    /// From now until midnight.
    case today
    /// Every airing the guide holds from now ("upcoming", "later", "any time").
    case anyTime

    /// Now and the next three hours.
    public static let standard = LiveTVSearchWindow.hours(3)
    /// The choices the search page offers, in order.
    public static let choices: [LiveTVSearchWindow] = [.now, .standard, .tonight, .anyTime]

    /// The longest programme search the guide index answers.
    static let anyTimeDuration: TimeInterval = 28 * 86_400

    public init(hours: Int) {
        self = .hours(min(24, max(1, hours)))
    }

    /// The span this window covers when the clock reads `now`. Never empty and never before `now`.
    public func interval(at now: Date, calendar: Calendar = .current) -> DateInterval {
        switch self {
        case .now:
            let end = LiveTVGuideClock.windowStart(for: now).addingTimeInterval(LiveTVGuideClock.slot)
            return DateInterval(start: now, end: max(end, now.addingTimeInterval(60)))
        case let .hours(count):
            // Counted from the half hour the guide starts at, so it ends on a guide mark (9:15 → midnight for 3 hours).
            let end = LiveTVGuideClock.windowStart(for: now).addingTimeInterval(TimeInterval(min(24, max(1, count))) * 3_600)
            return DateInterval(start: now, end: max(end, now.addingTimeInterval(60)))
        case .tonight:
            let day = calendar.startOfDay(for: now)
            let evening = calendar.date(byAdding: .hour, value: 18, to: day) ?? now
            let midnight = calendar.date(byAdding: .day, value: 1, to: day) ?? now.addingTimeInterval(86_400)
            return DateInterval(start: max(now, evening), end: max(midnight, now.addingTimeInterval(60)))
        case .today:
            let day = calendar.startOfDay(for: now)
            let end = calendar.date(byAdding: .day, value: 1, to: day) ?? now.addingTimeInterval(86_400)
            return DateInterval(start: now, end: max(end, now.addingTimeInterval(60)))
        case .anyTime:
            return DateInterval(start: now, duration: Self.anyTimeDuration)
        }
    }
}

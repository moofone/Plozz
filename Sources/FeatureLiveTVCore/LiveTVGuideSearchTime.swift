import Foundation

/// A resolved time clause, before capping the search to the saved guide's coverage.
/// The caller must try title text before interpreting potentially ambiguous time words.
enum LiveTVGuideSearchTime: Equatable, Sendable {
    case instant(Date)
    case overlap(DateInterval)
    case future(after: Date, leadsWithNext: Bool)

    func includes(start: Date, end: Date) -> Bool {
        switch self {
        case .instant(let time): start <= time && time < end
        case .overlap(let range): start < range.end && end > range.start
        case .future(let time, _): start > time
        }
    }

    static func parse(_ clause: String, now: Date, calendar: Calendar) -> Self? {
        guard clause.utf8.count <= 256, now.timeIntervalSince1970.isFinite else { return nil }
        let text = clause.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "a.m.", with: "am")
            .replacingOccurrences(of: "p.m.", with: "pm")
            .trimmingCharacters(in: .init(charactersIn: " .?!"))
        switch text {
        case "now", "right now", "currently", "currently playing", "on now", "playing": return .instant(now)
        case "next": return .future(after: now, leadsWithNext: true)
        case "upcoming", "coming up", "later", "soon": return .future(after: now, leadsWithNext: false)
        default: break
        }

        if let match = text.wholeMatch(of: #/(in the next|in|for the next) (?:([a-z]+(?:[ -][a-z]+)?|[0-9]{1,4}) )?(minutes?|hours?)/#) {
            let unit = match.3
            let count = match.2.map { quantity(String($0).replacingOccurrences(of: "-", with: " ")) } ?? 1
            guard let count, count > 0, match.2 != nil || (match.1 != "in" && !unit.hasSuffix("s")) else { return nil }
            let offset = Double(count) * (unit.hasPrefix("hour") ? 3_600 : 60)
            let time = now.addingTimeInterval(offset)
            return match.1 == "in" ? .instant(time) : interval(now, time)
        }

        let clockPattern = #/(?:(.+) )?(at|after|before|between) (.+)/#
        if let match = text.wholeMatch(of: clockPattern) {
            let dayText = match.1.map(String.init)
            let timeText = String(match.3)
            let parts = timeText.components(separatedBy: " and ")
            let between = match.2 == "between"
            guard parts.count == (between ? 2 : 1) else { return nil }
            let upperClock = between ? Clock(parts[1]) : nil
            guard !between || upperClock != nil,
                  let lowerClock = Clock(parts[0], inheritingMeridiem: upperClock?.meridiem) else { return nil }
            if let dayText {
                guard let day = dayWindow(dayText, now: now, calendar: calendar, clipToNow: false) else { return nil }
                return clockConstraint(
                    String(match.2), lower: lowerClock, upper: upperClock, window: day,
                    explicitDay: true, calendar: calendar
                )
            }
            guard let time = lowerClock.next(onOrAfter: now, calendar: calendar),
                  let day = calendar.dateInterval(of: .day, for: time.date) else { return nil }
            return clockConstraint(
                String(match.2), lower: lowerClock, upper: upperClock,
                window: .init(start: max(now, day.start), end: day.end),
                explicitDay: false, calendar: calendar, resolvedLower: time
            )
        }

        guard let window = dayWindow(text, now: now, calendar: calendar) else { return nil }
        return interval(window.start, window.end)
    }

    private enum DayPart: String {
        case morning, afternoon, evening, night

        var hours: Range<Int> {
            switch self {
            case .morning: 6..<12
            case .afternoon: 12..<18
            case .evening, .night: 18..<24
            }
        }
    }

    private struct DayWindow {
        let start: Date
        let end: Date
        var part: DayPart? = nil
    }

    private static func dayWindow(_ phrase: String, now: Date, calendar: Calendar, clipToNow: Bool = true) -> DayWindow? {
        let today = calendar.startOfDay(for: now)
        var text = phrase.hasPrefix("on ") ? String(phrase.dropFirst(3)) : phrase
        var part: DayPart?
        var clipsToNow = false
        if text == "tonight" {
            text = "today"
            part = .night
        } else if let last = text.split(separator: " ").last, let dayPart = DayPart(rawValue: String(last)) {
            part = dayPart
            text = text == "this \(last)" ? "today" : String(text.dropLast(last.count + 1))
        }

        let start: Date
        switch text {
        case "today":
            start = today
            clipsToNow = clipToNow && (part == nil || part == .evening || part == .night)
        case "tomorrow", "yesterday":
            guard let date = calendar.date(byAdding: .day, value: text == "tomorrow" ? 1 : -1, to: today) else { return nil }
            start = date
        case "this week":
            guard part == nil, let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return nil }
            return .init(start: now, end: week.end)
        case "this weekend":
            guard part == nil, let weekend = calendar.dateIntervalOfWeekend(containing: now)
                    ?? calendar.nextWeekend(startingAfter: now) else { return nil }
            return .init(start: max(now, weekend.start), end: weekend.end)
        default:
            var english = calendar
            english.locale = Locale(identifier: "en_US_POSIX")
            let weekdays = english.weekdaySymbols.map { $0.lowercased() }
            if let weekday = weekdays.firstIndex(of: text) {
                let offset = (weekday + 1 - calendar.component(.weekday, from: today) + weekdays.count) % weekdays.count
                guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
                start = date
            } else {
                guard let date = namedDate(text, today: today, calendar: english) else { return nil }
                start = date
            }
        }
        if let part {
            let hours = part.hours
            guard let from = localTime(hours.lowerBound, minute: 0, on: start, calendar: calendar) else { return nil }
            let to: Date?
            if hours.upperBound == 24 {
                to = calendar.dateInterval(of: .day, for: start)?.end
            } else {
                to = localTime(hours.upperBound, minute: 0, on: start, calendar: calendar)
            }
            guard let to else { return nil }
            return .init(start: clipsToNow ? max(now, from) : from, end: to, part: part)
        }
        guard let end = calendar.dateInterval(of: .day, for: start)?.end else { return nil }
        return .init(start: clipsToNow ? max(now, start) : start, end: end)
    }

    private static func namedDate(_ phrase: String, today: Date, calendar: Calendar) -> Date? {
        let current = calendar.dateComponents([.year, .month], from: today)
        let year: Int?
        let month: Int?
        let day: Int?
        if let match = phrase.wholeMatch(of: #/the ([0-9]{1,2})(?:st|nd|rd|th)/#) {
            year = current.year
            month = current.month
            day = Int(match.1)
        } else if let match = phrase.wholeMatch(of: #/([a-z]+) ([0-9]{1,2})(?:st|nd|rd|th)?(?:,? ([0-9]{4}))?/#) {
            let name = String(match.1)
            let months = calendar.monthSymbols.map { $0.lowercased() }
            month = months.firstIndex(of: name).map { $0 + 1 }
            day = Int(match.2)
            year = match.3.flatMap { Int($0) } ?? current.year
        } else if let match = phrase.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})/#) {
            year = Int(match.1)
            month = Int(match.2)
            day = Int(match.3)
        } else {
            return nil
        }
        guard let year, (1...9_999).contains(year), let month, let day else { return nil }
        let parts = DateComponents(year: year, month: month, day: day)
        guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { return nil }
        return calendar.startOfDay(for: date)
    }

    private struct Clock {
        enum Meridiem: String { case am, pm }

        let hour: Int
        let minute: Int
        let meridiem: Meridiem?
        let isAmbiguous: Bool

        init?(_ text: String, inheritingMeridiem: Meridiem? = nil) {
            if text == "noon" || text == "midnight" {
                hour = text == "noon" ? 12 : 0
                minute = 0
                meridiem = nil
                isAmbiguous = false
                return
            }
            guard let match = text.wholeMatch(of: #/([0-9]{1,2})(?::([0-9]{2}))? *(am|pm)?/#),
                  let hour = Int(match.1), hour < 24 else { return nil }
            let minute = match.2.flatMap { Int($0) } ?? 0
            let explicitMeridiem = match.3.flatMap { Meridiem(rawValue: String($0)) }
            let isTwelveHour = (1...12).contains(hour) && !match.1.hasPrefix("0")
            guard minute < 60, explicitMeridiem == nil || (1...12).contains(hour) else { return nil }
            self.hour = hour
            self.minute = minute
            self.meridiem = explicitMeridiem ?? (isTwelveHour ? inheritingMeridiem : nil)
            self.isAmbiguous = isTwelveHour && self.meridiem == nil
        }

        func onDay(_ date: Date, assuming assumption: Meridiem, calendar: Calendar) -> Date? {
            let meridiem = self.meridiem ?? (isAmbiguous ? assumption : nil)
            let hour = meridiem.map { hour % 12 + ($0 == .pm ? 12 : 0) } ?? hour
            return localTime(hour, minute: minute, on: date, calendar: calendar)
        }

        func next(onOrAfter now: Date, calendar: Calendar) -> (date: Date, assumption: Meridiem)? {
            for offset in 0...1 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { continue }
                for assumption: Meridiem in isAmbiguous ? [.am, .pm] : [.am] {
                    if let time = onDay(day, assuming: assumption, calendar: calendar), time >= now {
                        return (time, meridiem ?? assumption)
                    }
                }
            }
            return nil
        }
    }

    private static func clockConstraint(
        _ operation: String, lower: Clock, upper: Clock?, window: DayWindow, explicitDay: Bool,
        calendar: Calendar, resolvedLower: (date: Date, assumption: Clock.Meridiem)? = nil
    ) -> Self? {
        let assumption = resolvedLower?.assumption ?? (window.part == .morning ? .am : .pm)
        guard let time = resolvedLower?.date ?? lower.onDay(window.start, assuming: assumption, calendar: calendar) else { return nil }
        switch operation {
        case "at": return time >= window.start && time < window.end ? .instant(time) : nil
        case "after": return interval(max(window.start, time), window.end)
        case "before": return interval(window.start, min(window.end, time))
        case "between":
            guard let upper else { return nil }
            var end = upper.onDay(time, assuming: lower.meridiem ?? assumption, calendar: calendar)
            if !explicitDay, upper.isAmbiguous, let candidate = end, candidate <= time {
                end = upper.next(onOrAfter: time.addingTimeInterval(1), calendar: calendar)?.date
            }
            guard let end, time < end else { return nil }
            return interval(max(window.start, time), min(window.end, end))
        default: return nil
        }
    }

    private static func localTime(_ hour: Int, minute: Int, on date: Date, calendar: Calendar) -> Date? {
        let day = calendar.startOfDay(for: date)
        guard let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                                       matchingPolicy: .strict, repeatedTimePolicy: .first),
              calendar.isDate(time, inSameDayAs: day) else { return nil }
        return time
    }

    private static func interval(_ start: Date, _ end: Date) -> Self? {
        guard start < end else { return nil }
        return .overlap(DateInterval(start: start, end: end))
    }

    private static func quantity(_ word: String) -> Int? {
        if let value = Int(word) { return value }
        if word == "a" || word == "an" { return 1 }
        let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                     "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        if let value = small.firstIndex(of: word) { return value }
        let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        let parts = word.split(separator: " ")
        guard let first = parts.first, let tensIndex = tens.firstIndex(of: String(first)), parts.count <= 2 else { return nil }
        let base = (tensIndex + 2) * 10
        guard parts.count == 2 else { return base }
        guard let ones = small.firstIndex(where: { $0 == parts[1] }), (1...9).contains(ones) else { return nil }
        return base + ones
    }
}

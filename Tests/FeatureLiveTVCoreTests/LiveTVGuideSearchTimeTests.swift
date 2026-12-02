import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVGuideSearchTimeTests: XCTestCase {
    private func calendar(in zone: String = "UTC") throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(
        _ calendar: Calendar, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0
    ) throws -> Date {
        try XCTUnwrap(calendar.date(from: .init(year: 2026, month: month, day: day, hour: hour, minute: minute)))
    }

    func testRelativeClausesUseTheSuppliedClock() throws {
        let calendar = try calendar()
        let now = try date(calendar, 11, 19, 14, 30)
        let cases: [(String, LiveTVGuideSearchTime)] = [
            ("now", .instant(now)), ("right now", .instant(now)), ("currently", .instant(now)),
            ("on now", .instant(now)), ("playing", .instant(now)), ("currently playing", .instant(now)),
            ("next", .future(after: now, leadsWithNext: true)),
            ("upcoming", .future(after: now, leadsWithNext: false)),
            ("coming up", .future(after: now, leadsWithNext: false)),
            ("later", .future(after: now, leadsWithNext: false)),
            ("soon", .future(after: now, leadsWithNext: false)),
            ("in an hour", .instant(try date(calendar, 11, 19, 15, 30))),
            ("in 30 minutes", .instant(try date(calendar, 11, 19, 15))),
            ("in thirty five minutes", .instant(try date(calendar, 11, 19, 15, 5))),
            ("in the next two hours", .overlap(.init(start: now, end: try date(calendar, 11, 19, 16, 30)))),
            ("for the next hour", .overlap(.init(start: now, end: try date(calendar, 11, 19, 15, 30))))
        ]
        for (text, expected) in cases {
            XCTAssertEqual(LiveTVGuideSearchTime.parse(text, now: now, calendar: calendar), expected, text)
        }
    }

    func testNamedDaysAndPartsUseCalendarBoundaries() throws {
        let calendar = try calendar()
        let now = try date(calendar, 11, 19, 14, 30) // Thursday
        let cases: [(String, Date, Date)] = [
            ("today", now, try date(calendar, 11, 20)),
            ("tonight", try date(calendar, 11, 19, 18), try date(calendar, 11, 20)),
            ("this evening", try date(calendar, 11, 19, 18), try date(calendar, 11, 20)),
            ("this morning", try date(calendar, 11, 19, 6), try date(calendar, 11, 19, 12)),
            ("this afternoon", try date(calendar, 11, 19, 12), try date(calendar, 11, 19, 18)),
            ("tomorrow", try date(calendar, 11, 20), try date(calendar, 11, 21)),
            ("tomorrow night", try date(calendar, 11, 20, 18), try date(calendar, 11, 21)),
            ("tomorrow morning", try date(calendar, 11, 20, 6), try date(calendar, 11, 20, 12)),
            ("Thursday", try date(calendar, 11, 19), try date(calendar, 11, 20)),
            ("Saturday", try date(calendar, 11, 21), try date(calendar, 11, 22)),
            ("on Saturday", try date(calendar, 11, 21), try date(calendar, 11, 22)),
            ("Saturday night", try date(calendar, 11, 21, 18), try date(calendar, 11, 22)),
            ("this weekend", try date(calendar, 11, 21), try date(calendar, 11, 23)),
            ("this week", now, try date(calendar, 11, 23)),
            ("November 22", try date(calendar, 11, 22), try date(calendar, 11, 23)),
            ("the 22nd", try date(calendar, 11, 22), try date(calendar, 11, 23)),
            ("November 16, 2026", try date(calendar, 11, 16), try date(calendar, 11, 17)),
            ("2026-11-22", try date(calendar, 11, 22), try date(calendar, 11, 23))
        ]
        for (text, start, end) in cases {
            XCTAssertEqual(LiveTVGuideSearchTime.parse(text, now: now, calendar: calendar),
                           .overlap(.init(start: start, end: end)), text)
        }
        let weekend = try date(calendar, 11, 21, 20)
        XCTAssertEqual(LiveTVGuideSearchTime.parse("this weekend", now: weekend, calendar: calendar),
                       .overlap(.init(start: weekend, end: try date(calendar, 11, 23))))
        XCTAssertEqual(LiveTVGuideSearchTime.parse("tonight", now: weekend, calendar: calendar),
                       .overlap(.init(start: weekend, end: try date(calendar, 11, 22))))
    }

    func testClockClausesCombineWithDaysAndDayParts() throws {
        let calendar = try calendar()
        let now = try date(calendar, 11, 19, 14, 30)
        let cases: [(String, LiveTVGuideSearchTime)] = [
            ("at 8 pm", .instant(try date(calendar, 11, 19, 20))),
            ("at 8:30", .instant(try date(calendar, 11, 19, 20, 30))),
            ("at 20:00", .instant(try date(calendar, 11, 19, 20))),
            ("at 1", .instant(try date(calendar, 11, 20, 1))),
            ("at 08:00", .instant(try date(calendar, 11, 20, 8))),
            ("tomorrow at 8 p.m.", .instant(try date(calendar, 11, 20, 20))),
            ("tomorrow morning at 8", .instant(try date(calendar, 11, 20, 8))),
            ("today at 8 am", .instant(try date(calendar, 11, 19, 8))),
            ("after 9", .overlap(.init(start: try date(calendar, 11, 19, 21), end: try date(calendar, 11, 20)))),
            ("before noon", .overlap(.init(start: try date(calendar, 11, 20), end: try date(calendar, 11, 20, 12)))),
            ("between 8 and 10", .overlap(.init(start: try date(calendar, 11, 19, 20), end: try date(calendar, 11, 19, 22)))),
            ("Saturday night after 9", .overlap(.init(start: try date(calendar, 11, 21, 21), end: try date(calendar, 11, 22)))),
            ("Saturday between 8 and 10 am", .overlap(.init(start: try date(calendar, 11, 21, 8), end: try date(calendar, 11, 21, 10))))
        ]
        for (text, expected) in cases {
            XCTAssertEqual(LiveTVGuideSearchTime.parse(text, now: now, calendar: calendar), expected, text)
        }
    }

    func testCalendarDayCrossesTheClockChangeWithoutAdding24Hours() throws {
        let calendar = try calendar(in: "America/Toronto")
        let now = try date(calendar, 3, 7, 12)
        let start = try date(calendar, 3, 8)
        let end = try date(calendar, 3, 9)
        XCTAssertEqual(LiveTVGuideSearchTime.parse("tomorrow", now: now, calendar: calendar),
                       .overlap(.init(start: start, end: end)))
        XCTAssertEqual(end.timeIntervalSince(start), 23 * 3_600)
        XCTAssertNil(LiveTVGuideSearchTime.parse("tomorrow at 2:30 am", now: now, calendar: calendar))
    }

    func testExactBoundariesDifferForInstantOverlapAndFutureStarts() {
        let now = Date(timeIntervalSince1970: 1_789_000_000)
        let before = now.addingTimeInterval(-10)
        let after = now.addingTimeInterval(10)
        let instant = LiveTVGuideSearchTime.instant(now)
        let window = LiveTVGuideSearchTime.overlap(.init(start: now, end: after))
        let future = LiveTVGuideSearchTime.future(after: now, leadsWithNext: true)
        XCTAssertTrue(instant.includes(start: now, end: after))
        XCTAssertFalse(instant.includes(start: before, end: now))
        XCTAssertTrue(window.includes(start: before, end: after))
        XCTAssertFalse(window.includes(start: before, end: now))
        XCTAssertFalse(window.includes(start: after, end: after.addingTimeInterval(10)))
        XCTAssertFalse(future.includes(start: now, end: after))
        XCTAssertTrue(future.includes(start: after, end: after.addingTimeInterval(10)))
    }

    func testInvalidTimesAndUnconsumedTitleTextDoNotResolve() throws {
        let calendar = try calendar()
        let now = try date(calendar, 11, 19, 14, 30)
        for text in ["The Tonight Show", "Sunday Night Football", "60 Minutes", "at 25:00", "at 8:62",
                     "February 30", "between 9", "Saturday between 10 pm and 8 pm", "in zero minutes", ""] {
            XCTAssertNil(LiveTVGuideSearchTime.parse(text, now: now, calendar: calendar), text)
        }
    }
}

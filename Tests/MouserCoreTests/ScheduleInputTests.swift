import XCTest
@testable import MouserCore

final class ScheduleInputTests: XCTestCase {
    func testLocalTimeParsesValidHHMM() throws {
        let values = [
            "00:00": (0, 0),
            "09:05": (9, 5),
            "23:59": (23, 59)
        ]

        for (text, expected) in values {
            let time = try LocalTime.parse(text)
            XCTAssertEqual(time.hour, expected.0)
            XCTAssertEqual(time.minute, expected.1)
        }
    }

    func testLocalTimeRejectsMalformedOutOfRangeAndTrailingInput() {
        let invalidValues = [
            "", "0:00", "00:0", "0000", "00;00", "aa:bb", "24:00", "00:60", "-1:00",
            "00:00x", "00:00 ", "00:00\n", "００:００"
        ]

        for value in invalidValues {
            XCTAssertThrowsError(try LocalTime.parse(value), "Accepted invalid time: \(value)")
        }
    }

    func testWeekendFridaySaturdayAndSundayMondayBoundaries() throws {
        let settings = try testSettings(weekends: true)
        let evaluator = SlackPauseEvaluator()
        let calendar = testCalendar()
        let cases = [
            ("2026-12-18T23:59:00Z", false),
            ("2026-12-19T00:00:00Z", true),
            ("2026-12-20T23:59:00Z", true),
            ("2026-12-21T00:00:00Z", false)
        ]

        for (date, isWeekend) in cases {
            let reasons = evaluator.pauseReasons(
                at: testDate(date),
                calendar: calendar,
                settings: settings
            )
            XCTAssertEqual(reasons.contains(.slackWeekend), isWeekend, date)
        }
    }

    func testDailyAndWeekendReasonsUseORAndRetainBothCauses() throws {
        let pause = try testPause("22:00", "02:00")
        let dailyOnly = try testSettings(dailyPause: pause)
        let weekendOnly = try testSettings(weekends: true)
        let both = try testSettings(dailyPause: pause, weekends: true)
        let evaluator = SlackPauseEvaluator()
        let calendar = testCalendar()

        let weekdayReasons = evaluator.pauseReasons(
            at: testDate("2026-12-18T23:00:00Z"),
            calendar: calendar,
            settings: dailyOnly
        )
        let weekendReasons = evaluator.pauseReasons(
            at: testDate("2026-12-19T12:00:00Z"),
            calendar: calendar,
            settings: weekendOnly
        )
        let bothReasons = evaluator.pauseReasons(
            at: testDate("2026-12-19T23:00:00Z"),
            calendar: calendar,
            settings: both
        )

        XCTAssertEqual(weekdayReasons, [.dailySlackInterval])
        XCTAssertEqual(weekendReasons, [.slackWeekend])
        XCTAssertEqual(bothReasons, [.dailySlackInterval, .slackWeekend])
    }
}

import XCTest
@testable import MouserCore

final class ScheduleTests: XCTestCase {
    func testLocalTimeRejectsInvalidComponents() {
        XCTAssertThrowsError(try LocalTime(hour: 24, minute: 0)) { error in
            XCTAssertEqual(error as? ScheduleValidationError, .invalidHour)
        }
        XCTAssertThrowsError(try LocalTime(hour: 12, minute: 60)) { error in
            XCTAssertEqual(error as? ScheduleValidationError, .invalidMinute)
        }
    }

    func testDailyIntervalRejectsIdenticalEndpoints() throws {
        let time = try LocalTime(hour: 18, minute: 0)
        let parsedTime = try LocalTime.parse("18:00")

        XCTAssertThrowsError(try DailyPauseInterval(start: parsedTime, end: parsedTime)) { error in
            XCTAssertEqual(error as? ScheduleValidationError, .identicalEndpoints)
        }

        XCTAssertThrowsError(try DailyPauseInterval(start: time, end: time)) { error in
            XCTAssertEqual(error as? ScheduleValidationError, .identicalEndpoints)
        }
    }

    func testDailyIntervalIncludesStartAndExcludesEnd() throws {
        let interval = try DailyPauseInterval(
            start: LocalTime.parse("18:00"),
            end: LocalTime.parse("20:00")
        )

        XCTAssertTrue(interval.contains(try LocalTime.parse("18:00")))
        XCTAssertTrue(interval.contains(try LocalTime.parse("19:59")))
        XCTAssertFalse(interval.contains(try LocalTime.parse("20:00")))
    }

    func testDailyIntervalWrapsAcrossMidnight() throws {
        let interval = try DailyPauseInterval(
            start: LocalTime.parse("22:00"),
            end: LocalTime.parse("02:00")
        )

        XCTAssertTrue(interval.contains(try LocalTime.parse("23:00")))
        XCTAssertTrue(interval.contains(try LocalTime.parse("00:00")))
        XCTAssertTrue(interval.contains(try LocalTime.parse("01:59")))
        XCTAssertFalse(interval.contains(try LocalTime.parse("02:00")))
        XCTAssertFalse(interval.contains(try LocalTime.parse("12:00")))
    }
}

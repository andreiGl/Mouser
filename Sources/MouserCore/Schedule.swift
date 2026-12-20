import Foundation

public enum ScheduleValidationError: Error, Equatable {
    case invalidFormat
    case invalidHour
    case invalidMinute
    case identicalEndpoints
}

public struct LocalTime: Equatable, Sendable {
    public let hour: Int
    public let minute: Int

    public init(hour: Int, minute: Int) throws {
        guard (0..<24).contains(hour) else {
            throw ScheduleValidationError.invalidHour
        }
        guard (0..<60).contains(minute) else {
            throw ScheduleValidationError.invalidMinute
        }
        self.hour = hour
        self.minute = minute
    }

    public static func parse(_ value: String) throws -> LocalTime {
        let bytes = Array(value.utf8)
        guard bytes.count == 5, bytes[2] == UInt8(ascii: ":") else {
            throw ScheduleValidationError.invalidFormat
        }
        guard let hourTens = digit(bytes[0]),
              let hourOnes = digit(bytes[1]),
              let minuteTens = digit(bytes[3]),
              let minuteOnes = digit(bytes[4]) else {
            throw ScheduleValidationError.invalidFormat
        }
        return try LocalTime(
            hour: hourTens * 10 + hourOnes,
            minute: minuteTens * 10 + minuteOnes
        )
    }

    private static func digit(_ byte: UInt8) -> Int? {
        guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else {
            return nil
        }
        return Int(byte - UInt8(ascii: "0"))
    }

    fileprivate var minutesSinceMidnight: Int {
        hour * 60 + minute
    }
}

public struct DailyPauseInterval: Equatable, Sendable {
    public let start: LocalTime
    public let end: LocalTime

    public init(start: LocalTime, end: LocalTime) throws {
        guard start != end else {
            throw ScheduleValidationError.identicalEndpoints
        }
        self.start = start
        self.end = end
    }

    /// Start is inclusive and end is exclusive, including across midnight.
    public func contains(_ time: LocalTime) -> Bool {
        let value = time.minutesSinceMidnight
        let startValue = start.minutesSinceMidnight
        let endValue = end.minutesSinceMidnight
        if startValue < endValue {
            return value >= startValue && value < endValue
        }
        return value >= startValue || value < endValue
    }
}

public protocol SlackPauseEvaluating {
    func pauseReasons(
        at date: Date,
        calendar: Calendar,
        settings: MouserSettings
    ) -> Set<ActivityPauseReason>
}

public struct SlackPauseEvaluator: SlackPauseEvaluating {
    public init() {}

    public func pauseReasons(
        at date: Date,
        calendar: Calendar,
        settings: MouserSettings
    ) -> Set<ActivityPauseReason> {
        let components = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        var reasons: Set<ActivityPauseReason> = []
        if settings.slackOffWeekends,
           let weekday = components.weekday,
           weekday == 1 || weekday == 7 {
            reasons.insert(.slackWeekend)
        }
        if let interval = settings.dailySlackPause,
           let hour = components.hour,
           let minute = components.minute,
           let time = try? LocalTime(hour: hour, minute: minute),
           interval.contains(time) {
            reasons.insert(.dailySlackInterval)
        }
        return reasons
    }
}

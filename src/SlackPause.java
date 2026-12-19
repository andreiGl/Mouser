import java.time.DayOfWeek;
import java.time.LocalDate;
import java.time.LocalTime;

final class SlackPause {
    private final LocalTime start;
    private final LocalTime end;

    SlackPause(LocalTime start, LocalTime end) {
        if (start.equals(end)) {
            throw new IllegalArgumentException("Slack pause start and end times must differ.");
        }
        this.start = start;
        this.end = end;
    }

    static boolean isWeekend(LocalDate date) {
        DayOfWeek dayOfWeek = date.getDayOfWeek();
        return dayOfWeek == DayOfWeek.SATURDAY || dayOfWeek == DayOfWeek.SUNDAY;
    }

    boolean isPaused(LocalTime now) {
        if (start.isBefore(end)) {
            return !now.isBefore(start) && now.isBefore(end);
        }
        return !now.isBefore(start) || now.isBefore(end);
    }

    String describe() {
        return start + " to " + end;
    }
}

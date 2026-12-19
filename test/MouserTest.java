import java.awt.Point;
import java.awt.Rectangle;
import java.io.IOException;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.format.DateTimeParseException;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

public class MouserTest {
    private static int assertions = 0;

    public static void main(String[] args) throws Exception {
        testStopTimeParsing();
        testStopTimeComparison();
        testDelayCalculation();
        testPointerRetryStopsAtDeadline();
        testCornerExclusion();
        testSafeMoveDestination();
        testNativeHelper();
        testSlackPauseScheduling();
        testWeekendPause();
        System.out.println("MouserTest: " + assertions + " assertions passed");
    }

    private static void testStopTimeParsing() {
        assertEquals(LocalTime.of(14, 28), Mouser.getStopTime("14:28"), "Valid stop time");
        assertDateTimeParseFailure("not-a-time");
        assertDateTimeParseFailure("25:00");
    }

    private static void testStopTimeComparison() {
        LocalTime stopTime = LocalTime.of(18, 0);
        assertTrue(Mouser.isStopTimeNow(stopTime, LocalTime.of(18, 0, 1)), "Time after deadline");
        assertFalse(Mouser.isStopTimeNow(stopTime, LocalTime.of(17, 59, 59)), "Time before deadline");
        assertFalse(Mouser.isStopTimeNow(stopTime, stopTime), "Time equal to deadline");
    }

    private static void testDelayCalculation() {
        LocalTime stopTime = LocalTime.of(18, 0);
        assertEquals(60_000L, Mouser.delayBeforeStop(null, LocalTime.NOON, 60_000), "Delay without stop time");
        assertEquals(60_000L, Mouser.delayBeforeStop(stopTime, LocalTime.of(17, 58), 60_000), "Full activity delay");
        assertEquals(1_250L, Mouser.delayBeforeStop(stopTime, LocalTime.of(17, 59, 58, 750_000_000), 60_000),
                "Delay capped at stop time");
        assertEquals(2_000L, Mouser.delayBeforeStop(stopTime, LocalTime.of(17, 59, 55), 2_000), "Full ping delay");
        assertEquals(0L, Mouser.delayBeforeStop(stopTime, LocalTime.of(18, 1), 60_000), "Delay after stop time");
        assertEquals(0L, Mouser.delayBeforeStop(stopTime, stopTime, 60_000), "Delay at stop time");
    }

    private static void testPointerRetryStopsAtDeadline() throws Exception {
        LocalTime stopTime = LocalTime.of(18, 0);
        AtomicReference<LocalTime> currentTime = new AtomicReference<>(LocalTime.of(17, 59, 59));
        AtomicInteger retryCount = new AtomicInteger();
        Point result = Mouser.getPointerLocation(stopTime, currentTime::get, () -> null, () -> {
            retryCount.incrementAndGet();
            currentTime.set(stopTime.plusNanos(1));
            return null;
        });
        assertNull(result, "Pointer retry stops at deadline");
        assertEquals(1, retryCount.get(), "Pointer retry count");
    }

    private static void testCornerExclusion() {
        Rectangle[] screens = {
                new Rectangle(0, 0, 1920, 1080),
                new Rectangle(-1280, 0, 1280, 1024)
        };
        assertFalse(Mouser.isSafeMousePosition(new Point(0, 0), screens), "Top-left corner");
        assertFalse(Mouser.isSafeMousePosition(new Point(1919, 0), screens), "Top-right corner");
        assertFalse(Mouser.isSafeMousePosition(new Point(0, 1079), screens), "Bottom-left corner");
        assertFalse(Mouser.isSafeMousePosition(new Point(1919, 1079), screens), "Bottom-right corner");
        assertFalse(Mouser.isSafeMousePosition(new Point(10, 10), screens), "Corner exclusion boundary");
        assertTrue(Mouser.isSafeMousePosition(new Point(11, 11), screens), "Outside corner exclusion zone");
        assertTrue(Mouser.isSafeMousePosition(new Point(500, 0), screens), "Ordinary screen edge");
        assertTrue(Mouser.isSafeMousePosition(new Point(11, 10), screens), "One nearby axis is insufficient");
        assertTrue(Mouser.isSafeMousePosition(new Point(-640, 500), screens), "Negative-coordinate display");
        assertFalse(Mouser.isSafeMousePosition(new Point(-1280, 0), screens), "Negative-display top-left corner");
        assertFalse(Mouser.isSafeMousePosition(new Point(-1, 1023), screens), "Negative-display bottom-right corner");
        assertFalse(Mouser.isSafeMousePosition(new Point(-1281, 500), screens), "Position outside all displays");
    }

    private static void testSafeMoveDestination() {
        Rectangle[] screens = {new Rectangle(0, 0, 1920, 1080)};
        assertEquals(new Point(501, 500), Mouser.getSafeMoveDestination(new Point(500, 500), 1, screens),
                "Preferred safe move");
        assertEquals(new Point(12, 0), Mouser.getSafeMoveDestination(new Point(11, 0), -1, screens),
                "Alternate safe move avoids corner");
        assertNull(Mouser.getSafeMoveDestination(new Point(0, 0), 1, screens), "Both moves blocked at corner");
    }

    private static void testNativeHelper() throws Exception {
        assertTrue(NativeActivity.checkAccess(), "Read-only permission fixture");
        assertFalse(NativeActivity.isLocked(), "Unlocked-screen fixture");
        assertTrue(NativeActivity.idleSeconds() >= 0, "Read a nonnegative idle time from macOS");
        assertEquals(6.5, NativeActivity.parseIdleSeconds("6.5"), "Idle seconds parsing");
        assertInvalidNativeIdle("not-a-number");
        assertInvalidNativeIdle("-1");
    }

    private static void assertInvalidNativeIdle(String value) {
        assertions++;
        try {
            NativeActivity.parseIdleSeconds(value);
            throw new AssertionError("Expected IOException for idle time " + value);
        } catch (IOException expected) {
            // Expected input rejection.
        }
    }

    private static void testSlackPauseScheduling() {
        SlackPause overnight = new SlackPause(LocalTime.of(18, 0), LocalTime.of(8, 0));
        assertTrue(overnight.isPaused(LocalTime.of(18, 0)), "Pause starts at 18:00");
        assertTrue(overnight.isPaused(LocalTime.of(23, 59)), "Pause before midnight");
        assertTrue(overnight.isPaused(LocalTime.MIDNIGHT), "Pause at midnight");
        assertTrue(overnight.isPaused(LocalTime.of(7, 59)), "Pause before morning end");
        assertFalse(overnight.isPaused(LocalTime.of(8, 0)), "Pause ends at 08:00");
        assertFalse(overnight.isPaused(LocalTime.NOON), "No pause at noon");
        assertFalse(overnight.isPaused(LocalTime.of(17, 59)), "No pause before evening start");
        assertEquals("18:00 to 08:00", overnight.describe(), "Pause description");

        SlackPause daytime = new SlackPause(LocalTime.of(8, 0), LocalTime.of(18, 0));
        assertTrue(daytime.isPaused(LocalTime.of(8, 0)), "Daytime start is inclusive");
        assertTrue(daytime.isPaused(LocalTime.NOON), "Daytime pause at noon");
        assertTrue(daytime.isPaused(LocalTime.of(17, 59)), "Daytime pause before end");
        assertFalse(daytime.isPaused(LocalTime.of(18, 0)), "Daytime end is exclusive");
        assertFalse(daytime.isPaused(LocalTime.MIDNIGHT), "No daytime pause at midnight");
        assertEqualTimesRejected();
    }

    private static void assertEqualTimesRejected() {
        assertions++;
        try {
            new SlackPause(LocalTime.NOON, LocalTime.NOON);
            throw new AssertionError("Expected identical pause times to be rejected");
        } catch (IllegalArgumentException expected) {
            // Expected input rejection.
        }
    }

    private static void testWeekendPause() {
        LocalDateTime friday = LocalDateTime.of(2026, 12, 18, 12, 0);
        LocalDateTime saturday = LocalDateTime.of(2026, 12, 19, 12, 0);
        LocalDateTime sunday = LocalDateTime.of(2026, 12, 20, 12, 0);
        LocalDateTime monday = LocalDateTime.of(2026, 12, 21, 12, 0);
        assertTrue(SlackPause.isWeekend(saturday.toLocalDate()), "Saturday is a weekend");
        assertTrue(SlackPause.isWeekend(sunday.toLocalDate()), "Sunday is a weekend");
        assertFalse(SlackPause.isWeekend(friday.toLocalDate()), "Friday is not a weekend");
        assertFalse(SlackPause.isWeekend(monday.toLocalDate()), "Monday is not a weekend");

        assertTrue(Mouser.isSlackPaused(null, true, saturday), "Weekend-only pause");
        assertFalse(Mouser.isSlackPaused(null, false, saturday), "Weekend pause is optional");

        SlackPause overnight = new SlackPause(LocalTime.of(18, 0), LocalTime.of(8, 0));
        assertTrue(Mouser.isSlackPaused(overnight, true, monday.withHour(3)), "Time window wins on weekday");
        assertFalse(Mouser.isSlackPaused(overnight, true, monday), "Neither condition pauses on Monday noon");
        assertEquals("weekend", Mouser.slackPauseReason(overnight, true, saturday), "Weekend takes precedence in logs");
    }

    private static void assertDateTimeParseFailure(String value) {
        assertions++;
        try {
            Mouser.getStopTime(value);
            throw new AssertionError("Expected DateTimeParseException for " + value);
        } catch (DateTimeParseException expected) {
            // Expected input rejection.
        }
    }

    private static void assertNull(Object actual, String message) {
        assertions++;
        if (actual != null) {
            throw new AssertionError(message + ": expected null, got " + actual);
        }
    }

    private static void assertTrue(boolean actual, String message) {
        assertions++;
        if (!actual) {
            throw new AssertionError(message + ": expected true");
        }
    }

    private static void assertFalse(boolean actual, String message) {
        assertions++;
        if (actual) {
            throw new AssertionError(message + ": expected false");
        }
    }

    private static void assertEquals(long expected, long actual, String message) {
        assertions++;
        if (expected != actual) {
            throw new AssertionError(message + ": expected " + expected + ", got " + actual);
        }
    }

    private static void assertEquals(double expected, double actual, String message) {
        assertions++;
        if (Double.compare(expected, actual) != 0) {
            throw new AssertionError(message + ": expected " + expected + ", got " + actual);
        }
    }

    private static void assertEquals(Object expected, Object actual, String message) {
        assertions++;
        if (!expected.equals(actual)) {
            throw new AssertionError(message + ": expected " + expected + ", got " + actual);
        }
    }
}

import java.awt.Point;
import java.awt.Rectangle;
import java.io.IOException;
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

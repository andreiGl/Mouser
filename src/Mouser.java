import java.awt.*;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.format.DateTimeParseException;
import java.time.temporal.ChronoUnit;
import java.util.concurrent.Callable;
import java.util.concurrent.TimeUnit;
import java.util.function.Supplier;

public class Mouser {
    private static final long ACTIVITY_DELAY_MILLIS = 60_000;
    private static final long NATIVE_ACTIVITY_INTERVAL_NANOS = TimeUnit.SECONDS.toNanos(30);
    private static final long NATIVE_CHECK_DELAY_MILLIS = 10_000;
    private static final long POINTER_RETRY_DELAY_MILLIS = 2_000;
    private static final long PING_WAIT_LIMIT_MILLIS = 5_000;
    private static final int CORNER_EXCLUSION_PIXELS = 10;

    static LocalTime getStopTime(String stop) {
        System.out.println("Setting stopTime to " + stop);
        LocalTime stopTime = LocalTime.parse(stop);
        System.out.println("StopTime: " + stopTime.toString());
        return stopTime;
    }

    public static void process(String stop, String vpnHost) throws Exception {
        process(stop, vpnHost, false, null, null, false);
    }

    static void process(String stop, String vpnHost, boolean nativeActivity, Integer idleSeconds) throws Exception {
        process(stop, vpnHost, nativeActivity, idleSeconds, null, false);
    }

    static void process(String stop, String vpnHost, boolean nativeActivity, Integer idleSeconds, SlackPause slackPause) throws Exception {
        process(stop, vpnHost, nativeActivity, idleSeconds, slackPause, false);
    }

    static void process(String stop, String vpnHost, boolean nativeActivity, Integer idleSeconds,
                        SlackPause slackPause, boolean slackOffWeekends) throws Exception {
        LocalTime stopTime = stop != null ? getStopTime(stop) : null;
        String os = System.getProperty("os.name").toLowerCase();
        boolean isMac = os.contains("mac");
        if (nativeActivity && !isMac) {
            throw new IllegalArgumentException("Native activity is supported only on macOS.");
        }
        if (!nativeActivity && idleSeconds != null) {
            throw new IllegalArgumentException("The --idle-seconds option requires --native-activity.");
        }
        if (nativeActivity) {
            NativeActivity.ensureAvailable();
        }
        Process caffeinateProcess = null;
        Thread caffeinateShutdownHook = null;
        try {
            if (isMac) {
                Process process = new ProcessBuilder("caffeinate", "-dims").start();
                // SIGTERM can bypass normal cleanup, so the child needs a shutdown hook.
                Thread shutdownHook = new Thread(() -> stopProcess(process));
                try {
                    Runtime.getRuntime().addShutdownHook(shutdownHook);
                } catch (RuntimeException | Error ex) {
                    stopProcess(process);
                    throw ex;
                }
                caffeinateProcess = process;
                caffeinateShutdownHook = shutdownHook;
                System.out.println("Started caffeinate process to prevent sleep.");
            }
            if (vpnHost != null && !isMac) {
                System.out.println("VPN ping is supported only on macOS.");
            }
            Robot r = nativeActivity ? null : new Robot();
            int direction = 1;
            long nextPingNanos = System.nanoTime();
            long nextNativeActivityNanos = System.nanoTime();
            boolean nativePauseLogged = false;
            boolean slackPauseLogged = false;
            while (!shouldStop(stopTime)) {
                LocalDateTime now = LocalDateTime.now();
                boolean slackPaused = isSlackPaused(slackPause, slackOffWeekends, now);
                if (slackPaused && !slackPauseLogged) {
                    System.out.println("Slack activity paused for " + slackPauseReason(slackPause, slackOffWeekends, now) + ".");
                    slackPauseLogged = true;
                } else if (!slackPaused && slackPauseLogged) {
                    System.out.println("Slack activity resumed after the scheduled pause.");
                    slackPauseLogged = false;
                }
                if (isMac && vpnHost != null && System.nanoTime() >= nextPingNanos) {
                    long pingWait = delayBeforeStop(stopTime, LocalTime.now(), PING_WAIT_LIMIT_MILLIS);
                    pingVpnHost(vpnHost, pingWait);
                    nextPingNanos = System.nanoTime() + TimeUnit.SECONDS.toNanos(60);
                }
                if (shouldStop(stopTime)) {
                    break;
                }
                long cycleDelayMillis;
                if (nativeActivity) {
                    cycleDelayMillis = NATIVE_CHECK_DELAY_MILLIS;
                    if (!slackPaused && System.nanoTime() >= nextNativeActivityNanos) {
                        nextNativeActivityNanos = System.nanoTime() + NATIVE_ACTIVITY_INTERVAL_NANOS;
                        try {
                            if (NativeActivity.isLocked()) {
                                if (!nativePauseLogged) {
                                    System.out.println("Native activity paused while the screen is locked.");
                                }
                                nativePauseLogged = true;
                                nextNativeActivityNanos = System.nanoTime()
                                        + TimeUnit.MILLISECONDS.toNanos(NATIVE_CHECK_DELAY_MILLIS);
                            } else {
                                nativePauseLogged = false;
                                if (idleSeconds == null || NativeActivity.idleSeconds() >= idleSeconds) {
                                    NativeActivity.zen();
                                    System.out.println("Sent native zero-delta activity.");
                                }
                            }
                        } catch (java.io.IOException | NumberFormatException ex) {
                            System.out.println("Native activity error: " + ex.getMessage());
                        }
                    }
                    if (!slackPaused) {
                        long nativeDelayMillis = Math.max(0,
                                TimeUnit.NANOSECONDS.toMillis(nextNativeActivityNanos - System.nanoTime()));
                        cycleDelayMillis = Math.min(cycleDelayMillis, nativeDelayMillis);
                    }
                } else {
                    if (!slackPaused) {
                        Point p = getPointerLocation(stopTime);
                        if (p == null) {
                            break;
                        }
                        moveMouseSafely(r, p, direction);
                        direction *= -1;
                    }
                    cycleDelayMillis = ACTIVITY_DELAY_MILLIS;
                }
                if (isMac && vpnHost != null) {
                    long pingDelayMillis = Math.max(0, TimeUnit.NANOSECONDS.toMillis(nextPingNanos - System.nanoTime()));
                    cycleDelayMillis = Math.min(cycleDelayMillis, pingDelayMillis);
                }
                cycleDelayMillis = delayBeforeStop(stopTime, LocalTime.now(), cycleDelayMillis);
                if (cycleDelayMillis > 0) {
                    Thread.sleep(cycleDelayMillis);
                }
            }
        } finally {
            stopProcess(caffeinateProcess);
            if (caffeinateShutdownHook != null) {
                try {
                    Runtime.getRuntime().removeShutdownHook(caffeinateShutdownHook);
                } catch (IllegalStateException ex) {
                    // JVM shutdown already owns the hook.
                }
            }
            if (caffeinateProcess != null) {
                System.out.println("Stopped caffeinate process.");
            }
        }
    }

    private static Point getPointerLocation(LocalTime stopTime) throws Exception {
        return getPointerLocation(stopTime, LocalTime::now, MouseInfo::getPointerInfo, () -> {
            long retryDelay = delayBeforeStop(stopTime, LocalTime.now(), POINTER_RETRY_DELAY_MILLIS);
            if (retryDelay > 0) {
                Thread.sleep(retryDelay);
            }
            return null;
        });
    }

    // Time, pointer access, and retries are replaceable for pointer-loss tests.
    static Point getPointerLocation(LocalTime stopTime, Supplier<LocalTime> timeSupplier,
                                    Supplier<PointerInfo> pointerSupplier, Callable<Void> retryWaiter) throws Exception {
        while (true) {
            if (shouldStop(stopTime, timeSupplier.get())) {
                return null;
            }
            PointerInfo pointerInfo = pointerSupplier.get();
            if (pointerInfo != null) {
                return pointerInfo.getLocation();
            }
            retryWaiter.call();
        }
    }

    private static void moveMouseSafely(Robot robot, Point position, int direction) {
        Point destination = getSafeMoveDestination(position, direction, getScreenBounds());
        if (destination != null) {
            robot.mouseMove(destination.x, destination.y);
        }
    }

    static Point getSafeMoveDestination(Point position, int direction, Rectangle[] screenBounds) {
        Point preferredPosition = new Point(position.x + direction, position.y);
        if (isSafeMousePosition(preferredPosition, screenBounds)) {
            return preferredPosition;
        }
        Point alternatePosition = new Point(position.x - direction, position.y);
        if (isSafeMousePosition(alternatePosition, screenBounds)) {
            return alternatePosition;
        }
        return null;
    }

    private static Rectangle[] getScreenBounds() {
        GraphicsDevice[] devices = GraphicsEnvironment.getLocalGraphicsEnvironment().getScreenDevices();
        Rectangle[] bounds = new Rectangle[devices.length];
        for (int i = 0; i < devices.length; i++) {
            bounds[i] = devices[i].getDefaultConfiguration().getBounds();
        }
        return bounds;
    }

    static boolean isSafeMousePosition(Point point, Rectangle[] screenBounds) {
        boolean isOnScreen = false;
        for (Rectangle bounds : screenBounds) {
            if (bounds.contains(point)) {
                if (isInCornerExclusionZone(point, bounds)) {
                    return false;
                }
                isOnScreen = true;
            }
        }
        return isOnScreen;
    }

    // Keep an inset around each screen corner to avoid macOS hot-corner actions.
    private static boolean isInCornerExclusionZone(Point point, Rectangle bounds) {
        boolean nearLeft = point.x <= bounds.x + CORNER_EXCLUSION_PIXELS;
        boolean nearRight = point.x >= bounds.x + bounds.width - 1 - CORNER_EXCLUSION_PIXELS;
        boolean nearTop = point.y <= bounds.y + CORNER_EXCLUSION_PIXELS;
        boolean nearBottom = point.y >= bounds.y + bounds.height - 1 - CORNER_EXCLUSION_PIXELS;
        return (nearLeft || nearRight) && (nearTop || nearBottom);
    }

    private static boolean shouldStop(LocalTime stopTime) {
        return shouldStop(stopTime, LocalTime.now());
    }

    private static boolean shouldStop(LocalTime stopTime, LocalTime now) {
        if (stopTime != null && isStopTimeNow(stopTime, now)) {
            System.out.println("StopTime reached, current time: " + now);
            return true;
        }
        return false;
    }

    static boolean isStopTimeNow(LocalTime stopTime, LocalTime now) {
        return now.isAfter(stopTime);
    }

    // Cap each wait so the loop can enforce the requested stop time.
    static boolean isSlackPaused(SlackPause slackPause, boolean slackOffWeekends, LocalDateTime now) {
        return (slackOffWeekends && SlackPause.isWeekend(now.toLocalDate()))
                || (slackPause != null && slackPause.isPaused(now.toLocalTime()));
    }

    static String slackPauseReason(SlackPause slackPause, boolean slackOffWeekends, LocalDateTime now) {
        if (slackOffWeekends && SlackPause.isWeekend(now.toLocalDate())) {
            return "weekend";
        }
        return slackPause.describe();
    }

    static long delayBeforeStop(LocalTime stopTime, LocalTime now, long preferredDelay) {
        if (stopTime == null) {
            return preferredDelay;
        }
        long remainingMillis = ChronoUnit.MILLIS.between(now, stopTime);
        return Math.max(0, Math.min(preferredDelay, remainingMillis));
    }

    private static void pingVpnHost(String vpnHost, long waitLimitMillis) throws InterruptedException {
        if (waitLimitMillis == 0) {
            return;
        }
        // A failed ping launch must not stop mouse activity or sleep prevention.
        Process pingProcess;
        try {
            pingProcess = new ProcessBuilder("ping", "-c", "1", "-t", "3", vpnHost)
                    .redirectOutput(ProcessBuilder.Redirect.DISCARD)
                    .redirectError(ProcessBuilder.Redirect.DISCARD)
                    .start();
        } catch (java.io.IOException | SecurityException ex) {
            System.out.println("Could not start VPN ping for " + vpnHost + ": " + ex.getMessage());
            return;
        }
        try {
            if (!pingProcess.waitFor(waitLimitMillis, TimeUnit.MILLISECONDS)) {
                pingProcess.destroyForcibly();
                pingProcess.waitFor(1, TimeUnit.SECONDS);
                System.out.println("VPN ping timed out for " + vpnHost);
            } else if (pingProcess.exitValue() != 0) {
                System.out.println("VPN ping failed for " + vpnHost + " with exit code " + pingProcess.exitValue());
            }
        } finally {
            if (pingProcess.isAlive()) {
                pingProcess.destroyForcibly();
            }
        }
    }

    static void stopProcess(Process process) {
        if (process == null || !process.isAlive()) {
            return;
        }
        // Request termination first, then force it if the child does not exit.
        process.destroy();
        try {
            if (!process.waitFor(1, TimeUnit.SECONDS)) {
                process.destroyForcibly();
                process.waitFor(1, TimeUnit.SECONDS);
            }
        } catch (InterruptedException ex) {
            process.destroyForcibly();
            Thread.currentThread().interrupt();
        }
    }

    public static void main(String[] args) {
        try {
            String stop = null;
            String vpnHost = null;
            LocalTime slackOffFrom = null;
            LocalTime slackOffUntil = null;
            boolean slackOffWeekends = false;
            boolean nativeActivity = false;
            Integer idleSeconds = null;
            for (int i = 0; i < args.length; i++) {
                if ("--vpn-host".equals(args[i])) {
                    if (++i >= args.length) {
                        throw new IllegalArgumentException("Missing host after --vpn-host.");
                    }
                    vpnHost = args[i];
                } else if ("--slack-off-from".equals(args[i])) {
                    if (++i >= args.length) {
                        throw new IllegalArgumentException("Missing value after --slack-off-from.");
                    }
                    slackOffFrom = LocalTime.parse(args[i]);
                } else if ("--slack-off-until".equals(args[i])) {
                    if (++i >= args.length) {
                        throw new IllegalArgumentException("Missing value after --slack-off-until.");
                    }
                    slackOffUntil = LocalTime.parse(args[i]);
                } else if ("--slack-off-weekends".equals(args[i])) {
                    slackOffWeekends = true;
                } else if ("--native-activity".equals(args[i])) {
                    nativeActivity = true;
                } else if ("--idle-seconds".equals(args[i])) {
                    if (++i >= args.length) {
                        throw new IllegalArgumentException("Missing value after --idle-seconds.");
                    }
                    try {
                        idleSeconds = Integer.valueOf(args[i]);
                    } catch (NumberFormatException ex) {
                        throw new IllegalArgumentException("Invalid --idle-seconds value: " + args[i]);
                    }
                    if (idleSeconds <= 0) {
                        throw new IllegalArgumentException("The --idle-seconds value must be positive.");
                    }
                } else if (args[i].startsWith("--")) {
                    throw new IllegalArgumentException("Unknown option: " + args[i]);
                } else if (stop == null) {
                    stop = args[i];
                } else {
                    throw new IllegalArgumentException("Unexpected argument: " + args[i]);
                }
            }
            if (idleSeconds != null && !nativeActivity) {
                throw new IllegalArgumentException("The --idle-seconds option requires --native-activity.");
            }
            if ((slackOffFrom == null) != (slackOffUntil == null)) {
                throw new IllegalArgumentException("Provide both --slack-off-from and --slack-off-until.");
            }
            SlackPause slackPause = slackOffFrom == null ? null : new SlackPause(slackOffFrom, slackOffUntil);
            Mouser.process(stop, vpnHost, nativeActivity, idleSeconds, slackPause, slackOffWeekends);
        } catch (DateTimeParseException | IllegalArgumentException ex) {
            System.out.println(ex.getMessage());
            printUsage();
            System.exit(2);
        } catch (Exception ex) {
            System.out.println("Error: " + ex.getMessage());
            System.exit(1);
        }
    }

    private static void printUsage() {
        System.out.println("Usage: java -jar Mouser.jar [stopTime] [--vpn-host host] [--native-activity]");
        System.out.println("Options: --idle-seconds N and --slack-off-weekends");
        System.out.println("Pause interval: --slack-off-from HH:mm --slack-off-until HH:mm");
        System.out.println("Time format is HH:mm, for example: 14:28.");
        System.out.println("The --idle-seconds option requires --native-activity. Provide both Slack pause times.");
    }
}

import java.awt.*;
import java.time.LocalTime;
import java.time.format.DateTimeParseException;
import java.util.concurrent.TimeUnit;

public class Mouser {
    private static LocalTime getStopTime(String stop) {
        System.out.println("Setting stopTime to " + stop);
        LocalTime stopTime;
        try {
            stopTime = LocalTime.parse(stop);
        } catch (DateTimeParseException ex) {
            System.out.println("Invalid stopTime argument! \nTime format error: " + ex.getLocalizedMessage());
            return null;
        }
        System.out.println("StopTime: " + stopTime.toString());
        return stopTime;
    }

    public static void process(String stop, String vpnHost) {
        LocalTime stopTime = stop != null ? getStopTime(stop) : null;
        String os = System.getProperty("os.name").toLowerCase();
        boolean isMac = os.contains("mac");
        Process caffeinateProcess = null;
        try {
            if (isMac) {
                caffeinateProcess = new ProcessBuilder("caffeinate", "-dims").start();
                System.out.println("Started caffeinate process to prevent sleep.");
            }
            if (vpnHost != null && !isMac) {
                System.out.println("VPN ping is supported only on macOS.");
            }
            Robot r = new Robot();
            PointerInfo pInfo;
            int direction = 1;
            while (true) {
                if (stopTime != null && isStopTimeNow(stopTime)) {
                    break;
                }
                if (isMac && vpnHost != null) {
                    pingVpnHost(vpnHost);
                }
                do {
                    pInfo = MouseInfo.getPointerInfo();
                    if (pInfo == null) {
                        r.delay(1000 * 2);
                    }
                } while (pInfo == null);
                Point p = pInfo.getLocation();
                int x = (int) p.getX();
                int y = (int) p.getY();
                r.mouseMove(x + direction, y);
                direction *= -1;
                Thread.sleep(60_000);
            }
        } catch (Exception e) {
            System.out.println("Error: " + e.getMessage());
        } finally {
            if (isMac && caffeinateProcess != null) {
                caffeinateProcess.destroy();
                System.out.println("Stopped caffeinate process.");
            }
        }
    }

    private static void pingVpnHost(String vpnHost) throws Exception {
        Process pingProcess = new ProcessBuilder("ping", "-c", "1", "-t", "3", vpnHost)
                .redirectOutput(ProcessBuilder.Redirect.DISCARD)
                .redirectError(ProcessBuilder.Redirect.DISCARD)
                .start();
        if (!pingProcess.waitFor(5, TimeUnit.SECONDS)) {
            pingProcess.destroyForcibly();
            System.out.println("VPN ping timed out for " + vpnHost);
        } else if (pingProcess.exitValue() != 0) {
            System.out.println("VPN ping failed for " + vpnHost + " with exit code " + pingProcess.exitValue());
        }
    }

    private static boolean isStopTimeNow(LocalTime stopTime) {
        LocalTime now = LocalTime.now();
        if (now.isAfter(stopTime)) {
            System.out.println("StopTime reached, current time: " + now);
            return true;
        }
        return false;
    }

    public static void main(String[] args) {
        String stop = null;
        String vpnHost = null;
        for (int i = 0; i < args.length; i++) {
            if ("--vpn-host".equals(args[i])) {
                if (++i >= args.length) {
                    System.out.println("Missing host after --vpn-host.");
                    printUsage();
                    return;
                }
                vpnHost = args[i];
            } else if (args[i].startsWith("--")) {
                System.out.println("Unknown option: " + args[i]);
                printUsage();
                return;
            } else if (stop == null) {
                stop = args[i];
            } else {
                System.out.println("Unexpected argument: " + args[i]);
                printUsage();
                return;
            }
        }
        Mouser.process(stop, vpnHost);
    }

    private static void printUsage() {
        System.out.println("Usage: java -jar Mouser.jar [stopTime] [--vpn-host host]");
        System.out.println("The stopTime format is HH:mm, for example: 14:28");
    }
}

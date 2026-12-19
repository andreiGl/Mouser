import java.io.IOException;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.concurrent.TimeUnit;

final class NativeActivity {
    private static final long HELPER_TIMEOUT_MILLIS = 3_000;
    private static final String HELPER_NAME = "MouserNativeHelper";

    private NativeActivity() {
        // Utility class.
    }

    static void ensureAvailable() throws IOException, InterruptedException {
        Path helper = helperPath();
        if (!Files.isExecutable(helper)) {
            throw new IOException("Native helper is missing or not executable: " + helper);
        }
        if (!checkAccess()) {
            throw new IOException("Accessibility permission denied for " + helper);
        }
    }

    static boolean checkAccess() throws IOException, InterruptedException {
        return "granted".equals(runHelper("check-access"));
    }

    static boolean isLocked() throws IOException, InterruptedException {
        return "locked".equals(runHelper("locked"));
    }

    static double idleSeconds() throws IOException, InterruptedException {
        return parseIdleSeconds(runHelper("idle"));
    }

    static double parseIdleSeconds(String value) throws IOException {
        try {
            double seconds = Double.parseDouble(value);
            if (!Double.isFinite(seconds) || seconds < 0) {
                throw new IOException("Invalid idle time from native helper: " + value);
            }
            return seconds;
        } catch (NumberFormatException ex) {
            throw new IOException("Could not parse idle time from native helper: " + value, ex);
        }
    }

    static void zen() throws IOException, InterruptedException {
        String output = runHelper("zen");
        if (!"ok".equals(output)) {
            throw new IOException("Unexpected native-helper response: " + output);
        }
    }

    private static String runHelper(String command) throws IOException, InterruptedException {
        Process process = new ProcessBuilder(helperPath().toString(), command)
                .redirectErrorStream(true)
                .start();
        try {
            if (!process.waitFor(HELPER_TIMEOUT_MILLIS, TimeUnit.MILLISECONDS)) {
                throw new IOException("Native helper command timed out: " + command);
            }
            String output = new String(process.getInputStream().readAllBytes(), StandardCharsets.UTF_8).trim();
            if (process.exitValue() != 0) {
                throw new IOException("Native helper command failed: " + command + ". " + output);
            }
            return output;
        } finally {
            Mouser.stopProcess(process);
        }
    }

    private static Path helperPath() throws IOException {
        String override = System.getenv("MOUSER_NATIVE_HELPER");
        if (override != null && !override.trim().isEmpty()) {
            return Paths.get(override).toAbsolutePath().normalize();
        }
        try {
            Path location = Paths.get(NativeActivity.class.getProtectionDomain()
                    .getCodeSource().getLocation().toURI());
            Path directory = Files.isDirectory(location) ? location : location.getParent();
            return directory.resolve(HELPER_NAME).toAbsolutePath().normalize();
        } catch (URISyntaxException | RuntimeException ex) {
            throw new IOException("Could not locate native helper", ex);
        }
    }
}

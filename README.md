# Mouser

This repository contains a native Swift/AppKit app prototype and the legacy Java CLI. The native app is a local ad-hoc prototype. Do not install or distribute it.

## Native macOS app prototype

The app uses four Swift modules. `MouserCore` contains the Foundation-based engine, settings, and schedules. `MouserPlatform` supplies native event, session, user-activity, and process adapters. `MouserAppSupport` and `MouserApp` provide the AppKit menu-bar interface and executable.

The bundle identifier is `ca.glotov.mouser.app`. The build targets arm64 and declares macOS 12.0 as its minimum system version. `LSUIElement` is true, and the app uses the accessory activation policy.

Build the prototype from the repository root. Set both output variables to keep build products outside the repository.

```bash
MOUSER_SCRATCH_PATH="$TMPDIR/mouser-scratch" \
MOUSER_BUILD_DIR="$TMPDIR/mouser-build" \
./scripts/build-app.sh
```

The script creates `$TMPDIR/mouser-build/Mouser.app`. It signs the bundle ad hoc with identifier `ca.glotov.mouser.app`. The script supplies no installation or distribution package.

On first launch without saved settings, Mouser stays disabled. Select `Enable Mouser` to start it. The app saves accepted settings in standard `UserDefaults` and restores them on later launches.

The popover has Status and Settings sections. The outer circle is gray when disabled, green when enabled, orange when paused, and red on error. The center is gray when native activity is inactive, green after a posted call, and red on a native activity-call error. Status text repeats these states.

When enabled, the app attempts native activity immediately and then every 30 seconds. Each permitted attempt declares local user activity and posts a zero-delta `.mouseMoved` event at the current pointer. An activity call does not prove event delivery or Slack presence.

Optional idle gating suppresses calls until input idle time meets the configured threshold. A locked screen suppresses calls. Daily interval and weekend Slack pauses suppress desktop activity only. Sleep prevention and configured VPN pings continue during those pauses.

While enabled, sleep prevention and VPN checks operate independently of desktop activity. Sleep prevention runs `/usr/bin/caffeinate -dims -w <app-PID>`. A configured VPN check runs `/sbin/ping -c 1 -t 3 <host>`.

Each ping has a five-second application timeout. The next attempt starts 60 seconds after the previous attempt completes. A successful ping does not prove VPN authentication or connectivity.

Quit waits for each outstanding process registration to emit a collected or unresolved terminal cleanup result before the app terminates. The existing per-operation cleanup deadline remains five seconds. Quit adds no new timeout. Quit preserves the saved enabled setting.

Settings validate a finite positive idle threshold and strict `HH:mm` pause times with different endpoints. The optional VPN host rejects whitespace, a leading hyphen, the substring `://`, and `/`. `Save` validates the form and reports persistence errors. `Reset to Current` reloads current app values into the form. `Cancel` discards unsaved changes and returns to Status.

`Check Event Access` performs a read-only preflight. `Permission Access...` requests access without enabling Mouser. The privacy button opens System Settings without changing permissions. On the tested macOS 27.3 host, it opened `System Settings -> System & App Protection Override`. Users control any permission changes.

The final automated result is 322 passing XCTest cases: 86 `MouserCoreTests`, 119 `MouserPlatformTests`, and 117 `MouserAppSupportTests`. These automated results are separate from live observations.

The Phase 6 enable and VPN reports record native activity-call timestamps, an active `caffeinate` child with four AC-power assertions, and `Last ping exit: 0` for the configured VPN host. The VPN sample captured no in-flight ping process. These observations do not prove event delivery, Slack presence, VPN authentication, or VPN connectivity.

The app has ad-hoc signing, no notarization, and no permission-retention guarantee. No run on macOS 12 is recorded. Slack-presence proof and complete VoiceOver traversal are unavailable. Runtime results are also unavailable for denied event access, screen lock, idle gating, wake handling, dark appearance, and forced exit.

## Legacy Java CLI

The following sections document the existing Java utility in this repository. On macOS, it can prevent sleep, generate native input events, move the mouse pointer, and send pings through a VPN tunnel.

The separate Java CLI repository is [andreiGl/mouser-cli](https://github.com/andreiGl/mouser-cli). This repository retains the Java source, a ready-to-run JAR, tests, and a prebuilt native helper. The Java CLI has no third-party runtime dependencies.

### Features

`caffeinate` prevents sleep but does not generate desktop input or VPN traffic. Mouser keeps these functions independent so a Slack pause does not stop the others.

- **Sleep prevention** - runs `caffeinate -dims` on macOS.
- **Native activity** - posts a zero-delta HID event every 30 seconds without visible pointer movement.
- **Mouse activity** - moves the pointer by one pixel every minute, with hot-corner protection.
- **Independent VPN traffic** - pings a configurable IP address or hostname about once a minute.
- **Native idle gating** - generates native activity only after a specified idle period.
- **Safe pausing** - suppresses native activity while the screen is locked.
- **Slack schedules** - pauses desktop activity overnight and on weekends without stopping VPN traffic or sleep prevention.

### Requirements

- Java 17 or later.
- A graphical desktop session.
- On macOS, `MouserNativeHelper` beside `Mouser.jar` for native activity.

The native helper supports Apple Silicon (arm64). Other desktop platforms support Java mouse activity without the helper. Building a new helper requires the Swift compiler from Xcode Command Line Tools.

### Quick start

Run Mouser from the directory that contains `Mouser.jar`. This command uses Java mouse activity and prevents sleep on macOS.

```bash
java -jar Mouser.jar
```

For native activity without visible pointer movement, use the helper. This example also sends one VPN ping about once a minute.

```bash
java -jar Mouser.jar --native-activity --vpn-host 10.0.0.1
```

Press `Ctrl+C` to stop Mouser at any time. Pass a local `HH:mm` stop time to end the process automatically.

```bash
java -jar Mouser.jar 18:00
```

### macOS permissions

Native activity requires permission to post events. Mouser reports an error rather than continuing without the required access. `MouserNativeHelper` has its own code identity.

On macOS 27.3 or later, macOS reserves Accessibility for assistive applications. Native mode uses **System & App Protection Override** instead:

1. Open **System Settings > Privacy & Security > System & App Protection Override**.
2. Click `+` and select `MouserNativeHelper` beside this JAR.
3. Select **Override System Protections**, not **Choose Apps**, because Mouser posts input events to the whole system.
4. Use `+` to add the application that runs your terminal, such as **iTerm** or **Terminal**.
5. Grant that terminal application the same override.
6. Run this command in the terminal that will start Mouser:

```bash
./MouserNativeHelper check-access
```

If the command prints `granted`, start Mouser in that terminal. Each terminal application needs its own override.

On earlier macOS versions, grant Accessibility permission to the helper when macOS requests it. Default Java mouse mode may request Accessibility permission for the terminal or Java runtime.

### Options

| Option | Purpose |
| :--- | :--- |
| `[stopTime HH:mm]` | Stops when the local clock is later than this value. |
| `--native-activity` | Uses native activity instead of Java mouse movement. |
| `--idle-seconds N` | Requires native activity. Sets the minimum idle time in seconds; must be positive. |
| `--vpn-host HOST` | Sends one ping to an IP address or hostname about once a minute on macOS. |
| `--slack-off-from HH:mm --slack-off-until HH:mm` | Pauses desktop activity during the daily interval. |
| `--slack-off-weekends` | Pauses desktop activity throughout Saturday and Sunday. |

The stop time is optional and may appear before or after options. A stop time earlier than the current time causes an immediate exit.

Usage errors exit with status 2. Processing failures exit with status 1.

### Activity modes

Use `--native-activity` on macOS to invoke the helper every 30 seconds. Each activity call declares user activity through IOKit, then posts a zero-delta HID event at the current pointer. It does not type text or move the pointer to new coordinates.

Add `--idle-seconds N` to suppress native activity until input has been idle for at least `N` seconds. The helper reads lock-screen state and input idle time without capturing input content. A locked screen suppresses native activity until it becomes unlocked.

Without `--native-activity`, Mouser uses `java.awt.Robot`. It reads the current pointer position and moves one pixel to the side every 60 seconds. The direction alternates on each cycle.

Mouse mode rejects positions within 10 pixels of a screen corner. It tries the opposite direction when the preferred position is unsafe. It skips the move when both positions are unsafe. Screen bounds are read on each cycle, including displays with negative coordinates.

### Schedule Slack activity

Use `--slack-off-from` and `--slack-off-until` to pause Slack-related desktop activity during one daily interval. Provide both times in local 24-hour `HH:mm` format. The start is inclusive and the end is exclusive.

```bash
java -jar Mouser.jar --native-activity --slack-off-from 18:00 --slack-off-until 08:00
```

This example pauses Slack activity from 18:00 to 08:00 the next morning. It resumes at 08:00. Identical start and end times are rejected as ambiguous. The optional `stopTime` controls process termination, not this daily interval.

Use `--slack-off-weekends` to pause Slack activity throughout Saturday and Sunday. If you combine both schedules, Slack activity pauses when either condition applies.

```bash
java -jar Mouser.jar --vpn-host 10.0.0.1 --native-activity --slack-off-from 18:00 --slack-off-until 08:00 --slack-off-weekends
```

During either pause, Mouser suppresses native helper activity and default mouse movement. VPN pings and `caffeinate` continue. Mouser logs when Slack activity pauses and when it resumes.

### Choose a VPN target

Select a host whose packets use the VPN tunnel. The host must permit ICMP traffic. Contact your network administrator if you need a suitable address.

Use an IP address or hostname without a URL scheme, port, or path. For example, use `internal.example.com`, not `https://internal.example.com/path`. The `ping` command resolves a DNS hostname again on each invocation.

A host that responds to ping does not necessarily use the VPN. Public addresses often bypass the tunnel on a split-tunnel connection. Examine the route on macOS before starting Mouser:

```bash
route -n get internal.example.com
```

Look for a `utun` interface in the result. A physical interface such as `en0` or `en8` normally means that the target bypasses the VPN. Interface names vary between Macs.

Mouse activity and VPN activity are independent. Moving the pointer does not generate VPN traffic, and pinging a host does not update desktop inactivity timers.

### Operation and safety

On macOS, Mouser starts `caffeinate -dims`. These assertions prevent display sleep, idle system sleep, disk sleep, and system sleep. The system-sleep assertion applies only while the Mac uses AC power.

Mouser limits waits for helper commands, VPN pings, and process cleanup. Failed or timed-out ping commands are logged without stopping other activity. The activity loop checks the stop time and shortens waits when needed.

A shutdown hook stops `caffeinate` during JVM termination. Mouser also stops it during normal cleanup and waits for the child process to exit.

### Limitations

Application availability rules can change independently of Mouser. Synthetic activity can reset macOS input timers without controlling Slack's service-side availability.

The VPN option addresses traffic-based idle timeouts only. Fixed session limits, network failures, dead-peer detection failures, and administrator disconnects require different solutions.

Use VPN pings only when your network policy permits them. Mouser does not change VPN settings or bypass authentication.

### Build from source

Run these commands from the repository root. They compile the Java sources for Java 17, build the JAR, and compile the native helper for Apple Silicon on macOS 12 or later.

```bash
swiftc -target arm64-apple-macos12.0 native/MouserNativeHelper.swift -o MouserNativeHelper
codesign --sign - --identifier ca.glotov.mouser.nativehelper MouserNativeHelper
javac --release 17 -d out src/Mouser.java src/NativeActivity.java src/SlackPause.java
jar cfm Mouser.jar out/MANIFEST.MF -C out Mouser.class -C out NativeActivity.class -C out SlackPause.class
```

The signing command gives the helper its own macOS code identity. Keep the executable beside `Mouser.jar` for direct execution.

### Tests

Run `./test/run-tests.sh` from the repository root on a macOS desktop. The script builds the Java sources and native helper, then runs unit assertions, CLI checks, and process lifecycle checks.

```bash
./test/run-tests.sh
```

Unit tests use the compiled helper for read-only checks. Activity lifecycle tests use a controlled helper double, so they do not emit native input events. Schedule tests cover midnight and weekend boundaries. Process tests verify `caffeinate` cleanup, VPN pings during a Slack pause, and native activity suppression during that pause.

If Mouser is using the current helper build, preserve that executable during tests. The environment variable prevents the test build from replacing it:

```bash
MOUSER_SKIP_NATIVE_BUILD=1 ./test/run-tests.sh
```

# Mouser

Mouser is a small Java utility that helps a desktop session remain active. On macOS, it prevents sleep, moves the mouse pointer by one pixel every minute, and can send a ping through a VPN tunnel.

The repository contains the Java source and a ready-to-run JAR. Mouser has no third-party runtime dependencies.

## Requirements

Use Java 17 or later. Run Mouser inside a graphical desktop session because mouse activity uses `java.awt.Robot`.

macOS supports sleep prevention, mouse activity, VPN pings, and native activity. Other desktop platforms support mouse activity only. The repository includes a prebuilt native helper for Apple Silicon (arm64). Rebuilding it requires the Swift compiler from Xcode Command Line Tools.

macOS may request Accessibility permission for the terminal or Java runtime. Grant that permission if the mouse does not move.

## Usage

Run the following commands from the directory that contains `Mouser.jar`. Without options, Mouser prevents sleep on macOS and generates mouse activity until you stop it.

```bash
java -jar Mouser.jar
```

Pass a local stop time in 24-hour `HH:mm` format. Mouser stops when the current local time is later than this value.

```bash
java -jar Mouser.jar 14:28
```

On macOS, add `--vpn-host` to send one ping approximately every minute. The option accepts an IP address.

```bash
java -jar Mouser.jar --vpn-host 10.0.0.1
```

The option also accepts a DNS hostname. The `ping` command resolves the hostname again on each invocation.

```bash
java -jar Mouser.jar --vpn-host internal.example.com
```

Use an IP address or hostname without a URL scheme, port, or path. For example, use `internal.example.com`, not `https://internal.example.com/path`.

Combine the stop time and VPN ping in either order.

```bash
java -jar Mouser.jar 18:00 --vpn-host internal.example.com
java -jar Mouser.jar --vpn-host internal.example.com 18:00
```

Press `Ctrl+C` to stop Mouser before the configured stop time.

Usage errors exit with status 2. Processing failures exit with status 1.

## Native activity on macOS

Keep the executable `MouserNativeHelper` in the same directory as `Mouser.jar`. Native mode uses this companion file instead of Java `Robot` for its activity. The default mouse mode does not require the helper.

```bash
java -jar Mouser.jar --native-activity
```

This mode calls the helper every 30 seconds. Each helper call declares user activity through IOKit, then posts a zero-delta HID mouse event at the current pointer. It does not type text or move the pointer to new coordinates.

Add `--idle-seconds N` to allow native activity only after input has been idle for at least `N` seconds. The threshold must be positive, and it requires `--native-activity`.

```bash
java -jar Mouser.jar --vpn-host 10.0.0.1 --native-activity --idle-seconds 300
```

The helper reads lock-screen state and input idle time without capturing input content. A locked screen suppresses native activity until it becomes unlocked. VPN pings continue independently.

`MouserNativeHelper` has its own code identity. Missing permissions, helper files, or commands produce an error rather than a false success.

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

On earlier macOS versions, grant Accessibility permission to the helper when macOS requests it.

## Schedule Slack activity

Use `--slack-off-from HH:mm --slack-off-until HH:mm` to pause Slack-related desktop activity during one daily interval. Provide both times. The start is inclusive and the end is exclusive. Times use the local clock and 24-hour `HH:mm` format.

```bash
java -jar Mouser.jar --native-activity --slack-off-from 18:00 --slack-off-until 08:00
```

This example pauses Slack activity from 18:00 to 08:00 the next morning. It resumes at 08:00. Identical start and end times are rejected as ambiguous. The existing `stopTime` argument is separate from the pause interval.

Use `--slack-off-weekends` to pause Slack activity throughout Saturday and Sunday. It can be used alone or with a time interval. If both are supplied, Slack activity pauses when either condition applies.

```bash
java -jar Mouser.jar --vpn-host 10.0.0.1 --native-activity --slack-off-from 18:00 --slack-off-until 08:00 --slack-off-weekends
```

During a pause, Mouser suppresses native helper activity and default mouse movement. VPN pings and `caffeinate` continue. Mouser logs when Slack activity pauses and when it resumes. Without these options, no scheduled pause applies.

## Choose a VPN target

Select a host whose packets use the VPN tunnel. A host that responds to ping does not necessarily use the VPN. Public addresses often bypass the tunnel on a split-tunnel connection.

A private address inside the VPN routes is usually a suitable target. Your network administrator can provide an address that permits ICMP traffic.

You can examine the route on macOS before starting Mouser.

```bash
route -n get internal.example.com
```

Look for a `utun` interface in the result. A physical interface such as `en0` or `en8` normally means that the target bypasses the VPN. Interface names vary between Macs.

Mouse activity and VPN activity are independent. Moving the pointer does not generate VPN traffic, and pinging a host does not update desktop inactivity timers.

## How it works

On macOS, Mouser starts `caffeinate -dims`. These assertions prevent display sleep, idle system sleep, disk sleep, and system sleep. The system-sleep assertion applies only while the Mac uses AC power.

Mouser uses `java.awt.Robot` on every platform. It reads the current pointer location and moves the pointer one pixel to the side. The direction alternates on each cycle.

Mouser rejects moves within 10 pixels of any screen corner. If the preferred move is unsafe, it tries the opposite direction. It skips the move when both directions are unsafe. Screen bounds are read on each cycle, including displays with negative coordinates.

When `--vpn-host` is set on macOS, Mouser runs `ping -c 1 -t 3 <host>`. The Java wait ends after five seconds or at the configured stop time, whichever comes first. Failed, timed-out, and unavailable ping commands are logged, and the activity loop continues.

In default mode, each cycle performs the optional ping, moves the pointer, and waits 60 seconds. The wait is shorter when the stop time falls inside the interval. Mouser checks the stop time after ping and pointer waits.

A shutdown hook stops `caffeinate` when JVM termination bypasses normal cleanup. Both cleanup paths wait for the child process to exit.

## Limitations

Application availability rules can change independently of Mouser. Synthetic desktop activity can reset macOS input timers without changing application presence. Native activity does not control Slack’s service-side availability.

The ping option addresses traffic-based VPN idle timeouts only. Fixed session limits, network failures, dead-peer detection failures, and administrator disconnects require different solutions.

Use VPN pings only when your network policy permits them. Mouser does not change VPN settings or bypass authentication.

## Build from source

Run the Java commands from the repository root. They compile both Java classes for Java 17 and build the executable JAR.

Build the arm64 native helper with the Swift compiler that macOS provides, then give it Mouser’s own code identity. Keep the helper next to the JAR for direct execution.

```bash
swiftc -target arm64-apple-macos12.0 native/MouserNativeHelper.swift -o MouserNativeHelper
codesign --sign - --identifier ca.glotov.mouser.nativehelper MouserNativeHelper
javac --release 17 -d out src/Mouser.java src/NativeActivity.java src/SlackPause.java
jar cfm Mouser.jar out/MANIFEST.MF -C out Mouser.class -C out NativeActivity.class -C out SlackPause.class
```

Use `./test/run-tests.sh` to build the helper and Java artifacts before running the tests.

## Tests

On a macOS desktop, run `test/run-tests.sh` from the repository root. The script compiles the source and JAR in a temporary directory. It runs unit assertions, CLI checks, and process lifecycle checks.

Unit tests use the compiled helper for read-only checks. The lifecycle test uses a controlled helper double for activity commands, so it does not emit native activity. Temporary files are removed on exit.

```bash
./test/run-tests.sh
```

Schedule tests check midnight and weekend boundaries. Process tests verify VPN pings and cleanup while Slack activity is paused. If Mouser is already using its current helper build, preserve that executable during tests instead of rebuilding it:

```bash
MOUSER_SKIP_NATIVE_BUILD=1 ./test/run-tests.sh
```

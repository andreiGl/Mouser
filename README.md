# Mouser

Mouser is a small Java utility that helps a desktop session remain active. On macOS, it prevents sleep, moves the mouse pointer by one pixel every minute, and can send a ping through a VPN tunnel.

The repository contains the Java source and a ready-to-run JAR. Mouser has no third-party runtime dependencies.

## Requirements

Use Java 17 or later. Run Mouser inside a graphical desktop session because mouse activity uses `java.awt.Robot`.

macOS supports sleep prevention, mouse activity, and VPN pings. Other desktop platforms support mouse activity only.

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

Each cycle performs the optional ping, moves the pointer, and waits 60 seconds. The wait is shorter when the stop time falls inside the interval. Mouser checks the stop time after ping and pointer waits.

A shutdown hook stops `caffeinate` when JVM termination bypasses normal cleanup. Both cleanup paths wait for the child process to exit.

## Limitations

Application availability rules can change independently of Mouser. Synthetic mouse activity does not guarantee that a particular application will report an active status.

The ping option addresses traffic-based VPN idle timeouts only. Fixed session limits, network failures, dead-peer detection failures, and administrator disconnects require different solutions.

Use VPN pings only when your network policy permits them. Mouser does not change VPN settings or bypass authentication.

## Build from source

Run both commands from the repository root. The first command compiles the source for Java 17, and the second command builds the executable JAR.

The manifest declares `Mouser` as the main class. These commands replace the class file and JAR that are included in the repository.

```bash
javac --release 17 -d out src/Mouser.java
jar cfm Mouser.jar out/MANIFEST.MF -C out Mouser.class
```

## Tests

On a macOS desktop, run `test/run-tests.sh` from the repository root. The script compiles the source and JAR in a temporary directory. It runs unit assertions, CLI checks, and process lifecycle checks.

The lifecycle test starts a real `caffeinate` child and a Mouser instance with `ping` unavailable. It stops only the processes that the test starts. Temporary files are removed on exit.

```bash
./test/run-tests.sh
```

# Mouser

Mouser is a small menu-bar app that keeps your Mac awake and active. It prevents sleep, signals user activity every 30 seconds, and can ping a VPN host to help prevent idle disconnects.

**[Download Mouser 0.1.2](https://github.com/andreiGl/Mouser/releases/tag/v0.1.2)** for Apple Silicon Macs with macOS 12 or later.

<img width="425" height="474" alt="Mouser Status tab with activity and sleep prevention on" src="https://github.com/user-attachments/assets/3404459e-c0e6-4a35-b939-8a01a2fbdc68" />

- [Install](#install)
- [Features](#features)
- [Settings](#settings)
- [Good to know](#good-to-know)
- [Build from source](#build-from-source)
- [Testing](#testing)
- [History](#history)

## Install

1. Download and open `Mouser-0.1.2.dmg`.
2. Drag `Mouser.app` to the `Applications` folder.
3. Start Mouser and select the mouse icon in the menu bar.
4. Turn on `Enable Mouser`. The app is off until you do this.
5. If macOS asks, grant Mouser permission in System Settings.

**If macOS blocks the app:** Mouser is self-signed. It is not notarized by Apple, so macOS can show a security warning. Apple explains how to [open an app from an unknown developer](https://support.apple.com/guide/mac-help/mh40616/mac).

**If the status says "event access denied":** Select `Open Privacy Settings` and allow Mouser. On macOS 27.3, the button opens `System & App Protection Override`. Without this permission, sleep prevention and VPN checks still work, but activity does not.

**If you update from 0.1.0:** Version 0.1.1 uses a different signing certificate. macOS can require you to grant permission again.

To check the download, compare its SHA-256 with this value:

```text
9546f3a91025370ec506a272bdb7d35221a79b594b8f2ed38ab56f18f155e46f
```

## Features

| Feature | What it does |
| :--- | :--- |
| Sleep prevention | Keeps the Mac and its display awake while Mouser is enabled. |
| Activity | Signals user activity every 30 seconds. The pointer does not move. |
| Idle threshold | Signals activity only after you have been idle for a set time. |
| Slack pauses | Stops activity during a daily interval, on weekends, or both. |
| VPN check | Pings a host that you choose, about once a minute. |

Activity also stops while the screen is locked. Sleep prevention and VPN checks continue during a lock or a Slack pause.

The color in the mouse's palm shows the status:

| Color | Status |
| :--- | :--- |
| Gray | Disabled |
| Green | Enabled |
| Orange | Activity is paused |
| Red | Error. Open the popover for details. |

## Settings

All settings are optional. Select `Save` to apply your changes.

<img width="430" height="441" alt="Mouser Settings tab" src="https://github.com/user-attachments/assets/689686b3-c40c-4181-9b11-45c0f4c8f38e" />

| Setting | Accepted values |
| :--- | :--- |
| VPN host | A host name, IPv4 address, or IPv6 address. Do not include a port, path, or `https://`. |
| Idle threshold | A number of seconds greater than zero. |
| Daily Slack pause | Start and end times in 24-hour `HH:mm` format, such as `22:00` and `07:30`. The interval can cross midnight. |
| Weekend pause | On or off. |

Mouser remembers its settings and whether it was enabled. To start it at login, select `Launch at Startup...` and add Mouser to your login items.

**VoiceOver:** Use `Control-Option-Space` to select Status or Settings. Use `Control-Option-Shift-Up Arrow` to leave that group, then `Control-Option-Right Arrow` to reach the next controls.

## Good to know

- **Slack:** Mouser signals activity to macOS. It cannot confirm that Slack shows you as active.
- **VPN:** A successful ping shows only that the host answered. It does not prove that the VPN is connected or signed in.
- **Host names use IPv4.** To check an IPv6 host, enter its address.
- **Quit can take a few seconds** while Mouser stops the processes that it started.

## Build from source

You need Xcode with Swift 6. Run these commands from the repository root:

```bash
MOUSER_SCRATCH_PATH="$TMPDIR/mouser-scratch" \
MOUSER_BUILD_DIR="$TMPDIR/mouser-build" \
./scripts/build-app.sh
```

The script creates `$TMPDIR/mouser-build/Mouser.app` with an ad hoc signature. The two variables keep build files outside the repository.

### Package a DMG

You need a self-signed code-signing certificate with its private key in Keychain Access.

1. Find the certificate's SHA-1 fingerprint:

   ```bash
   security find-certificate -a -c "<certificate-name>" -Z "$HOME/Library/Keychains/login.keychain-db"
   ```

2. Sign the app and create the DMG:

   ```bash
   MOUSER_SIGNING_IDENTITY=<certificate-sha1-fingerprint> \
   ./scripts/package-dmg.sh "$TMPDIR/mouser-build/Mouser.app" "$TMPDIR/Mouser-0.1.2.dmg"
   ```

The DMG appears only after every check passes. The script does not overwrite an existing file, notarize the app, or publish anything.

Use the same certificate for every release. macOS can ask for permission again when the certificate changes.

### How it works

| Module | Contents |
| :--- | :--- |
| `MouserCore` | Engine, settings, and schedules |
| `MouserPlatform` | macOS events, power, and process control |
| `MouserAppSupport` | Menu-bar interface |
| `MouserApp` | Executable |

- **Sleep prevention** runs `/usr/bin/caffeinate -dims -w <app-PID>`, which stops when Mouser stops.
- **Activity** declares user activity to macOS and posts a mouse-moved event with zero movement at the current pointer position.
- **VPN check** runs `/sbin/ping -c 1 -t 3 <host>`, or `/sbin/ping6 -c 1 <address>` for IPv6. Mouser stops a ping that takes longer than five seconds. The next one starts 60 seconds after the previous one ends. A new host is checked as soon as the old ping stops.
- **Quit** waits for each process to stop, for up to five seconds.
- **Settings** are stored in `UserDefaults` under the bundle identifier `ca.glotov.mouser.app`. If they cannot be loaded, the next save keeps a copy under `ca.glotov.mouser.app.settings.unreadable-backup`.

## Testing

Run the automated tests from the repository root:

```bash
swift test
python3 Tests/ReleaseToolTests/test_package_dmg.py
```

There are 340 Swift tests and eight packaging tests. The packaging tests use stand-ins for the signing and disk-image tools.

These cases were also checked by hand on macOS 27.3:

- Without permission, Mouser posted no events during a 65-second check.
- Activity stayed off below a 10-second idle threshold.
- Activity stopped while the screen was locked, and resumed after unlock and after sleep.
- A forced exit also stopped `caffeinate`.
- VoiceOver reached every item in Status and Settings.
- Version 0.1.1 was installed from a browser download and started after permission was granted.

Not tested:

- macOS versions other than 27.3, including the declared minimum, macOS 12
- Dark appearance on a live system
- Slack status
- A forced exit during a ping

## History

Mouser began as a simple pixel-wiggle. It moved the pointer by one pixel to keep the Mac awake, and that wiggle gave Mouser its name.

`caffeinate` followed for stronger sleep prevention. VPN pings came next to help with disconnect timeouts. Slack's habit of going inactive led to native activity and pause schedules. Even a mouse needs time off.

The original Java command-line version is in [andreiGl/mouser-cli](https://github.com/andreiGl/mouser-cli). The native app does not need Java.

## License

Mouser is available under the [MIT License](LICENSE).

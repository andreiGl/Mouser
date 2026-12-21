# Mouser

## Idea and history

Mouser began as a simple pixel-wiggle. It moved the pointer by one pixel to keep the Mac awake. That wiggle gave Mouser its name.

`caffeinate` followed for stronger sleep prevention. VPN pings came next to help with disconnect timeouts. Slack's habit of going inactive led to native activity and pause schedules. Even a mouse needs time off.

This repository contains the native Swift/AppKit app prototype. The native app is an unnotarized local prototype. Users who want it can build it themselves.

## Native macOS app

Mouser provides native desktop activity, sleep prevention, and optional VPN traffic through a menu-bar interface. It uses Swift 6, SwiftPM, and AppKit.

The app targets Apple Silicon (arm64) and declares macOS 12.0 as its minimum system version. Runtime tests used macOS 27.3.

### Features

The popover has Status and Settings sections. Its controls provide:

- **Sleep prevention** - runs `/usr/bin/caffeinate -dims -w <app-PID>` while Mouser is enabled.
- **Native activity** - declares user activity and posts a zero-delta `.mouseMoved` event at the current pointer.
- **Idle gating** - suppresses activity until input idle time reaches a configured threshold.
- **Safe pausing** - suppresses native activity while the screen is locked.
- **Slack schedules** - pauses desktop activity during a daily interval or on weekends.
- **VPN traffic** - sends a ping to a configured host independently of desktop activity.

Sleep prevention and VPN checks continue during Slack pauses. A locked screen suppresses desktop activity without stopping sleep prevention or VPN checks.

The menu bar and popover use the original white mouse artwork. The palm contains a status indicator. Gray means disabled, green means enabled, orange means paused, and red means error. The menu bar hides the visible title and retains the full accessibility label.

### Download and quick start

[Download Mouser 0.1.1](https://github.com/andreiGl/Mouser/releases/tag/v0.1.1). The release contains `Mouser-0.1.1.dmg`.

SHA-256:

```text
dae7aab75aa8e0a9dcbe000d43619bb5ef0af60b89719ef25556b2fd442cbdd3
```

The app is signed with the self-signed `Mouser Local` certificate. Version 0.1.1 uses a different certificate from 0.1.0, so macOS can require you to grant permission again. It has no Developer ID signature or notarization. macOS security warnings can occur. The release does not guarantee Gatekeeper acceptance.

The DMG includes an `/Applications` link. To use it:

1. Open the DMG.
2. Drag `Mouser.app` to `/Applications`.
3. Start Mouser and select its menu-bar icon.
4. Select `Enable Mouser` if Mouser is disabled.

On first launch without saved settings, Mouser stays disabled. The app saves accepted settings in `UserDefaults` and restores them on later launches. If saved settings cannot be loaded, the next save keeps a copy under `ca.glotov.mouser.app.settings.unreadable-backup`.

### Requirements and macOS permissions

Mouser requires an Apple Silicon Mac running an arm64 version of macOS. The declared minimum is macOS 12.0. No runtime test on macOS 12 is available.

Native activity requires compatible event access. `Check Event Access` performs a read-only check. `Permission Access...` requests access without enabling Mouser. The privacy button opens System Settings without changing permissions.

On macOS 27.3, that button opened `System Settings > System & App Protection Override`. Grant permissions through System Settings. Mouser does not change them programmatically. The signing method does not guarantee permission retention between app versions.

### Activity, settings, and operation

When enabled, Mouser attempts native activity immediately and then every 30 seconds. An activity call does not prove event delivery or Slack presence.

The optional idle threshold accepts a finite positive value. Daily pause times use strict `HH:mm` format and must have different endpoints. The optional VPN host rejects whitespace, a leading hyphen, `://`, and `/`.

`Save` validates and saves settings. `Reset to Current` reloads current app values. `Cancel` discards unsaved changes and returns to Status.

A configured VPN check runs `/sbin/ping -c 1 -t 3 <host>`. For an IPv6 address, it runs `/sbin/ping6 -c 1 <address>`. Host names use IPv4. Each ping has a five-second application timeout. The next attempt starts 60 seconds after the previous attempt completes. If the host changes during a ping, the new host is checked as soon as the old ping stops. A successful ping does not prove VPN authentication or connectivity.

Quit preserves the saved enabled setting. During shutdown, Mouser waits for owned process cleanup results. The existing per-operation cleanup deadline is five seconds. Quit adds no separate timeout.

For VoiceOver, use `Control-Option-Space` to activate Status or Settings. Use `Control-Option-Shift-Up Arrow` to leave the segmented-control group. `Control-Option-Right Arrow` then advances to the following controls.

### Build from source and package a DMG

The package has four modules. `MouserCore` contains the engine, settings, and schedules. `MouserPlatform` supplies native adapters. `MouserAppSupport` provides the interface, and `MouserApp` contains the executable.

The bundle identifier is `ca.glotov.mouser.app`. `LSUIElement` is true, and the app uses the accessory activation policy. The deployment target remains macOS 12.0.

Build from the repository root. Set both output variables to keep build products outside the repository:

```bash
MOUSER_SCRATCH_PATH="$TMPDIR/mouser-scratch" \
MOUSER_BUILD_DIR="$TMPDIR/mouser-build" \
./scripts/build-app.sh
```

The script creates `$TMPDIR/mouser-build/Mouser.app`. It signs the app ad hoc with identifier `ca.glotov.mouser.app`. It does not install or publish the app.

To create a local DMG, you need a compatible code-signing certificate and its private key in Keychain Access. List available identities with:

```bash
security find-identity -v -p codesigning
```

If this omits your self-signed certificate, locate its public SHA-1 fingerprint by name:

```bash
security find-certificate -c "<certificate-name>" -Z "$HOME/Library/Keychains/login.keychain-db"
```

Copy one fingerprint into `MOUSER_SIGNING_IDENTITY`. The packager signs a copy of the app. It then creates and checks a compressed DMG with an `/Applications` link. The DMG appears at the output path only after every check passes:

```bash
MOUSER_SIGNING_IDENTITY=<certificate-sha1-fingerprint> \
./scripts/package-dmg.sh "$TMPDIR/mouser-build/Mouser.app" "$TMPDIR/Mouser-0.1.1.dmg"
```

Use a new output path. The script refuses to overwrite an existing file. It does not import private keys, change keychains, notarize, or publish anything.

### Tests and limitations

The automated suite contains 339 XCTest cases: 89 `MouserCoreTests`, 120 `MouserPlatformTests`, and 130 `MouserAppSupportTests`. Eight packaging tests use tool doubles instead of real credentials.

Runtime tests on macOS 27.3 confirmed these cases:

- Denied access produced no observed Mouser-sourced native event during a 65-second listener window.
- A controlled idle-gating test suppressed activity below the configured 10-second threshold.
- Native activity stopped during a locked session and resumed after unlock.
- Actual sleep and wake notifications were observed. Activity resumed after waking and unlocking.
- Forced app termination also terminated the owned `caffeinate` child.
- Saved settings remained unchanged through these checks.
- A VoiceOver traversal reached all items in Status and Settings.

Artifact checks confirmed a valid `Mouser Local` signature and the expected DMG contents. The published asset matches the local DMG checksum. The 0.1.1 app was installed from the local DMG and used on macOS 27.3.

These limits remain:

- No runtime test on macOS 12 is available.
- Dark appearance has no live runtime verification.
- Slack presence is unverified.
- A successful ping does not prove VPN authentication or connectivity.
- Forced-exit cleanup with an in-flight ping was not tested.
- Gatekeeper acceptance and notarization were not tested.
- Installation from a browser-downloaded DMG was not tested.

## Legacy Java CLI

The original Java CLI is maintained in its own [andreiGl/mouser-cli](https://github.com/andreiGl/mouser-cli) repository. It contains the Java sources, `Mouser.jar`, `MouserNativeHelper`, tests, and original releases.

The native app does not require Java or those files.

## License

Mouser is available under the MIT License.

See [LICENSE](LICENSE) for the copyright and permission terms.

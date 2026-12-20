# Mouser

This repository contains the native Swift/AppKit app prototype. The native app is a local ad-hoc prototype. Do not install or distribute it.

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

The original Java CLI is maintained in its own [andreiGl/mouser-cli](https://github.com/andreiGl/mouser-cli) repository. It contains the Java sources, `Mouser.jar`, `MouserNativeHelper`, tests, and original releases.

The native app does not require Java or those files.

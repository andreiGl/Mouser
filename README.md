# Mouser

## Idea and history

Mouser began as a simple pixel-wiggle. It moved the pointer by one pixel to keep the Mac awake. That wiggle gave Mouser its name.

`caffeinate` followed for stronger sleep prevention. VPN pings came next to help with disconnect timeouts. Slack's habit of going inactive led to native activity and pause schedules. Even a mouse needs time off.

This repository contains the native Swift/AppKit app prototype. The native app is an unnotarized local prototype. Users who want it can build it themselves.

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

To create a local DMG, you need a compatible code-signing certificate and its private key in Keychain Access. You can list available identities and their public SHA-1 fingerprints with:

```bash
security find-identity -v -p codesigning
```

If this omits your self-signed certificate, locate its public SHA-1 fingerprint by name:

```bash
security find-certificate -c "<certificate-name>" -Z "$HOME/Library/Keychains/login.keychain-db"
```

Copy one fingerprint into `MOUSER_SIGNING_IDENTITY`. The packager signs a copy of the app, creates a compressed DMG with an `/Applications` symlink, and checks the result.

```bash
MOUSER_SIGNING_IDENTITY=<certificate-sha1-fingerprint> \
./scripts/package-dmg.sh "$TMPDIR/mouser-build/Mouser.app" "$TMPDIR/Mouser-0.1.0.dmg"
```

Use a new output path. The script refuses to overwrite an existing file. It does not import private keys or change keychains. It does not notarize or publish anything. macOS security warnings can still occur.

On first launch without saved settings, Mouser stays disabled. Select `Enable Mouser` to start it. The app saves accepted settings in standard `UserDefaults` and restores them on later launches.

The popover has Status and Settings sections. The menu bar and popover use an 18-point white image of user-provided original mouse artwork with a transparent background. A status-colored indicator appears in the empty palm area. Gray means disabled, green means enabled, orange means paused, and red means error. The menu bar hides the visible title and keeps the full accessibility label. Status text repeats these states.


When enabled, the app attempts native activity immediately and then every 30 seconds. Each permitted attempt declares local user activity and posts a zero-delta `.mouseMoved` event at the current pointer. An activity call does not prove event delivery or Slack presence.

Optional idle gating suppresses calls until input idle time meets the configured threshold. A locked screen suppresses calls. Daily interval and weekend Slack pauses suppress desktop activity only. Sleep prevention and configured VPN pings continue during those pauses.

While enabled, sleep prevention and VPN checks operate independently of desktop activity. Sleep prevention runs `/usr/bin/caffeinate -dims -w <app-PID>`. A configured VPN check runs `/sbin/ping -c 1 -t 3 <host>`.

Each ping has a five-second application timeout. The next attempt starts 60 seconds after the previous attempt completes. A successful ping does not prove VPN authentication or connectivity.

Quit waits for each outstanding process registration to emit a collected or unresolved terminal cleanup result before the app terminates. The existing per-operation cleanup deadline remains five seconds. Quit adds no new timeout. Quit preserves the saved enabled setting.

Settings validate a finite positive idle threshold and strict `HH:mm` pause times with different endpoints. The optional VPN host rejects whitespace, a leading hyphen, the substring `://`, and `/`. `Save` validates the form and reports persistence errors. `Reset to Current` reloads current app values into the form. `Cancel` discards unsaved changes and returns to Status.

`Check Event Access` performs a read-only preflight. `Permission Access...` requests access without enabling Mouser. The privacy button opens System Settings without changing permissions. On the tested macOS 27.3 host, it opened `System Settings -> System & App Protection Override`. Users control any permission changes.

The final automated result is 333 passing XCTest cases: 86 `MouserCoreTests`, 119 `MouserPlatformTests`, and 128 `MouserAppSupportTests`. These automated results are separate from live observations.

The controlled idle-gating check on macOS 27.3 suppressed a scheduled call at 6.860 seconds of input idle time, below the configured 10-second threshold. It later showed activity calls after the threshold. After restoration of the original configuration, saved settings matched the baseline byte for byte. These are observed Mouser activity calls, not proof of delivery to Slack.

The screen-lock check on macOS 27.3 recorded `Screen is locked` during the locked session and a later activity call after unlock. Sleep prevention remained active. Saved settings matched the baseline.

The actual sleep test used the user's manual Sleep and wake actions. System sleep and wake notifications were observed. After waking and unlocking, Mouser reported no current blocker and a new activity call at `2026-12-21 02:32:58 UTC`. Sleep prevention was active at wake, and saved settings matched the baseline.

The approved forced-exit test terminated Mouser and its owned `caffeinate` child. Saved settings matched before and after. No in-flight ping was captured during the forced-exit check, so that specific timeout case was not tested.

A VoiceOver traversal covered all items in Status and Settings. `Control-Option-Space` activates a section. `Control-Option-Shift-Up Arrow` leaves the segmented-control group, and `Control-Option-Right Arrow` advances to the following controls. The user confirmed the spoken output. No VoiceOver state was changed by Mouser.

The Phase 6 enable and VPN reports record native activity-call timestamps, an active `caffeinate` child with four AC-power assertions, and `Last ping exit: 0` for the configured VPN host. The VPN sample captured no in-flight ping process. These observations do not prove event delivery, Slack presence, VPN authentication, or VPN connectivity.

A denied-access launch on macOS 27.3 produced no Mouser-sourced event at the approved session tap during the 65-second observation window. Saved settings matched the baseline byte for byte.

The normal builder uses ad-hoc signing, with no notarization or permission-retention guarantee. The optional packager needs an existing signing identity and also performs no notarization. A local packaging run on macOS 27.3 created a disk image with `Authority=Mouser Local`. Its signature and content checks passed during packaging and after an independent read-only mount. Its four packaging tests use tool doubles, not proof of certificate behavior or Gatekeeper acceptance. No run on macOS 12 is recorded. Slack-presence proof is unavailable. Runtime results are also unavailable for dark appearance.

## Legacy Java CLI

The original Java CLI is maintained in its own [andreiGl/mouser-cli](https://github.com/andreiGl/mouser-cli) repository. It contains the Java sources, `Mouser.jar`, `MouserNativeHelper`, tests, and original releases.

The native app does not require Java or those files.

## License

Mouser is available under the MIT License.

See [LICENSE](LICENSE) for the copyright and permission terms.

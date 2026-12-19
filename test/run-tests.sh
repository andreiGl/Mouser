#!/bin/bash

set -u

ROOT_DIR=$(cd "$(dirname "$0")/.." && pwd)
TEMP_DIR=""
JAVA_PID=""
CAFFEINATE_PID=""
FAILURES=0

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    FAILURES=$((FAILURES + 1))
}

cleanup() {
    if [ -n "$CAFFEINATE_PID" ] && kill -0 "$CAFFEINATE_PID" 2>/dev/null; then
        kill "$CAFFEINATE_PID" 2>/dev/null || true
    fi
    if [ -n "$JAVA_PID" ] && kill -0 "$JAVA_PID" 2>/dev/null; then
        kill "$JAVA_PID" 2>/dev/null || true
    fi
    if [ -n "$TEMP_DIR" ]; then
        rm -rf "$TEMP_DIR"
    fi
}
trap cleanup EXIT

TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mouser-tests.XXXXXX") || exit 1
mkdir -p "$TEMP_DIR/unit" "$TEMP_DIR/app" "$TEMP_DIR/bin" || exit 1

if [ "${MOUSER_SKIP_NATIVE_BUILD:-0}" -ne 1 ]; then
    swiftc -target arm64-apple-macos12.0 "$ROOT_DIR/native/MouserNativeHelper.swift" -o "$ROOT_DIR/MouserNativeHelper" || exit 1
    codesign --sign - --identifier "ca.glotov.mouser.nativehelper" "$ROOT_DIR/MouserNativeHelper" || exit 1
fi
if [ "$("$ROOT_DIR/MouserNativeHelper" check-access)" != "granted" ]; then
    printf '%s\n' 'Native helper does not have event-posting permission.' >&2
    exit 1
fi
export MOUSER_NATIVE_HELPER="$ROOT_DIR/MouserNativeHelper"

if ! javac --release 17 -d "$TEMP_DIR/unit" "$ROOT_DIR/src/Mouser.java" "$ROOT_DIR/src/NativeActivity.java" "$ROOT_DIR/src/SlackPause.java" "$ROOT_DIR/test/MouserTest.java"; then
    exit 1
fi
if ! java -cp "$TEMP_DIR/unit" MouserTest; then
    fail "Unit tests"
fi

if ! javac --release 17 -d "$TEMP_DIR/app" "$ROOT_DIR/src/Mouser.java" "$ROOT_DIR/src/NativeActivity.java" "$ROOT_DIR/src/SlackPause.java"; then
    exit 1
fi
if ! jar cfm "$TEMP_DIR/Mouser.jar" "$ROOT_DIR/out/MANIFEST.MF" -C "$TEMP_DIR/app" Mouser.class -C "$TEMP_DIR/app" NativeActivity.class -C "$TEMP_DIR/app" SlackPause.class; then
    exit 1
fi

JAR_FILE="$TEMP_DIR/Mouser.jar"

cat > "$TEMP_DIR/bin/MouserNativeHelper" <<'EOF'
#!/bin/sh
case "$1" in
    check-access)
        if [ "${MOUSER_TEST_ACCESS:-granted}" = "denied" ]; then
            printf '%s\n' 'denied'
        else
            printf '%s\n' 'granted'
        fi
        ;;
    idle)
        printf '%s\n' '6.500'
        ;;
    locked)
        printf '%s\n' 'unlocked'
        ;;
    zen)
        printf '%s\n' 'zen' >> "$MOUSER_TEST_LOG_DIR/zen.log"
        printf '%s\n' 'ok'
        ;;
    *)
        printf 'Unknown native helper command: %s\n' "$1" >&2
        exit 1
        ;;
esac
EOF
chmod +x "$TEMP_DIR/bin/MouserNativeHelper" || exit 1
export MOUSER_TEST_LOG_DIR="$TEMP_DIR"
export MOUSER_NATIVE_HELPER="$TEMP_DIR/bin/MouserNativeHelper"

assert_status() {
    label=$1
    expected=$2
    shift 2
    output=$("$@" 2>&1)
    actual=$?
    if [ "$actual" -eq "$expected" ]; then
        printf 'PASS: %s\n' "$label"
    else
        fail "$label: expected status $expected, got $actual"
        printf '%s\n' "$output" >&2
    fi
}

assert_status "Unknown option" 2 /usr/bin/java -jar "$JAR_FILE" --unknown
assert_status "Missing VPN host" 2 /usr/bin/java -jar "$JAR_FILE" --vpn-host
assert_status "Unexpected argument" 2 /usr/bin/java -jar "$JAR_FILE" 18:00 extra
assert_status "Malformed stop time" 2 /usr/bin/java -jar "$JAR_FILE" invalid-time
assert_status "Combined options" 0 /usr/bin/java -jar "$JAR_FILE" --vpn-host 127.0.0.1 00:00
assert_status "Native activity with stop time" 0 /usr/bin/java -jar "$JAR_FILE" --native-activity 00:00
assert_status "Idle threshold requires native mode" 2 /usr/bin/java -jar "$JAR_FILE" --idle-seconds 300
assert_status "Missing idle threshold" 2 /usr/bin/java -jar "$JAR_FILE" --native-activity --idle-seconds
assert_status "Invalid idle threshold" 2 /usr/bin/java -jar "$JAR_FILE" --native-activity --idle-seconds 0
assert_status "Combined native options" 0 /usr/bin/java -jar "$JAR_FILE" --native-activity --idle-seconds 300 00:00
assert_status "Overnight Slack pause" 0 /usr/bin/java -jar "$JAR_FILE" --native-activity --slack-off-from 18:00 --slack-off-until 08:00 00:00
assert_status "Missing Slack pause end" 2 /usr/bin/java -jar "$JAR_FILE" --native-activity --slack-off-from 18:00 00:00
assert_status "Missing Slack pause start" 2 /usr/bin/java -jar "$JAR_FILE" --native-activity --slack-off-until 08:00 00:00
assert_status "Equal Slack pause times" 2 /usr/bin/java -jar "$JAR_FILE" --native-activity --slack-off-from 12:00 --slack-off-until 12:00 00:00
assert_status "Weekend-only Slack pause" 0 /usr/bin/java -jar "$JAR_FILE" --slack-off-weekends 00:00
assert_status "Missing native helper" 1 env MOUSER_NATIVE_HELPER="$TEMP_DIR/missing-helper" /usr/bin/java -jar "$JAR_FILE" --native-activity 00:00
assert_status "Denied native helper access" 1 env MOUSER_TEST_ACCESS=denied /usr/bin/java -jar "$JAR_FILE" --native-activity 00:00

ln -s /usr/bin/caffeinate "$TEMP_DIR/bin/caffeinate" || exit 1
PATH="$TEMP_DIR/bin" /usr/bin/java -jar "$JAR_FILE" --vpn-host 127.0.0.1 --native-activity --idle-seconds 1 > "$TEMP_DIR/lifecycle.log" 2>&1 &
JAVA_PID=$!

attempt=0
while [ -z "$CAFFEINATE_PID" ] && [ "$attempt" -lt 50 ] && kill -0 "$JAVA_PID" 2>/dev/null; do
    CAFFEINATE_PID=$(/usr/bin/pgrep -P "$JAVA_PID" -x caffeinate)
    if [ -z "$CAFFEINATE_PID" ]; then
        sleep 0.1
    fi
    attempt=$((attempt + 1))
done

attempt=0
while [ "$attempt" -lt 50 ]; do
    if grep -q "Could not start VPN ping" "$TEMP_DIR/lifecycle.log"; then
        break
    fi
    if ! kill -0 "$JAVA_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
    attempt=$((attempt + 1))
done

if grep -q "Could not start VPN ping" "$TEMP_DIR/lifecycle.log" && kill -0 "$JAVA_PID" 2>/dev/null; then
    printf 'PASS: Missing ping leaves Mouser active\n'
else
    fail "Missing ping leaves Mouser active"
    printf '%s\n' "$(<"$TEMP_DIR/lifecycle.log")" >&2
fi

if grep -q "Sent native zero-delta activity." "$TEMP_DIR/lifecycle.log" && grep -q "zen" "$TEMP_DIR/zen.log"; then
    printf 'PASS: Native activity uses its own helper\n'
else
    fail "Native activity uses its own helper"
    printf '%s\n' "$(<"$TEMP_DIR/lifecycle.log")" >&2
fi

if kill -0 "$JAVA_PID" 2>/dev/null; then
    kill -TERM "$JAVA_PID"
fi
wait "$JAVA_PID" 2>/dev/null
JAVA_PID=""

if [ -z "$CAFFEINATE_PID" ]; then
    fail "Caffeinate child was not found"
    printf '%s\n' "$(<"$TEMP_DIR/lifecycle.log")" >&2
else
    attempt=0
    while kill -0 "$CAFFEINATE_PID" 2>/dev/null && [ "$attempt" -lt 30 ]; do
        sleep 0.1
        attempt=$((attempt + 1))
    done
    if kill -0 "$CAFFEINATE_PID" 2>/dev/null; then
        fail "Caffeinate survived Mouser SIGTERM"
    else
        printf 'PASS: Caffeinate stops on Mouser SIGTERM\n'
        CAFFEINATE_PID=""
    fi
fi

rm -f "$TEMP_DIR/zen.log"
mkdir -p "$TEMP_DIR/pingbin"
ln -s /usr/bin/caffeinate "$TEMP_DIR/pingbin/caffeinate" || exit 1
cat > "$TEMP_DIR/pingbin/ping" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOUSER_TEST_LOG_DIR/ping.log"
EOF
chmod +x "$TEMP_DIR/pingbin/ping" || exit 1

pause_from=$(date -v-1m '+%H:%M')
pause_until=$(date -v+23H '+%H:%M')
PATH="$TEMP_DIR/pingbin" /usr/bin/java -jar "$JAR_FILE" --vpn-host 127.0.0.1 --native-activity --slack-off-from "$pause_from" --slack-off-until "$pause_until" > "$TEMP_DIR/pause-lifecycle.log" 2>&1 &
JAVA_PID=$!

attempt=0
while [ -z "$CAFFEINATE_PID" ] && [ "$attempt" -lt 50 ] && kill -0 "$JAVA_PID" 2>/dev/null; do
    CAFFEINATE_PID=$(/usr/bin/pgrep -P "$JAVA_PID" -x caffeinate)
    if [ -z "$CAFFEINATE_PID" ]; then
        sleep 0.1
    fi
    attempt=$((attempt + 1))
done

if grep -q "Slack activity paused for" "$TEMP_DIR/pause-lifecycle.log"; then
    printf 'PASS: Scheduled pause takes effect\n'
else
    fail "Scheduled pause takes effect"
    printf '%s\n' "$(<"$TEMP_DIR/pause-lifecycle.log")" >&2
fi

attempt=0
while [ ! -s "$TEMP_DIR/ping.log" ] && [ "$attempt" -lt 50 ] && kill -0 "$JAVA_PID" 2>/dev/null; do
    sleep 0.1
    attempt=$((attempt + 1))
done

if [ -s "$TEMP_DIR/ping.log" ]; then
    printf 'PASS: VPN pings continue during Slack pause\n'
else
    fail "VPN pings continue during Slack pause"
    printf '%s\n' "$(<"$TEMP_DIR/pause-lifecycle.log")" >&2
    /bin/ls -la "$TEMP_DIR/pingbin" >&2
fi

if [ ! -f "$TEMP_DIR/zen.log" ]; then
    printf 'PASS: Native activity stops during Slack pause\n'
else
    fail "Native activity stops during Slack pause"
    printf '%s\n' "$(<"$TEMP_DIR/pause-lifecycle.log")" >&2
fi

if kill -0 "$JAVA_PID" 2>/dev/null; then
    kill -TERM "$JAVA_PID"
    wait "$JAVA_PID" 2>/dev/null
else
    fail "Mouser stopped before scheduled pause test completed"
fi
JAVA_PID=""
CAFFEINATE_PID=""

if [ "$FAILURES" -ne 0 ]; then
    printf '%s test checks failed\n' "$FAILURES" >&2
    exit 1
fi

printf '%s\n' 'All integration checks passed'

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

if ! javac --release 17 -d "$TEMP_DIR/unit" "$ROOT_DIR/src/Mouser.java" "$ROOT_DIR/test/MouserTest.java"; then
    exit 1
fi
if ! java -cp "$TEMP_DIR/unit" MouserTest; then
    fail "Unit tests"
fi

if ! javac --release 17 -d "$TEMP_DIR/app" "$ROOT_DIR/src/Mouser.java"; then
    exit 1
fi
if ! jar cfm "$TEMP_DIR/Mouser.jar" "$ROOT_DIR/out/MANIFEST.MF" -C "$TEMP_DIR/app" Mouser.class; then
    exit 1
fi

JAR_FILE="$TEMP_DIR/Mouser.jar"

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

ln -s /usr/bin/caffeinate "$TEMP_DIR/bin/caffeinate" || exit 1
PATH="$TEMP_DIR/bin" /usr/bin/java -jar "$JAR_FILE" --vpn-host 127.0.0.1 > "$TEMP_DIR/lifecycle.log" 2>&1 &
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

if [ "$FAILURES" -ne 0 ]; then
    printf '%s test checks failed\n' "$FAILURES" >&2
    exit 1
fi

printf '%s\n' 'All integration checks passed'

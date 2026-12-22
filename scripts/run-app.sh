#!/usr/bin/env bash
# Launch only the signed Looped Whisper app.
# xcodebuild also produces an unsigned copy in DerivedData with the same
# bundle id. If Launch Services starts that copy, TCC prompts fail and
# previously granted permissions no longer match.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FOREGROUND=0
if [[ "${1:-}" == "--foreground" ]]; then
    FOREGROUND=1
    shift
fi

if [[ "${WHISPER_LAB:-0}" == "1" ]]; then
    APP="$ROOT/build/VTypeLab.app"
    BUNDLE_ID="com.looped.whisper.lab"
    EXEC_NAME="VType"
elif [[ "${WHISPER_DEV:-0}" == "1" ]]; then
    APP="$ROOT/build/LoopedWhisperDev.app"
    BUNDLE_ID="com.looped.whisper.dev"
    EXEC_NAME="LoopedWhisper"
else
    APP="$ROOT/build/VType.app"
    LEGACY_APP="$ROOT/build/LoopedWhisper.app"
    BUNDLE_ID="com.looped.whisper"
    EXEC_NAME="LoopedWhisper"
fi
BIN="$APP/Contents/MacOS/$EXEC_NAME"
DERIVED_APP="$ROOT/build/DerivedData/Build/Products/Release/LoopedWhisper.app"
DERIVED_DEBUG="$ROOT/build/DerivedData/Build/Products/Debug/LoopedWhisper.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

[[ -d "$APP" ]] || { echo "✗ Signed app not found at $APP. Run make build first."; exit 1; }
[[ -x "$BIN" ]] || { echo "✗ Signed executable missing: $BIN"; exit 1; }

IDENTIFIER="$(codesign -dv "$APP" 2>&1 | sed -n 's/^Identifier=//p')"
REQUIREMENT="$(codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^designated => //p')"
if [[ "$IDENTIFIER" != "$BUNDLE_ID" ]]; then
    echo "✗ Signed app identifier is '$IDENTIFIER', expected '$BUNDLE_ID'."
    exit 1
fi
if [[ "$REQUIREMENT" == cdhash* || -z "$REQUIREMENT" ]]; then
    echo "✗ Designated requirement is not stable: ${REQUIREMENT:-missing}"
    echo "  Rebuild with a stable signing identity so permissions can persist."
    exit 1
fi

# Daily-use VType must keep running. Verification builds never quit it.
PERSONAL_BIN="$ROOT/build/VType.app/Contents/MacOS/LoopedWhisper"
personal_running() {
    pgrep -f "$PERSONAL_BIN" >/dev/null 2>&1
}

# Stop only this flavor. The personal VType.app and the multiuser Dev app
# share the executable name LoopedWhisper, so a blanket pkill would quit
# the daily-use copy.
running_pids() {
    pgrep -f "$BIN" || true
}
if [[ -n "$(running_pids)" ]]; then
    echo "Quitting running ${BUNDLE_ID}..."
    osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [[ -z "$(running_pids)" ]] && break
        sleep 0.2
    done
    if [[ -n "$(running_pids)" ]]; then
        pkill -f "$BIN" || true
        sleep 0.3
    fi
fi

if [[ -x "$LSREGISTER" ]]; then
    [[ -d "$DERIVED_APP" ]] && "$LSREGISTER" -u "$DERIVED_APP" >/dev/null 2>&1 || true
    [[ -d "$DERIVED_DEBUG" ]] && "$LSREGISTER" -u "$DERIVED_DEBUG" >/dev/null 2>&1 || true
    [[ -n "${LEGACY_APP:-}" && -d "$LEGACY_APP" ]] && "$LSREGISTER" -u "$LEGACY_APP" >/dev/null 2>&1 || true
    "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true
fi

if [[ "$BUNDLE_ID" != "com.looped.whisper" ]] && personal_running; then
    echo "▶ Personal VType is running. Leaving it untouched."
    echo "  This verification build will pause Fn so the two apps do not share the key."
    echo "  Use ⌃⌥D or the menu to dictate in the verification build."
fi

echo "Launching signed app: $APP"
echo "  identifier: $IDENTIFIER"
echo "  requirement: $REQUIREMENT"

if [[ "$FOREGROUND" == "1" ]]; then
    exec "$BIN"
fi

open "$APP"

# Confirm Launch Services started the signed bundle, not DerivedData.
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    PID="$(pgrep -f "$BIN" | head -1 || true)"
    if [[ -n "$PID" ]]; then
        RUNNING="$(ps -p "$PID" -o command=)"
        if [[ "$RUNNING" == "$BIN"* ]]; then
            echo "✓ Running pid $PID from signed app"
            exit 0
        fi
        echo "✗ Started unexpected binary: $RUNNING"
        exit 1
    fi
    sleep 0.2
done

echo "✗ App did not start"
exit 1

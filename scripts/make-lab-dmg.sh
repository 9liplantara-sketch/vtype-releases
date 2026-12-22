#!/usr/bin/env bash
# Packages the lab distribution build as a DMG for another Mac.
# Does not upload, publish, or replace personal VType.app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/VTypeLab.app"
OUT_DIR="$ROOT/build"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ -z "$VERSION" ]]; then
    VERSION="$(python3 -c "import json;print(json.load(open('$ROOT/package.json'))['version'])")"
fi
STAGE="$OUT_DIR/dmg-stage-lab"
DMG="$OUT_DIR/VType-Lab-${VERSION}.dmg"

if [[ ! -d "$APP" ]]; then
    echo "✗ $APP がありません。先に make build-lab を実行してください。"
    exit 1
fi

IDENTIFIER="$(codesign -dv "$APP" 2>&1 | sed -n 's/^Identifier=//p')"
if [[ "$IDENTIFIER" != "com.looped.whisper.lab" ]]; then
    echo "✗ 配布用アプリの識別子が lab ではありません: ${IDENTIFIER:-unknown}"
    exit 1
fi

RELAY_URL="$(/usr/libexec/PlistBuddy -c 'Print :VTypeRelayBaseURL' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ -z "$RELAY_URL" ]]; then
    echo "✗ 中継URLが未設定です。VTYPE_RELAY_BASE_URL を付けて作り直してください。"
    exit 1
fi

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/VType.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "VType" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

IDENTITY="${WHISPER_SIGN_ID:-}"
if [[ -z "$IDENTITY" && -f "$ROOT/build/.whisper-lab-sign-identity" ]]; then
    IDENTITY="$(tr -d '\n' < "$ROOT/build/.whisper-lab-sign-identity")"
fi
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)"
fi
if [[ -n "$IDENTITY" ]] && security find-identity -p codesigning 2>/dev/null | grep -Fq "$IDENTITY"; then
    SIGN_FLAGS=(--force --sign "$IDENTITY")
    if [[ "$IDENTITY" == *"Developer ID"* ]]; then
        SIGN_FLAGS+=(--timestamp)
    fi
    codesign "${SIGN_FLAGS[@]}" "$DMG"
    echo "▶ Signed DMG with $IDENTITY"
else
    echo "▶ DMG is unsigned. Developer ID が入ると署名します。"
fi

echo "✓ $DMG"

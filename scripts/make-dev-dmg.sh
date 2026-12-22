#!/usr/bin/env bash
# Packages the isolated multiuser build as a local DMG.
# Does not upload, notarize, or replace the personal VType.app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/LoopedWhisperDev.app"
OUT_DIR="$ROOT/build"
VERSION="$(python3 -c "import json;print(json.load(open('$ROOT/package.json'))['version'])")"
STAGE="$OUT_DIR/dmg-stage-dev"

if [[ ! -d "$APP" ]]; then
    echo "✗ $APP がありません。先に make build-dev を実行してください。"
    exit 1
fi

LOCAL_ONLY=0
if strings "$APP/Contents/MacOS/LoopedWhisper" | grep -F "http://127.0.0.1:8787" >/dev/null; then
    LOCAL_ONLY=1
fi

if [[ "$LOCAL_ONLY" == "1" ]]; then
    DMG="$OUT_DIR/VType-Dev-${VERSION}-local.dmg"
    echo "▶ ローカル中継向けの検証用DMGを作ります。他のMacへの配布には使いません。"
else
    DMG="$OUT_DIR/VType-Dev-${VERSION}.dmg"
fi

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/VType (Dev).app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "VType (Dev)" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
echo "✓ $DMG"

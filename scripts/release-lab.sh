#!/usr/bin/env bash
# Repeatable lab distribution:
#   build → Developer ID sign → DMG → notarize → staple → Gatekeeper verify → archive
# Does not publish the lab site, enable the download button, push git, or replace
# personal VType 0.1.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RELAY_URL="${VTYPE_RELAY_BASE_URL:-https://vtype-relay.9liplant-ara.workers.dev}"
APP="$ROOT/build/VTypeLab.app"
ARCHIVE_ROOT="$ROOT/build/releases"
STABLE_LINK="$ARCHIVE_ROOT/stable"
PERSONAL_APP="$ROOT/build/VType.app"
PERSONAL_MTIME_BEFORE=""
if [[ -d "$PERSONAL_APP" ]]; then
    PERSONAL_MTIME_BEFORE="$(stat -f '%m' "$PERSONAL_APP")"
fi

need_devid() {
    local identity
    identity="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)"
    if [[ -z "$identity" ]]; then
        echo "✗ Developer ID Application 証明書が Keychain にありません。"
        exit 1
    fi
    printf '%s\n' "$identity"
}

notary_args() {
    if [[ -n "${NOTARY_KEY:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER:-}" ]]; then
        printf '%s\n' --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER"
        return
    fi
    if [[ -n "${APPLE_ID:-}" && -n "${AC_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
        printf '%s\n' --apple-id "$APPLE_ID" --password "$AC_PASSWORD" --team-id "$APPLE_TEAM_ID"
        return
    fi
    if [[ -n "${VTYPE_NOTARY_PROFILE:-}" ]]; then
        printf '%s\n' --keychain-profile "$VTYPE_NOTARY_PROFILE"
        return
    fi
    if xcrun notarytool history --keychain-profile VTYPE_NOTARY >/dev/null 2>&1; then
        printf '%s\n' --keychain-profile VTYPE_NOTARY
        return
    fi
    echo "✗ 公証用の認証情報がありません。"
    echo "  App Store Connect APIキー: NOTARY_KEY, NOTARY_KEY_ID, NOTARY_ISSUER"
    echo "  または Apple ID: APPLE_ID, AC_PASSWORD, APPLE_TEAM_ID"
    echo "  または notarytool store-credentials で作った VTYPE_NOTARY_PROFILE"
    exit 1
}

IDENTITY="$(need_devid)"
echo "▶ Developer ID: $IDENTITY"

echo "▶ Building lab app"
# Distribution archives must not inherit the local verification feed.
# Pass VTYPE_SPARKLE_FEED_URL when the HTTPS appcast is ready to publish.
WHISPER_LAB=1 WHISPER_SIGN_ID="$IDENTITY" VTYPE_RELAY_BASE_URL="$RELAY_URL" \
    VTYPE_SPARKLE_FEED_URL="${VTYPE_SPARKLE_FEED_URL:-}" \
    "$ROOT/scripts/build-app.sh" release

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="$ROOT/build/VType-Lab-${VERSION}.dmg"
ARCHIVE_DIR="$ARCHIVE_ROOT/${VERSION}"
if [[ "$VERSION" == "0.1.0" || "$VERSION" == "0.1.1" || "$VERSION" == "0.1.2" ]]; then
    echo "✗ 公開済みアーカイブ $VERSION は上書きしません。"
    exit 1
fi

echo "▶ Checking hardened runtime and entitlements"
codesign -dv --verbose=2 "$APP" 2>&1 | grep -E 'Identifier=|TeamIdentifier=|Runtime Version=|Timestamp='
codesign -d --entitlements :- "$APP" 2>/dev/null | grep -E 'audio-input|network.client|network.server'
codesign --verify --deep --strict "$APP"

echo "▶ Creating and signing DMG"
"$ROOT/scripts/make-lab-dmg.sh"

echo "▶ Notarizing DMG"
NOTARY_ARGV=()
while IFS= read -r line; do
    NOTARY_ARGV+=("$line")
done < <(notary_args)
SUBMIT_JSON="$(xcrun notarytool submit "$DMG" "${NOTARY_ARGV[@]}" --wait --output-format json)"
STATUS="$(printf '%s' "$SUBMIT_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))')"
SUB_ID="$(printf '%s' "$SUBMIT_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')"
echo "▶ Notarization status: $STATUS ($SUB_ID)"
if [[ "$STATUS" != "Accepted" ]]; then
    xcrun notarytool log "$SUB_ID" "${NOTARY_ARGV[@]}" || true
    exit 1
fi

echo "▶ Stapling tickets"
xcrun stapler staple "$APP"
xcrun stapler staple "$DMG"

echo "▶ Gatekeeper verification"
spctl --assess --type execute --verbose=4 "$APP"
spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG"
xcrun stapler validate "$APP"
xcrun stapler validate "$DMG"

echo "▶ Creating update zip from the stapled app"
ZIP="$ARCHIVE_DIR/VType-Lab-${VERSION}.zip"
mkdir -p "$ARCHIVE_DIR"
STAGE_ZIP="$ROOT/build/zip-stage-lab"
rm -rf "$STAGE_ZIP" "$ZIP"
mkdir -p "$STAGE_ZIP"
cp -R "$APP" "$STAGE_ZIP/VType.app"
ditto -c -k --keepParent "$STAGE_ZIP/VType.app" "$ZIP"
rm -rf "$STAGE_ZIP"

echo "▶ Archiving $VERSION"
rm -rf "$ARCHIVE_DIR/VTypeLab.app"
cp -R "$APP" "$ARCHIVE_DIR/VTypeLab.app"
cp "$DMG" "$ARCHIVE_DIR/VType-Lab-${VERSION}.dmg"
(
    cd "$ARCHIVE_DIR"
    shasum -a 256 "VType-Lab-${VERSION}.dmg" "VType-Lab-${VERSION}.zip" > SHA256SUMS
)
cp "$ARCHIVE_DIR/SHA256SUMS" "$ARCHIVE_DIR/SHA256"
if [[ "${VTYPE_PROMOTE:-0}" == "1" ]]; then
    printf '%s\n' "$VERSION" > "$ARCHIVE_ROOT/latest"
    if [[ ! -e "$STABLE_LINK" ]]; then
        ln -s "$VERSION" "$STABLE_LINK"
    fi
else
    echo "▶ latest/stable は確認まで据え置き: latest=$(cat "$ARCHIVE_ROOT/latest" 2>/dev/null || echo none) stable=$(readlink "$STABLE_LINK" 2>/dev/null || echo none)"
fi

if [[ -n "$PERSONAL_MTIME_BEFORE" ]]; then
    PERSONAL_MTIME_AFTER="$(stat -f '%m' "$PERSONAL_APP")"
    if [[ "$PERSONAL_MTIME_BEFORE" != "$PERSONAL_MTIME_AFTER" ]]; then
        echo "✗ Personal VType 0.1 の更新時刻が変わりました。"
        exit 1
    fi
fi

echo "✓ Release ready: $ARCHIVE_DIR/VType-Lab-${VERSION}.dmg"
echo "  Update zip: $ZIP"
echo "  Current stable: $(readlink "$STABLE_LINK" 2>/dev/null || echo "$VERSION")"
echo "  Roll back with: ./scripts/rollback-lab.sh <version>"
echo "  GitHub Releases への配置と vtype-releases の作成は、確認後に行います。"

#!/usr/bin/env bash
# Builds Looped Whisper as a proper macOS .app via Xcode (xcodebuild), then
# codesigns it. Building with Xcode (rather than `swift build` + hand-assembly)
# is required so SwiftPM dependency resource bundles (KeyboardShortcuts, etc.)
# are embedded into Contents/Resources where `Bundle.module` can find them —
# otherwise the app traps (EXC_BREAKPOINT) the moment that code runs.
set -euo pipefail

CONFIG_ARG="${1:-release}"
case "$CONFIG_ARG" in
    debug) CONFIGURATION="Debug" ;;
    *)     CONFIGURATION="Release" ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EXEC_NAME="LoopedWhisper"
DERIVED="$ROOT/build/DerivedData"

# Flavor:
# - WHISPER_DEV=1  isolated local verification build
# - WHISPER_LAB=1  distribution build for other lab Macs
# Personal VType 0.1 stays on com.looped.whisper / build/VType.app.
if [[ "${WHISPER_LAB:-0}" == "1" ]]; then
    BUNDLE_ID="com.looped.whisper.lab"
    DISPLAY_NAME="VType"
    APP="$ROOT/build/VTypeLab.app"
    echo "▶ LAB flavor: $BUNDLE_ID"
elif [[ "${WHISPER_DEV:-0}" == "1" ]]; then
    BUNDLE_ID="com.looped.whisper.dev"
    DISPLAY_NAME="VType (Dev)"
    APP="$ROOT/build/LoopedWhisperDev.app"
    echo "▶ DEV flavor: $BUNDLE_ID"
else
    BUNDLE_ID="com.looped.whisper"
    DISPLAY_NAME="VType"
    APP="$ROOT/build/VType.app"
fi

# 1. App icon (generate .icns from the source PNG so xcodebuild can embed it).
if [[ -f "$ROOT/Resources/AppIcon.png" ]]; then
    "$ROOT/scripts/make-icon.sh" >/dev/null || true
fi

# 2. Generate the Xcode project from project.yml.
echo "▶ Generating Xcode project…"
( cd "$ROOT" && xcodegen generate --quiet )

# 3. Build (without signing — we sign separately below so the same logic works
#    for the local self-signed identity and the CI Developer ID).
echo "▶ Building ($CONFIGURATION) with xcodebuild…"
xcodebuild \
    -project "$ROOT/LoopedWhisper.xcodeproj" \
    -scheme LoopedWhisper \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED" \
    PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
    ENABLE_DEBUG_DYLIB=NO \
    CODE_SIGNING_ALLOWED=NO \
    build | (xcbeautify 2>/dev/null || cat) | tail -5

BUILT_APP="$DERIVED/Build/Products/$CONFIGURATION/LoopedWhisper.app"
[[ -d "$BUILT_APP" ]] || { echo "✗ Build product not found at $BUILT_APP"; exit 1; }

echo "▶ Staging $APP …"
rm -rf "$APP"
mkdir -p "$ROOT/build"
cp -R "$BUILT_APP" "$APP"
# The previous bundle name must not stay registered beside VType.app.
if [[ "$APP" == "$ROOT/build/VType.app" && -d "$ROOT/build/LoopedWhisper.app" ]]; then
    rm -rf "$ROOT/build/LoopedWhisper.app"
fi

# 4. Version is single-sourced from package.json (managed by changesets).
if [[ -f "$ROOT/package.json" ]]; then
    VERSION="$(python3 -c "import json;print(json.load(open('$ROOT/package.json'))['version'])")"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
    echo "▶ Version $VERSION (from package.json)"
fi

# 4a. Dev/Lab flavor: distinguish the name everywhere (Info.plist + localized strings).
if [[ "${WHISPER_DEV:-0}" == "1" || "${WHISPER_LAB:-0}" == "1" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleName $DISPLAY_NAME" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $DISPLAY_NAME" "$APP/Contents/Info.plist"
    for STRINGS in \
        "$APP/Contents/Resources/en.lproj/InfoPlist.strings" \
        "$APP/Contents/Resources/ja.lproj/InfoPlist.strings"; do
        if [[ -f "$STRINGS" ]]; then
            printf '"CFBundleDisplayName" = "%s";\n"CFBundleName" = "%s";\n' "$DISPLAY_NAME" "$DISPLAY_NAME" > "$STRINGS"
        fi
    done
fi
if [[ "${WHISPER_LAB:-0}" == "1" ]]; then
    RELAY_URL="${VTYPE_RELAY_BASE_URL:-}"
    /usr/libexec/PlistBuddy -c "Set :VTypeRelayBaseURL $RELAY_URL" "$APP/Contents/Info.plist" \
        || /usr/libexec/PlistBuddy -c "Add :VTypeRelayBaseURL string $RELAY_URL" "$APP/Contents/Info.plist"
    # Input Monitoring names the process in the system prompt and Settings
    # list. Keep the lab executable aligned with the VType name members see.
    if [[ -x "$APP/Contents/MacOS/LoopedWhisper" && ! -e "$APP/Contents/MacOS/VType" ]]; then
        mv "$APP/Contents/MacOS/LoopedWhisper" "$APP/Contents/MacOS/VType"
    fi
    /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable VType" "$APP/Contents/Info.plist"
fi

# Lab/dev Sparkle feed. Personal VType does not receive these keys.
if [[ "${WHISPER_DEV:-0}" == "1" || "${WHISPER_LAB:-0}" == "1" ]]; then
    SPARKLE_FRAMEWORK=""
    if [[ -d "$APP/Contents/Frameworks/Sparkle.framework" ]]; then
        SPARKLE_FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
    else
        SPARKLE_FRAMEWORK="$(find "$DERIVED/Build/Products/$CONFIGURATION" -name Sparkle.framework -type d | head -1)"
        if [[ -n "$SPARKLE_FRAMEWORK" ]]; then
            mkdir -p "$APP/Contents/Frameworks"
            rm -rf "$APP/Contents/Frameworks/Sparkle.framework"
            cp -R "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/Sparkle.framework"
        fi
    fi
    FEED_URL="${VTYPE_SPARKLE_FEED_URL-http://127.0.0.1:8792/appcast.xml}"
    PUBLIC_KEY="${VTYPE_SPARKLE_PUBLIC_KEY:-}"
    if [[ -z "$PUBLIC_KEY" && -f "$ROOT/build/sparkle/eddsa-public.key" ]]; then
        PUBLIC_KEY="$(tr -d '\n' < "$ROOT/build/sparkle/eddsa-public.key")"
    fi
    /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
    if [[ -n "$FEED_URL" ]]; then
        /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $FEED_URL" "$APP/Contents/Info.plist"
        echo "▶ Sparkle feed $FEED_URL"
    else
        echo "▶ Sparkle feed omitted until the HTTPS appcast is published"
    fi
    if [[ -n "$PUBLIC_KEY" ]]; then
        /usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
        /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $PUBLIC_KEY" "$APP/Contents/Info.plist"
    fi
    /usr/libexec/PlistBuddy -c "Delete :SUEnableAutomaticChecks" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :SUEnableAutomaticChecks bool true" "$APP/Contents/Info.plist"
    GOOGLE_CLIENT_ID="${VTYPE_GOOGLE_CLIENT_ID:-}"
    GOOGLE_CLIENT_SECRET="${VTYPE_GOOGLE_CLIENT_SECRET:-}"
    if [[ -f "$ROOT/build/google-oauth-desktop.json" ]]; then
        if [[ -z "$GOOGLE_CLIENT_ID" ]]; then
            GOOGLE_CLIENT_ID="$(python3 -c "import json;print(json.load(open('$ROOT/build/google-oauth-desktop.json'))['installed']['client_id'])")"
        fi
        if [[ -z "$GOOGLE_CLIENT_SECRET" ]]; then
            GOOGLE_CLIENT_SECRET="$(python3 -c "import json;print(json.load(open('$ROOT/build/google-oauth-desktop.json'))['installed']['client_secret'])")"
        fi
    elif [[ -z "$GOOGLE_CLIENT_ID" && -f "$ROOT/build/google-client-id.txt" ]]; then
        GOOGLE_CLIENT_ID="$(tr -d '\n' < "$ROOT/build/google-client-id.txt")"
    fi
    if [[ -n "$GOOGLE_CLIENT_ID" ]]; then
        /usr/libexec/PlistBuddy -c "Delete :VTypeGoogleClientID" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
        /usr/libexec/PlistBuddy -c "Add :VTypeGoogleClientID string $GOOGLE_CLIENT_ID" "$APP/Contents/Info.plist"
    fi
    if [[ -n "$GOOGLE_CLIENT_SECRET" ]]; then
        /usr/libexec/PlistBuddy -c "Delete :VTypeGoogleClientSecret" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true
        /usr/libexec/PlistBuddy -c "Add :VTypeGoogleClientSecret string $GOOGLE_CLIENT_SECRET" "$APP/Contents/Info.plist"
    fi
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 0.1.3" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 3" "$APP/Contents/Info.plist"
fi

# 5. Codesign. Hardened runtime + audio-input entitlement (required for the mic
#    prompt). TCC keeps Accessibility / Input Monitoring / Microphone grants
#    only when Bundle ID + designated requirement stay the same across rebuilds.
#    Ad-hoc signing (`-`) changes that requirement every time.
#    Keep the identity stable: WHISPER_SIGN_ID, then the identity used last
#    time, then Apple Development, then Developer ID, then the local self-signed
#    cert. Switching identity (for example Apple Development -> Developer ID)
#    requires one fresh permission grant.
SIGN_FLAGS=()
IDENTITY=""
# Personal and lab builds keep separate identity pins so a Developer ID
# distribution build cannot change the daily-use VType 0.1 signature.
if [[ "${WHISPER_LAB:-0}" == "1" ]]; then
    IDENTITY_PIN="$ROOT/build/.whisper-lab-sign-identity"
else
    IDENTITY_PIN="$ROOT/build/.whisper-sign-identity"
fi
identity_available() {
    local name="$1"
    [[ -n "$name" ]] && security find-identity -p codesigning 2>/dev/null | grep -Fq "$name"
}
if [[ -n "${WHISPER_SIGN_ID:-}" ]]; then
    IDENTITY="$WHISPER_SIGN_ID"
elif [[ -f "$IDENTITY_PIN" ]]; then
    PINNED="$(tr -d '\n' < "$IDENTITY_PIN")"
    if identity_available "$PINNED"; then
        IDENTITY="$PINNED"
    fi
fi
# Lab distribution builds prefer Developer ID so later updates keep the same
# Gatekeeper and TCC requirement. Personal 0.1 still prefers Apple Development.
if [[ "${WHISPER_LAB:-0}" == "1" ]]; then
    if [[ -z "$IDENTITY" ]]; then
        IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)"
    fi
    if [[ -z "$IDENTITY" ]]; then
        IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)"
    fi
else
    if [[ -z "$IDENTITY" ]]; then
        IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)"
    fi
    if [[ -z "$IDENTITY" ]]; then
        IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)"
    fi
fi
if [[ -z "$IDENTITY" ]] && identity_available "Looped Whisper Dev"; then
    IDENTITY="Looped Whisper Dev"
fi
if identity_available "$IDENTITY"; then
    echo "▶ Codesigning with stable identity: $IDENTITY"
    # Notarization REQUIRES a secure timestamp (Developer ID only).
    if [[ "$IDENTITY" == *"Developer ID"* ]]; then
        SIGN_FLAGS+=(--timestamp)
        echo "  (adding secure timestamp for notarization)"
    fi
else
    IDENTITY="-"
    echo "▶ Codesigning (ad-hoc — permissions will not survive the next rebuild)"
    echo "  Install an Apple Development certificate, or run scripts/dev-cert.sh."
fi

# Sign nested code inside-out: resource bundles, dylibs (e.g. the debug-dylib in
# Debug builds), and frameworks must be signed with the SAME identity as the app,
# or dyld rejects them ("different Team IDs").
shopt -s nullglob
if [[ -d "$APP/Contents/Frameworks/Sparkle.framework" ]]; then
    SPARKLE_VERSION="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
    for nested in \
        "$SPARKLE_VERSION/XPCServices/"*.xpc \
        "$SPARKLE_VERSION/Autoupdate" \
        "$SPARKLE_VERSION/Updater.app" \
        "$APP/Contents/Frameworks/Sparkle.framework"; do
        if [[ -e "$nested" ]]; then
            codesign --force --options runtime --sign "$IDENTITY" ${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"} "$nested"
        fi
    done
fi
for nested in \
    "$APP/Contents/Resources/"*.bundle \
    "$APP/Contents/MacOS/"*.dylib \
    "$APP/Contents/Frameworks/"*.dylib \
    "$APP/Contents/Frameworks/"*.framework; do
    codesign --force --options runtime --sign "$IDENTITY" ${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"} "$nested"
done
shopt -u nullglob
codesign --force --sign "$IDENTITY" \
    --identifier "$BUNDLE_ID" \
    --options runtime \
    ${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"} \
    --entitlements "$ROOT/Resources/LoopedWhisper.entitlements" \
    "$APP"

# A stable identity must produce a certificate-based requirement. A cdhash-only
# requirement changes on every rebuild and silently drops TCC grants.
SIGNED_ID="$(codesign -dv "$APP" 2>&1 | sed -n 's/^Identifier=//p')"
TEAM_ID="$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
REQUIREMENT="$(codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^designated => //p')"
if [[ "$SIGNED_ID" != "$BUNDLE_ID" ]]; then
    echo "✗ Signed identifier is '$SIGNED_ID', expected '$BUNDLE_ID'."
    exit 1
fi
if [[ "$IDENTITY" != "-" ]]; then
    if [[ "$REQUIREMENT" == cdhash* || -z "$REQUIREMENT" ]]; then
        echo "✗ Designated requirement is cdhash-only; permissions would not persist."
        exit 1
    fi
    if [[ "$IDENTITY" == "Apple Development:"* || "$IDENTITY" == "Developer ID Application:"* ]]; then
        if [[ -z "$TEAM_ID" || "$TEAM_ID" == "not set" ]]; then
            echo "✗ Team ID missing after signing with $IDENTITY."
            exit 1
        fi
    fi
    mkdir -p "$ROOT/build"
    printf '%s\n' "$IDENTITY" > "$IDENTITY_PIN"
    echo "▶ Team ID: ${TEAM_ID:-none}"
    echo "▶ Designated requirement: $REQUIREMENT"
fi

# xcodebuild leaves an unsigned copy in DerivedData. Launch Services can start
# that copy instead of the signed app, and macOS then refuses the microphone
# prompt because the code signature does not validate.
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -u "$BUILT_APP" >/dev/null 2>&1 || true
    "$LSREGISTER" -f "$APP" >/dev/null 2>&1 || true
fi

echo "✓ Built $APP"
if [[ "${WHISPER_LAB:-0}" == "1" ]]; then
    echo "  Run with: open \"$APP\"   (or: \"$APP/Contents/MacOS/VType\" for logs)"
else
    echo "  Run with: open \"$APP\"   (or: \"$APP/Contents/MacOS/$EXEC_NAME\" for logs)"
fi

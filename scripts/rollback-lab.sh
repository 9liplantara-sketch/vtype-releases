#!/usr/bin/env bash
# Restores a previously archived notarized lab DMG as the current distribution file.
# Does not publish, push, or replace personal VType 0.1.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCHIVE_ROOT="$ROOT/build/releases"
VERSION="${1:-}"

if [[ -z "$VERSION" ]]; then
    echo "Usage: ./scripts/rollback-lab.sh <version>|stable"
    echo "Archived versions:"
    ls -1 "$ARCHIVE_ROOT" 2>/dev/null | grep -E '^[0-9]' || echo "  (none)"
    exit 1
fi

if [[ "$VERSION" == "stable" ]]; then
    VERSION="$(readlink "$ARCHIVE_ROOT/stable" 2>/dev/null || true)"
fi
if [[ -z "$VERSION" || ! -f "$ARCHIVE_ROOT/$VERSION/VType-Lab-${VERSION}.dmg" ]]; then
    echo "✗ 指定した安定版がありません: ${VERSION:-unknown}"
    exit 1
fi

SRC="$ARCHIVE_ROOT/$VERSION/VType-Lab-${VERSION}.dmg"
DEST="$ROOT/build/VType-Lab-${VERSION}.dmg"
cp "$SRC" "$DEST"
if [[ -f "$ARCHIVE_ROOT/$VERSION/VType-Lab-${VERSION}.zip" ]]; then
    cp "$ARCHIVE_ROOT/$VERSION/VType-Lab-${VERSION}.zip" "$ROOT/build/VType-Lab-${VERSION}.zip"
fi
ln -sfn "$VERSION" "$ARCHIVE_ROOT/stable"
printf '%s\n' "$VERSION" > "$ARCHIVE_ROOT/current"

echo "▶ Verifying restored DMG"
xcrun stapler validate "$DEST"
spctl --assess --type open --context context:primary-signature --verbose=4 "$DEST"
echo "✓ Restored $DEST"
echo "  Current stable is now $VERSION"
echo "  GitHub Releases 上の差し替えは、確認後に行います。"

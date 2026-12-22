#!/usr/bin/env bash
# Creates a local Sparkle EdDSA keypair for lab verification.
# The private key stays in the login Keychain. The public key is written under
# build/sparkle/, which is gitignored with the rest of build/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/sparkle"
mkdir -p "$OUT"

GENERATE=""
for candidate in \
    "$ROOT/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys" \
    "$HOME/Library/Developer/Xcode/DerivedData/"*/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys; do
    if [[ -x "$candidate" ]]; then
        GENERATE="$candidate"
        break
    fi
done
if [[ -z "$GENERATE" ]]; then
    echo "✗ Sparkle generate_keys が見つかりません。先に研究室ビルドでパッケージを解決してください。"
    exit 1
fi

echo "▶ Generating or reading the Sparkle EdDSA key"
KEY_OUTPUT="$("$GENERATE")"
PUBLIC_KEY="$(printf '%s\n' "$KEY_OUTPUT" | sed -n 's/.*<string>\(.*\)<\/string>.*/\1/p' | tail -1)"
if [[ -z "$PUBLIC_KEY" ]]; then
    PUBLIC_KEY="$(printf '%s\n' "$KEY_OUTPUT" | awk '/^[A-Za-z0-9+\/=]{40,}$/ { print; exit }')"
fi
if [[ -z "$PUBLIC_KEY" ]]; then
    echo "$KEY_OUTPUT"
    echo "✗ 公開鍵を読み取れませんでした。"
    exit 1
fi
printf '%s\n' "$PUBLIC_KEY" > "$OUT/eddsa-public.key"
echo "▶ Public key saved to build/sparkle/eddsa-public.key"

#!/usr/bin/env bash
# Restores the last known-good Vercel production deployment for the lab API.
# Does not change Worker code, budget caps, personal VType, or the lab site.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${1:-}"
API="https://ta-rabo-works.vercel.app"

if [[ -z "$TARGET" ]]; then
    echo "Usage: ./scripts/rollback-vtype-api.sh <deployment-url-or-id>"
    echo "Example: ./scripts/rollback-vtype-api.sh dpl_4GvvjEcDU9q3ous5Q8L3wcEDxHkC"
    echo "After rollback, this script checks required endpoints. Health alone is not enough."
    exit 1
fi

echo "▶ Rolling Vercel production alias back to $TARGET"
npx vercel rollback "$TARGET" --yes

echo "▶ Checking required API endpoints"
python3 "$ROOT/scripts/check-vtype-compat.py"

echo "▶ Confirming ledgerSnapshot is not 404"
STATUS="$(/usr/bin/curl -sS -o /tmp/vtype-rollback-snapshot.json -w '%{http_code}' \
    -A 'VType-Lab/compat-check' \
    "$API/api/vtype?action=ledgerSnapshot")"
echo "ledgerSnapshot $STATUS"
if [[ "$STATUS" == "404" ]]; then
    echo "✗ ledgerSnapshot is still missing after rollback"
    exit 1
fi
echo "✓ API rollback checks passed. Run with --auth --wait-ttl before declaring recovery."

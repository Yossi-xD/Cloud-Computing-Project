#!/usr/bin/env bash
# Create a synthetic JSON-ish file larger than SCAN_MAX_BYTES (default 1 MiB).
# Not committed — generated on demand for the oversized demo scenario.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../scripts/scan-policy.sh
source "$ROOT/scripts/config.sh"
source "$ROOT/scripts/scan-policy.sh"
OUT_DIR="$(cd "$(dirname "$0")" && pwd)/generated"
mkdir -p "$OUT_DIR"
OUT="$OUT_DIR/12-oversized.json"
# Target: SCAN_MAX_BYTES + 1 KiB of padding inside a JSON string field.
pad=$((SCAN_MAX_BYTES + 1024))
{
  printf '{"test_id":"T-DEMO-OVERSIZE","lab_id":"LAB-07","patient_id":"P-SYN-10012","test_type":"CBC","sampled_at":"2026-12-14T10:15:00Z","results":[{"code":"HGB","value":13.4,"unit":"g/dL"}],"pad":"'
  # shellcheck disable=SC2183
  printf '%*s' "$pad" '' | tr ' ' 'x'
  printf '"}'
} >"$OUT"
chmod 600 "$OUT"
echo "$OUT"

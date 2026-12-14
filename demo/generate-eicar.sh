#!/usr/bin/env bash
# Build the standard EICAR anti-malware test file locally (not stored in Git).
# See https://www.eicar.org/ — this is a harmless COM test string for AV engines.
set -euo pipefail
OUT_DIR="$(cd "$(dirname "$0")" && pwd)/generated"
mkdir -p "$OUT_DIR"
OUT="$OUT_DIR/02-eicar.com"
# Assembled from parts so the full signature is not a single committed literal.
p1='X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR'
p2='-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*'
printf '%s%s' "$p1" "$p2" >"$OUT"
chmod 600 "$OUT"
echo "$OUT"

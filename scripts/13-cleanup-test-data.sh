#!/usr/bin/env bash
# Step 13: remove the files our permission tests left behind, so the demo starts empty.
# Only removes test files:  T-<digits>.json, T-<digits>-ok/-bad/-http.json, T-0001.json,
# and scanner/test-*.log in the log bucket. Every version is removed (not only hidden).
# S3 access logs (access-logs/) are evidence and are never touched.
#
#   ./13-cleanup-test-data.sh        -> only shows what would be removed
#   ./13-cleanup-test-data.sh --yes  -> removes it (admin only: the bucket rules allow no one else)
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh

DO_IT="${1:-}"
TOTAL=0

for B in $LANDING_BUCKET $CLEAN_BUCKET $QUARANTINE_BUCKET $LOGS_BUCKET; do
  aws s3api list-object-versions --bucket "$B" --output json > /tmp/versions-$B.json
  python3 - "/tmp/versions-$B.json" > /tmp/delete-$B.txt <<'PY'
import json, re, sys
d = json.load(open(sys.argv[1]))
test_file = re.compile(r"(^|/)T-\d+(-ok|-bad|-http)?\.json$")
test_log = re.compile(r"^scanner/test-.*\.log$")
for item in d.get("Versions", []) + d.get("DeleteMarkers", []):
    k = item["Key"]
    if k.startswith("access-logs/"):
        continue
    if test_file.search(k) or test_log.match(k):
        print(k + "\t" + item["VersionId"])
PY
  N=$(wc -l < /tmp/delete-$B.txt)
  TOTAL=$((TOTAL+N))
  echo "=== $B: $N test versions"
  cut -f1 /tmp/delete-$B.txt | sort | uniq -c | sed 's/^/   /'

  if [ "$DO_IT" = "--yes" ] && [ "$N" -gt 0 ]; then
    # delete-objects takes up to 1000 versions per call
    split -l 1000 /tmp/delete-$B.txt /tmp/delete-$B.part.
    for PART in /tmp/delete-$B.part.*; do
      python3 -c '
import json, sys
objs = [dict(zip(("Key", "VersionId"), line.rstrip("\n").split("\t"))) for line in open(sys.argv[1])]
print(json.dumps({"Objects": objs, "Quiet": True}))' "$PART" > /tmp/delete-req.json
      ERRS="$(aws s3api delete-objects --bucket "$B" --delete file:///tmp/delete-req.json \
        --query 'Errors[].[Key,Code]' --output text)"
      if [ -n "$ERRS" ] && [ "$ERRS" != "None" ]; then echo "   errors: $ERRS"; fi
      rm -f "$PART"
    done
    echo "   removed"
  fi
done

echo
if [ "$DO_IT" = "--yes" ]; then
  echo "Done: $TOTAL test versions removed."
else
  echo "Nothing removed. Run with --yes to remove these $TOTAL versions."
fi

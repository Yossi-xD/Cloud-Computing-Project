#!/usr/bin/env bash
# Step 13: remove the files our tests and demo runs left behind, so the demo starts empty.
# Only removes test files (every version, not only hidden):
#   - permission tests (05, 07, 09, 02):  T-<digits>.json, T-<digits>-ok/-bad/-http.json
#   - Khairy's demo.sh runs:              T-R<14 digits>-<pid>-<scenario>[...].json
#   - decision logs of those tests:       scanner/test-*.log, scanner/<date>/...T-...log
# S3 access logs (access-logs/) are evidence and are never touched.
# Course account (CCC_ACCOUNT=course): versioning is off and listing versions is denied there,
# so it lists the current objects and removes them by key.
#
#   ./13-cleanup-test-data.sh                      -> only shows what would be removed
#   ./13-cleanup-test-data.sh --yes                -> removes it (admin only: the bucket rules allow no one else)
#   add --all-scanner-logs                         -> also every decision log under scanner/
#       (a broken file has no test_id, so its log is named ...-unknown-...; use this just before the demo)
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh

DO_IT=""
ALL_LOGS=0
for ARG in "$@"; do
  case "$ARG" in
    --yes) DO_IT="--yes" ;;
    --all-scanner-logs) ALL_LOGS=1 ;;
    *) echo "usage: $0 [--yes] [--all-scanner-logs]" >&2; exit 1 ;;
  esac
done
export ALL_LOGS
TOTAL=0

for B in $LANDING_BUCKET $CLEAN_BUCKET $QUARANTINE_BUCKET $LOGS_BUCKET; do
  if [ "$CCC_ACCOUNT" = "course" ]; then
    aws s3api list-objects-v2 --bucket "$B" --output json > /tmp/versions-$B.json
  else
    aws s3api list-object-versions --bucket "$B" --output json > /tmp/versions-$B.json
  fi
  python3 - "/tmp/versions-$B.json" > /tmp/delete-$B.txt <<'PY'
import json, os, re, sys
text = open(sys.argv[1]).read().strip()
d = json.loads(text) if text else {}   # an empty bucket can give no output at all
test_file = re.compile(r"(^|/)T-(\d+(-ok|-bad|-http)?|R\d{14}-\d+-[A-Za-z0-9._-]+)\.json$")
test_log = re.compile(r"^scanner/(test-.*|.*-T-(\d+|R\d{14}-\d+)[-.].*)\.log$")
all_logs = os.environ.get("ALL_LOGS") == "1"
for item in d.get("Versions", []) + d.get("DeleteMarkers", []) + d.get("Contents", []):
    k = item["Key"]
    if k.startswith("access-logs/"):
        continue
    if test_file.search(k) or test_log.match(k) or (all_logs and k.startswith("scanner/")):
        print(k + "\t" + item.get("VersionId", ""))   # no VersionId: list-objects-v2 (course account)
PY
  N=$(wc -l < /tmp/delete-$B.txt)
  TOTAL=$((TOTAL+N))
  echo "=== $B: $N test versions"
  cut -f1 /tmp/delete-$B.txt | sort | uniq -c | sed 's/^/   /' | head -25
  if [ "$(cut -f1 /tmp/delete-$B.txt | sort -u | wc -l)" -gt 25 ]; then echo "   ..."; fi

  if [ "$DO_IT" = "--yes" ] && [ "$N" -gt 0 ]; then
    # delete-objects takes up to 1000 versions per call
    split -l 1000 /tmp/delete-$B.txt /tmp/delete-$B.part.
    for PART in /tmp/delete-$B.part.*; do
      python3 -c '
import json, sys
objs = []
for line in open(sys.argv[1]):
    key, ver = line.rstrip("\n").split("\t")
    objs.append({"Key": key, "VersionId": ver} if ver else {"Key": key})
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
  echo "Nothing removed. Run with --yes to remove these $TOTAL versions (add --all-scanner-logs for every decision log)."
fi

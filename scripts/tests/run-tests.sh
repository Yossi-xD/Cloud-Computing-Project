#!/usr/bin/env bash
# Local automated tests for scan.sh — mocked AWS, ClamAV and e-mail.
# Never contacts real AWS or reads ~/.aws / ~/.msmtprc.
#
# Prints assertion PASS/FAIL counts. Scenario labels are the assertion names.
set -euo pipefail

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS_DIR="$(cd "$TESTS_DIR/.." && pwd)"
MOCKS="$TESTS_DIR/mocks"
WORK="$TESTS_DIR/.work"
PASSED=0
FAILED=0
SCENARIOS=0
BASH_BIN="$(command -v bash)"

rm -rf "$WORK"
mkdir -p "$WORK"
chmod 700 "$WORK"

# shellcheck source=../config.sh
source "$SCRIPTS_DIR/config.sh"

pass() { echo "PASS  $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL  $1"; echo "      $2"; FAILED=$((FAILED + 1)); }
scenario() { echo; echo "--- scenario: $1 ---"; SCENARIOS=$((SCENARIOS + 1)); }

assert_file() {
  local name="$1" path="$2"
  if [ -f "$path" ]; then pass "$name"; else fail "$name" "missing $path"; fi
}
assert_no_file() {
  local name="$1" path="$2"
  if [ ! -f "$path" ]; then pass "$name"; else fail "$name" "unexpected file $path"; fi
}
assert_grep() {
  local name="$1" pattern="$2" path="$3"
  if grep -qE "$pattern" "$path" 2>/dev/null; then pass "$name"; else fail "$name" "pattern /$pattern/ not in $path"; fi
}

valid_json() {
  local test_id="$1" lab_id="${2:-LAB-07}"
  cat <<EOF
{
  "test_id": "$test_id",
  "lab_id": "$lab_id",
  "patient_id": "P-55821",
  "test_type": "CBC",
  "sampled_at": "2026-12-14T10:15:00Z",
  "results": [
    { "code": "HGB", "value": 13.4, "unit": "g/dL" },
    { "code": "WBC", "value": 6.8, "unit": "10^3/uL" }
  ]
}
EOF
}

setup_case() {
  CASE_DIR="$WORK/$1"
  rm -rf "$CASE_DIR"
  mkdir -p "$CASE_DIR"/{buckets,meta,tags,errors,attr,size,out}
  MOCK_S3_ROOT="$CASE_DIR"
  MOCK_ALERT_LOG="$CASE_DIR/alerts.log"
  : >"$MOCK_ALERT_LOG"
  export MOCK_S3_ROOT MOCK_ALERT_LOG
  unset MOCK_CLAM_MODE MOCK_ALERT_FAIL MOCK_FILE_MIME MOCK_PAGE_SIZE MOCK_DENY_DELETE_VERSION MOCK_FLIP_ETAG
  export MOCK_CLAM_MODE=clean MOCK_ALERT_FAIL=0
}

obj() { printf '%s/buckets/%s/%s' "$MOCK_S3_ROOT" "$1" "$2"; }
meta() { printf '%s/meta/%s/%s' "$MOCK_S3_ROOT" "$1" "$2"; }
attr() { printf '%s/attr/%s/%s' "$MOCK_S3_ROOT" "$1" "$2"; }

# put_landing lab name file [etag] [version] [last_modified]
put_landing() {
  local lab="$1" name="$2" content_file="$3"
  local etag="${4:-}"
  local ver="${5:-v-land-1}"
  local lm="${6:-2026-12-14T10:00:00.000Z}"
  local key="incoming/$lab/$name" dest sha
  dest="$(obj "$LANDING_BUCKET" "$key")"
  mkdir -p "$(dirname "$dest")" "$(dirname "$(meta "$LANDING_BUCKET" "$key")")" "$(dirname "$(attr "$LANDING_BUCKET" "$key")")"
  cp "$content_file" "$dest"
  sha="$(sha256sum "$content_file" | awk '{print $1}')"
  jq -nc --arg s "$sha" '{sha256:$s}' >"$(meta "$LANDING_BUCKET" "$key")"
  if [ -z "$etag" ]; then
    etag="$(cksum <"$content_file" | awk '{print $1}')"
  fi
  printf '%s|%s|%s|\n' "$etag" "$ver" "$lm" >"$(attr "$LANDING_BUCKET" "$key")"
  printf '%s' "$key"
}

# Seed clean object with recovery metadata
seed_clean() {
  local lab="$1" test_id="$2" content_file="$3" src_etag="$4" src_ver="$5"
  local src_lm="${6:-}" src_landing_key="${7:-}" src_kh=""
  [ -n "$src_landing_key" ] && src_kh="$(printf '%s' "$src_landing_key" | sha256sum | cut -c1-16)"
  local key="$lab/$test_id.json" dest sha
  dest="$(obj "$CLEAN_BUCKET" "$key")"
  mkdir -p "$(dirname "$dest")" "$(dirname "$(meta "$CLEAN_BUCKET" "$key")")"
  cp "$content_file" "$dest"
  sha="$(sha256sum "$content_file" | awk '{print $1}')"
  jq -nc --arg s "$sha" --arg e "$src_etag" --arg v "$src_ver" --arg l "$src_lm" --arg k "$src_kh" \
    '{sha256:$s, src_etag:$e, src_ver:$v, src_lm:$l, src_kh:$k}' >"$(meta "$CLEAN_BUCKET" "$key")"
}

inject_error() {
  local op="$1" bucket="$2" key="$3" msg="$4"
  local f="$MOCK_S3_ROOT/errors/${op}:${bucket}:${key}"
  mkdir -p "$(dirname "$f")"
  printf '%s\n' "$msg" >"$f"
}

run_scan() {
  local out="$CASE_DIR/out/scan.out"
  (
    export PATH="$MOCKS:$PATH"
    export AWS_CMD="$MOCKS/aws"
    export CLAMSCAN_CMD="$MOCKS/clamscan"
    export FILE_CMD="$MOCKS/file"
    export SEND_ALERT_CMD="$MOCKS/send-alert.sh"
    export AWS_PROFILE=course
    export SCAN_SKIP_LOCK=1
    export SCAN_MOCK_MODE=1
    export SCAN_HOURS_ENABLED="${SCAN_HOURS_ENABLED:-0}"
    export SCAN_HOURS_TZ="${SCAN_HOURS_TZ:-UTC}"
    export SCAN_HOURS_START="${SCAN_HOURS_START:-6}"
    export SCAN_HOURS_END="${SCAN_HOURS_END:-22}"
    "$BASH_BIN" "$SCRIPTS_DIR/scan.sh"
  ) >"$out" 2>"$CASE_DIR/out/scan.err" || true
  cat "$CASE_DIR/out/scan.err" >>"$out"
}

chmod +x "$MOCKS/aws" "$MOCKS/clamscan" "$MOCKS/send-alert.sh" "$MOCKS/file"
chmod +x "$SCRIPTS_DIR/scan.sh" "$SCRIPTS_DIR/scan-policy.sh"

echo "=== bash -n syntax checks ==="
for f in "$SCRIPTS_DIR/scan.sh" "$SCRIPTS_DIR/scan-policy.sh" \
         "$MOCKS/aws" "$MOCKS/clamscan" "$MOCKS/send-alert.sh" "$MOCKS/file" \
         "$TESTS_DIR/run-tests.sh"; do
  if "$BASH_BIN" -n "$f"; then pass "bash -n $(basename "$f")"; else fail "bash -n $(basename "$f")" "syntax error"; fi
done

# ---------------------------------------------------------------------------
scenario "valid JSON → Clean"
setup_case valid_clean
valid_json "T-1001" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-1001.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "valid → clean object" "$(obj "$CLEAN_BUCKET" "LAB-07/T-1001.json")"
assert_no_file "valid → landing removed" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-1001.json")"
assert_no_file "valid → not quarantined" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-1001.json")"
assert_grep "valid → CLEAN console" "^CLEAN " "$CASE_DIR/out/scan.out"
log_hit=0
while IFS= read -r lf; do
  [ -z "$lf" ] && continue
  grep -q 'decision=CLEAN' "$lf" && log_hit=1 && break
done < <(find "$CASE_DIR/buckets/$LOGS_BUCKET/scanner" -type f 2>/dev/null)
[ "$log_hit" -eq 1 ] && pass "valid → decision=CLEAN in log" || fail "valid → decision=CLEAN in log" "missing"

# ---------------------------------------------------------------------------
scenario "invalid JSON → Quarantine"
setup_case bad_json
printf '{not json' >"$CASE_DIR/sample.json"
put_landing LAB-07 broken.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "bad-json → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/broken.json")"
assert_grep "bad-json → reason tag" "reason" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/broken.json"
assert_grep "bad-json → alert" "LAB-07" "$MOCK_ALERT_LOG"
# Alert 5th column must be the exact primary quarantine object key
assert_grep "bad-json → alert primary quar key" \
  $'LAB-07\tincoming/LAB-07/broken.json\t.*\t.*\tLAB-07/broken.json' "$MOCK_ALERT_LOG"

# ---------------------------------------------------------------------------
scenario "invalid schema → Quarantine"
setup_case bad_schema
cat >"$CASE_DIR/sample.json" <<'EOF'
{"test_id":"T-2001","lab_id":"LAB-07","patient_id":"P-1","test_type":"CBC","sampled_at":"2026-12-14T10:00:00Z","results":[]}
EOF
put_landing LAB-07 T-2001.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "bad-schema → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-2001.json")"
assert_grep "bad-schema → tag" "Value=bad-schema" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-2001.json"

# ---------------------------------------------------------------------------
scenario "incorrect file type → Quarantine"
setup_case bad_filetype
printf 'MZ\x90\x00this is not json' >"$CASE_DIR/sample.json"
export MOCK_FILE_MIME="application/x-dosexec"
put_landing LAB-07 malware.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "bad-filetype → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/malware.json")"
assert_grep "bad-filetype → tag" "bad-filetype" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/malware.json"
unset MOCK_FILE_MIME

# ---------------------------------------------------------------------------
scenario "malware ClamAV exit 1 → Quarantine"
setup_case malware
valid_json "T-3001" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-3001.json "$CASE_DIR/sample.json" >/dev/null
export MOCK_CLAM_MODE=infect
run_scan
assert_file "malware → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-3001.json")"
assert_grep "malware → clamav tag" "clamav" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-3001.json"
export MOCK_CLAM_MODE=clean

# ---------------------------------------------------------------------------
scenario "ClamAV exit 2 → DEFER"
setup_case clam_error
valid_json "T-3002" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-3002.json "$CASE_DIR/sample.json" >/dev/null
export MOCK_CLAM_MODE=error
run_scan
assert_file "clamav-error → still landing" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-3002.json")"
assert_no_file "clamav-error → not clean" "$(obj "$CLEAN_BUCKET" "LAB-07/T-3002.json")"
assert_grep "clamav-error → DEFER" "DEFER" "$CASE_DIR/out/scan.out"
export MOCK_CLAM_MODE=clean

# ---------------------------------------------------------------------------
scenario "formula injection raw → Quarantine"
setup_case formula
cat >"$CASE_DIR/sample.json" <<'EOF'
{
  "test_id": "T-4001",
  "lab_id": "LAB-07",
  "patient_id": "P-55821",
  "test_type": "CBC",
  "sampled_at": "2026-12-14T10:15:00Z",
  "results": [
    { "code": "HGB", "value": 13.4, "unit": "=HYPERLINK(\"http://evil\",\"x\")" }
  ]
}
EOF
put_landing LAB-07 T-4001.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "formula → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-4001.json")"
assert_grep "formula → tag" "formula-injection" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-4001.json"

# ---------------------------------------------------------------------------
scenario "SHA-256 mismatch → Quarantine"
setup_case sha_mismatch
valid_json "T-5001" >"$CASE_DIR/sample.json"
key="$(put_landing LAB-07 T-5001.json "$CASE_DIR/sample.json")"
jq -nc '{sha256:"deadbeef"}' >"$(meta "$LANDING_BUCKET" "$key")"
run_scan
assert_file "sha mismatch → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-5001.json")"
assert_grep "sha mismatch → tag" "sha256-mismatch" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-5001.json"

# ---------------------------------------------------------------------------
scenario "lab identity mismatch → Quarantine"
setup_case lab_mismatch
valid_json "T-6001" "LAB-12" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-6001.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "lab mismatch → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-6001.json")"
assert_grep "lab mismatch → tag" "lab-id-mismatch" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-6001.json"

# ---------------------------------------------------------------------------
scenario "different-content duplicate → Quarantine"
setup_case duplicate
valid_json "T-7001" >"$CASE_DIR/sample.json"
mkdir -p "$(dirname "$(obj "$CLEAN_BUCKET" "LAB-07/T-7001.json")")" "$(dirname "$(meta "$CLEAN_BUCKET" "LAB-07/T-7001.json")")"
echo '{"test_id":"T-7001","lab_id":"LAB-07","patient_id":"P-other","test_type":"CBC","sampled_at":"2026-01-01T00:00:00Z","results":[{"code":"HGB","value":12,"unit":"g/dL"}]}' \
  >"$(obj "$CLEAN_BUCKET" "LAB-07/T-7001.json")"
jq -nc '{sha256:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",src_etag:"old",src_ver:"oldv"}' \
  >"$(meta "$CLEAN_BUCKET" "LAB-07/T-7001.json")"
put_landing LAB-07 T-7001.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "duplicate → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-7001.json")"
assert_grep "duplicate → tag" "duplicate-test-id" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-7001.json"

# ---------------------------------------------------------------------------
scenario "AccessDenied on clean head → DEFER"
setup_case access_denied
valid_json "T-8001" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-8001.json "$CASE_DIR/sample.json" >/dev/null
inject_error head "$CLEAN_BUCKET" "LAB-07/T-8001.json" \
  "An error occurred (AccessDenied) when calling the HeadObject operation: Forbidden"
run_scan
assert_file "AccessDenied → still landing" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-8001.json")"
assert_no_file "AccessDenied → not clean" "$(obj "$CLEAN_BUCKET" "LAB-07/T-8001.json")"
assert_grep "AccessDenied → DEFER" "DEFER" "$CASE_DIR/out/scan.out"

# ---------------------------------------------------------------------------
scenario "clean put failure → leave landing"
setup_case put_fail
valid_json "T-8101" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-8101.json "$CASE_DIR/sample.json" >/dev/null
inject_error put "$CLEAN_BUCKET" "LAB-07/T-8101.json" \
  "An error occurred (AccessDenied) when calling the PutObject operation: Forbidden"
run_scan
assert_file "put-fail → still landing" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-8101.json")"
assert_no_file "put-fail → not clean" "$(obj "$CLEAN_BUCKET" "LAB-07/T-8101.json")"

# ---------------------------------------------------------------------------
scenario "quarantine tagging failure → leave landing"
setup_case tag_fail
printf '{not-json' >"$CASE_DIR/sample.json"
put_landing LAB-07 tagfail.json "$CASE_DIR/sample.json" >/dev/null
inject_error tag "$QUARANTINE_BUCKET" "LAB-07/tagfail.json" \
  "An error occurred (AccessDenied) when calling the PutObjectTagging operation: Forbidden"
run_scan
assert_file "tag-fail → still landing" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/tagfail.json")"
assert_grep "tag-fail → message" "tagging failed" "$CASE_DIR/out/scan.out"
# Tagging is part of successful quarantine finalize — do not claim success via alert
[ ! -s "$MOCK_ALERT_LOG" ] && pass "tag-fail → no alert" || fail "tag-fail → no alert" "alert log not empty"

scenario "quarantine put failure → leave landing; no success alert"
setup_case quar_put_fail
printf '{not-json' >"$CASE_DIR/sample.json"
put_landing LAB-07 putfail.json "$CASE_DIR/sample.json" >/dev/null
inject_error put "$QUARANTINE_BUCKET" "LAB-07/putfail.json" \
  "An error occurred (AccessDenied) when calling the PutObject operation: Forbidden"
run_scan
assert_file "quar-put-fail → still landing" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/putfail.json")"
assert_no_file "quar-put-fail → not quarantined" "$(obj "$QUARANTINE_BUCKET" "LAB-07/putfail.json")"
assert_grep "quar-put-fail → evidence write failed" "quarantine evidence write failed" "$CASE_DIR/out/scan.out"
[ ! -s "$MOCK_ALERT_LOG" ] && pass "quar-put-fail → no alert" || fail "quar-put-fail → no alert" "alert log not empty"

# ---------------------------------------------------------------------------
scenario "email failure → still quarantined"
setup_case email_fail
printf '{not-json' >"$CASE_DIR/sample.json"
put_landing LAB-07 mailfail.json "$CASE_DIR/sample.json" >/dev/null
export MOCK_ALERT_FAIL=1
run_scan
assert_file "email-fail → quarantined" "$(obj "$QUARANTINE_BUCKET" "LAB-07/mailfail.json")"
assert_no_file "email-fail → landing removed" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/mailfail.json")"
assert_grep "email-fail → alert=failed" "alert=failed" "$CASE_DIR/out/scan.out"
export MOCK_ALERT_FAIL=0

# ---------------------------------------------------------------------------
scenario "logging failure after clean write → keep landing"
setup_case log_fail_clean
valid_json "T-8201" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-8201.json "$CASE_DIR/sample.json" >/dev/null
inject_error put "$LOGS_BUCKET" "*" \
  "An error occurred (AccessDenied) when calling the PutObject operation: Forbidden"
run_scan
assert_file "log-fail → landing kept" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-8201.json")"
assert_grep "log-fail → DEFER/partial" "DEFER|clean-finalize|decision log upload failed|CLEAN_PARTIAL" "$CASE_DIR/out/scan.out"

# ---------------------------------------------------------------------------
scenario "unsafe object key → DEFER"
setup_case unsafe_key
mkdir -p "$CASE_DIR/buckets/$LANDING_BUCKET/incoming"
printf 'x' >"$CASE_DIR/buckets/$LANDING_BUCKET/incoming/not-a-lab.json"
# attr/meta so list finds it; head will run after parse fails... parse fails first on key shape
run_scan
assert_no_file "unsafe → not in clean" "$(obj "$CLEAN_BUCKET" "not-a-lab.json")"
assert_grep "unsafe → DEFER/skip" "unsafe|DEFER|skipping" "$CASE_DIR/out/scan.out"

# ---------------------------------------------------------------------------
scenario "impossible value → Quarantine"
setup_case impossible_value
cat >"$CASE_DIR/sample.json" <<'EOF'
{
  "test_id": "T-9001",
  "lab_id": "LAB-07",
  "patient_id": "P-55821",
  "test_type": "CBC",
  "sampled_at": "2026-12-14T10:15:00Z",
  "results": [ { "code": "HGB", "value": 999, "unit": "g/dL" } ]
}
EOF
put_landing LAB-07 T-9001.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "impossible-value → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-9001.json")"
assert_grep "impossible-value → tag" "impossible-value" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-9001.json"

# ===========================================================================
# Phase 1.1 regression scenarios
# ===========================================================================

scenario "hours: LastModified outside window → Quarantine (not scanner clock)"
setup_case hours_outside
valid_json "T-H001" >"$CASE_DIR/sample.json"
# 03:00 UTC with window 06–22 UTC
put_landing LAB-07 T-H001.json "$CASE_DIR/sample.json" "etag-h1" "ver-h1" "2026-12-14T03:00:00.000Z" >/dev/null
SCAN_HOURS_ENABLED=1 SCAN_HOURS_TZ=UTC SCAN_HOURS_START=6 SCAN_HOURS_END=22 run_scan
assert_file "hours-outside → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-H001.json")"
assert_grep "hours-outside → tag" "outside-hours" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-H001.json"

scenario "hours: LastModified inside window → Clean (delayed processing OK)"
setup_case hours_inside
valid_json "T-H002" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-H002.json "$CASE_DIR/sample.json" "etag-h2" "ver-h2" "2026-12-14T10:00:00.000Z" >/dev/null
SCAN_HOURS_ENABLED=1 SCAN_HOURS_TZ=UTC SCAN_HOURS_START=6 SCAN_HOURS_END=22 run_scan
assert_file "hours-inside → clean" "$(obj "$CLEAN_BUCKET" "LAB-07/T-H002.json")"
assert_grep "hours-inside → CLEAN" "^CLEAN " "$CASE_DIR/out/scan.out"

scenario "hours: boundary 06:00 inclusive → Clean"
setup_case hours_boundary_start
valid_json "T-H003" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-H003.json "$CASE_DIR/sample.json" "e" "v" "2026-12-14T06:00:00.000Z" >/dev/null
SCAN_HOURS_ENABLED=1 SCAN_HOURS_TZ=UTC SCAN_HOURS_START=6 SCAN_HOURS_END=22 run_scan
assert_file "hours-06:00 → clean" "$(obj "$CLEAN_BUCKET" "LAB-07/T-H003.json")"

scenario "hours: boundary 22:00 exclusive → Quarantine"
setup_case hours_boundary_end
valid_json "T-H004" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-H004.json "$CASE_DIR/sample.json" "e" "v" "2026-12-14T22:00:00.000Z" >/dev/null
SCAN_HOURS_ENABLED=1 SCAN_HOURS_TZ=UTC SCAN_HOURS_START=6 SCAN_HOURS_END=22 run_scan
assert_file "hours-22:00 → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-H004.json")"
assert_grep "hours-22:00 → tag" "outside-hours" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-H004.json"

scenario "hours: invalid LastModified → DEFER"
setup_case hours_bad_ts
valid_json "T-H005" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-H005.json "$CASE_DIR/sample.json" "e" "v" "not-a-timestamp" >/dev/null
SCAN_HOURS_ENABLED=1 SCAN_HOURS_TZ=UTC SCAN_HOURS_START=6 SCAN_HOURS_END=22 run_scan
assert_file "bad-ts → still landing" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-H005.json")"
assert_grep "bad-ts → DEFER" "DEFER" "$CASE_DIR/out/scan.out"

scenario "identical SHA reupload (new VersionId) → duplicate, not recovery"
setup_case reupload_same_sha
valid_json "T-R001" >"$CASE_DIR/sample.json"
# Prior clean from a *different* source version, same bytes/sha
seed_clean LAB-07 T-R001 "$CASE_DIR/sample.json" "etag-old" "ver-old"
put_landing LAB-07 T-R001.json "$CASE_DIR/sample.json" "etag-new" "ver-new" "2026-12-14T10:00:00.000Z" >/dev/null
run_scan
assert_file "reupload → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-R001.json")"
assert_grep "reupload → duplicate tag" "duplicate-test-id" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-R001.json"
assert_file "reupload → prior clean preserved" "$(obj "$CLEAN_BUCKET" "LAB-07/T-R001.json")"

scenario "genuine recovery: same source identity after partial failure → Clean finalize"
setup_case recovery_identity
valid_json "T-R002" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-R002.json "$CASE_DIR/sample.json" "etag-same" "ver-same" "2026-12-14T10:00:00.000Z" >/dev/null
seed_clean LAB-07 T-R002 "$CASE_DIR/sample.json" "etag-same" "ver-same" \
  "2026-12-14T10:00:00.000Z" "incoming/LAB-07/T-R002.json"
run_scan
assert_no_file "recovery → landing cleared" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-R002.json")"
assert_file "recovery → still clean" "$(obj "$CLEAN_BUCKET" "LAB-07/T-R002.json")"
assert_no_file "recovery → not quarantined" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-R002.json")"
assert_grep "recovery → CLEAN" "^CLEAN " "$CASE_DIR/out/scan.out"

scenario "no versioning: identical re-upload to another key → duplicate, not recovery"
setup_case reupload_unversioned
valid_json "T-U001" >"$CASE_DIR/sample.json"
# First upload: no VersionId (course account has no versioning) → clean
put_landing LAB-07 T-U001.json "$CASE_DIR/sample.json" "etag-u" "x" "2026-12-14T10:00:00.000Z" >/dev/null
printf 'etag-u||2026-12-14T10:00:00.000Z|\n' >"$(attr "$LANDING_BUCKET" "incoming/LAB-07/T-U001.json")"
run_scan
assert_file "unversioned first → clean" "$(obj "$CLEAN_BUCKET" "LAB-07/T-U001.json")"
# Same bytes (same ETag), empty VersionId, later upload, other key → must be a duplicate
put_landing LAB-07 T-U001-2.json "$CASE_DIR/sample.json" "etag-u" "x" "2026-12-14T10:05:00.000Z" >/dev/null
printf 'etag-u||2026-12-14T10:05:00.000Z|\n' >"$(attr "$LANDING_BUCKET" "incoming/LAB-07/T-U001-2.json")"
run_scan
assert_file "unversioned re-upload → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-U001-2.json")"
assert_grep "unversioned re-upload → duplicate tag" "duplicate-test-id" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-U001-2.json"
assert_grep "unversioned re-upload → alert" "T-U001-2.json" "$MOCK_ALERT_LOG"

scenario "conditional put: existing clean without matching src → PreconditionFailed path"
setup_case cond_put_race
valid_json "T-C001" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-C001.json "$CASE_DIR/sample.json" >/dev/null
# Race: head reports 404 (injected) while object already exists for put-object.
mkdir -p "$(dirname "$(obj "$CLEAN_BUCKET" "LAB-07/T-C001.json")")" \
         "$(dirname "$(meta "$CLEAN_BUCKET" "LAB-07/T-C001.json")")"
valid_json "T-C001" >"$(obj "$CLEAN_BUCKET" "LAB-07/T-C001.json")"
jq -nc '{sha256:"other"}' >"$(meta "$CLEAN_BUCKET" "LAB-07/T-C001.json")"
inject_error head "$CLEAN_BUCKET" "LAB-07/T-C001.json" \
  "An error occurred (404) when calling the HeadObject operation: Not Found"
run_scan
# duplicate check gets notfound → tries conditional put → PreconditionFailed → quarantine
assert_file "cond-put → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-C001.json")"
assert_grep "cond-put → duplicate tag" "duplicate-test-id" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-C001.json"

scenario "source replaced before delete → CLEAN_PARTIAL / landing retained"
setup_case source_replaced
valid_json "T-S001" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-S001.json "$CASE_DIR/sample.json" "etag-orig" "ver-orig" "2026-12-14T10:00:00.000Z" >/dev/null
# After get-object, flip attr so re-HEAD sees different identity
export MOCK_FLIP_ETAG=1
# Implement flip in mock via marker file watched on get-object
mkdir -p "$CASE_DIR/flags"
echo "etag-orig>etag-flipped|ver-orig>ver-flipped" >"$CASE_DIR/flags/flip_etag_on_get"
run_scan
# Clean should exist; landing should remain (identity mismatch on delete)
assert_file "replaced → clean written" "$(obj "$CLEAN_BUCKET" "LAB-07/T-S001.json")"
assert_file "replaced → landing retained" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-S001.json")"
assert_grep "replaced → partial or defer" "CLEAN_PARTIAL|source replaced|clean-finalize-failed|DEFER" "$CASE_DIR/out/scan.out"
unset MOCK_FLIP_ETAG

scenario "remote ContentLength over limit → quarantine without local body download path"
setup_case oversized
valid_json "T-O001" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-O001.json "$CASE_DIR/sample.json" >/dev/null
mkdir -p "$(dirname "$CASE_DIR/size/$LANDING_BUCKET/incoming/LAB-07/T-O001.json")"
echo 99999999 >"$CASE_DIR/size/$LANDING_BUCKET/incoming/LAB-07/T-O001.json"
SCAN_MAX_BYTES=100 run_scan
assert_file "oversized → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-O001.json")"
assert_grep "oversized → file-too-large" "file-too-large" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-O001.json"

scenario "escaped unicode formula in JSON string → Quarantine"
setup_case formula_escaped
# \u003d is '=' — must be caught on decoded strings
python3 - <<'PY' >"$CASE_DIR/sample.json"
import json
print(json.dumps({
  "test_id": "T-F001",
  "lab_id": "LAB-07",
  "patient_id": "P-55821",
  "test_type": "CBC",
  "sampled_at": "2026-12-14T10:15:00Z",
  "results": [{"code": "HGB", "value": 13.4, "unit": "\u003dHYPERLINK(\"http://evil\",\"x\")"}]
}))
PY
put_landing LAB-07 T-F001.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "escaped-formula → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-F001.json")"
assert_grep "escaped-formula → tag" "formula-injection" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-F001.json"

scenario "two top-level JSON values → bad-json"
setup_case multi_json
printf '%s\n%s\n' "$(valid_json T-M001)" "$(valid_json T-M002)" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-M001.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "multi-json → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/T-M001.json")"
assert_grep "multi-json → bad-json or bad-schema" "bad-json|bad-schema" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/T-M001.json"

scenario "control character in test_id → bad-schema"
setup_case ctrl_id
python3 - <<'PY' >"$CASE_DIR/sample.json"
import json
print(json.dumps({
  "test_id": "T-BAD\u0001ID",
  "lab_id": "LAB-07",
  "patient_id": "P-55821",
  "test_type": "CBC",
  "sampled_at": "2026-12-14T10:15:00Z",
  "results": [{"code": "HGB", "value": 13.4, "unit": "g/dL"}]
}))
PY
put_landing LAB-07 ctrl.json "$CASE_DIR/sample.json" >/dev/null
run_scan
assert_file "ctrl-id → quarantine" "$(obj "$QUARANTINE_BUCKET" "LAB-07/ctrl.json")"
assert_grep "ctrl-id → bad-schema" "bad-schema" "$CASE_DIR/tags/$QUARANTINE_BUCKET/LAB-07/ctrl.json"

scenario "delete landing failure → not reported as full CLEAN success"
setup_case delete_fail
valid_json "T-D001" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-D001.json "$CASE_DIR/sample.json" >/dev/null
inject_error delete "$LANDING_BUCKET" "incoming/LAB-07/T-D001.json" \
  "An error occurred (AccessDenied) when calling the DeleteObject operation: Forbidden"
run_scan
assert_file "delete-fail → clean exists" "$(obj "$CLEAN_BUCKET" "LAB-07/T-D001.json")"
assert_file "delete-fail → landing remains" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-D001.json")"
assert_grep "delete-fail → PARTIAL not bare CLEAN success" "CLEAN_PARTIAL|clean-finalize-failed|DEFER" "$CASE_DIR/out/scan.out"
# Must not have a successful-only CLEAN line without PARTIAL when delete failed
if grep -qE '^CLEAN  ' "$CASE_DIR/out/scan.out" && ! grep -qE 'CLEAN_PARTIAL|DEFER|finalize-failed' "$CASE_DIR/out/scan.out"; then
  fail "delete-fail → must not claim bare CLEAN" "found CLEAN without failure marker"
else
  pass "delete-fail → no false full CLEAN claim"
fi

scenario "head AccessDenied on landing → DEFER (metadata classification)"
setup_case head_denied
valid_json "T-HD01" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-HD01.json "$CASE_DIR/sample.json" >/dev/null
inject_error head "$LANDING_BUCKET" "incoming/LAB-07/T-HD01.json" \
  "An error occurred (AccessDenied) when calling the HeadObject operation: Forbidden"
run_scan
assert_file "head-denied → landing kept" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-HD01.json")"
assert_grep "head-denied → DEFER" "DEFER" "$CASE_DIR/out/scan.out"

# ---- Course-account infrastructure regressions ----

scenario "config loads course profile and a2g2 bucket names"
cfg_profile="$(
  unset AWS_PROFILE
  # shellcheck source=../config.sh
  source "$SCRIPTS_DIR/config.sh"
  printf '%s' "$AWS_PROFILE"
)"
[ "$cfg_profile" = "course" ] && pass "config → default AWS_PROFILE=course" \
  || fail "config → default AWS_PROFILE=course" "got '$cfg_profile'"
case "$LANDING_BUCKET" in
  a2g2-ccc-project-landing) pass "config → LANDING_BUCKET a2g2-*" ;;
  *) fail "config → LANDING_BUCKET a2g2-*" "got $LANDING_BUCKET" ;;
esac
case "$CLEAN_BUCKET" in
  a2g2-ccc-project-clean) pass "config → CLEAN_BUCKET a2g2-*" ;;
  *) fail "config → CLEAN_BUCKET a2g2-*" "got $CLEAN_BUCKET" ;;
esac
case "$QUARANTINE_BUCKET" in
  a2g2-ccc-project-quarantine) pass "config → QUARANTINE_BUCKET a2g2-*" ;;
  *) fail "config → QUARANTINE_BUCKET a2g2-*" "got $QUARANTINE_BUCKET" ;;
esac
case "$LOGS_BUCKET" in
  a2g2-ccc-project-log) pass "config → LOGS_BUCKET a2g2-*" ;;
  *) fail "config → LOGS_BUCKET a2g2-*" "got $LOGS_BUCKET" ;;
esac
assert_grep "harden → DenyNonHTTPS" "DenyNonHTTPS" "$SCRIPTS_DIR/01-harden-buckets.sh"
assert_grep "harden → landing JSON path" "incoming/\\*/\\*\\.json" "$SCRIPTS_DIR/01-harden-buckets.sh"
assert_grep "harden → DenyDelete on clean/quarantine/log" "DenyDelete" "$SCRIPTS_DIR/01-harden-buckets.sh"

scenario "HTTP upload rejected (legacy demo scenario 3 / DenyNonHTTPS)"
setup_case http_denied
valid_json "T-HTTP01" >"$CASE_DIR/sample.json"
set +e
# Signed, like demo.sh: only a signed request proves DenyNonHTTPS (anonymous uploads fail anyway).
"$MOCKS/aws" s3 cp "$CASE_DIR/sample.json" \
  "s3://$LANDING_BUCKET/incoming/LAB-07/T-HTTP01.json" \
  --metadata "sha256=$(sha256sum "$CASE_DIR/sample.json" | awk '{print $1}')" \
  --endpoint-url "http://s3.$AWS_REGION.amazonaws.com" >"$CASE_DIR/out/http.out" 2>&1
http_rc=$?
set -e
[ "$http_rc" -ne 0 ] && pass "http → non-zero exit" || fail "http → non-zero exit" "rc=$http_rc"
assert_grep "http → AccessDenied" "AccessDenied|Forbidden|403" "$CASE_DIR/out/http.out"
assert_no_file "http → object not stored" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-HTTP01.json")"

# ---- Phase 2 Part A regressions ----

scenario "conditional delete denied → no unconditional fallback; PARTIAL + landing kept"
setup_case no_unsafe_delete
valid_json "T-ND01" >"$CASE_DIR/sample.json"
put_landing LAB-07 T-ND01.json "$CASE_DIR/sample.json" "etag-nd" "ver-nd" "2026-12-14T10:00:00.000Z" >/dev/null
inject_error delete "$LANDING_BUCKET" "incoming/LAB-07/T-ND01.json" \
  "An error occurred (AccessDenied) when calling the DeleteObject operation: Forbidden"
run_scan
assert_file "no-unsafe-delete → clean written" "$(obj "$CLEAN_BUCKET" "LAB-07/T-ND01.json")"
assert_file "no-unsafe-delete → landing retained" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-ND01.json")"
assert_grep "no-unsafe-delete → PARTIAL" "CLEAN_PARTIAL|conditional delete failed|retaining landing" "$CASE_DIR/out/scan.out"

scenario "quarantine evidence: second different source keeps primary; uses alt key"
setup_case quar_no_overwrite
# First bad file occupies LAB-07/same.json in quarantine
printf '{not-json-one' >"$CASE_DIR/a.json"
put_landing LAB-07 same.json "$CASE_DIR/a.json" "etag-a" "ver-a" "2026-12-14T10:00:00.000Z" >/dev/null
run_scan
assert_file "quar1 → primary key" "$(obj "$QUARANTINE_BUCKET" "LAB-07/same.json")"
assert_grep "quar1 → alert primary dest" \
  $'LAB-07\tincoming/LAB-07/same.json\t.*\t.*\tLAB-07/same.json' "$MOCK_ALERT_LOG"
# Second different source, same basename
printf '{not-json-two-different' >"$CASE_DIR/b.json"
put_landing LAB-07 same.json "$CASE_DIR/b.json" "etag-b" "ver-b" "2026-12-14T10:00:00.000Z" >/dev/null
: >"$MOCK_ALERT_LOG"
run_scan
assert_file "quar2 → primary preserved" "$(obj "$QUARANTINE_BUCKET" "LAB-07/same.json")"
assert_file "quar2 → alt evidence key" "$(obj "$QUARANTINE_BUCKET" "LAB-07/same.src-etag-b.json")"
# Primary content still first fixture
assert_grep "quar2 → primary not replaced" "not-json-one" "$(obj "$QUARANTINE_BUCKET" "LAB-07/same.json")"
assert_grep "quar2 → alt has second" "not-json-two" "$(obj "$QUARANTINE_BUCKET" "LAB-07/same.src-etag-b.json")"
# Alert must reference the alternate evidence key, not the primary basename path
assert_grep "quar2 → alert alt dest" \
  $'LAB-07\tincoming/LAB-07/same.json\t.*\t.*\tLAB-07/same.src-etag-b.json' "$MOCK_ALERT_LOG"
# Must not claim the primary key for the second quarantine
if grep -q $'\tLAB-07/same.json$' "$MOCK_ALERT_LOG"; then
  fail "quar2 → alert must not use primary key" "found primary key in alert log"
else
  pass "quar2 → alert must not use primary key"
fi

scenario "conditional delete by ETag when VersionId absent"
setup_case cond_delete_etag
valid_json "T-CD01" >"$CASE_DIR/sample.json"
# Empty version field → scanner uses --if-match
put_landing LAB-07 T-CD01.json "$CASE_DIR/sample.json" "etag-cd" "" "2026-12-14T10:00:00.000Z" >/dev/null
# Force attr version empty
printf 'etag-cd||2026-12-14T10:00:00.000Z|\n' >"$(attr "$LANDING_BUCKET" "incoming/LAB-07/T-CD01.json")"
run_scan
assert_file "cond-del → clean" "$(obj "$CLEAN_BUCKET" "LAB-07/T-CD01.json")"
assert_no_file "cond-del → landing removed" "$(obj "$LANDING_BUCKET" "incoming/LAB-07/T-CD01.json")"
assert_grep "cond-del → CLEAN" "^CLEAN " "$CASE_DIR/out/scan.out"

# ---------------------------------------------------------------------------
echo
echo "========== summary =========="
echo "Scenarios:  $SCENARIOS"
echo "Assertions: $PASSED passed, $FAILED failed (total $((PASSED + FAILED)))"
if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
exit 0

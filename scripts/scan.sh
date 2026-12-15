#!/usr/bin/env bash
# scan.sh — pull new blood-test results from the landing bucket, check them on
# ccc-server, then place each file in clean or quarantine.
#
# Contract (Task Plan) end-state:
#   clean key:      <LAB>/<test_id>.json
#   quarantine key: <LAB>/<basename of landing key>  + object tag reason=<code>
#   decision log:   scanner/<YYYY-MM-DD>/<HHMMSS>-<LAB>-<TEST_ID>.log
#   alert:          ./send-alert.sh <lab_id> <landing key> <reason> [test_id]
#
# Safe-transfer note (differs from a naive `aws s3 mv`):
#   S3 "move" is copy+delete and is not atomic. This script uploads the *local
#   bytes that were validated*, then tags/logs, and only then deletes the
#   landing object — and only if the source identity (ETag/VersionId) is still
#   the one that was validated.
#
# Alert setup (required once on ccc-server, outside Git):
#   ./10-setup-alerts.sh
#   Creates ~/.config/ccc/alert.conf (ALERT_TO=...) and ~/.msmtprc.
#   send-alert.sh refuses to run without those files. scan.sh still quarantines
#   if the mail fails.
#
# Usage (on ccc-server; profile/buckets come from config.sh):
#   export AWS_PROFILE=course          # optional — config.sh already defaults to course
#   export COURSE_AWS_ACCOUNT_ID=<12-digit course account>   # mandatory for live/cron
#   ./scripts/scan.sh
#
# Cron (scan.sh locks itself — do NOT wrap with an outer flock).
# On the shared deployment VM the install path is typically under /home/yousef;
# use the real home + clone path on that host (do not hardcode in this script):
#   * * * * * COURSE_AWS_ACCOUNT_ID=xxxxxxxxxxxx \
#       /home/yousef/Cloud-Computing-Project/scripts/scan.sh >>/home/yousef/scan.log 2>&1
#
# Deletion: uses DeleteObject + If-Match (ETag) so S3 places a delete marker.
# We do NOT delete by VersionId — that would make an older version current and
# re-expose it to the next scan. Never unconditional delete.
#
# copy-object --if-none-match "*" is supported by AWS CLI v2.43.7 (course VM)
# and S3 conditional copy (docs: s3api copy-object --if-none-match).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"
# shellcheck source=config.sh
source ./config.sh
# shellcheck source=scan-policy.sh
source ./scan-policy.sh

# config.sh already sets AWS_PROFILE=course; keep an explicit non-default fallback.
export AWS_PROFILE="${AWS_PROFILE:-course}"
export AWS_REGION AWS_DEFAULT_REGION

SEND_ALERT_CMD="${SEND_ALERT_CMD:-$SCRIPT_DIR/send-alert.sh}"

# Fail closed before any real S3 I/O. Local mocked tests/demo MUST set
# SCAN_MOCK_MODE=1 so this stays fully offline (no STS).
require_course_account() {
  if [ "${SCAN_MOCK_MODE:-0}" = "1" ]; then
    return 0
  fi
  if [ -z "${COURSE_AWS_ACCOUNT_ID:-}" ]; then
    echo "scan.sh: STOP — COURSE_AWS_ACCOUNT_ID is not set. Refusing real AWS." >&2
    echo "Set the lecturer course account id (authorized course account only)." >&2
    exit 1
  fi
  if ! [[ "$COURSE_AWS_ACCOUNT_ID" =~ ^[0-9]{12}$ ]]; then
    echo "scan.sh: STOP — COURSE_AWS_ACCOUNT_ID must be 12 digits." >&2
    exit 1
  fi
  local acct
  if ! acct="$("$AWS_CMD" sts get-caller-identity --profile "${AWS_PROFILE:-course}" \
    --query Account --output text 2>/dev/null)"; then
    echo "scan.sh: STOP — sts get-caller-identity failed for profile ${AWS_PROFILE:-course}." >&2
    exit 1
  fi
  if [ "$acct" != "$COURSE_AWS_ACCOUNT_ID" ]; then
    echo "scan.sh: STOP — account mismatch profile=${AWS_PROFILE:-course} got=$acct want=$COURSE_AWS_ACCOUNT_ID" >&2
    exit 1
  fi
}

# Runtime state (set in main / process_one)
WORK_DIR=""
LOCK_DIR=""
LOCK_FD=""
SRC_ETAG=""
SRC_VERSION=""
SRC_LAST_MODIFIED=""
SRC_CONTENT_LENGTH=""
SRC_SHA_META=""
RECOVERY_CLEAN=0
REASON_CODE=""
JSON_TEST_ID=""
JSON_LAB_ID=""

# ---------------------------------------------------------------------------
# Workdir + locking (one EXIT trap owns both)
# ---------------------------------------------------------------------------
cleanup_all() {
  if [ -n "${WORK_DIR:-}" ] && [ -d "${WORK_DIR:-}" ]; then
    rm -rf "$WORK_DIR"
  fi
  if [ -n "${LOCK_DIR:-}" ] && [ -d "${LOCK_DIR:-}" ]; then
    rmdir "$LOCK_DIR" 2>/dev/null || true
  fi
}

diag() {
  # Path inside the secure workdir for stderr/stdout scraps
  printf '%s/%s' "$WORK_DIR" "$1"
}

acquire_lock() {
  if [ "$SCAN_SKIP_LOCK" = "1" ]; then
    return 0
  fi
  # Single strategy: flock when available; otherwise atomic mkdir.
  # Cron must not wrap this script in another flock (see header).
  if command -v flock >/dev/null 2>&1; then
    exec 9>"$SCAN_LOCK_FILE"
    LOCK_FD=9
    if ! flock -n 9; then
      echo "scan.sh: another run holds $SCAN_LOCK_FILE — exiting" >&2
      exit 0
    fi
    return 0
  fi
  LOCK_DIR="${SCAN_LOCK_FILE}.d"
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "scan.sh: another run holds $LOCK_DIR — exiting" >&2
    exit 0
  fi
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
utc_now() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }
utc_day() { date -u '+%Y-%m-%d'; }
utc_hms() { date -u '+%H%M%S'; }

reason_tag_ok() {
  case "$1" in
    *[!A-Za-z0-9._:/=+@-]*) return 1 ;;
    "") return 1 ;;
    *) return 0 ;;
  esac
}

sanitize_reason_tag() {
  local r="$1"
  r="${r// /_}"
  r="$(printf '%s' "$r" | tr -cd 'A-Za-z0-9._:/=+@-')"
  [ -z "$r" ] && r="unspecified"
  printf '%s' "${r:0:256}"
}

fail_reason() {
  REASON_CODE="$1"
}

# Expected: incoming/<LAB>/<file>.json — no newlines, no "..".
parse_landing_key() {
  local key="$1"
  KEY_LAB=""
  KEY_FILE=""
  KEY_BASE=""

  case "$key" in
    *..*|*$'\n'*|*$'\r'*|*$'\t'*) return 1 ;;
  esac

  if [[ ! "$key" =~ ^incoming/([A-Za-z0-9][A-Za-z0-9_-]*)/([^/]+)\.json$ ]]; then
    return 1
  fi
  KEY_LAB="${BASH_REMATCH[1]}"
  KEY_FILE="${BASH_REMATCH[2]}.json"
  KEY_BASE="$KEY_FILE"

  local allowed=0 lab
  for lab in $LABS; do
    if [ "$lab" = "$KEY_LAB" ]; then
      allowed=1
      break
    fi
  done
  [ "$allowed" -eq 1 ]
}

# Identifiers: no path separators, no control chars.
id_is_safe() {
  local s="$1"
  if [[ ! "$s" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]]; then
    return 1
  fi
  # Reject ASCII controls explicitly (defense if regex engine differs)
  case "$s" in
    *[[:cntrl:]]*) return 1 ;;
  esac
  return 0
}

sha256_file() {
  sha256sum "$1" | awk '{print $1}'
}

classify_aws_error() {
  local out="$1"
  if [ ! -f "$out" ]; then
    echo error
    return 0
  fi
  if grep -qE 'Not Found|404|NoSuchKey|NotFound' "$out"; then
    echo notfound
  elif grep -qE 'AccessDenied|Forbidden|UnauthorizedOperation|403' "$out"; then
    echo denied
  elif grep -qE 'PreconditionFailed|412|IfNoneMatch|if-none-match' "$out"; then
    echo precondition
  else
    echo error
  fi
}

# List keys as NUL-separated records (untrusted keys may contain newlines).
# Writes to $1 (file path). Returns 0/1.
list_incoming_keys_nul() {
  local out_file="$1"
  local token="" page errf
  : >"$out_file"
  errf="$(diag list.err)"
  while true; do
    local args=(s3api list-objects-v2 --bucket "$LANDING_BUCKET" --prefix "incoming/" --output json)
    if [ -n "$token" ]; then
      args+=(--continuation-token "$token")
    fi
    if ! page="$("$AWS_CMD" "${args[@]}" 2>"$errf")"; then
      echo "scan.sh: list-objects-v2 failed:" >&2
      cat "$errf" >&2
      return 1
    fi
    # Emit each Key as a NUL-terminated record; skip empty.
    printf '%s' "$page" | jq -j '.Contents[]?.Key // empty | select(length>0) | . + "\u0000"' >>"$out_file" \
      || true
    token="$(printf '%s' "$page" | jq -r '.NextContinuationToken // empty')"
    if [ -z "$token" ] || [ "$token" = "null" ]; then
      break
    fi
  done
  return 0
}

# Bind to one source object: ETag, VersionId, LastModified, ContentLength, sha256 meta.
# Sets SRC_* globals. Returns 0 ok, 1 failure (classify via diag head.err).
head_source_object() {
  local bucket="$1" key="$2"
  local out errf
  errf="$(diag head.err)"
  SRC_ETAG=""
  SRC_VERSION=""
  SRC_LAST_MODIFIED=""
  SRC_CONTENT_LENGTH=""
  SRC_SHA_META=""
  # Which landing upload this is: a hash of its key (no commas, safe in --metadata)
  SRC_KEY_HASH="$(printf '%s' "$key" | sha256sum | cut -c1-16)"
  if ! out="$("$AWS_CMD" s3api head-object --bucket "$bucket" --key "$key" --output json 2>"$errf")"; then
    return 1
  fi
  SRC_ETAG="$(printf '%s' "$out" | jq -r '.ETag // empty' | tr -d '"')"
  SRC_VERSION="$(printf '%s' "$out" | jq -r '.VersionId // empty')"
  SRC_LAST_MODIFIED="$(printf '%s' "$out" | jq -r '.LastModified // empty')"
  SRC_CONTENT_LENGTH="$(printf '%s' "$out" | jq -r '.ContentLength // empty')"
  SRC_SHA_META="$(printf '%s' "$out" | jq -r '.Metadata.sha256 // .Metadata.SHA256 // empty')"
  if [ -z "$SRC_ETAG" ] || [ -z "$SRC_LAST_MODIFIED" ] || [ -z "$SRC_CONTENT_LENGTH" ]; then
    echo "scan.sh: incomplete head-object for $key" >&2
    return 1
  fi
  return 0
}

# head for clean/duplicate — prints exists|notfound|denied|error|precondition
object_exists() {
  local bucket="$1" key="$2"
  local errf
  errf="$(diag head-exist.err)"
  if "$AWS_CMD" s3api head-object --bucket "$bucket" --key "$key" >/dev/null 2>"$errf"; then
    echo exists
    return 0
  fi
  classify_aws_error "$errf"
}

# Read metadata JSON fields from an existing clean object (stdout = json snippet).
head_clean_meta() {
  local key="$1"
  local out errf
  errf="$(diag head-clean.err)"
  if ! out="$("$AWS_CMD" s3api head-object --bucket "$CLEAN_BUCKET" --key "$key" --output json 2>"$errf")"; then
    return 1
  fi
  printf '%s' "$out"
}

# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------
check_remote_size() {
  # Uses SRC_CONTENT_LENGTH from head_source_object (before download).
  if ! [[ "$SRC_CONTENT_LENGTH" =~ ^[0-9]+$ ]]; then
    REASON_CODE="size-meta-invalid"
    return 2
  fi
  if [ "$SRC_CONTENT_LENGTH" -le 0 ] || [ "$SRC_CONTENT_LENGTH" -gt "$SCAN_MAX_BYTES" ]; then
    fail_reason "file-too-large"
    return 1
  fi
  return 0
}

check_size_local() {
  local path="$1" size
  size="$(wc -c <"$path" | tr -d ' ')"
  if [ "$size" -le 0 ] || [ "$size" -gt "$SCAN_MAX_BYTES" ]; then
    fail_reason "file-too-large"
    return 1
  fi
  return 0
}

check_file_type() {
  local path="$1" mime raw stripped
  mime="$("$FILE_CMD" --mime-type -b "$path" 2>/dev/null || true)"
  case "$mime" in
    application/json|text/plain|text/json|application/javascript) ;;
    *)
      fail_reason "bad-filetype"
      return 1
      ;;
  esac
  raw="$(wc -c <"$path" | tr -d ' ')"
  stripped="$(tr -d '\0' <"$path" | wc -c | tr -d ' ')"
  if [ "$raw" -ne "$stripped" ]; then
    fail_reason "bad-filetype"
    return 1
  fi
  if [ "$(head -c 2 "$path" | LC_ALL=C tr -d '\0')" = "MZ" ]; then
    fail_reason "bad-filetype"
    return 1
  fi
  return 0
}

check_clamav() {
  local path="$1" rc=0 outf errf
  outf="$(diag clam.out)"
  errf="$(diag clam.err)"
  set +e
  "$CLAMSCAN_CMD" --no-summary "$path" >"$outf" 2>"$errf"
  rc=$?
  set -e
  case "$rc" in
    0) return 0 ;;
    1)
      fail_reason "clamav"
      return 1
      ;;
    *)
      REASON_CODE="clamav-unavailable"
      return 2
      ;;
  esac
}

# Formula check on *decoded* JSON string values (handles \u003d HYPERLINK etc.).
check_formula_in_json() {
  local path="$1" hit
  if ! hit="$(jq -r '
    def bad:
      tostring
      | test("^=\\s*HYPERLINK\\s*\\(";"i")
        or test("^=\\s*CMD\\s*\\(";"i")
        or test("^=\\s*SYSTEM\\s*\\(";"i")
        or test("^=[A-Za-z]");
    [.. | strings | select(bad)] | length
  ' "$path" 2>"$(diag jq-formula.err)")"; then
    REASON_CODE="jq-failed"
    return 2
  fi
  if [ "$hit" != "0" ]; then
    fail_reason "formula-injection"
    return 1
  fi
  return 0
}

# Also scan raw bytes for common formula forms (defense in depth before jq).
check_formula_raw() {
  local path="$1"
  if grep -Eiq '=\s*HYPERLINK\s*\(|=\s*CMD\s*\(|=\s*SYSTEM\s*\(' "$path"; then
    fail_reason "formula-injection"
    return 1
  fi
  return 0
}

# Exactly one top-level JSON object; schema; safe ids; sampled_at shape; ranges.
# Sets JSON_TEST_ID / JSON_LAB_ID only after id_is_safe passes.
check_json_schema() {
  local path="$1" report tid lid
  JSON_TEST_ID=""
  JSON_LAB_ID=""

  # Syntax first (invalid JSON is malicious/bad content → quarantine, not DEFER).
  if ! jq -e . "$path" >/dev/null 2>"$(diag jq-parse.err)"; then
    fail_reason "bad-json"
    return 1
  fi

  # Slurp: require exactly one top-level value and it must be an object.
  if ! report="$(
    SCAN_HGB_MIN="$SCAN_HGB_MIN" SCAN_HGB_MAX="$SCAN_HGB_MAX" \
    SCAN_WBC_MIN="$SCAN_WBC_MIN" SCAN_WBC_MAX="$SCAN_WBC_MAX" \
    SCAN_PLT_MIN="$SCAN_PLT_MIN" SCAN_PLT_MAX="$SCAN_PLT_MAX" \
    SCAN_RBC_MIN="$SCAN_RBC_MIN" SCAN_RBC_MAX="$SCAN_RBC_MAX" \
    SCAN_HCT_MIN="$SCAN_HCT_MIN" SCAN_HCT_MAX="$SCAN_HCT_MAX" \
    jq -s -r '
      def num($x): ($x|type) == "number";
      def str($x): ($x|type) == "string" and ($x|length) > 0;
      def no_ctrl($x): str($x) and (($x | explode | map(select(. < 32 or . == 127)) | length) == 0);
      def id_ok($x): no_ctrl($x) and ($x|test("^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$"));
      def iso8601($x): str($x) and ($x|test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})$"));
      def in_range($v; $lo; $hi): num($v) and ($v >= ($lo|tonumber)) and ($v <= ($hi|tonumber));
      def check_result:
        . as $r
        | if (str($r.code)|not) or (num($r.value)|not) or (str($r.unit)|not) then "bad-schema"
          else
            ($r.code|ascii_upcase) as $c
            | if $c == "HGB" then (if in_range($r.value; env.SCAN_HGB_MIN; env.SCAN_HGB_MAX) then empty else "impossible-value" end)
              elif $c == "WBC" then (if in_range($r.value; env.SCAN_WBC_MIN; env.SCAN_WBC_MAX) then empty else "impossible-value" end)
              elif $c == "PLT" then (if in_range($r.value; env.SCAN_PLT_MIN; env.SCAN_PLT_MAX) then empty else "impossible-value" end)
              elif $c == "RBC" then (if in_range($r.value; env.SCAN_RBC_MIN; env.SCAN_RBC_MAX) then empty else "impossible-value" end)
              elif $c == "HCT" then (if in_range($r.value; env.SCAN_HCT_MIN; env.SCAN_HCT_MAX) then empty else "impossible-value" end)
              else "bad-schema" end
          end;
      if length != 1 then "bad-json"
      elif (.[0]|type) != "object" then "bad-schema"
      else
        .[0] as $o
        | if (id_ok($o.test_id)|not) then "bad-schema"
          elif (id_ok($o.lab_id)|not) then "bad-schema"
          elif (no_ctrl($o.patient_id)|not) then "bad-schema"
          elif (no_ctrl($o.test_type)|not) then "bad-schema"
          elif (iso8601($o.sampled_at)|not) then "bad-schema"
          elif (($o.results|type) != "array") or (($o.results|length) < 1) then "bad-schema"
          else
            ([$o.results[] | check_result] | map(select(length>0)) | .[0] // null) as $err
            | if $err != null then $err
              else "OK\u0001\($o.test_id)\u0001\($o.lab_id)"
              end
          end
      end
    ' "$path" 2>"$(diag jq-schema.err)"
  )"; then
    REASON_CODE="jq-failed"
    return 2
  fi

  if [[ "$report" == OK$'\1'* ]]; then
    tid="$(printf '%s' "$report" | cut -d $'\1' -f2)"
    lid="$(printf '%s' "$report" | cut -d $'\1' -f3)"
    if ! id_is_safe "$tid" || ! id_is_safe "$lid"; then
      fail_reason "bad-schema"
      return 1
    fi
    JSON_TEST_ID="$tid"
    JSON_LAB_ID="$lid"
    return 0
  fi
  fail_reason "$report"
  return 1
}

check_sha256() {
  local path="$1" expected="$2" actual
  actual="$(sha256_file "$path")"
  if [ -z "$expected" ] || [ "$expected" = "null" ]; then
    fail_reason "sha256-mismatch"
    return 1
  fi
  if [ "$actual" != "$expected" ]; then
    fail_reason "sha256-mismatch"
    return 1
  fi
  return 0
}

check_lab_identity() {
  local folder_lab="$1" json_lab="$2"
  if [ "$folder_lab" != "$json_lab" ]; then
    fail_reason "lab-id-mismatch"
    return 1
  fi
  return 0
}

# Upload hours from source LastModified in SCAN_HOURS_TZ (not scanner "now").
# Returns 0 ok, 1 outside-hours, 2 defer (bad/missing timestamp).
check_upload_hours() {
  if [ "$SCAN_HOURS_ENABLED" != "1" ]; then
    return 0
  fi
  local lm="$SRC_LAST_MODIFIED" hour epoch
  if [ -z "$lm" ] || [ "$lm" = "null" ]; then
    REASON_CODE="timestamp-unavailable"
    return 2
  fi
  # LastModified examples: 2026-12-14T08:15:00.000Z
  if ! epoch="$(TZ=UTC date -d "$lm" '+%s' 2>/dev/null || date -ujf '%Y-%m-%dT%H:%M:%S' "${lm%%.*}" '+%s' 2>/dev/null)"; then
    REASON_CODE="timestamp-unavailable"
    return 2
  fi
  if [ -z "$epoch" ] || ! [[ "$epoch" =~ ^[0-9]+$ ]]; then
    REASON_CODE="timestamp-unavailable"
    return 2
  fi
  hour="$(TZ="$SCAN_HOURS_TZ" date -d "@$epoch" '+%H' 2>/dev/null || TZ="$SCAN_HOURS_TZ" date -r "$epoch" '+%H' 2>/dev/null || true)"
  if [ -z "$hour" ]; then
    REASON_CODE="timestamp-unavailable"
    return 2
  fi
  hour=$((10#$hour))
  if [ "$hour" -lt "$SCAN_HOURS_START" ] || [ "$hour" -ge "$SCAN_HOURS_END" ]; then
    fail_reason "outside-hours"
    return 1
  fi
  return 0
}

# Duplicate vs recovery:
#   Recovery only when clean metadata records the *same source identity*
#   (src_etag + src_ver + src_lm + src_kh) as the landing object we bound — not merely same SHA.
#   Without bucket versioning (course account) src_ver is always empty and identical bytes
#   have the same ETag, so the upload time (LastModified) and the landing key hash are what
#   tell a real re-upload (duplicate) from the scanner's own unfinished move (recovery).
check_duplicate() {
  local lab="$1" test_id="$2" local_sha="$3"
  local key="$lab/$test_id.json" status meta remote_sha remote_etag remote_ver remote_lm remote_kh
  RECOVERY_CLEAN=0

  status="$(object_exists "$CLEAN_BUCKET" "$key")"
  case "$status" in
    notfound) return 0 ;;
    denied|error|precondition)
      REASON_CODE="duplicate-check-aws-error"
      return 2
      ;;
    exists)
      if ! meta="$(head_clean_meta "$key")"; then
        REASON_CODE="duplicate-check-aws-error"
        return 2
      fi
      remote_sha="$(printf '%s' "$meta" | jq -r '.Metadata.sha256 // empty')"
      remote_etag="$(printf '%s' "$meta" | jq -r '.Metadata.src_etag // empty')"
      remote_ver="$(printf '%s' "$meta" | jq -r '.Metadata.src_ver // empty')"
      remote_lm="$(printf '%s' "$meta" | jq -r '.Metadata.src_lm // empty')"
      remote_kh="$(printf '%s' "$meta" | jq -r '.Metadata.src_kh // empty')"
      if [ -n "$remote_etag" ] \
        && [ "$remote_etag" = "$SRC_ETAG" ] \
        && [ "${remote_ver:-}" = "${SRC_VERSION:-}" ] \
        && [ -n "$remote_lm" ] && [ "$remote_lm" = "${SRC_LAST_MODIFIED:-}" ] \
        && [ -n "$remote_kh" ] && [ "$remote_kh" = "${SRC_KEY_HASH:-}" ] \
        && [ -n "$remote_sha" ] && [ "$remote_sha" = "$local_sha" ]; then
        RECOVERY_CLEAN=1
        return 0
      fi
      fail_reason "duplicate-test-id"
      return 1
      ;;
    *)
      REASON_CODE="duplicate-check-aws-error"
      return 2
      ;;
  esac
}

# ---------------------------------------------------------------------------
# Transfers
# ---------------------------------------------------------------------------
write_decision_log() {
  local decision="$1" lab="$2" test_id="$3" landing_key="$4" reason_code="$5" detail="$6"
  local tmp log_key stamp errf
  stamp="$(utc_hms)"
  tmp="$(mktemp "$WORK_DIR/decision.XXXXXX")"
  errf="$(diag log.err)"
  {
    echo "time=$(utc_now)"
    echo "decision=$decision"
    echo "lab_id=$lab"
    echo "test_id=$test_id"
    echo "landing_key=$landing_key"
    echo "reason_code=$reason_code"
    echo "detail=$detail"
    echo "src_etag=${SRC_ETAG:-}"
    echo "src_version=${SRC_VERSION:-}"
    echo "server=$(hostname 2>/dev/null || echo unknown)"
    echo "profile=${AWS_PROFILE:-}"
  } >"$tmp"

  log_key="scanner/$(utc_day)/${stamp}-${lab}-${test_id}-$$-$RANDOM.log"
  if ! "$AWS_CMD" s3 cp "$tmp" "s3://$LOGS_BUCKET/$log_key" >/dev/null 2>"$errf"; then
    echo "scan.sh: decision log upload failed for $landing_key" >&2
    cat "$errf" >&2
    rm -f "$tmp"
    return 1
  fi
  rm -f "$tmp"
  return 0
}

# Delete landing only if it is still the bound source object.
# Uses DeleteObject WITHOUT VersionId + If-Match ETag → S3 creates a delete
# marker as the current version, so older versions stay noncurrent and are
# NOT listed by list-objects-v2 (cannot be scanned again unintentionally).
# Never deletes by VersionId (that would resurrect an older version as current).
# Never unconditional delete.
delete_landing_if_same_source() {
  local key="$1"
  local errf now_etag now_ver out
  errf="$(diag rehead.err)"
  if ! out="$("$AWS_CMD" s3api head-object --bucket "$LANDING_BUCKET" --key "$key" --output json 2>"$errf")"; then
    echo "scan.sh: cannot re-HEAD landing before delete: $key" >&2
    cat "$errf" >&2
    return 1
  fi
  now_etag="$(printf '%s' "$out" | jq -r '.ETag // empty' | tr -d '"')"
  now_ver="$(printf '%s' "$out" | jq -r '.VersionId // empty')"
  if [ -z "$SRC_ETAG" ]; then
    echo "scan.sh: missing source ETag — refusing delete of $key" >&2
    return 1
  fi
  if [ "$now_etag" != "$SRC_ETAG" ]; then
    echo "scan.sh: source replaced during processing — not deleting $key (bound etag=$SRC_ETAG now=$now_etag)" >&2
    return 2
  fi
  if [ -n "${SRC_VERSION:-}" ] && [ "$SRC_VERSION" != "null" ] && [ "${now_ver:-}" != "${SRC_VERSION:-}" ]; then
    echo "scan.sh: source version changed — not deleting $key (bound ver=$SRC_VERSION now=$now_ver)" >&2
    return 2
  fi

  errf="$(diag rm.err)"
  if "$AWS_CMD" s3api delete-object --bucket "$LANDING_BUCKET" --key "$key" \
    --if-match "$SRC_ETAG" >/dev/null 2>"$errf"; then
    return 0
  fi
  echo "scan.sh: conditional delete failed — retaining landing: $key" >&2
  cat "$errf" >&2
  return 1
}

# Conditional put to clean: If-None-Match * (no overwrite).
put_clean_conditional() {
  local local_path="$1" dest_key="$2" local_sha="$3"
  local errf
  errf="$(diag put-clean.err)"
  # Metadata carries content hash + source identity for recovery detection.
  if ! "$AWS_CMD" s3api put-object \
    --bucket "$CLEAN_BUCKET" \
    --key "$dest_key" \
    --body "$local_path" \
    --if-none-match "*" \
    --metadata "sha256=$local_sha,src_etag=$SRC_ETAG,src_ver=${SRC_VERSION:-},src_lm=${SRC_LAST_MODIFIED:-},src_kh=${SRC_KEY_HASH:-}" \
    >/dev/null 2>"$errf"; then
    case "$(classify_aws_error "$errf")" in
      precondition)
        fail_reason "duplicate-test-id"
        return 3
        ;;
      *)
        cat "$errf" >&2
        return 1
        ;;
    esac
  fi
  return 0
}

finalize_clean() {
  local local_path="$1" lab="$2" test_id="$3" landing_key="$4" local_sha="$5"
  local dest_key="$lab/$test_id.json" rc

  if [ "$RECOVERY_CLEAN" != "1" ]; then
    set +e
    put_clean_conditional "$local_path" "$dest_key" "$local_sha"
    rc=$?
    set -e
    if [ "$rc" -eq 3 ]; then
      # Lost race: object appeared between duplicate check and put.
      finalize_quarantine "$local_path" "$lab" "$test_id" "$landing_key" "duplicate-test-id" \
        "Duplicate test_id (conditional put precondition failed)"
      return 0
    fi
    if [ "$rc" -ne 0 ]; then
      return 1
    fi
  fi

  if ! write_decision_log "CLEAN" "$lab" "$test_id" "$landing_key" "ok" "passed-all-checks"; then
    return 1
  fi

  set +e
  delete_landing_if_same_source "$landing_key"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    echo "scan.sh: CLEAN written but landing not removed (rc=$rc): $landing_key" >&2
    # Do not claim a fully successful transfer.
    echo "CLEAN_PARTIAL  $landing_key -> s3://$CLEAN_BUCKET/$dest_key (landing-delete-failed)"
    return 1
  fi
  echo "CLEAN  $landing_key -> s3://$CLEAN_BUCKET/$dest_key"
  return 0
}

# Quarantine write that never blindly overwrites another source's evidence.
# Contract path: <LAB>/<basename>. If that key already exists (If-None-Match *),
# store under <LAB>/<stem>.src-<etag>.json instead. (The course account has no
# versioning, so If-None-Match is what keeps the first evidence file.)
# Oversized objects may use server-side copy (no local body) to the chosen key.
put_quarantine_evidence() {
  # sets QUAR_DEST_KEY; uses SRC_ETAG/SRC_VERSION; args: local_path|SERVER_COPY landing_key lab
  local local_path="$1" landing_key="$2" lab="$3"
  local base stem primary alt errf local_sha=""
  base="$(basename "$landing_key")"
  stem="${base%.json}"
  primary="$lab/$base"
  # Sanitize etag for key suffix (hex/cksum-safe).
  alt="$lab/${stem}.src-$(printf '%s' "${SRC_ETAG:-unknown}" | tr -cd 'A-Za-z0-9._-').json"
  errf="$(diag put-q.err)"
  QUAR_DEST_KEY="$primary"

  if [ "$local_path" != "SERVER_COPY" ] && [ -f "$local_path" ]; then
    local_sha="$(sha256_file "$local_path")"
  fi

  _quar_put_one() {
    local dest="$1"
    # Scanner has no GetObject on quarantine — never HEAD there. Use conditional
    # PutObject / CopyObject (If-None-Match *) so an existing key is not replaced.
    if [ "$local_path" = "SERVER_COPY" ] || [ ! -f "$local_path" ]; then
      if ! "$AWS_CMD" s3api copy-object \
        --bucket "$QUARANTINE_BUCKET" \
        --key "$dest" \
        --copy-source "${LANDING_BUCKET}/${landing_key}" \
        --metadata-directive REPLACE \
        --metadata "src_etag=${SRC_ETAG:-},src_ver=${SRC_VERSION:-}" \
        --if-none-match "*" \
        >/dev/null 2>"$errf"; then
        case "$(classify_aws_error "$errf")" in
          precondition) return 3 ;;
          *) return 1 ;;
        esac
      fi
      return 0
    fi
    if ! "$AWS_CMD" s3api put-object \
      --bucket "$QUARANTINE_BUCKET" \
      --key "$dest" \
      --body "$local_path" \
      --metadata "sha256=${local_sha},src_etag=${SRC_ETAG:-},src_ver=${SRC_VERSION:-}" \
      --if-none-match "*" \
      >/dev/null 2>"$errf"; then
      case "$(classify_aws_error "$errf")" in
        precondition) return 3 ;;
        *) return 1 ;;
      esac
    fi
    return 0
  }

  set +e
  _quar_put_one "$primary"
  local prc=$?
  set -e
  if [ "$prc" -eq 0 ]; then
    QUAR_DEST_KEY="$primary"
    return 0
  fi
  if [ "$prc" -eq 1 ]; then
    cat "$errf" >&2
    return 1
  fi
  # Primary occupied — do not overwrite; write etag-qualified evidence key.
  echo "scan.sh: quarantine key exists — writing alternate evidence key (no overwrite)" >&2
  set +e
  _quar_put_one "$alt"
  prc=$?
  set -e
  if [ "$prc" -eq 0 ]; then
    QUAR_DEST_KEY="$alt"
    return 0
  fi
  if [ "$prc" -eq 3 ]; then
    echo "scan.sh: alternate quarantine key also occupied — retaining landing" >&2
    return 1
  fi
  cat "$errf" >&2
  return 1
}

finalize_quarantine() {
  local local_path="$1" lab="$2" test_id="$3" landing_key="$4" reason_code="$5" human_reason="$6"
  local dest_key tag errf alert_status rc

  tag="$(sanitize_reason_tag "$reason_code")"
  reason_tag_ok "$tag" || tag="unspecified"

  if ! put_quarantine_evidence "$local_path" "$landing_key" "$lab"; then
    echo "scan.sh: quarantine evidence write failed for $landing_key" >&2
    return 1
  fi
  dest_key="$QUAR_DEST_KEY"

  errf="$(diag tag.err)"
  if ! "$AWS_CMD" s3api put-object-tagging \
    --bucket "$QUARANTINE_BUCKET" \
    --key "$dest_key" \
    --tagging "TagSet=[{Key=reason,Value=$tag}]" >/dev/null 2>"$errf"; then
    echo "scan.sh: quarantine tagging failed for $dest_key — leaving landing in place" >&2
    cat "$errf" >&2
    return 1
  fi

  # Alert only after evidence is stored; pass the exact quarantine object key
  # (primary LAB/basename or alternate LAB/stem.src-<etag>.json).
  alert_status="sent"
  if ! "$SEND_ALERT_CMD" "$lab" "$landing_key" "$human_reason" "$test_id" "$dest_key" \
    >"$(diag alert.out)" 2>"$(diag alert.err)"; then
    alert_status="failed"
    echo "scan.sh: alert e-mail failed (file stays quarantined): $landing_key" >&2
  fi

  if ! write_decision_log "QUARANTINE" "$lab" "$test_id" "$landing_key" "$tag" \
    "alert=$alert_status;quarantine_key=$dest_key"; then
    return 1
  fi

  set +e
  delete_landing_if_same_source "$landing_key"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    echo "scan.sh: QUARANTINE written but landing not removed (rc=$rc): $landing_key" >&2
    echo "QUARANTINE_PARTIAL  $landing_key -> s3://$QUARANTINE_BUCKET/$dest_key reason=$tag alert=$alert_status"
    return 1
  fi
  echo "QUARANTINE  $landing_key -> s3://$QUARANTINE_BUCKET/$dest_key reason=$tag alert=$alert_status"
  return 0
}

defer_object() {
  local landing_key="$1" lab="$2" test_id="$3" detail="$4"
  echo "DEFER  $landing_key ($detail)" >&2
  write_decision_log "DEFER" "${lab:-unknown}" "${test_id:-unknown}" "$landing_key" "scanner-error" "$detail" || true
  return 0
}

# ---------------------------------------------------------------------------
# Per-object pipeline
# ---------------------------------------------------------------------------
process_one() {
  local key="$1"
  local local_path actual_sha rc
  JSON_TEST_ID="unknown"
  JSON_LAB_ID="unknown"
  RECOVERY_CLEAN=0
  REASON_CODE=""

  if ! parse_landing_key "$key"; then
    echo "scan.sh: skipping unsafe or unexpected key" >&2
    defer_object "$key" "unknown" "unknown" "unsafe-key"
    return 0
  fi

  # 1) Bind source identity + metadata BEFORE download.
  if ! head_source_object "$LANDING_BUCKET" "$key"; then
    case "$(classify_aws_error "$(diag head.err)")" in
      notfound) echo "scan.sh: object disappeared before scan: $key" >&2 ;;
      denied) defer_object "$key" "$KEY_LAB" "unknown" "head-access-denied"; return 0 ;;
      *) defer_object "$key" "$KEY_LAB" "unknown" "head-failed"; return 0 ;;
    esac
    return 0
  fi

  # 2) Reject oversized objects without downloading body.
  set +e
  check_remote_size
  rc=$?
  set -e
  if [ "$rc" -eq 2 ]; then
    defer_object "$key" "$KEY_LAB" "unknown" "size-meta-invalid"
    return 0
  fi
  if [ "$rc" -eq 1 ]; then
    finalize_quarantine "SERVER_COPY" "$KEY_LAB" "unknown" "$key" "$REASON_CODE" \
      "File size rejected before download ($REASON_CODE)"
    return 0
  fi

  local_path="$WORK_DIR/body.$KEY_BASE"
  rm -f "$local_path"
  if ! "$AWS_CMD" s3api get-object \
    --bucket "$LANDING_BUCKET" \
    --key "$key" \
    "$local_path" >/dev/null 2>"$(diag get.err)"; then
    defer_object "$key" "$KEY_LAB" "unknown" "download-failed"
    return 0
  fi
  chmod 600 "$local_path" 2>/dev/null || true

  # Defense in depth after download.
  if ! check_size_local "$local_path"; then
    finalize_quarantine "$local_path" "$KEY_LAB" "unknown" "$key" "$REASON_CODE" \
      "File size rejected ($REASON_CODE)"
    return 0
  fi

  if ! check_file_type "$local_path"; then
    finalize_quarantine "$local_path" "$KEY_LAB" "unknown" "$key" "$REASON_CODE" \
      "Rejected file type ($REASON_CODE)"
    return 0
  fi

  set +e
  check_clamav "$local_path"
  rc=$?
  set -e
  if [ "$rc" -eq 2 ]; then
    defer_object "$key" "$KEY_LAB" "unknown" "clamav-unavailable"
    return 0
  fi
  if [ "$rc" -eq 1 ]; then
    finalize_quarantine "$local_path" "$KEY_LAB" "unknown" "$key" "$REASON_CODE" \
      "ClamAV: malware signature detected"
    return 0
  fi

  if ! check_formula_raw "$local_path"; then
    finalize_quarantine "$local_path" "$KEY_LAB" "unknown" "$key" "$REASON_CODE" \
      "Suspicious formula-like content"
    return 0
  fi

  set +e
  check_json_schema "$local_path"
  rc=$?
  set -e
  if [ "$rc" -eq 2 ]; then
    defer_object "$key" "$KEY_LAB" "unknown" "jq-failed"
    return 0
  fi
  if [ "$rc" -eq 1 ]; then
    finalize_quarantine "$local_path" "$KEY_LAB" "${JSON_TEST_ID:-unknown}" "$key" "$REASON_CODE" \
      "JSON/schema/value check failed ($REASON_CODE)"
    return 0
  fi

  set +e
  check_formula_in_json "$local_path"
  rc=$?
  set -e
  if [ "$rc" -eq 2 ]; then
    defer_object "$key" "$KEY_LAB" "$JSON_TEST_ID" "jq-failed"
    return 0
  fi
  if [ "$rc" -eq 1 ]; then
    finalize_quarantine "$local_path" "$KEY_LAB" "$JSON_TEST_ID" "$key" "$REASON_CODE" \
      "Suspicious formula-like content in JSON strings"
    return 0
  fi

  actual_sha="$(sha256_file "$local_path")"
  if ! check_sha256 "$local_path" "$SRC_SHA_META"; then
    finalize_quarantine "$local_path" "$JSON_LAB_ID" "$JSON_TEST_ID" "$key" "$REASON_CODE" \
      "SHA-256 metadata mismatch"
    return 0
  fi

  if ! check_lab_identity "$KEY_LAB" "$JSON_LAB_ID"; then
    finalize_quarantine "$local_path" "$KEY_LAB" "$JSON_TEST_ID" "$key" "$REASON_CODE" \
      "lab_id does not match upload folder"
    return 0
  fi

  set +e
  check_upload_hours
  rc=$?
  set -e
  if [ "$rc" -eq 2 ]; then
    defer_object "$key" "$JSON_LAB_ID" "$JSON_TEST_ID" "timestamp-unavailable"
    return 0
  fi
  if [ "$rc" -eq 1 ]; then
    finalize_quarantine "$local_path" "$JSON_LAB_ID" "$JSON_TEST_ID" "$key" "$REASON_CODE" \
      "Upload outside allowed lab hours (source LastModified)"
    return 0
  fi

  set +e
  check_duplicate "$JSON_LAB_ID" "$JSON_TEST_ID" "$actual_sha"
  rc=$?
  set -e
  if [ "$rc" -eq 2 ]; then
    defer_object "$key" "$JSON_LAB_ID" "$JSON_TEST_ID" "duplicate-check-aws-error"
    return 0
  fi
  if [ "$rc" -eq 1 ]; then
    finalize_quarantine "$local_path" "$JSON_LAB_ID" "$JSON_TEST_ID" "$key" "$REASON_CODE" \
      "Duplicate test_id already in clean"
    return 0
  fi

  if ! finalize_clean "$local_path" "$JSON_LAB_ID" "$JSON_TEST_ID" "$key" "$actual_sha"; then
    defer_object "$key" "$JSON_LAB_ID" "$JSON_TEST_ID" "clean-finalize-failed"
  fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
  acquire_lock

  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ccc-scan.XXXXXX")"
  chmod 700 "$WORK_DIR"
  trap cleanup_all EXIT

  # Before any S3 list/get/put (cron included). Skipped only when SCAN_MOCK_MODE=1.
  require_course_account

  echo "scan.sh: start $(utc_now) profile=$AWS_PROFILE landing=$LANDING_BUCKET"

  local keyfile
  keyfile="$(diag keys.nul)"
  if ! list_incoming_keys_nul "$keyfile"; then
    echo "scan.sh: aborting — cannot list landing" >&2
    exit 1
  fi

  if [ ! -s "$keyfile" ]; then
    echo "scan.sh: no incoming objects"
    exit 0
  fi

  local key
  while IFS= read -r -d '' key; do
    [ -z "$key" ] && continue
    process_one "$key" || echo "scan.sh: unexpected error processing a key" >&2
  done <"$keyfile"

  echo "scan.sh: done $(utc_now)"
}

main "$@"

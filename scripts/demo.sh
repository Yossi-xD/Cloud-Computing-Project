#!/usr/bin/env bash
# demo.sh — end-to-end demonstration of scan.sh (Khairy).
#
# DEFAULT: local mocked mode (no real AWS, no credentials touched).
# LIVE:    opt-in only, after explicit course-account verification.
#
#   bash scripts/demo.sh                  # mocked (safe default)
#   bash scripts/demo.sh --mock           # same
#   COURSE_AWS_ACCOUNT_ID=123456789012 \
#     bash scripts/demo.sh --live         # Ubuntu course VM only
#
# Never uses the default AWS profile. The account verification mechanism
# prevents accidental execution against unauthorized AWS accounts.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$SCRIPT_DIR"
# shellcheck source=config.sh
source ./config.sh
# shellcheck source=scan-policy.sh
source ./scan-policy.sh

MODE="mock"
COURSE_AWS_ACCOUNT_ID="${COURSE_AWS_ACCOUNT_ID:-}"
RUN_ID="R$(date -u +%Y%m%d%H%M%S)-$$"
DEMO_LAB="LAB-07"
# Single course CLI profile (config.sh default). Never "default".
COURSE_PROFILE="${AWS_PROFILE:-course}"
PASSED=0
FAILED=0
SKIPPED=0

usage() {
  cat <<EOF
Usage: $0 [--mock|--live] [--help]

  --mock   Local demonstration with mocked AWS (DEFAULT). No network, no ~/.aws.
  --live   Real S3 against the lecturer course account only. Requires:
             export COURSE_AWS_ACCOUNT_ID=<12-digit course account id>
           Uses AWS_PROFILE=course from config.sh (never "default").
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mock) MODE="mock"; shift ;;
    --live) MODE="live"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown arg: $1" >&2; usage; exit 1 ;;
  esac
done

pass() { echo "PASS  $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL  $1 — $2"; FAILED=$((FAILED + 1)); }
skip() { echo "SKIP  $1 — $2"; SKIPPED=$((SKIPPED + 1)); }

# ---------------------------------------------------------------------------
# Live account gate — fail closed
# ---------------------------------------------------------------------------
verify_course_account() {
  if [ -z "$COURSE_AWS_ACCOUNT_ID" ]; then
    echo "STOP: COURSE_AWS_ACCOUNT_ID is not set. Refusing live mode." >&2
    echo "The account verification mechanism prevents accidental execution against unauthorized AWS accounts." >&2
    exit 1
  fi
  if ! [[ "$COURSE_AWS_ACCOUNT_ID" =~ ^[0-9]{12}$ ]]; then
    echo "STOP: COURSE_AWS_ACCOUNT_ID must be a 12-digit account id." >&2
    exit 1
  fi
  # Explicit course profile only — never "default".
  local acct_p
  if ! acct_p="$(aws sts get-caller-identity --profile "$COURSE_PROFILE" --query Account --output text 2>/dev/null)"; then
    echo "STOP: cannot call sts with profile $COURSE_PROFILE. Configure course keys on ccc-server first." >&2
    exit 1
  fi
  if [ "$acct_p" != "$COURSE_AWS_ACCOUNT_ID" ]; then
    echo "STOP: account mismatch. profile=$COURSE_PROFILE account=$acct_p expected=$COURSE_AWS_ACCOUNT_ID" >&2
    echo "Aborting to avoid using an unauthorized (non-course) AWS account." >&2
    exit 1
  fi
  echo "course account verified: $COURSE_AWS_ACCOUNT_ID (profile $COURSE_PROFILE)"
}

# ---------------------------------------------------------------------------
# Fixture preparation
# ---------------------------------------------------------------------------
WORK="$ROOT/demo/generated/run-$RUN_ID"
mkdir -p "$WORK"
chmod 700 "$WORK"

EICAR="$("$ROOT/demo/generate-eicar.sh")"
OVERSIZED="$("$ROOT/demo/generate-oversized.sh")"

# Rewrite test_id in a JSON fixture to be unique for this run (when jq-parseable).
uniq_json() {
  local src="$1" dest="$2" tid="$3" lab="${4:-$DEMO_LAB}"
  if jq -e . "$src" >/dev/null 2>&1; then
    jq --arg t "$tid" --arg l "$lab" '.test_id=$t | .lab_id=(.lab_id // $l)' "$src" >"$dest"
  else
    cp "$src" "$dest"
  fi
}

# ---------------------------------------------------------------------------
# Mock environment (default mode)
# ---------------------------------------------------------------------------
setup_mock() {
  MOCK_ROOT="$WORK/mock-s3"
  mkdir -p "$MOCK_ROOT"/{buckets,meta,tags,errors,attr,size}
  export MOCK_S3_ROOT="$MOCK_ROOT"
  export MOCK_ALERT_LOG="$WORK/alerts.log"
  : >"$MOCK_ALERT_LOG"
  export MOCK_CLAM_MODE=clean
  export AWS_CMD="$SCRIPT_DIR/tests/mocks/aws"
  export CLAMSCAN_CMD="$SCRIPT_DIR/tests/mocks/clamscan"
  export FILE_CMD="$SCRIPT_DIR/tests/mocks/file"
  export SEND_ALERT_CMD="$SCRIPT_DIR/tests/mocks/send-alert.sh"
  export AWS_PROFILE="$COURSE_PROFILE"
  export SCAN_SKIP_LOCK=1
  export SCAN_MOCK_MODE=1
  # Hours off for deterministic mock demo (outside-hours covered in unit tests)
  export SCAN_HOURS_ENABLED=0
  chmod +x "$AWS_CMD" "$CLAMSCAN_CMD" "$FILE_CMD" "$SEND_ALERT_CMD"
}

mock_put_landing() {
  local file="$1" name="$2" sha_override="${3:-}"
  local key="incoming/$DEMO_LAB/$name"
  local dest="$MOCK_S3_ROOT/buckets/$LANDING_BUCKET/$key"
  mkdir -p "$(dirname "$dest")" "$(dirname "$MOCK_S3_ROOT/meta/$LANDING_BUCKET/$key")" \
           "$(dirname "$MOCK_S3_ROOT/attr/$LANDING_BUCKET/$key")"
  cp "$file" "$dest"
  local sha
  sha="$(sha256sum "$file" | awk '{print $1}')"
  if [ -n "$sha_override" ]; then
    sha="$sha_override"
  fi
  jq -nc --arg s "$sha" '{sha256:$s}' >"$MOCK_S3_ROOT/meta/$LANDING_BUCKET/$key"
  local etag
  etag="$(cksum <"$file" | awk '{print $1}')-$name"
  printf '%s|%s|%s|\n' "$etag" "v-$RUN_ID" "2026-12-14T10:00:00.000Z" \
    >"$MOCK_S3_ROOT/attr/$LANDING_BUCKET/$key"
  printf '%s' "$key"
}

# ---------------------------------------------------------------------------
# Live helpers (course account only — never called in mock mode)
# ---------------------------------------------------------------------------
live_put() {
  local file="$1" name="$2" sha_override="${3:-}"
  local key="incoming/$DEMO_LAB/$name" sha
  sha="$(sha256sum "$file" | awk '{print $1}')"
  [ -n "$sha_override" ] && sha="$sha_override"
  aws s3 cp "$file" "s3://$LANDING_BUCKET/$key" \
    --metadata "sha256=$sha" \
    --profile "$COURSE_PROFILE"
}

# ---------------------------------------------------------------------------
# Scenario runner
# ---------------------------------------------------------------------------
expect_clean() {
  local tid="$1" name="$2"
  if [ "$MODE" = "mock" ]; then
    if [ -f "$MOCK_S3_ROOT/buckets/$CLEAN_BUCKET/$DEMO_LAB/$tid.json" ]; then
      pass "$name → Clean"
    else
      fail "$name → Clean" "missing clean object"
    fi
  else
    if aws s3api head-object --bucket "$CLEAN_BUCKET" --key "$DEMO_LAB/$tid.json" \
      --profile "$COURSE_PROFILE" >/dev/null 2>&1; then
      pass "$name → Clean"
    else
      fail "$name → Clean" "not in clean"
    fi
  fi
}

expect_quarantine() {
  local fname="$1" reason="$2" name="$3"
  local key="$DEMO_LAB/$fname"
  if [ "$MODE" = "mock" ]; then
    local tagf="$MOCK_S3_ROOT/tags/$QUARANTINE_BUCKET/$key"
    if [ -f "$MOCK_S3_ROOT/buckets/$QUARANTINE_BUCKET/$key" ] \
      && grep -q "Value=$reason" "$tagf" 2>/dev/null; then
      pass "$name → Quarantine ($reason)"
    else
      fail "$name → Quarantine ($reason)" "object or tag missing"
    fi
  else
    local tag
    tag="$(aws s3api get-object-tagging --bucket "$QUARANTINE_BUCKET" --key "$key" \
      --profile "$COURSE_PROFILE" --output json 2>/dev/null \
      | jq -r '.TagSet[] | select(.Key=="reason") | .Value' || true)"
    if [ "$tag" = "$reason" ]; then
      pass "$name → Quarantine ($reason)"
    else
      fail "$name → Quarantine ($reason)" "tag='$tag'"
    fi
  fi
}

run_scan_once() {
  if [ "$MODE" = "mock" ]; then
    "$SCRIPT_DIR/scan.sh" >"$WORK/scan.out" 2>"$WORK/scan.err" || true
    cat "$WORK/scan.err" >>"$WORK/scan.out"
  else
    # cron may be running scan.sh at the same moment (it holds the lock and processes
    # our files). Then this run exits at once — wait and retry until we get the lock,
    # so every uploaded file has been handled before we check where it went.
    local tries=0
    while :; do
      AWS_PROFILE="$COURSE_PROFILE" SCAN_SKIP_LOCK=0 \
        "$SCRIPT_DIR/scan.sh" >"$WORK/scan.out" 2>"$WORK/scan.err" || true
      cat "$WORK/scan.err" >>"$WORK/scan.out"
      grep -q "another run holds" "$WORK/scan.err" || break
      tries=$((tries + 1))
      if [ "$tries" -ge 60 ]; then
        echo "WARN  scan.sh lock still held after 5 minutes — checking anyway" >&2
        break
      fi
      sleep 5
    done
  fi
}

echo "=== demo.sh mode=$MODE run_id=$RUN_ID ==="

if [ "$MODE" = "live" ]; then
  verify_course_account
  # The design accepts uploads only during lab hours; outside them every file is
  # (correctly) quarantined as outside-hours, so the scenario results would be wrong.
  if [ "${SCAN_HOURS_ENABLED:-1}" = "1" ]; then
    HOUR_NOW=$((10#$(TZ="$SCAN_HOURS_TZ" date +%H)))
    if [ "$HOUR_NOW" -lt "$SCAN_HOURS_START" ] || [ "$HOUR_NOW" -ge "$SCAN_HOURS_END" ]; then
      echo "STOP: it is $(TZ="$SCAN_HOURS_TZ" date +%H:%M) in $SCAN_HOURS_TZ — uploads are accepted only" >&2
      echo "      ${SCAN_HOURS_START}:00-${SCAN_HOURS_END}:00, so every file would go to quarantine (outside-hours)." >&2
      echo "      Run the live demo inside those hours." >&2
      exit 1
    fi
  fi
else
  setup_mock
  echo "mock AWS root: $MOCK_S3_ROOT"
fi

# --- Prepare unique fixtures ---
F_VALID="$WORK/01-valid.json"
F_EXE="$WORK/03-exe-disguised.json"
F_FORM="$WORK/04-formula.json"
F_WLAB="$WORK/05-wrong-lab.json"
F_DUP="$WORK/06-duplicate.json"
F_IMP="$WORK/07-impossible-value.json"
F_BROKEN="$WORK/08-broken.json"
F_SHA="$WORK/09-sha-mismatch.json"
F_SCHEMA="$WORK/11-bad-schema.json"

uniq_json "$ROOT/demo/fixtures/01-valid.json" "$F_VALID" "T-${RUN_ID}-OK"
cp "$ROOT/demo/fixtures/03-exe-disguised.json" "$F_EXE"
uniq_json "$ROOT/demo/fixtures/04-formula.json" "$F_FORM" "T-${RUN_ID}-FORM"
uniq_json "$ROOT/demo/fixtures/05-wrong-lab.json" "$F_WLAB" "T-${RUN_ID}-WLAB" "LAB-12"
uniq_json "$ROOT/demo/fixtures/06-duplicate.json" "$F_DUP" "T-${RUN_ID}-DUP"
uniq_json "$ROOT/demo/fixtures/07-impossible-value.json" "$F_IMP" "T-${RUN_ID}-IMP"
cp "$ROOT/demo/fixtures/08-broken.json" "$F_BROKEN"
uniq_json "$ROOT/demo/fixtures/09-sha-mismatch.json" "$F_SHA" "T-${RUN_ID}-SHA"
uniq_json "$ROOT/demo/fixtures/11-bad-schema.json" "$F_SCHEMA" "T-${RUN_ID}-SCH"

# EICAR as .json name for landing policy (labs may only upload *.json)
F_EICAR="$WORK/02-eicar.json"
cp "$EICAR" "$F_EICAR"
F_OVER="$WORK/12-oversized.json"
cp "$OVERSIZED" "$F_OVER"

upload() {
  local file="$1" name="$2" sha_override="${3:-}"
  if [ "$MODE" = "mock" ]; then
    mock_put_landing "$file" "$name" "$sha_override" >/dev/null
  else
    live_put "$file" "$name" "$sha_override"
  fi
}

echo
echo "--- scanner scenarios ---"

# 1 valid
upload "$F_VALID" "T-${RUN_ID}-OK.json"
# 2 eicar — mock clam infect for this object only: set MOCK_CLAM_MODE for whole run after others?
# For mock: enable infect when scanning eicar by running eicar in a dedicated scan pass.
upload "$F_EXE" "T-${RUN_ID}-EXE.json"
upload "$F_FORM" "T-${RUN_ID}-FORM.json"
upload "$F_WLAB" "T-${RUN_ID}-WLAB.json"
upload "$F_IMP" "T-${RUN_ID}-IMP.json"
upload "$F_BROKEN" "T-${RUN_ID}-BROKEN.json"
upload "$F_SHA" "T-${RUN_ID}-SHA.json" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
upload "$F_SCHEMA" "T-${RUN_ID}-SCH.json"
upload "$F_OVER" "T-${RUN_ID}-OVER.json"

# Duplicate: first upload+scan to clean, then re-upload same test_id
upload "$F_DUP" "T-${RUN_ID}-DUP.json"
run_scan_once
expect_clean "T-${RUN_ID}-OK" "01 valid"
expect_quarantine "T-${RUN_ID}-EXE.json" "bad-filetype" "03 exe-disguised"
expect_quarantine "T-${RUN_ID}-FORM.json" "formula-injection" "04 formula"
expect_quarantine "T-${RUN_ID}-WLAB.json" "lab-id-mismatch" "05 wrong lab_id"
expect_quarantine "T-${RUN_ID}-IMP.json" "impossible-value" "07 impossible value"
expect_quarantine "T-${RUN_ID}-BROKEN.json" "bad-json" "08 broken JSON"
expect_quarantine "T-${RUN_ID}-SHA.json" "sha256-mismatch" "09 sha mismatch"
expect_quarantine "T-${RUN_ID}-SCH.json" "bad-schema" "11 bad schema"
expect_quarantine "T-${RUN_ID}-OVER.json" "file-too-large" "12 oversized"
expect_clean "T-${RUN_ID}-DUP" "06 duplicate (first copy → clean)"

# Second copy with same test_id → duplicate
upload "$F_DUP" "T-${RUN_ID}-DUP-2.json"
run_scan_once
expect_quarantine "T-${RUN_ID}-DUP-2.json" "duplicate-test-id" "06 duplicate (second → quarantine)"

# EICAR in a dedicated pass so ClamAV mock can be set to infect
upload "$F_EICAR" "T-${RUN_ID}-EICAR.json"
if [ "$MODE" = "mock" ]; then
  # Force text mime so the pipeline reaches ClamAV (EICAR is not JSON).
  export MOCK_FILE_MIME="text/plain"
  export MOCK_CLAM_MODE=infect
fi
run_scan_once
if [ "$MODE" = "mock" ]; then
  unset MOCK_FILE_MIME
  export MOCK_CLAM_MODE=clean
fi
expect_quarantine "T-${RUN_ID}-EICAR.json" "clamav" "02 EICAR"

echo
echo "--- permission / policy scenarios (legacy demo numbers 1–3) ---"
# 1 = own-folder HTTPS upload: covered by scanner scenarios above (PASS when clean/quarantine works).
# 2 = cross-lab folder upload: not enforceable with a single course IAM user.
skip "02 cross-lab upload" \
  "unsupported under single-user course infrastructure (no separate lab IAM users)"

# 3 = plain HTTP upload must be denied by bucket policy (DenyNonHTTPS in 01-harden-buckets.sh).
# The probe is SIGNED on purpose: an unsigned (anonymous) upload is refused by S3 anyway,
# so only a signed request shows that DenyNonHTTPS is what blocks it. SigV4 never sends the
# secret key, only the access key id and a one-request signature, so no secret crosses HTTP.
HTTP_FILE="$WORK/http-probe.json"
cp "$F_VALID" "$HTTP_FILE"
HTTP_KEY="incoming/$DEMO_LAB/T-${RUN_ID}-HTTP.json"
HTTP_OUT="$WORK/http-probe.out"
if [ "$MODE" = "mock" ]; then
  set +e
  "$AWS_CMD" s3 cp "$HTTP_FILE" "s3://$LANDING_BUCKET/$HTTP_KEY" \
    --metadata "sha256=$(sha256sum "$HTTP_FILE" | awk '{print $1}')" \
    --endpoint-url "http://s3.$AWS_REGION.amazonaws.com" >"$HTTP_OUT" 2>&1
  http_rc=$?
  set -e
else
  set +e
  aws s3 cp "$HTTP_FILE" "s3://$LANDING_BUCKET/$HTTP_KEY" \
    --metadata "sha256=$(sha256sum "$HTTP_FILE" | awk '{print $1}')" \
    --endpoint-url "http://s3.$AWS_REGION.amazonaws.com" >"$HTTP_OUT" 2>&1
  http_rc=$?
  set -e
fi
if [ "$http_rc" -ne 0 ] && grep -qE 'AccessDenied|Forbidden|403' "$HTTP_OUT"; then
  pass "03 HTTP upload rejection → AccessDenied (signed request; refused by DenyNonHTTPS)"
elif [ "$http_rc" -eq 0 ]; then
  fail "03 HTTP upload rejection" "upload succeeded over HTTP (policy not enforced)"
else
  fail "03 HTTP upload rejection" "failed without AccessDenied (see $HTTP_OUT)"
fi

echo "INFO  outside-hours → covered by mocked unit tests (LastModified)."
echo "INFO  For a genuine live outside-hours demo: upload when S3 LastModified"
echo "      falls outside SCAN_HOURS_* on the course VM (do not fake local clocks)."

echo
echo "========== demo summary =========="
echo "Mode:       $MODE"
echo "Assertions: $PASSED passed, $FAILED failed, $SKIPPED skipped"
echo "Work dir:   $WORK (synthetic only)"
if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
exit 0

#!/usr/bin/env bash
# Scanner policy knobs for scan.sh.
# Loaded after config.sh. Does NOT change bucket names or IAM (those stay in config.sh).
#
# ---------------------------------------------------------------------------
# ASSUMPTIONS REQUIRING TEAM / LECTURER APPROVAL
# The submitted design (section 3.2) requires file-size limits, value ranges and
# lab upload hours, but does not publish numeric thresholds. The defaults below
# are DEMONSTRATION ASSUMPTIONS only. Override via environment before running
# scan.sh, for example:
#   SCAN_MAX_BYTES=2097152 SCAN_HOURS_START=7 ./scan.sh
# ---------------------------------------------------------------------------

# Maximum accepted object size in bytes (design: "גודל מוגבל"). Default: 1 MiB.
: "${SCAN_MAX_BYTES:=1048576}"

# Upload-hours window in local wall-clock of SCAN_HOURS_TZ (inclusive start,
# exclusive end). Default: 06:00–22:00 Asia/Jerusalem.
: "${SCAN_HOURS_ENABLED:=1}"
: "${SCAN_HOURS_TZ:=Asia/Jerusalem}"
: "${SCAN_HOURS_START:=6}"
: "${SCAN_HOURS_END:=22}"

# Per-analyte numeric ranges for results[].code (synthetic CBC demo defaults).
# Unknown codes are rejected (fail-closed).
: "${SCAN_HGB_MIN:=3}"
: "${SCAN_HGB_MAX:=25}"
: "${SCAN_WBC_MIN:=0.1}"
: "${SCAN_WBC_MAX:=100}"
: "${SCAN_PLT_MIN:=10}"
: "${SCAN_PLT_MAX:=1000}"
: "${SCAN_RBC_MIN:=1}"
: "${SCAN_RBC_MAX:=10}"
: "${SCAN_HCT_MIN:=10}"
: "${SCAN_HCT_MAX:=70}"

# Lock file for single-flight execution (flock on Linux; mkdir fallback elsewhere).
: "${SCAN_LOCK_FILE:=/tmp/ccc-scan.lock}"

# Set to 1 in unit tests to skip locking.
: "${SCAN_SKIP_LOCK:=0}"

# Course AWS account id (12 digits). Required for real AWS / cron.
# Prevents accidental execution against unauthorized AWS accounts.
: "${COURSE_AWS_ACCOUNT_ID:=}"

# Set to 1 in local mocked tests so scan.sh skips STS (stays fully offline).
: "${SCAN_MOCK_MODE:=0}"

# Command overrides for local mocked tests (production leaves these unset).
: "${AWS_CMD:=aws}"
: "${CLAMSCAN_CMD:=clamscan}"
: "${FILE_CMD:=file}"
# Absolute or relative path to send-alert.sh; default resolved in scan.sh.
: "${SEND_ALERT_CMD:=}"

export SCAN_MAX_BYTES SCAN_HOURS_ENABLED SCAN_HOURS_TZ SCAN_HOURS_START SCAN_HOURS_END
export SCAN_HGB_MIN SCAN_HGB_MAX SCAN_WBC_MIN SCAN_WBC_MAX
export SCAN_PLT_MIN SCAN_PLT_MAX SCAN_RBC_MIN SCAN_RBC_MAX SCAN_HCT_MIN SCAN_HCT_MAX
export SCAN_LOCK_FILE SCAN_SKIP_LOCK COURSE_AWS_ACCOUNT_ID SCAN_MOCK_MODE
export AWS_CMD CLAMSCAN_CMD FILE_CMD SEND_ALERT_CMD

#!/usr/bin/env bash
# Sends one alert e-mail to the security admin about a quarantined file.
# Called by scan.sh for every file it successfully stores in quarantine.
#
#   send-alert.sh <lab_id> <landing key> <reason> [test_id] [quarantine_key]
#   e.g. ./send-alert.sh LAB-07 incoming/LAB-07/T-0042.json "ClamAV: Eicar-Test-Signature" T-0042
#   e.g. ./send-alert.sh LAB-07 incoming/LAB-07/same.json "bad-json" unknown \
#          LAB-07/same.src-etag123.json
#
# quarantine_key defaults to <lab_id>/<basename of landing key> (original contract).
# When the scanner used an alternate evidence key, pass that key as the 5th argument.
#
# Exit code 0 = sent, 1 = not sent (scan.sh should log that, but still quarantine the file).
# The mail never contains the file's content: it is medical data and may be malicious.
# Setup (once): ./10-setup-alerts.sh
set -uo pipefail
cd "$(dirname "$0")"
source ./config.sh

if [ $# -lt 3 ]; then
  echo "usage: $0 <lab_id> <landing key> <reason> [test_id] [quarantine_key]" >&2
  exit 1
fi
LAB_ID="$1"; KEY="$2"; REASON="$3"; TEST_ID="${4:-unknown}"
FILE_NAME="$(basename "$KEY")"
# Exact S3 object key under the quarantine bucket (may differ from LAB/FILE_NAME).
QUAR_KEY="${5:-$LAB_ID/$FILE_NAME}"

CONF="$HOME/.config/ccc/alert.conf"
if [ ! -f "$CONF" ] || [ ! -f "$HOME/.msmtprc" ]; then
  echo "send-alert: not set up, run ./10-setup-alerts.sh first" >&2
  exit 1
fi
source "$CONF"

NOW="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"

{
  echo "To: $ALERT_TO"
  echo "Subject: [CCC SECURITY ALERT] File quarantined: $FILE_NAME from $LAB_ID"
  echo "Content-Type: text/plain; charset=UTF-8"
  echo
  echo "A blood test result failed a security check and was moved to quarantine."
  echo
  echo "Lab:          $LAB_ID"
  echo "Test ID:      $TEST_ID"
  echo "Uploaded as:  s3://$LANDING_BUCKET/$KEY"
  echo "Now in:       s3://$QUARANTINE_BUCKET/$QUAR_KEY"
  echo "Reason:       $REASON"
  echo "Time:         $NOW"
  echo "Server:       $(hostname)"
  echo
  echo "The file content is not included in this mail."
  echo "Review it with the security profile:"
  echo "  aws s3api get-object-tagging --bucket $QUARANTINE_BUCKET --key $QUAR_KEY --profile security"
  echo "  aws s3 cp s3://$QUARANTINE_BUCKET/$QUAR_KEY . --profile security"
} | msmtp -t

if [ "${PIPESTATUS[1]}" -eq 0 ]; then
  echo "alert sent to $ALERT_TO: $LAB_ID $QUAR_KEY ($REASON)"
else
  echo "send-alert: FAILED to send, see ~/.config/ccc/msmtp.log" >&2
  exit 1
fi

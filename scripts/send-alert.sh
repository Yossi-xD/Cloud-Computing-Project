#!/usr/bin/env bash
# Sends one e-mail to the security admin about one file in quarantine. scan.sh calls it:
#   ./send-alert.sh <lab> <file name> <reason> <test_id> <its name in quarantine>
# The mail never contains the file: it is medical data, and it may be dangerous.
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
source ~/.config/ccc/alert.conf             # gives ALERT_TO. It was made by 03-setup-alerts.sh

LAB="$1"; NAME="$2"; REASON="$3"; TEST_ID="$4"; QUARANTINE_KEY="$5"

# msmtp sends the text up to EOF. With -t it takes the address from the "To:" line
msmtp -t <<EOF
To: $ALERT_TO
Subject: [CCC SECURITY ALERT] File quarantined: $NAME from $LAB
Content-Type: text/plain; charset=UTF-8

A blood test result failed a security check and was moved to quarantine.

Lab:          $LAB
Test ID:      $TEST_ID
Uploaded as:  s3://$LANDING_BUCKET/incoming/$LAB/$NAME
Now in:       s3://$QUARANTINE_BUCKET/$QUARANTINE_KEY
Reason:       $REASON
Time:         $(date -u '+%Y-%m-%d %H:%M:%S UTC')
Server:       $(hostname)

The file content is not included in this mail.
EOF

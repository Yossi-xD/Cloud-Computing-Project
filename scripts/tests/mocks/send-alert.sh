#!/usr/bin/env bash
# Mock send-alert.sh — records invocations; never sends mail or reads secrets.
set -euo pipefail
LOG="${MOCK_ALERT_LOG:?MOCK_ALERT_LOG is required}"
printf '%s\t%s\t%s\t%s\n' "${1:-}" "${2:-}" "${3:-}" "${4:-}" >>"$LOG"
if [ "${MOCK_ALERT_FAIL:-0}" = "1" ]; then
  echo "send-alert: mock failure" >&2
  exit 1
fi
echo "alert sent (mock): $1 $2"
exit 0

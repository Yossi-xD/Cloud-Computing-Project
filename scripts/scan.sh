#!/usr/bin/env bash
# The scanner. It checks every file that waits in landing and moves it:
#   good file -> clean          bad file -> quarantine + e-mail to the security admin
# cron runs it every minute on ccc-server, with this line (crontab -e):
#   * * * * * /home/yousef/Cloud-Computing-Project/scripts/scan.sh >>/home/yousef/scan.log 2>&1
set -uo pipefail                            # no -e here: one bad file must not stop the whole run
cd "$(dirname "$0")"                        # cron starts in the home folder, our files are here
source ./config.sh

# ============ 1. Two small helpers ============

# Asks jq a yes/no question about the file. The file must hold exactly one JSON value
json_ok() {
  jq --exit-status --slurp --argjson ranges "$RANGES" "length == 1 and (.[0] | $1)" "$FILE" >/dev/null 2>&1
}

# Writes one decision: a line on the screen, and the same line as a small file in the log bucket
write_log() {
  echo "$(date -u +%FT%TZ)  $1  test_id=$TEST_ID  $LAB/$NAME" | tee "$WORK/line.log"
  aws s3api put-object --bucket "$LOG_BUCKET" --key "scanner/$(date -u +%F/%H%M%S)-$LAB-$NAME.log" \
    --body "$WORK/line.log" --if-none-match "*" >/dev/null
}

# ============ 2. The ten checks ============

# return 0 = we decided: REASON is the name of the check that failed, or it is empty (a good file)
# return 1 = we could not check, so we do not decide anything
check_file() {
  # 1. Size. S3 already told us the size, so a file that is too big is not even downloaded
  if [[ $SIZE -gt $MAX_BYTES ]]; then REASON="file-too-large"; return 0; fi
  aws s3api get-object --bucket "$LANDING_BUCKET" --key "$KEY" --if-match "$ETAG" "$FILE" >/dev/null || return 1

  # 2. Type: what is really inside the file, not what its name says
  TYPE="$(file --brief --mime-type "$FILE")" || return 1
  if [[ "$TYPE" != "application/json" && "$TYPE" != "text/plain" ]]; then REASON="bad-filetype"; return 0; fi

  # 3. Malware. clamscan answers 0 = clean, 1 = virus, other = ClamAV itself has a problem
  clamscan --no-summary "$FILE" >/dev/null
  case $? in
    0) ;;
    1) REASON="clamav"; return 0 ;;
    *) return 1 ;;
  esac

  # 4. Valid JSON: one object { ... } and nothing after it
  if ! json_ok 'type == "object"'; then REASON="bad-json"; return 0; fi

  # 5. Formulas and scripts: no text starts with = + - @ (Excel would run it) or has <script in it
  if ! json_ok 'all(.. | strings; test("^\\s*[=+@-]|<script"; "i") | not)'; then
    REASON="formula-injection"; return 0
  fi

  # 6. Schema: exactly the fields that we agreed on with the labs, each one of the right kind
  if ! json_ok '
      keys == ["lab_id", "patient_id", "results", "sampled_at", "test_id", "test_type"]
      and all(.test_id, .lab_id, .patient_id, .test_type; test("^[A-Za-z0-9._-]{1,64}$"))
      and (.sampled_at | fromdate <= now)
      and (.results | type == "array" and length > 0)
      and all(.results[]; keys == ["code", "unit", "value"] and $ranges[.code] != null
              and (.value | type == "number") and .unit == $ranges[.code][2])
    '; then REASON="bad-schema"; return 0; fi
  TEST_ID="$(jq -r .test_id "$FILE")"       # safe to use from here: only letters, digits, . _ -

  # 7. Values: between the lowest and the highest number in config.sh
  if ! json_ok 'all(.results[]; .value >= $ranges[.code][0] and .value <= $ranges[.code][1])'; then
    REASON="impossible-value"; return 0
  fi

  # 8. Integrity: our SHA-256 of the file is the one that the lab sent with it
  if [[ "$(sha256sum "$FILE" | cut -d' ' -f1)" != "$LAB_SHA" ]]; then REASON="sha256-mismatch"; return 0; fi

  # 9. Identity: a lab that we know, and the lab_id inside the file is the folder it came to
  if [[ " $LABS " != *" $LAB "* || "$(jq -r .lab_id "$FILE")" != "$LAB" ]]; then
    REASON="lab-id-mismatch"; return 0
  fi

  # 10. Process: it came in working hours, and we do not have a result with this test_id yet
  HOUR="$(TZ=Asia/Jerusalem date -d "$UPLOADED" +%-H)"      # 8 and not 08: bash cannot compare 08
  if [[ $HOUR -lt $OPEN_HOUR || $HOUR -ge $CLOSE_HOUR ]]; then REASON="outside-hours"; return 0; fi
  if aws s3api head-object --bucket "$CLEAN_BUCKET" --key "$LAB/$TEST_ID.json" >/dev/null 2>&1; then
    REASON="duplicate-test-id"
  fi
  return 0
}

# ============ 3. One file, from start to end ============

# "|| return 1" means: if this step failed, stop here. The file stays in landing for the next run
handle_file() {
  REASON=""; TEST_ID="unknown"

  # KEY is the full name in S3, for example incoming/LAB-07/T-0001.json
  LAB="$(echo "$KEY" | cut -d/ -f2)"        # LAB-07
  NAME="$(echo "$KEY" | cut -d/ -f3-)"      # T-0001.json
  # The sender chose this name, so in our copy of it every unusual character becomes _
  LAB="${LAB//[^A-Za-z0-9-]/_}"
  NAME="${NAME//[^A-Za-z0-9._-]/_}"

  # A. Ask S3 about the file: size, upload time, ETag, and the SHA-256 that the lab sent.
  #    The ETag is a fingerprint of the content. If the lab replaces the file, the ETag changes
  INFO="$(aws s3api head-object --bucket "$LANDING_BUCKET" --key "$KEY" \
    --query "[ContentLength, LastModified, ETag, Metadata.sha256]" --output text | tr -d '"')" || return 1
  read -r SIZE UPLOADED ETAG LAB_SHA <<<"$INFO"             # four words into four names

  # B. Download it and check it
  check_file || return 1

  # C. Write the decision to the log, and only then move the file
  if [[ -z "$REASON" ]]; then
    write_log "CLEAN" || return 1
    # --if-none-match "*" = save it only if this name is free, so a result is never overwritten
    aws s3api put-object --bucket "$CLEAN_BUCKET" --key "$LAB/$TEST_ID.json" --body "$FILE" \
      --metadata "sha256=$LAB_SHA" --if-none-match "*" >/dev/null || return 1
  else
    write_log "QUARANTINE reason=$REASON" || return 1
    QUARANTINE_KEY="$LAB/$NAME.$(date -u +%Y%m%d-%H%M%S)"     # with the time, every name is new
    # S3 copies the file itself, because a file that is too big was never downloaded
    aws s3api copy-object --copy-source "$LANDING_BUCKET/$KEY" --copy-source-if-match "$ETAG" \
      --bucket "$QUARANTINE_BUCKET" --key "$QUARANTINE_KEY" \
      --tagging-directive REPLACE --tagging "reason=$REASON" >/dev/null || return 1
    ./send-alert.sh "$LAB" "$NAME" "$REASON" "$TEST_ID" "$QUARANTINE_KEY" ||
      echo "ERROR  the e-mail about $LAB/$NAME was not sent"
  fi

  # D. Last step: delete it from landing, but only if it is still the same file that we checked.
  #    If only this step fails, the next run says duplicate-test-id: a false alarm, but nothing is lost
  aws s3api delete-object --bucket "$LANDING_BUCKET" --key "$KEY" --if-match "$ETAG" >/dev/null
}

# ============ 4. Main: go over all the files in landing ============

# One scanner at a time. If the run of the last minute is still working, this one stops
exec 9>"$HOME/.ccc-scan.lock" || exit 1     # open the lock file as number 9
flock --nonblock 9 || { echo "another scan is still running"; exit 0; }

# If RANGES (config.sh) is not valid JSON, every file would look bad. So we check it first
jq . <<<"$RANGES" >/dev/null || exit 1

WORK="$(mktemp -d)"                         # a private folder for the file that we check
trap 'rm -rf "$WORK"' EXIT                  # it is deleted at the end: no medical data stays here
FILE="$WORK/result.json"

# Ask S3 which files wait in landing, and take only their names, one in each line
aws s3api list-objects-v2 --bucket "$LANDING_BUCKET" --prefix "incoming/" --output json \
  >"$WORK/list.json" || exit 1
jq -r '.Contents[]?.Key' "$WORK/list.json" >"$WORK/names.txt"
mapfile -t KEYS <"$WORK/names.txt"          # read the lines into the list KEYS

for KEY in "${KEYS[@]}"; do
  handle_file || echo "ERROR  $LAB/$NAME was not finished. The next run will try again"
done

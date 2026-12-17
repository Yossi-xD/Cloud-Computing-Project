#!/usr/bin/env bash
# The live demo. It acts like a lab: it uploads one good file and ten bad ones, runs the scanner,
# and shows where every file ended. Run it on ccc-server, between 06:00 and 22:00.
set -u
cd "$(dirname "$0")"
source ./config.sh

HOUR="$(TZ=Asia/Jerusalem date +%-H)"
if [[ $HOUR -lt $OPEN_HOUR || $HOUR -ge $CLOSE_HOUR ]]; then
  echo "The labs are closed now, so every file would be quarantined as outside-hours"; exit 1
fi

RUN="demo-$(date +%m%d-%H%M%S)"             # new names in every run, because clean never deletes
DIR="$(mktemp -d)"                          # the demo files are made here
trap 'rm -rf "$DIR"' EXIT

# ============ 1. Make the files: a good one, and a bad one for every check ============

# make_file <name> <change>: a copy of sample-result.json with its own test_id and one change
make_file() {
  jq ".test_id = \"$RUN-$1\" | $2" sample-result.json >"$DIR/$1.json"
}

make_file 01-valid       '.'                # "." = no change
make_file 06-formula     '.results[0].unit = "=HYPERLINK(\"http://example.com\")"'
make_file 07-wrong-lab   '.lab_id = "LAB-12"'
make_file 10-bad-schema  'del(.patient_id)'
make_file 11-bad-value   '.results[0].value = 999'
make_file 12-wrong-sha   '.'
cp "$DIR/01-valid.json" "$DIR/08-same-id.json"
echo '{ "test_id": ' >"$DIR/09-broken.json"
# EICAR: a harmless text that every antivirus reports as a virus. In two parts, so that
# an antivirus does not stop this script itself
printf '%s%s' 'X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR' '-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*' >"$DIR/04-virus.json"
printf 'MZ\220\000\003\000 a Windows program starts like this' >"$DIR/05-exe.json"
head -c 2000000 /dev/zero | tr '\0' 'x' >"$DIR/13-too-big.json"

# ============ 2. Upload them like a lab ============

# upload <name> [sha]: over HTTPS, to the lab's folder, together with the SHA-256 of the file
upload() {
  SHA="$(sha256sum "$DIR/$1.json" | cut -d' ' -f1)"
  if [[ $# -eq 2 ]]; then SHA="$2"; fi      # only 12-wrong-sha gives another SHA
  aws s3 cp "$DIR/$1.json" "s3://$LANDING_BUCKET/incoming/LAB-07/$RUN-$1.json" --metadata "sha256=$SHA"
}

for NAME in 01-valid 04-virus 05-exe 06-formula 07-wrong-lab 08-same-id \
            09-broken 10-bad-schema 11-bad-value 13-too-big; do
  upload "$NAME"
done
upload 12-wrong-sha "not-the-sha-of-this-file"

# ============ 3. Scan, until none of our files waits in landing ============

# cron can run the scanner in the same minute. Then our run stops, and we look again after 5 seconds
for ROUND in {1..60}; do
  aws s3 ls "s3://$LANDING_BUCKET/incoming/LAB-07/$RUN" >/dev/null || break
  ./scan.sh
  sleep 5
done

# ============ 4. Where did every file end? ============

# where <name>: prints "clean", or the reason on the tag of the file in quarantine
where() {
  KEY="$(aws s3api list-objects-v2 --bucket "$QUARANTINE_BUCKET" --prefix "LAB-07/$RUN-$1.json" \
    --query "Contents[0].Key" --output text)"
  if [[ "$KEY" != "None" ]]; then
    aws s3api get-object-tagging --bucket "$QUARANTINE_BUCKET" --key "$KEY" \
      --query "TagSet[0].Value" --output text
  elif aws s3api head-object --bucket "$CLEAN_BUCKET" --key "LAB-07/$RUN-$1.json" >/dev/null 2>&1; then
    echo "clean"
  else
    echo "not found"
  fi
}

# try <command>: runs a command that a bucket policy must refuse
try() {
  if ANSWER="$("$@" 2>&1)"; then echo "allowed"
  elif [[ "$ANSWER" == *AccessDenied* ]]; then echo "AccessDenied"
  else echo "another error"; fi
}

# show <name> <what we expect> <what happened>
show() {
  if [[ "$2" == "$3" ]]; then echo "OK     $1 -> $3"; else echo "WRONG  $1 -> $3, expected $2"; fi
}

GOOD="$DIR/01-valid.json"                                  # the good file, here on the server
SAVED="s3://$CLEAN_BUCKET/LAB-07/$RUN-01-valid.json"       # the same result, saved in clean
LANDING="s3://$LANDING_BUCKET/incoming"
HTTP="http://s3.$AWS_REGION.amazonaws.com"                 # S3 without HTTPS

echo
show 01-valid          clean              "$(where 01-valid)"
# In the design, 02 is LAB-07 that writes to the folder of LAB-12. S3 cannot refuse this here, because
# all the labs are the one course user. So we show the folder of a lab that does not exist
show 02-no-such-lab    AccessDenied       "$(try aws s3 cp "$GOOD" "$LANDING/LAB-99/$RUN.json")"
show 03-http           AccessDenied       "$(try aws s3 cp "$GOOD" "$LANDING/LAB-07/$RUN.json" --endpoint-url "$HTTP")"
show 04-virus          clamav             "$(where 04-virus)"
show 05-exe            bad-filetype       "$(where 05-exe)"
show 06-formula        formula-injection  "$(where 06-formula)"
show 07-wrong-lab      lab-id-mismatch    "$(where 07-wrong-lab)"
show 08-same-id        duplicate-test-id  "$(where 08-same-id)"
show 09-broken         bad-json           "$(where 09-broken)"
show 10-bad-schema     bad-schema         "$(where 10-bad-schema)"
show 11-bad-value      impossible-value   "$(where 11-bad-value)"
show 12-wrong-sha      sha256-mismatch    "$(where 12-wrong-sha)"
show 13-too-big        file-too-large     "$(where 13-too-big)"
show 14-change-clean   AccessDenied       "$(try aws s3 cp "$DIR/11-bad-value.json" "$SAVED")"
show 15-delete-clean   AccessDenied       "$(try aws s3 rm "$SAVED")"
show 16-fake-evidence  AccessDenied       "$(try aws s3 cp "$GOOD" "s3://$QUARANTINE_BUCKET/LAB-07/$RUN.json")"
echo
echo "Now look in the mailbox of the security admin: 10 new e-mails, one for every file in quarantine"

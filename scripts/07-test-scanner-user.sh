#!/usr/bin/env bash
# Step 7: prove the scanner permissions from step 6.
# Does by hand what scan.sh will do (move to clean / quarantine, tag, log, duplicate check)
# and shows what the scanner key is NOT allowed to do. Prints PASS or FAIL per test.
# This only tests permissions; the real checks are in scan.sh.
set -uo pipefail
cd "$(dirname "$0")"
source ./config.sh
personal_account_only "it tests the IAM scanner user"

S="scanner"            # scanner profile
LABP="lab-07"          # lab profile, to put test files into landing
LAB="LAB-07"
PASSED=0; FAILED=0

# expect <allowed|denied|notfound> <description> <command...>
expect() {
  local want="$1" what="$2"; shift 2
  local out got
  if out="$("$@" 2>&1)"; then got=allowed
  elif echo "$out" | grep -qE 'AccessDenied|Forbidden|403'; then got=denied
  elif echo "$out" | grep -qE 'Not Found|404|NoSuchKey'; then got=notfound
  else got="error"
  fi
  if [ "$got" = "$want" ]; then
    echo "PASS  $what -> $got"; PASSED=$((PASSED+1))
  else
    echo "FAIL  $what -> $got (expected $want)"; echo "      $out" | head -3; FAILED=$((FAILED+1))
  fi
}

new_result() {   # new_result <test_id> -> uploads a result as the lab
  local id="$1" f="/tmp/$1.json"
  printf '{"test_id":"%s","lab_id":"%s","patient_id":"P-55821","test_type":"CBC","results":[{"code":"HGB","value":13.4,"unit":"g/dL"}]}\n' "$id" "$LAB" > "$f"
  aws s3 cp "$f" "s3://$LANDING_BUCKET/incoming/$LAB/$id.json" \
    --metadata "sha256=$(sha256sum "$f" | cut -d' ' -f1)" --profile "$LABP" >/dev/null
}

for i in $(seq 1 12); do
  aws sts get-caller-identity --profile "$S" >/dev/null 2>&1 && break
  sleep 5
done
sleep 5

GOOD="T-$(date +%s)-ok"
BAD="T-$(date +%s)-bad"
new_result "$GOOD"
new_result "$BAD"
echo "Two test files uploaded by $LAB: $GOOD, $BAD"
echo

expect allowed  "1. list new files in landing/incoming" \
  aws s3 ls "s3://$LANDING_BUCKET/incoming/$LAB/" --profile "$S"

expect allowed  "2. download a file from landing to check it" \
  aws s3 cp "s3://$LANDING_BUCKET/incoming/$LAB/$GOOD.json" /tmp/scan-check.json --profile "$S"

expect notfound "3. duplicate check: test_id not in clean yet (404, not 403)" \
  aws s3api head-object --bucket "$CLEAN_BUCKET" --key "$LAB/$GOOD.json" --profile "$S"

expect allowed  "4. move a good file landing -> clean" \
  aws s3 mv "s3://$LANDING_BUCKET/incoming/$LAB/$GOOD.json" "s3://$CLEAN_BUCKET/$LAB/$GOOD.json" --profile "$S"

expect allowed  "5. duplicate check: same test_id now found in clean" \
  aws s3api head-object --bucket "$CLEAN_BUCKET" --key "$LAB/$GOOD.json" --profile "$S"

expect allowed  "6. move a bad file landing -> quarantine" \
  aws s3 mv "s3://$LANDING_BUCKET/incoming/$LAB/$BAD.json" "s3://$QUARANTINE_BUCKET/$LAB/$BAD.json" --profile "$S"

expect allowed  "7. tag the quarantined file with the reason" \
  aws s3api put-object-tagging --bucket "$QUARANTINE_BUCKET" --key "$LAB/$BAD.json" \
  --tagging 'TagSet=[{Key=reason,Value=permission-test}]' --profile "$S"

echo "$(date -u +%FT%TZ) $LAB $BAD QUARANTINE reason=permission-test" > /tmp/decision.log
expect allowed  "8. write the decision log" \
  aws s3 cp /tmp/decision.log "s3://$LOGS_BUCKET/scanner/test-$BAD.log" --profile "$S"

expect denied   "9. delete a result from clean" \
  aws s3 rm "s3://$CLEAN_BUCKET/$LAB/$GOOD.json" --profile "$S"

expect denied   "10. read a file in quarantine" \
  aws s3 cp "s3://$QUARANTINE_BUCKET/$LAB/$BAD.json" /tmp/q.json --profile "$S"

expect denied   "11. delete from quarantine" \
  aws s3 rm "s3://$QUARANTINE_BUCKET/$LAB/$BAD.json" --profile "$S"

expect denied   "12. delete the decision log" \
  aws s3 rm "s3://$LOGS_BUCKET/scanner/test-$BAD.log" --profile "$S"

expect denied   "13. upload into landing (pretend to be a lab)" \
  aws s3 cp /tmp/decision.log "s3://$LANDING_BUCKET/incoming/$LAB/fake.json" --profile "$S"

expect denied   "14. read the S3 access logs" \
  aws s3 ls "s3://$LOGS_BUCKET/access-logs/" --profile "$S"

echo
echo "As admin: where the two files ended up"
aws s3 ls "s3://$CLEAN_BUCKET/$LAB/$GOOD.json"
aws s3 ls "s3://$QUARANTINE_BUCKET/$LAB/$BAD.json"
aws s3api get-object-tagging --bucket "$QUARANTINE_BUCKET" --key "$LAB/$BAD.json" --query TagSet --output text

echo
echo "Result: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]

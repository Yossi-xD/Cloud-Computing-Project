#!/usr/bin/env bash
# Step 9: prove the processing and security-admin permissions from step 8,
# and that the scanner still works under the new bucket rules. Prints PASS or FAIL per test.
set -uo pipefail
cd "$(dirname "$0")"
source ./config.sh
personal_account_only "it tests the IAM reader users"

LAB="LAB-07"
PASSED=0; FAILED=0

# expect <allowed|denied> <description> <command...>
expect() {
  local want="$1" what="$2"; shift 2
  local out got
  if out="$("$@" 2>&1)"; then got=allowed
  elif echo "$out" | grep -qE 'AccessDenied|Forbidden|403'; then got=denied
  else got="error"
  fi
  if [ "$got" = "$want" ]; then
    echo "PASS  $what -> $got"; PASSED=$((PASSED+1))
  else
    echo "FAIL  $what -> $got (expected $want)"; echo "      $out" | head -3; FAILED=$((FAILED+1))
  fi
}

for P in processing security; do
  for i in $(seq 1 12); do
    aws sts get-caller-identity --profile "$P" >/dev/null 2>&1 && break
    sleep 5
  done
done
sleep 5

# One file in clean and one in quarantine, made the same way scan.sh will (lab uploads, scanner moves)
GOOD="T-$(date +%s)-ok"; BAD="T-$(date +%s)-bad"
for ID in "$GOOD" "$BAD"; do
  printf '{"test_id":"%s","lab_id":"%s","patient_id":"P-55821","test_type":"CBC","results":[{"code":"HGB","value":13.4,"unit":"g/dL"}]}\n' "$ID" "$LAB" > "/tmp/$ID.json"
  aws s3 cp "/tmp/$ID.json" "s3://$LANDING_BUCKET/incoming/$LAB/$ID.json" --profile lab-07 >/dev/null
done
echo "--- scanner (must still work under the new bucket rules)"
expect allowed "1. scanner moves a good file to clean" \
  aws s3 mv "s3://$LANDING_BUCKET/incoming/$LAB/$GOOD.json" "s3://$CLEAN_BUCKET/$LAB/$GOOD.json" --profile scanner
expect allowed "2. scanner moves a bad file to quarantine" \
  aws s3 mv "s3://$LANDING_BUCKET/incoming/$LAB/$BAD.json" "s3://$QUARANTINE_BUCKET/$LAB/$BAD.json" --profile scanner
expect allowed "3. scanner tags it with the reason" \
  aws s3api put-object-tagging --bucket "$QUARANTINE_BUCKET" --key "$LAB/$BAD.json" \
  --tagging 'TagSet=[{Key=reason,Value=permission-test}]' --profile scanner
expect allowed "4. scanner duplicate check in clean" \
  aws s3api head-object --bucket "$CLEAN_BUCKET" --key "$LAB/$GOOD.json" --profile scanner

P=processing
echo "--- processing systems (profile $P)"
expect allowed "5. list the clean bucket" \
  aws s3 ls "s3://$CLEAN_BUCKET/$LAB/" --profile $P
expect allowed "6. read a result from clean" \
  aws s3 cp "s3://$CLEAN_BUCKET/$LAB/$GOOD.json" /tmp/p.json --profile $P
expect denied  "7. change a result in clean" \
  aws s3 cp "/tmp/$GOOD.json" "s3://$CLEAN_BUCKET/$LAB/$GOOD.json" --profile $P
expect denied  "8. delete a result from clean" \
  aws s3 rm "s3://$CLEAN_BUCKET/$LAB/$GOOD.json" --profile $P
expect denied  "9. read a quarantined file" \
  aws s3 cp "s3://$QUARANTINE_BUCKET/$LAB/$BAD.json" /tmp/q.json --profile $P
expect denied  "10. read the logs" \
  aws s3 ls "s3://$LOGS_BUCKET/" --profile $P

P=security
echo "--- security admin (profile $P)"
expect allowed "11. list the quarantine bucket" \
  aws s3 ls "s3://$QUARANTINE_BUCKET/$LAB/" --profile $P
expect allowed "12. read a quarantined file" \
  aws s3 cp "s3://$QUARANTINE_BUCKET/$LAB/$BAD.json" /tmp/q.json --profile $P
expect allowed "13. read the quarantine reason (tag)" \
  aws s3api get-object-tagging --bucket "$QUARANTINE_BUCKET" --key "$LAB/$BAD.json" --profile $P
expect allowed "14. list the logs (decision log + S3 access logs)" \
  aws s3 ls "s3://$LOGS_BUCKET/" --profile $P
expect denied  "15. delete a quarantined file" \
  aws s3 rm "s3://$QUARANTINE_BUCKET/$LAB/$BAD.json" --profile $P
expect denied  "16. read a result in clean" \
  aws s3 cp "s3://$CLEAN_BUCKET/$LAB/$GOOD.json" /tmp/c.json --profile $P
expect denied  "17. change a result in clean" \
  aws s3 cp "/tmp/$GOOD.json" "s3://$CLEAN_BUCKET/$LAB/$GOOD.json" --profile $P

echo "--- a lab"
expect denied  "18. a lab reads clean" \
  aws s3 ls "s3://$CLEAN_BUCKET/" --profile lab-07

echo
echo "Result: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]

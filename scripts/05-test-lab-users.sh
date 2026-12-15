#!/usr/bin/env bash
# Step 5: prove the lab permissions from step 4. Plays lab LAB-07 (profile lab-07).
# Every line prints PASS or FAIL; the output is evidence for the defense (demo scenarios 1-3).
set -uo pipefail
cd "$(dirname "$0")"
source ./config.sh
personal_account_only "it tests the IAM lab users"

LAB="LAB-07"
OTHER="LAB-12"
P="lab-07"
TEST_ID="T-$(date +%s)"
FILE="/tmp/$TEST_ID.json"
PASSED=0; FAILED=0

cat > "$FILE" <<EOF
{
  "test_id": "$TEST_ID",
  "lab_id": "$LAB",
  "patient_id": "P-55821",
  "test_type": "CBC",
  "sampled_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "results": [
    { "code": "HGB", "value": 13.4, "unit": "g/dL" },
    { "code": "WBC", "value": 6.8, "unit": "10^3/uL" }
  ]
}
EOF
SHA="$(sha256sum "$FILE" | cut -d' ' -f1)"

# expect <allowed|denied> <description> <command...>
# "denied" counts only when AWS answers AccessDenied / 403, not on any other error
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

echo "Playing $LAB with profile $P (test_id $TEST_ID)"
# A new access key takes a few seconds to work everywhere
for i in $(seq 1 12); do
  aws sts get-caller-identity --profile "$P" >/dev/null 2>&1 && break
  sleep 5
done
sleep 5
echo

expect allowed "1. upload a result to its own folder over HTTPS" \
  aws s3 cp "$FILE" "s3://$LANDING_BUCKET/incoming/$LAB/$TEST_ID.json" --metadata "sha256=$SHA" --profile "$P"

expect denied  "2. upload into another lab's folder ($OTHER)" \
  aws s3 cp "$FILE" "s3://$LANDING_BUCKET/incoming/$OTHER/$TEST_ID.json" --profile "$P"

expect denied  "3. upload over plain HTTP instead of HTTPS" \
  aws s3 cp "$FILE" "s3://$LANDING_BUCKET/incoming/$LAB/$TEST_ID-http.json" --profile "$P" \
  --endpoint-url "http://s3.$AWS_REGION.amazonaws.com"

expect denied  "4. upload a file that is not .json (result.exe)" \
  aws s3 cp "$FILE" "s3://$LANDING_BUCKET/incoming/$LAB/result.exe" --profile "$P"

expect denied  "5. list the landing bucket" \
  aws s3 ls "s3://$LANDING_BUCKET/incoming/$LAB/" --profile "$P"

expect denied  "6. read back its own uploaded file" \
  aws s3 cp "s3://$LANDING_BUCKET/incoming/$LAB/$TEST_ID.json" /tmp/readback.json --profile "$P"

expect denied  "7. delete its own uploaded file" \
  aws s3 rm "s3://$LANDING_BUCKET/incoming/$LAB/$TEST_ID.json" --profile "$P"

expect denied  "8. write to the clean bucket directly" \
  aws s3 cp "$FILE" "s3://$CLEAN_BUCKET/$LAB/$TEST_ID.json" --profile "$P"

echo
echo "As admin: the file from test 1 is in landing, with its SHA-256 in the metadata:"
aws s3api head-object --bucket "$LANDING_BUCKET" --key "incoming/$LAB/$TEST_ID.json" \
  --query '{size:ContentLength,sha256:Metadata.sha256,encryption:ServerSideEncryption}'

echo
echo "Result: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]

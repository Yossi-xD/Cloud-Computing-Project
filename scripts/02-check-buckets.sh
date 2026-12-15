#!/usr/bin/env bash
# Step 2: show that the four buckets are locked (Block Public Access, HTTPS-only policy)
# and that a lab upload is stored encrypted (AES-256). Its output is evidence for the defense.
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh

echo "account user: $(aws sts get-caller-identity --query Arn --output text)"
for B in $ALL_BUCKETS; do
  echo "=== $B ==="
  echo "region: $(aws s3api get-bucket-location --bucket "$B" --query LocationConstraint --output text)"
  echo "public access block:"
  aws s3api get-public-access-block --bucket "$B" --query PublicAccessBlockConfiguration
  echo "policy statements: $(aws s3api get-bucket-policy --bucket "$B" --query Policy --output text \
    | python3 -c 'import json,sys; print([s["Sid"] for s in json.load(sys.stdin)["Statement"]])')"
done

# A lab upload, with the command from the design document, then its encryption
K="incoming/LAB-07/T-0001.json"
cat > /tmp/T-0001.json <<'EOF'
{
  "test_id": "T-0001",
  "lab_id": "LAB-07",
  "patient_id": "P-55821",
  "test_type": "CBC",
  "sampled_at": "2026-12-06T08:15:00Z",
  "results": [
    { "code": "HGB", "value": 13.4, "unit": "g/dL" },
    { "code": "WBC", "value": 6.8, "unit": "10^3/uL" }
  ]
}
EOF
echo
echo "=== test upload to $LANDING_BUCKET ==="
aws s3 cp /tmp/T-0001.json "s3://$LANDING_BUCKET/$K" \
  --metadata sha256="$(sha256sum /tmp/T-0001.json | cut -d' ' -f1)"
echo "encryption at rest: $(aws s3api head-object --bucket "$LANDING_BUCKET" --key "$K" \
  --query ServerSideEncryption --output text)"

# Remove the test file, so the scanner does not pick it up
aws s3 rm "s3://$LANDING_BUCKET/$K" >/dev/null
echo "test file removed"

# Nobody may delete from clean: try it on a key that does not exist (nothing is at risk).
# The bucket policy is checked first, so the answer is AccessDenied, not "deleted".
echo
echo "=== delete from $CLEAN_BUCKET (expect AccessDenied) ==="
if OUT="$(aws s3api delete-object --bucket "$CLEAN_BUCKET" --key "LAB-07/delete-probe.json" 2>&1)"; then
  echo "WARNING: the delete was accepted, so the DenyDelete rule is NOT in place"
else
  echo "$OUT" | grep -oE '\([A-Za-z]+\)' | head -1
fi

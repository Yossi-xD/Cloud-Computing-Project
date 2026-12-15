#!/usr/bin/env bash
# Step 2: show that the hardening from step 1 is in place, then test one upload.
# Run it after 01-harden-buckets.sh; its output is good evidence for the defense.
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
echo "account: $CCC_ACCOUNT  ($(aws sts get-caller-identity --query Arn --output text))"

for B in $ALL_BUCKETS; do
  echo "=== $B ==="
  echo "region:     $(aws s3api get-bucket-location --bucket "$B" --query LocationConstraint --output text 2>/dev/null || echo 'cannot read')"
  echo "ownership:  $(aws s3api get-bucket-ownership-controls --bucket "$B" \
    --query 'OwnershipControls.Rules[0].ObjectOwnership' --output text 2>/dev/null || echo 'cannot read')"
  echo "versioning: $(aws s3api get-bucket-versioning --bucket "$B" --query Status --output text 2>/dev/null || echo 'cannot read')"
  echo "encryption: $(aws s3api get-bucket-encryption --bucket "$B" \
    --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text 2>/dev/null || echo 'cannot read')"
  echo "public access block:"
  aws s3api get-public-access-block --bucket "$B" --query PublicAccessBlockConfiguration
  echo "policy statements: $(aws s3api get-bucket-policy --bucket "$B" --query Policy --output text \
    | python3 -c 'import json,sys; print([s["Sid"] for s in json.load(sys.stdin)["Statement"]])')"
  echo "access log: $(aws s3api get-bucket-logging --bucket "$B" \
    --query 'LoggingEnabled.[TargetBucket,TargetPrefix]' --output text 2>/dev/null || echo 'cannot read')"
done

echo
echo "=== test upload to the landing bucket ==="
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
aws s3 cp /tmp/T-0001.json "s3://$LANDING_BUCKET/incoming/LAB-07/T-0001.json"
aws s3 ls "s3://$LANDING_BUCKET" --recursive

# Object-level proof of encryption and ACLs-off (the course user may not read the bucket settings)
K="incoming/LAB-07/T-0001.json"
echo
echo "=== encryption of the uploaded object (expect AES256) ==="
aws s3api head-object --bucket "$LANDING_BUCKET" --key "$K" --query ServerSideEncryption --output text
echo "=== try to set an ACL on it (expect AccessControlListNotSupported = ACLs are off) ==="
if OUT="$(aws s3api put-object-acl --bucket "$LANDING_BUCKET" --key "$K" --acl private 2>&1)"; then
  echo "WARNING: the ACL was accepted, so ACLs are NOT disabled on $LANDING_BUCKET"
else
  CODE="$(echo "$OUT" | grep -oE '\([A-Za-z]+\)' | head -1)"
  echo "$CODE"
  if [ "$CODE" = "(AccessDenied)" ]; then
    # The course user may not touch ACLs at all, so this cannot tell whether ACLs are off.
    echo "-> no ACL can be set by this user; public ACLs are also refused by the public access block above"
  fi
fi

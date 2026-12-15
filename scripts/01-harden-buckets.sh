#!/usr/bin/env bash
# Step 1: lock down the four buckets.
# Safe to run more than once: every command sets the same final state.
#
# Threats it handles (see the design document):
#   V3  man-in-the-middle  -> HTTPS only (aws:SecureTransport)
#   V10 misconfigured bucket -> block all public access, ACLs disabled, encryption on
#   V7/V11 overwrite or delete -> versioning keeps every earlier version
#
# Course account (CCC_ACCOUNT=course): the course user may not change ownership, versioning or
# encryption settings. New buckets already have ACLs off (BucketOwnerEnforced) and SSE-S3 (AES256)
# by AWS default, so the script only reads them back; versioning stays off there, and scan.sh's
# conditional writes (--if-none-match / --if-match) are what stop an overwrite.
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
source ./policy.sh

for ROLE in landing clean quarantine log; do
  B="$(bucket_of "$ROLE")"
  echo "=== $B ==="

  # Create the bucket if it does not exist yet
  if ! aws s3api head-bucket --bucket "$B" >/dev/null 2>&1; then
    aws s3api create-bucket --bucket "$B" \
      --create-bucket-configuration LocationConstraint="$AWS_REGION" >/dev/null
    echo "created $B"
  fi

  # No public access, whatever a policy or ACL says later
  aws s3api put-public-access-block --bucket "$B" \
    --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

  if [ "$CCC_ACCOUNT" = "course" ]; then
    # Not allowed to set these here; show the AWS defaults instead
    echo "ownership:  $(aws s3api get-bucket-ownership-controls --bucket "$B" \
      --query 'OwnershipControls.Rules[0].ObjectOwnership' --output text 2>/dev/null || echo 'cannot read')"
    echo "encryption: $(aws s3api get-bucket-encryption --bucket "$B" \
      --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' \
      --output text 2>/dev/null || echo 'cannot read')"
  else
    # ACLs disabled: only bucket policies and IAM decide access
    aws s3api put-bucket-ownership-controls --bucket "$B" \
      --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'

    # Keep every version of every object
    aws s3api put-bucket-versioning --bucket "$B" \
      --versioning-configuration Status=Enabled

    # Encrypt every object at rest
    aws s3api put-bucket-encryption --bucket "$B" \
      --server-side-encryption-configuration \
      '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
  fi

  # Refuse any request that is not over HTTPS, plus the rules in policies/$ROLE.json
  apply_bucket_policy "$ROLE"

  if [ "$CCC_ACCOUNT" = "course" ]; then
    echo "done: public access blocked, HTTPS only, bucket rules (ACLs off and AES256 are AWS defaults)"
  else
    echo "done: public access blocked, ACLs off, versioning on, AES256 encryption, HTTPS only"
  fi
done

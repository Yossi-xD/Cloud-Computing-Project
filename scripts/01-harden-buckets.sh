#!/usr/bin/env bash
# Step 1: lock down the three buckets.
# Safe to run more than once: every command sets the same final state.
#
# Threats it handles (see the design document):
#   V3  man-in-the-middle  -> HTTPS only (aws:SecureTransport)
#   V10 misconfigured bucket -> block all public access, ACLs disabled, encryption on
#   V7/V11 overwrite or delete -> versioning keeps every earlier version
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh

for B in $ALL_BUCKETS; do
  echo "=== $B ==="

  # No public access, whatever a policy or ACL says later
  aws s3api put-public-access-block --bucket "$B" \
    --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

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

  # Refuse any request that is not over HTTPS
  cat > /tmp/policy-$B.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "DenyNonHTTPS",
      "Effect": "Deny",
      "Principal": "*",
      "Action": "s3:*",
      "Resource": ["arn:aws:s3:::$B", "arn:aws:s3:::$B/*"],
      "Condition": { "Bool": { "aws:SecureTransport": "false" } }
    }
  ]
}
EOF
  aws s3api put-bucket-policy --bucket "$B" --policy "file:///tmp/policy-$B.json"

  echo "done: public access blocked, ACLs off, versioning on, AES256 encryption, HTTPS only"
done

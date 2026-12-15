#!/usr/bin/env bash
# Step 1: create the four buckets and lock them down.
# Safe to run more than once: every command sets the same final state.
#
# Threats it handles (see the design document):
#   V3  man-in-the-middle    -> HTTPS only (aws:SecureTransport)
#   V2  lab writes elsewhere -> uploads only to incoming/<lab>/*.json
#   V7  open bucket          -> block all public access; AES-256 encryption (on by AWS default for new buckets)
#   V8  insider deletes      -> nobody may delete from clean, quarantine or log (only scan.sh deletes, from landing)
#
# The course account allows only S3: access is controlled by bucket policies (no IAM users).
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh

for B in $ALL_BUCKETS; do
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

  # Bucket policy: refuse any request that is not over HTTPS
  STATEMENTS="{
    \"Sid\": \"DenyNonHTTPS\", \"Effect\": \"Deny\", \"Principal\": \"*\", \"Action\": \"s3:*\",
    \"Resource\": [\"arn:aws:s3:::$B\", \"arn:aws:s3:::$B/*\"],
    \"Condition\": {\"Bool\": {\"aws:SecureTransport\": \"false\"}}
  }"
  # Landing only: refuse any upload outside incoming/<lab>/*.json
  if [ "$B" = "$LANDING_BUCKET" ]; then
    STATEMENTS="$STATEMENTS, {
      \"Sid\": \"DenyUploadOutsideIncomingJson\", \"Effect\": \"Deny\", \"Principal\": \"*\",
      \"Action\": \"s3:PutObject\", \"NotResource\": \"arn:aws:s3:::$B/incoming/*/*.json\"
    }"
  else
    # Clean, quarantine, log: results, evidence and the decision log are never deleted
    STATEMENTS="$STATEMENTS, {
      \"Sid\": \"DenyDelete\", \"Effect\": \"Deny\", \"Principal\": \"*\",
      \"Action\": [\"s3:DeleteObject\", \"s3:DeleteObjectVersion\"], \"Resource\": \"arn:aws:s3:::$B/*\"
    }"
  fi
  aws s3api put-bucket-policy --bucket "$B" \
    --policy "{\"Version\": \"2012-10-17\", \"Statement\": [$STATEMENTS]}"

  if [ "$B" = "$LANDING_BUCKET" ]; then
    echo "done: public access blocked, HTTPS only, uploads only to incoming/<lab>/*.json"
  else
    echo "done: public access blocked, HTTPS only, no deletes"
  fi
done

#!/usr/bin/env bash
# Step 1: create the four buckets and lock them. It is safe to run it again at any time.
set -euo pipefail                           # stop at the first error
cd "$(dirname "$0")"                        # work in this folder, wherever we were called from
source ./config.sh

for NAME in landing clean quarantine log; do
  BUCKET="$PREFIX-$NAME"
  echo "=== $BUCKET"

  # 1. Create the bucket, if it does not exist yet
  if ! aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
    aws s3api create-bucket --bucket "$BUCKET" \
      --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
  fi

  # 2. Block Public Access: all four switches on
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
    "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"

  # 3. The bucket policy: the rules that S3 checks on every request to this bucket
  aws s3api put-bucket-policy --bucket "$BUCKET" --policy "file://policies/$NAME.json"

  echo "locked with the rules in policies/$NAME.json"
done

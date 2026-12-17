#!/usr/bin/env bash
# Step 2: ask AWS if the buckets are really locked. The output is our evidence for the defence.
set -u                                      # a wrong variable name is an error
cd "$(dirname "$0")"
source ./config.sh

echo "user: $(aws sts get-caller-identity --query Arn --output text | cut -d/ -f2)"

for NAME in landing clean quarantine log; do
  BUCKET="$PREFIX-$NAME"
  echo
  echo "=== $BUCKET"
  echo "region: $(aws s3api get-bucket-location --bucket "$BUCKET" --query LocationConstraint --output text)"
  echo "public access:"
  aws s3api get-public-access-block --bucket "$BUCKET" --query PublicAccessBlockConfiguration
  echo "bucket policy, one rule in every line:"
  aws s3api get-bucket-policy --bucket "$BUCKET" --query Policy --output text | jq -c '.Statement[]'
done

echo
echo "=== upload a file to landing: how does S3 store it? (expect AES256)"
aws s3api put-object --bucket "$LANDING_BUCKET" --key "incoming/LAB-07/check.json" \
  --body sample-result.json --query ServerSideEncryption --output text
aws s3api delete-object --bucket "$LANDING_BUCKET" --key "incoming/LAB-07/check.json"

echo
echo "=== delete a file from clean (expect AccessDenied)"
aws s3api delete-object --bucket "$CLEAN_BUCKET" --key "LAB-07/check.json" 2>&1 |
  grep -o "AccessDenied" || echo "NOT refused! Run 01-harden-buckets.sh"

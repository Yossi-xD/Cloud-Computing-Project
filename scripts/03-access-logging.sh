#!/usr/bin/env bash
# Step 3: S3 server access logging.
# Every request to the landing, clean and quarantine buckets (who, what, when, from which IP)
# is written by S3 itself to ccc-project-log/access-logs/<bucket>/.
# Safe to run more than once.
#
# Threat it handles (see the design document):
#   V8 insider deletes or changes results -> every access is recorded (with Versioning, nothing is lost)
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
source ./policy.sh

# 1. The log bucket (create it if it does not exist yet)
if aws s3api head-bucket --bucket "$LOGS_BUCKET" >/dev/null 2>&1; then
  echo "$LOGS_BUCKET exists"
else
  aws s3api create-bucket --bucket "$LOGS_BUCKET" \
    --create-bucket-configuration LocationConstraint="$AWS_REGION" >/dev/null
  echo "created $LOGS_BUCKET"
fi

# 2. Harden all four buckets (same as step 1; also applies each full bucket policy)
./01-harden-buckets.sh

if [ "$CCC_ACCOUNT" = "course" ]; then
  echo
  echo "SKIP access logging: the course user may not turn it on (PutBucketLogging is denied)."
  echo "     The buckets are hardened; the access-log evidence comes from our personal account."
  echo "     In the course account, scan.sh's decision log (s3://$LOGS_BUCKET/scanner/) is the audit trail."
  exit 0
fi

# 3. Send the access log of each data bucket to the log bucket
for B in $LANDING_BUCKET $CLEAN_BUCKET $QUARANTINE_BUCKET; do
  aws s3api put-bucket-logging --bucket "$B" --bucket-logging-status "{
    \"LoggingEnabled\": {
      \"TargetBucket\": \"$LOGS_BUCKET\",
      \"TargetPrefix\": \"access-logs/$B/\"
    }
  }"
  echo "$B -> s3://$LOGS_BUCKET/access-logs/$B/"
done

echo
echo "Done. S3 delivers access logs every few minutes up to a few hours, so the first files appear later."
echo "See them with: aws s3 ls s3://$LOGS_BUCKET/access-logs/ --recursive | tail"

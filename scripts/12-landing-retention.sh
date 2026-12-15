#!/usr/bin/env bash
# Step 12: do not keep copies of results in the landing bucket.
# Landing has versioning on, so when scan.sh moves a file out (aws s3 mv = copy + delete),
# S3 keeps the original as a hidden "noncurrent version". Without this rule every result,
# including the malicious ones, would stay in landing forever.
#
# Rule on incoming/: delete noncurrent versions 1 day after the file was moved,
# remove the leftover delete markers, and drop unfinished uploads after 1 day.
# Files still waiting for the scanner are current versions, so they are never touched.
# Safe to run more than once.
#
# Course account (CCC_ACCOUNT=course): versioning is off there, so a moved file is gone at once and the
# old-version rule has nothing to do; the rule is still set (allowed) and still drops unfinished uploads.
#
# Threats it handles (see the design document):
#   V7 data leak -> medical data exists in one place only (clean or quarantine), not also in landing
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh

aws s3api put-bucket-lifecycle-configuration --bucket "$LANDING_BUCKET" --lifecycle-configuration '{
  "Rules": [{
    "ID": "purge-moved-files",
    "Status": "Enabled",
    "Filter": { "Prefix": "incoming/" },
    "NoncurrentVersionExpiration": { "NoncurrentDays": 1 },
    "Expiration": { "ExpiredObjectDeleteMarker": true },
    "AbortIncompleteMultipartUpload": { "DaysAfterInitiation": 1 }
  }]
}' >/dev/null

echo "lifecycle on $LANDING_BUCKET:"
aws s3api get-bucket-lifecycle-configuration --bucket "$LANDING_BUCKET" \
  --query 'Rules[].{id:ID,status:Status,prefix:Filter.Prefix,old_versions_days:NoncurrentVersionExpiration.NoncurrentDays}'
echo "S3 runs lifecycle rules once a day, so old versions disappear within about 1-2 days."

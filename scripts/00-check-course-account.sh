#!/usr/bin/env bash
# Checks what the lecturer's course user (CLI profile "course") may do, on a temporary bucket.
# Every setting our scripts need is tried once and reported as OK or DENIED; the bucket is
# removed at the end. Nothing else is touched.
#
#   ./00-check-course-account.sh [profile] [group]      default: course a2g2
set -uo pipefail

P="${1:-course}"
G="${2:-a2g2}"
R="il-central-1"
B="$G-permtest-$(date +%s)"
T="$G-permtest-target-$(date +%s)"
export AWS_PROFILE="$P" AWS_REGION="$R" AWS_DEFAULT_REGION="$R"

try() {   # try <description> <command...>
  local what="$1"; shift
  local out
  if out="$("$@" 2>&1)"; then
    printf 'OK      %s\n' "$what"
  else
    printf 'DENIED  %s\n        %s\n' "$what" "$(echo "$out" | grep -oE '\(([A-Za-z]+)\)[^:]*:[^.]*' | head -1 | cut -c1-150)"
  fi
}

echo "profile=$P  account=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)  bucket=$B"
echo

try "create bucket"                aws s3api create-bucket --bucket "$B" --create-bucket-configuration LocationConstraint="$R"
try "create 2nd bucket (log target)" aws s3api create-bucket --bucket "$T" --create-bucket-configuration LocationConstraint="$R"
try "head-bucket"                  aws s3api head-bucket --bucket "$B"
try "block public access"          aws s3api put-public-access-block --bucket "$B" --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
try "ACLs off (ownership)"         aws s3api put-bucket-ownership-controls --bucket "$B" --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'
try "versioning"                   aws s3api put-bucket-versioning --bucket "$B" --versioning-configuration Status=Enabled
try "default encryption"           aws s3api put-bucket-encryption --bucket "$B" --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

cat > /tmp/permtest-policy.json <<EOF
{"Version":"2012-10-17","Statement":[{"Sid":"DenyNonHTTPS","Effect":"Deny","Principal":"*","Action":"s3:*",
 "Resource":["arn:aws:s3:::$B","arn:aws:s3:::$B/*"],"Condition":{"Bool":{"aws:SecureTransport":"false"}}}]}
EOF
try "bucket policy"                aws s3api put-bucket-policy --bucket "$B" --policy file:///tmp/permtest-policy.json
try "lifecycle rule"               aws s3api put-bucket-lifecycle-configuration --bucket "$B" --lifecycle-configuration '{"Rules":[{"ID":"t","Status":"Enabled","Filter":{"Prefix":"incoming/"},"NoncurrentVersionExpiration":{"NoncurrentDays":1}}]}'

cat > /tmp/permtest-logpolicy.json <<EOF
{"Version":"2012-10-17","Statement":[{"Sid":"AllowS3ServerAccessLogs","Effect":"Allow","Principal":{"Service":"logging.s3.amazonaws.com"},
 "Action":"s3:PutObject","Resource":"arn:aws:s3:::$T/*","Condition":{"ArnLike":{"aws:SourceArn":"arn:aws:s3:::$B"}}}]}
EOF
try "log-target bucket policy"     aws s3api put-bucket-policy --bucket "$T" --policy file:///tmp/permtest-logpolicy.json
try "server access logging"        aws s3api put-bucket-logging --bucket "$B" --bucket-logging-status "{\"LoggingEnabled\":{\"TargetBucket\":\"$T\",\"TargetPrefix\":\"access-logs/\"}}"

echo '{"test_id":"T-1","lab_id":"LAB-07"}' > /tmp/permtest.json
try "upload with sha256 metadata"  aws s3 cp /tmp/permtest.json "s3://$B/incoming/LAB-07/T-1.json" --metadata sha256=abc
try "head-object (metadata)"       aws s3api head-object --bucket "$B" --key incoming/LAB-07/T-1.json
try "object tag"                   aws s3api put-object-tagging --bucket "$B" --key incoming/LAB-07/T-1.json --tagging 'TagSet=[{Key=reason,Value=test}]'
try "read object tag"              aws s3api get-object-tagging --bucket "$B" --key incoming/LAB-07/T-1.json
try "put if-none-match (no overwrite)" aws s3api put-object --bucket "$B" --key new.json --body /tmp/permtest.json --if-none-match '*'
ETAG="$(aws s3api head-object --bucket "$B" --key new.json --query ETag --output text 2>/dev/null)"
try "copy-object if-none-match"    aws s3api copy-object --bucket "$B" --key copy.json --copy-source "$B/new.json" --if-none-match '*'
try "delete-object if-match (ETag)" aws s3api delete-object --bucket "$B" --key new.json --if-match "$ETAG"
try "upload over plain HTTP is refused (DENIED = good)" \
  aws s3 cp /tmp/permtest.json "s3://$B/incoming/LAB-07/http.json" --endpoint-url "http://s3.$R.amazonaws.com"
try "budgets (zero-spend)"         aws budgets describe-budgets --account-id "$(aws sts get-caller-identity --query Account --output text)" --region us-east-1

echo
echo "--- removing the temporary buckets"
for X in "$B" "$T"; do
  aws s3api list-object-versions --bucket "$X" --output json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin)
o=[{"Key":i["Key"],"VersionId":i["VersionId"]} for i in d.get("Versions",[])+d.get("DeleteMarkers",[])]
print(json.dumps({"Objects":o,"Quiet":True}) if o else "")' > /tmp/permtest-del.json
  [ -s /tmp/permtest-del.json ] && aws s3api delete-objects --bucket "$X" --delete file:///tmp/permtest-del.json >/dev/null
  aws s3api delete-bucket --bucket "$X" && echo "removed $X"
done

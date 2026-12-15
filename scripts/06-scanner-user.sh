#!/usr/bin/env bash
# Step 6: the IAM user that scan.sh runs as (ccc-scanner, CLI profile "scanner").
# It is the only identity that moves files out of the landing bucket.
#
#   landing     list incoming/, read, delete (aws s3 mv = copy + delete)  - cannot upload
#   clean       write and read <lab>/<test_id>.json (read = duplicate check)  - cannot delete
#   quarantine  write and tag (the tag holds the reason)                  - cannot read or delete
#   log         write and read scanner/ (the decision log)                 - cannot delete
#
# scan.sh must use it with:  export AWS_PROFILE=scanner
# Safe to run more than once.
#
# Threats it handles (see the design document):
#   V7 wide permissions -> the scanner's key can never delete a stored result or a log entry
#   V8 insider          -> deletes are refused even if someone runs commands with the scanner key
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
personal_account_only "IAM is denied there"

USER="ccc-scanner"
PROFILE="scanner"

if aws iam get-user --user-name "$USER" >/dev/null 2>&1; then
  echo "user $USER exists"
else
  aws iam create-user --user-name "$USER" --tags Key=project,Value=ccc Key=role,Value=scanner >/dev/null
  echo "created user $USER"
fi

L="arn:aws:s3:::$LANDING_BUCKET"
C="arn:aws:s3:::$CLEAN_BUCKET"
Q="arn:aws:s3:::$QUARANTINE_BUCKET"
G="arn:aws:s3:::$LOGS_BUCKET"

cat > /tmp/scanner-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ListIncoming",
      "Effect": "Allow",
      "Action": "s3:ListBucket",
      "Resource": "$L",
      "Condition": { "StringLike": { "s3:prefix": ["incoming/*"] } }
    },
    {
      "Sid": "TakeFilesFromLanding",
      "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:GetObjectTagging", "s3:DeleteObject"],
      "Resource": "$L/incoming/*"
    },
    {
      "Sid": "ListCleanForDuplicateCheck",
      "Effect": "Allow",
      "Action": "s3:ListBucket",
      "Resource": "$C"
    },
    {
      "Sid": "WriteAndCheckClean",
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:PutObjectTagging", "s3:GetObject"],
      "Resource": "$C/*"
    },
    {
      "Sid": "WriteQuarantine",
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:PutObjectTagging"],
      "Resource": "$Q/*"
    },
    {
      "Sid": "DecisionLog",
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:GetObject"],
      "Resource": "$G/scanner/*"
    },
    {
      "Sid": "NeverDeleteStoredData",
      "Effect": "Deny",
      "Action": ["s3:DeleteObject", "s3:DeleteObjectVersion", "s3:PutLifecycleConfiguration",
                 "s3:PutBucketPolicy", "s3:DeleteBucket", "s3:PutBucketVersioning"],
      "Resource": ["$C", "$C/*", "$Q", "$Q/*", "$G", "$G/*"]
    }
  ]
}
EOF
aws iam put-user-policy --user-name "$USER" --policy-name scanner-access \
  --policy-document file:///tmp/scanner-policy.json
echo "policy scanner-access set"

if aws configure get aws_access_key_id --profile "$PROFILE" >/dev/null 2>&1; then
  echo "profile $PROFILE already set up"
else
  read -r KEY_ID SECRET < <(aws iam create-access-key --user-name "$USER" \
    --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text)
  aws configure set aws_access_key_id "$KEY_ID" --profile "$PROFILE"
  aws configure set aws_secret_access_key "$SECRET" --profile "$PROFILE"
  aws configure set region "$AWS_REGION" --profile "$PROFILE"
  unset SECRET
  echo "created access key, saved as profile $PROFILE"
fi

echo
echo "Done. Next: ./07-test-scanner-user.sh"

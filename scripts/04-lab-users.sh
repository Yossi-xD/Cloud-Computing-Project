#!/usr/bin/env bash
# Step 4: one IAM user per lab.
# A lab may only upload *.json files to incoming/<its own lab_id>/ in the landing bucket.
# It cannot list, read, delete, or write anywhere else.
# Each lab's access key is saved as an AWS CLI profile on this server (lab-07, lab-12, ...),
# so we can play the lab in the tests and the demo. The keys are never printed.
# Safe to run more than once.
#
# Threats it handles (see the design document):
#   V1 stolen lab key   -> the key can only add files to that lab's folder, and they are still scanned
#   V2 lab pretends to be another lab -> it cannot write into another lab's folder
#   V7 open bucket / wide permissions -> least privilege, plus a bucket rule that refuses
#                                        any upload that is not incoming/<lab>/*.json
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
personal_account_only "IAM is denied there"
source ./policy.sh

# 1. Landing bucket: refuse any upload outside incoming/*/*.json, whoever sends it
apply_bucket_policy landing

# 2. One user per lab
for LAB in $LABS; do
  USER="$(echo "$LAB" | tr 'A-Z' 'a-z')"        # LAB-07 -> lab-07
  echo "=== $USER ($LAB) ==="

  if aws iam get-user --user-name "$USER" >/dev/null 2>&1; then
    echo "user exists"
  else
    aws iam create-user --user-name "$USER" --tags Key=project,Value=ccc Key=lab_id,Value="$LAB" >/dev/null
    echo "created user"
  fi

  cat > "/tmp/lab-policy-$USER.json" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "UploadOwnFolderOnly",
      "Effect": "Allow",
      "Action": "s3:PutObject",
      "Resource": "arn:aws:s3:::$LANDING_BUCKET/incoming/$LAB/*.json"
    }
  ]
}
EOF
  aws iam put-user-policy --user-name "$USER" --policy-name upload-own-folder \
    --policy-document "file:///tmp/lab-policy-$USER.json"
  echo "policy: PutObject on $LANDING_BUCKET/incoming/$LAB/*.json only"

  # Access key -> CLI profile, only if this server has no profile for the lab yet
  if aws configure get aws_access_key_id --profile "$USER" >/dev/null 2>&1; then
    echo "profile $USER already set up"
  else
    read -r KEY_ID SECRET < <(aws iam create-access-key --user-name "$USER" \
      --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text)
    aws configure set aws_access_key_id "$KEY_ID" --profile "$USER"
    aws configure set aws_secret_access_key "$SECRET" --profile "$USER"
    aws configure set region "$AWS_REGION" --profile "$USER"
    unset SECRET
    echo "created access key, saved as profile $USER"
  fi
done

echo
echo "Done. New keys take a few seconds to work. Next: ./05-test-lab-users.sh"

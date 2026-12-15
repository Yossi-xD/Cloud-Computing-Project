#!/usr/bin/env bash
# Step 8: the two users that only read, and the bucket rules that decide who may read at all.
#
#   ccc-processing (profile processing)  the HMO's processing systems: read the clean bucket, nothing else
#   ccc-security   (profile security)    the security admin: read quarantine (with the reason tags)
#                                        and the log bucket; cannot change anything
#
# Bucket rules (policies/clean.json, quarantine.json, log.json), on top of IAM:
#   clean       read: processing, scanner, admins   write: scanner, admins   delete: admins
#   quarantine  read: security, admins                                        delete: admins
#   log         read: security, scanner, admins                               delete: admins
# "admins" = the account root + ADMIN_USERS in config.sh. Even an IAM user with AdministratorAccess
# that is not listed there cannot read medical results.
# Safe to run more than once.
#
# Threats it handles (see the design document):
#   V7 wide permissions -> every identity gets only what its job needs, enforced on the bucket too
#   V8 insider          -> nobody but the admins can delete results, quarantined files or logs
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
personal_account_only "IAM is denied there"
source ./policy.sh

check_caller_is_admin || exit 1

C="arn:aws:s3:::$CLEAN_BUCKET"
Q="arn:aws:s3:::$QUARANTINE_BUCKET"
G="arn:aws:s3:::$LOGS_BUCKET"

# make_user <iam user> <cli profile> <policy name> <policy file>
make_user() {
  local user="$1" profile="$2" pname="$3" pfile="$4"
  echo "=== $user (profile $profile) ==="
  if aws iam get-user --user-name "$user" >/dev/null 2>&1; then
    echo "user exists"
  else
    aws iam create-user --user-name "$user" --tags Key=project,Value=ccc Key=role,Value="$profile" >/dev/null
    echo "created user"
  fi
  aws iam put-user-policy --user-name "$user" --policy-name "$pname" --policy-document "file://$pfile"
  echo "policy $pname set"
  if aws configure get aws_access_key_id --profile "$profile" >/dev/null 2>&1; then
    echo "profile $profile already set up"
  else
    read -r KEY_ID SECRET < <(aws iam create-access-key --user-name "$user" \
      --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text)
    aws configure set aws_access_key_id "$KEY_ID" --profile "$profile"
    aws configure set aws_secret_access_key "$SECRET" --profile "$profile"
    aws configure set region "$AWS_REGION" --profile "$profile"
    unset SECRET
    echo "created access key, saved as profile $profile"
  fi
}

cat > /tmp/processing-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "ListClean", "Effect": "Allow", "Action": "s3:ListBucket", "Resource": "$C" },
    { "Sid": "ReadClean", "Effect": "Allow", "Action": "s3:GetObject",  "Resource": "$C/*" }
  ]
}
EOF

cat > /tmp/security-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "ListQuarantineAndLog", "Effect": "Allow", "Action": "s3:ListBucket", "Resource": ["$Q", "$G"] },
    { "Sid": "ReadQuarantine", "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:GetObjectTagging"], "Resource": "$Q/*" },
    { "Sid": "ReadLog", "Effect": "Allow", "Action": "s3:GetObject", "Resource": "$G/*" }
  ]
}
EOF

make_user ccc-processing processing read-clean     /tmp/processing-policy.json
make_user ccc-security   security   read-security  /tmp/security-policy.json

echo
echo "=== bucket rules ==="
apply_bucket_policy clean
apply_bucket_policy quarantine
apply_bucket_policy log

echo
echo "Done. Next: ./09-test-reader-users.sh"

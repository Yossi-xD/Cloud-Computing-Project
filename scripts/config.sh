#!/usr/bin/env bash
# Shared settings for every project script. Load with: source config.sh

export AWS_REGION="il-central-1"           # Israel (Tel Aviv): every resource lives here
export AWS_DEFAULT_REGION="$AWS_REGION"

# Which AWS account the scripts work in:
#   CCC_ACCOUNT=personal (default)  our own account: buckets ccc-project-*, the current default CLI profile
#   CCC_ACCOUNT=course              the lecturer's course account: buckets <group>-ccc-*, CLI profile "course"
#                                   (the lecturer requires every bucket name to start with "<group>-")
# Example: CCC_ACCOUNT=course ./01-harden-buckets.sh
export CCC_ACCOUNT="${CCC_ACCOUNT:-personal}"

if [ "$CCC_ACCOUNT" = "course" ]; then
  export CCC_GROUP="${CCC_GROUP:-a2g2}"              # our group name in the course account
  export AWS_PROFILE="${CCC_PROFILE:-course}"        # the course user's CLI profile (keys stay in ~/.aws only)
  export LANDING_BUCKET="$CCC_GROUP-ccc-landing"
  export CLEAN_BUCKET="$CCC_GROUP-ccc-clean"
  export QUARANTINE_BUCKET="$CCC_GROUP-ccc-quarantine"
  export LOGS_BUCKET="$CCC_GROUP-ccc-log"
  export ADMIN_USERS="${ADMIN_USERS:-$CCC_GROUP}"    # the one course user is the admin there
elif [ "$CCC_ACCOUNT" = "personal" ]; then
  export LANDING_BUCKET="ccc-project-landing"         # labs upload here; nothing reads it but the checks
  export CLEAN_BUCKET="ccc-project-clean"             # files that passed every check (the repository)
  export QUARANTINE_BUCKET="ccc-project-quarantine"   # suspicious files, security role only
  export LOGS_BUCKET="ccc-project-log"                # S3 access logs + the scanner's decision log (replaces DynamoDB)
else
  echo "config.sh: CCC_ACCOUNT must be personal or course, not '$CCC_ACCOUNT'" >&2
  return 1 2>/dev/null || exit 1
fi

export ALL_BUCKETS="$LANDING_BUCKET $CLEAN_BUCKET $QUARANTINE_BUCKET $LOGS_BUCKET"

# The labs that may upload. Each one gets an IAM user (lab-07, ...) and an AWS CLI profile of the same name.
export LABS="LAB-07 LAB-12"

# Human admins (IAM user names). Only they, the account root and the project's own users
# may read the clean, quarantine and log buckets (see policies/*.json). Add Khairy's IAM user name here.
export ADMIN_USERS="${ADMIN_USERS:-yossi-admin}"

# The course user may not use IAM or AWS Budgets (policy allow-own-s3-buckets-only), may not
# change versioning, default encryption or ownership settings, and may not turn on access logging.
# Scripts that need those call this first; their evidence comes from our personal account.
personal_account_only() {
  if [ "$CCC_ACCOUNT" = "course" ]; then
    echo "SKIP: $(basename "$0") is not possible in the course account ($1)." >&2
    echo "      Its evidence comes from our personal account (run it without CCC_ACCOUNT=course)." >&2
    exit 0
  fi
}

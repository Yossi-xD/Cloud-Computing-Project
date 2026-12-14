#!/usr/bin/env bash
# Shared settings for every project script. Load with: source config.sh

export AWS_REGION="il-central-1"           # Israel (Tel Aviv): every resource lives here
export AWS_DEFAULT_REGION="$AWS_REGION"

export LANDING_BUCKET="ccc-project-landing"         # labs upload here; nothing reads it but the checks
export CLEAN_BUCKET="ccc-project-clean"             # files that passed every check (the repository)
export QUARANTINE_BUCKET="ccc-project-quarantine"   # suspicious files, security role only

export LOGS_BUCKET="ccc-project-log"               # S3 access logs + the scanner's decision log (replaces DynamoDB)

export ALL_BUCKETS="$LANDING_BUCKET $CLEAN_BUCKET $QUARANTINE_BUCKET $LOGS_BUCKET"

# The labs that may upload. Each one gets an IAM user (lab-07, ...) and an AWS CLI profile of the same name.
export LABS="LAB-07 LAB-12"

# Human admins (IAM user names). Only they, the account root and the project's own users
# may read the clean, quarantine and log buckets (see policies/*.json). Add Khairy's IAM user name here.
export ADMIN_USERS="yossi-admin"

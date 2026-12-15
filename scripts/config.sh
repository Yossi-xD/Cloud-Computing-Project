#!/usr/bin/env bash
# Shared settings for every project script. Load with: source config.sh

export AWS_REGION="il-central-1"           # Israel (Tel Aviv): every resource lives here
export AWS_DEFAULT_REGION="$AWS_REGION"

# The lecturer's course account: CLI access only, through the profile "course"
# (set up once with: aws configure --profile course; the keys stay in ~/.aws, never in the repo).
export AWS_PROFILE="${AWS_PROFILE:-course}"

# The lecturer requires every bucket name to start with our group name and a hyphen.
export GROUP="a2g2"

export LANDING_BUCKET="$GROUP-ccc-project-landing"         # labs upload here; nothing reads it but the checks
export CLEAN_BUCKET="$GROUP-ccc-project-clean"             # files that passed every check (the repository)
export QUARANTINE_BUCKET="$GROUP-ccc-project-quarantine"   # suspicious files
export LOGS_BUCKET="$GROUP-ccc-project-log"                # the scanner's decision log

export ALL_BUCKETS="$LANDING_BUCKET $CLEAN_BUCKET $QUARANTINE_BUCKET $LOGS_BUCKET"

# The labs that may upload, each to its own folder incoming/<LAB>/
export LABS="LAB-07 LAB-12"

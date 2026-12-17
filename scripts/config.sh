#!/usr/bin/env bash
# The settings that the scripts share. They load this file with: source ./config.sh

# AWS. The keys of the course user are in ~/.aws on the server, never in this repo
export AWS_PROFILE="course"
export AWS_REGION="il-central-1"            # Israel (Tel Aviv)
export PATH="/usr/local/bin:$PATH"          # the AWS CLI is here, so it is found also when cron starts us

# The four buckets. The lecturer requires names that start with our group name, a2g2
PREFIX="a2g2-ccc-project"
LANDING_BUCKET="$PREFIX-landing"            # the labs upload here
CLEAN_BUCKET="$PREFIX-clean"                # files that passed all the checks
QUARANTINE_BUCKET="$PREFIX-quarantine"      # suspicious files, kept as evidence
LOG_BUCKET="$PREFIX-log"                    # every decision of the scanner

# The rules that scan.sh checks
LABS="LAB-07 LAB-12"                        # a new lab: add it here and in policies/landing.json, then run 01
MAX_BYTES=1048576                           # 1 MB
OPEN_HOUR=6                                 # uploads are accepted from 06:00
CLOSE_HOUR=22                               # until 22:00, Israel time

# The tests that we know: the lowest value, the highest value and the unit. The limits are wide on purpose:
# they stop typing mistakes and fakes, not the real result of a very sick patient
RANGES='{
  "HGB": [1, 30, "g/dL"],
  "WBC": [0, 1000, "10^3/uL"],
  "PLT": [0, 5000, "10^3/uL"],
  "RBC": [0.1, 15, "10^6/uL"],
  "HCT": [1, 90, "%"]
}'

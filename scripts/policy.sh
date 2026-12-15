#!/usr/bin/env bash
# Builds and applies the full bucket policy of one bucket.
# Load with: source policy.sh   (after config.sh)
#
# Every bucket policy = the HTTPS-only rule + the rules in policies/<role>.json (if that file exists).
# Each script that adds rules writes them in policies/<role>.json and calls apply_bucket_policy again,
# so no script can wipe out the rules of another one.
#
# Placeholders in policies/*.json: __ACCOUNT_ID__ __LANDING__ __CLEAN__ __QUARANTINE__ __LOG__
#   __ADMIN_ARNS__ = the account root + every user in ADMIN_USERS (+ the caller's own ARN), as quoted JSON strings

POLICY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/policies"

account_id() {
  aws sts get-caller-identity --query Account --output text
}

# role = landing | clean | quarantine | log
bucket_of() {
  case "$1" in
    landing)    echo "$LANDING_BUCKET" ;;
    clean)      echo "$CLEAN_BUCKET" ;;
    quarantine) echo "$QUARANTINE_BUCKET" ;;
    log)        echo "$LOGS_BUCKET" ;;
    *) echo "unknown role: $1" >&2; return 1 ;;
  esac
}

# Refuse to run if the caller is not one of ADMIN_USERS: the read rules would lock them out.
check_caller_is_admin() {
  local me
  me="$(aws sts get-caller-identity --query Arn --output text)"
  for u in $ADMIN_USERS; do
    # also accept an IAM path, such as user/students/a2g2
    [[ "$me" == *":user/$u" || "$me" == *":user/"*"/$u" ]] && return 0
  done
  echo "STOP: you are $me, which is not in ADMIN_USERS ($ADMIN_USERS) in config.sh." >&2
  echo "Add your IAM user name there first, or the bucket rules would lock you out." >&2
  return 1
}

apply_bucket_policy() {
  local role="$1" bucket out
  check_caller_is_admin || return 1
  bucket="$(bucket_of "$role")"
  out="/tmp/policy-$bucket.json"

  ROLE="$role" BUCKET="$bucket" ACCOUNT_ID="$(account_id)" POLICY_DIR="$POLICY_DIR" \
  CALLER_ARN="$(aws sts get-caller-identity --query Arn --output text)" \
  python3 - > "$out" <<'PY'
import json, os
b = os.environ["BUCKET"]
statements = [{
    "Sid": "DenyNonHTTPS",
    "Effect": "Deny",
    "Principal": "*",
    "Action": "s3:*",
    "Resource": [f"arn:aws:s3:::{b}", f"arn:aws:s3:::{b}/*"],
    "Condition": {"Bool": {"aws:SecureTransport": "false"}},
}]
extra = os.path.join(os.environ["POLICY_DIR"], os.environ["ROLE"] + ".json")
if os.path.exists(extra):
    text = open(extra).read()
    acct = os.environ["ACCOUNT_ID"]
    admins = [f"arn:aws:iam::{acct}:root"] + [
        f"arn:aws:iam::{acct}:user/{u}" for u in os.environ.get("ADMIN_USERS", "").split()]
    # the caller passed check_caller_is_admin; add its exact ARN too (covers an IAM path)
    if os.environ.get("CALLER_ARN") and os.environ["CALLER_ARN"] not in admins:
        admins.append(os.environ["CALLER_ARN"])
    text = text.replace("__ADMIN_ARNS__", ", ".join(json.dumps(a) for a in admins))
    for key, val in {
        "__ACCOUNT_ID__": os.environ["ACCOUNT_ID"],
        "__LANDING__": os.environ["LANDING_BUCKET"],
        "__CLEAN__": os.environ["CLEAN_BUCKET"],
        "__QUARANTINE__": os.environ["QUARANTINE_BUCKET"],
        "__LOG__": os.environ["LOGS_BUCKET"],
    }.items():
        text = text.replace(key, val)
    statements += json.loads(text)["Statement"]
print(json.dumps({"Version": "2012-10-17", "Statement": statements}, indent=2))
PY

  aws s3api put-bucket-policy --bucket "$bucket" --policy "file://$out"
  echo "policy on $bucket: $(python3 -c 'import json,sys; print([s["Sid"] for s in json.load(open(sys.argv[1]))["Statement"]])' "$out")"
}

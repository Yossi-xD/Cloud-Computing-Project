#!/usr/bin/env bash
# Step 11: zero-spend budget. AWS e-mails you as soon as the account spends anything at all,
# so a forgotten resource can never turn into a surprise bill.
# This protects the course account; it is not part of the blood-test solution.
# Safe to run more than once (it does nothing if the budget already exists).
#
#   ./11-budget.sh                -> sends the alert to ALERT_TO from step 10
#   ./11-budget.sh you@mail.com   -> sends it to that address
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
personal_account_only "AWS Budgets is denied there"

NAME="ccc-zero-spend"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
EMAIL="${1:-}"
if [ -z "$EMAIL" ] && [ -f "$HOME/.config/ccc/alert.conf" ]; then
  source "$HOME/.config/ccc/alert.conf"; EMAIL="$ALERT_TO"
fi
[ -n "$EMAIL" ] || { echo "usage: $0 <e-mail>" >&2; exit 1; }

# AWS Budgets is a global service; its API lives in us-east-1
if aws budgets describe-budget --account-id "$ACCOUNT" --budget-name "$NAME" --region us-east-1 >/dev/null 2>&1; then
  echo "budget $NAME already exists"
else
  aws budgets create-budget --account-id "$ACCOUNT" --region us-east-1 \
    --budget "{
      \"BudgetName\": \"$NAME\",
      \"BudgetLimit\": {\"Amount\": \"1\", \"Unit\": \"USD\"},
      \"TimeUnit\": \"MONTHLY\",
      \"BudgetType\": \"COST\"
    }" \
    --notifications-with-subscribers "[{
      \"Notification\": {
        \"NotificationType\": \"ACTUAL\",
        \"ComparisonOperator\": \"GREATER_THAN\",
        \"Threshold\": 0.01,
        \"ThresholdType\": \"ABSOLUTE_VALUE\"
      },
      \"Subscribers\": [{\"SubscriptionType\": \"EMAIL\", \"Address\": \"$EMAIL\"}]
    }]"
  echo "created budget $NAME: e-mail to $EMAIL when actual spend > \$0.01 this month"
fi

aws budgets describe-budget --account-id "$ACCOUNT" --budget-name "$NAME" --region us-east-1 \
  --query 'Budget.{name:BudgetName,limit:BudgetLimit.Amount,spent_this_month:CalculatedSpend.ActualSpend.Amount}'

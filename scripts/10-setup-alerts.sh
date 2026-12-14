#!/usr/bin/env bash
# Step 10: e-mail alerts to the security admin, sent from ccc-server (no AWS service needed).
# Installs msmtp (a small SMTP client), asks for the sender mailbox and the security admin's address,
# saves them OUTSIDE the repo (~/.msmtprc and ~/.config/ccc/, readable only by you),
# then sends one test alert with send-alert.sh.
# Run it again any time to change the settings.
#
# Sender: a Gmail account with an App Password (Google Account > Security > 2-Step Verification
# > App passwords). The normal Gmail password does not work for SMTP.
set -euo pipefail
cd "$(dirname "$0")"

CONF_DIR="$HOME/.config/ccc"
mkdir -p "$CONF_DIR"
chmod 700 "$CONF_DIR"

# 1. msmtp
if ! command -v msmtp >/dev/null; then
  echo "Installing msmtp (needs sudo)..."
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y msmtp >/dev/null
fi
echo "msmtp: $(msmtp --version | head -1)"

# 2. Settings
read -r -p "SMTP server [smtp.gmail.com]: " SMTP_HOST
SMTP_HOST="${SMTP_HOST:-smtp.gmail.com}"
read -r -p "Sender e-mail (the account that sends the alerts): " FROM
read -r -s -p "App password of $FROM (not shown): " PASS; echo
read -r -p "Security admin e-mail (receives the alerts): " TO

printf '%s' "$PASS" > "$CONF_DIR/smtp-pass"
chmod 600 "$CONF_DIR/smtp-pass"
unset PASS

cat > "$HOME/.msmtprc" <<EOF
defaults
auth           on
tls            on
tls_trust_file /etc/ssl/certs/ca-certificates.crt
logfile        $CONF_DIR/msmtp.log

account        ccc
host           $SMTP_HOST
port           587
from           $FROM
user           $FROM
passwordeval   "cat $CONF_DIR/smtp-pass"

account default : ccc
EOF
chmod 600 "$HOME/.msmtprc"

cat > "$CONF_DIR/alert.conf" <<EOF
# Read by send-alert.sh
ALERT_TO="$TO"
EOF
chmod 600 "$CONF_DIR/alert.conf"
echo "Saved: ~/.msmtprc, $CONF_DIR/alert.conf, $CONF_DIR/smtp-pass (all chmod 600, not in git)"

# 3. Test alert
echo
./send-alert.sh LAB-07 "incoming/LAB-07/TEST-ALERT.json" "test alert from 10-setup-alerts.sh" TEST-ALERT
echo "Check the inbox of $TO (and the spam folder the first time)."

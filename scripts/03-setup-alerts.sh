#!/usr/bin/env bash
# Step 3 (once, on ccc-server): prepare the e-mail alerts and send a test mail.
# The address and the password are saved in the home folder, never in this repo.
set -euo pipefail
cd "$(dirname "$0")"

# msmtp is a small program that sends mail through a mailbox we already have
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y msmtp      # noninteractive = ask no questions

read -rp  "Gmail address that sends the alerts: " SENDER
read -rsp "App password of this address (you will not see it): " PASSWORD; echo
read -rp  "E-mail address of the security admin: " ADMIN

umask 077                                   # new files can be read only by this user
mkdir -p ~/.config/ccc
echo "ALERT_TO=\"$ADMIN\"" > ~/.config/ccc/alert.conf

rm -f ~/.msmtprc
cat > ~/.msmtprc <<EOF
account        default
host           smtp.gmail.com
port           587
timeout        30
tls            on
tls_trust_file /etc/ssl/certs/ca-certificates.crt
auth           on
user           $SENDER
password       "$PASSWORD"
from           $SENDER
EOF

./send-alert.sh LAB-07 test.json "this is only a test" T-0000 LAB-07/test.json
echo "Sent. Look in the mailbox of $ADMIN (the first time, also in spam)"

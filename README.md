# Cloud Computing Project – Protecting blood test results

Assignment 3 of the Cloud Computing course, Shenkar, 2026/27 (תשפ"ז).
Yousef Yousef and Khairy Krayyem.

An HMO (קופת חולים) receives blood test results from external labs and stores them in Amazon S3.
The project secures the path from the moment a lab asks to send a result until the file is ready for processing:

- secure upload of results to the repository
- detection and isolation of suspicious files, with an alert to the information security admin

## How it works

The only AWS service is **Amazon S3**, with IAM controlling access to it.
No file goes straight into the repository: every file lands in an isolated bucket and is checked first.

1. Each lab has its own IAM user and access key.
2. The lab uploads its result over HTTPS, with the file's SHA-256 in the object metadata.
3. The bucket and IAM policies allow it to write `*.json` files to `incoming/<lab_id>/` only.
4. `scan.sh` runs from cron on the HMO's Ubuntu server (`ccc-server`) every minute and downloads new files.
5. It checks each file: real file type (`file`), malware (ClamAV), schema and values (`jq`), SHA-256 (`sha256sum`), `lab_id` against the folder, duplicate `test_id`, and upload hours.
6. A file that passes moves to the clean bucket (`aws s3 mv`).
7. A file that fails moves to quarantine, with the reason in an object tag.
8. The security admin gets an e-mail from the server.
9. Every decision is written to the logs bucket, next to S3 server access logs.

| Bucket | Role |
| --- | --- |
| `ccc-project-landing` | Isolated waiting area. Labs write here, only the scanner reads |
| `ccc-project-clean` | The repository, `<lab_id>/<test_id>.json`. Processing apps read only |
| `ccc-project-quarantine` | Suspicious files. Only the security admin reads |
| `ccc-project-log` | S3 access logs and the scanner's decision log |

All buckets: Block Public Access, ACLs disabled, SSE-S3 (AES-256) encryption, versioning, HTTPS only.
Everything runs in region `il-central-1` (Tel Aviv).

## Files

| File | What it is |
| --- | --- |
| `מטלה מס 3 - קורס מחשוב ענן תשפז.pdf` | The assignment |
| `CC Design Document.pdf` | Our design document |
| `Task Plan - Assignment 3.pdf` | Who does what and when; Khairy's start steps and the `scan.sh` contract |
| `diagrams/architecture.drawio` | Architecture diagram (diagrams.net source) |
| `diagrams/protectingbloodtest.drawio.pdf`, `.png` | Architecture diagram, exported |
| `scripts/config.sh` | Shared settings: region and bucket names |
| `scripts/policy.sh` | Builds each bucket's full policy: HTTPS only + the rules in `scripts/policies/<role>.json` |
| `scripts/policies/log.json` | Lets S3 write access logs into the log bucket |
| `scripts/policies/landing.json` | Landing bucket refuses any upload outside `incoming/<lab>/*.json` |
| `scripts/policies/clean.json`, `quarantine.json` | Who may read, write and delete each bucket (admins = root + `ADMIN_USERS` in `config.sh`) |
| `scripts/01-harden-buckets.sh` | Locks down all four buckets (public access, ACLs, versioning, encryption, HTTPS only) |
| `scripts/02-check-buckets.sh` | Shows the hardening and access logging are in place, then tests one upload |
| `scripts/03-access-logging.sh` | Creates the log bucket if needed and sends every bucket's access log to it |
| `scripts/04-lab-users.sh` | One IAM user per lab: may only upload `*.json` to `incoming/<its lab>/`; saves its key as a CLI profile |
| `scripts/05-test-lab-users.sh` | Plays a lab and proves what it can and cannot do (PASS / FAIL per test) |
| `scripts/06-scanner-user.sh` | IAM user `ccc-scanner` (profile `scanner`) for `scan.sh`: takes files from landing, writes clean / quarantine / log, can never delete stored data |
| `scripts/07-test-scanner-user.sh` | Proves the scanner permissions: moves, tag, log, duplicate check, and the refused deletes (PASS / FAIL per test) |
| `scripts/08-reader-users.sh` | Users `ccc-processing` (reads clean) and `ccc-security` (reads quarantine + logs), and the bucket rules for who may read, write and delete |
| `scripts/09-test-reader-users.sh` | Proves the processing and security-admin permissions, and that the scanner still works (PASS / FAIL per test) |
| `scripts/10-setup-alerts.sh` | Sets up e-mail alerts on ccc-server (msmtp), settings saved outside the repo, sends a test alert |
| `scripts/send-alert.sh` | `send-alert.sh <lab_id> <landing key> <reason> [test_id]`: e-mails the security admin about a quarantined file (called by `scan.sh`) |
| `scripts/11-budget.sh` | Zero-spend budget: e-mail as soon as the account spends anything (protects the course account) |
| `scripts/12-landing-retention.sh` | Lifecycle rule: the copy that versioning keeps in landing after a file is moved is deleted after 1 day |
| `scripts/13-cleanup-test-data.sh` | Shows, then with `--yes` removes, every version of the test files (never the access logs) |

All scripts use the AWS CLI and run from the Ubuntu server.

## Deadlines

Design document 13/12/2026 · submission and presentation 20/12/2026.

# Cloud Computing Project – Protecting blood test results

Assignment 3 of the Cloud Computing course, Shenkar, 2026/27 (תשפ"ז).  
Yousef Yousef and Khairy Krayyem.

An HMO receives blood test results from external labs and stores them in Amazon S3.
This project secures the path from lab upload until a file is ready for processing:

- secure upload into an isolated landing bucket
- automated scanning on `ccc-server` (`scan.sh`)
- isolation of suspicious files in quarantine, with an e-mail alert

## Architecture (S3 + IAM only)

```
Lab (IAM lab-07 / lab-12)
  │  HTTPS + metadata sha256=
  ▼
ccc-project-landing / incoming/<LAB>/*.json
  │  scan.sh (cron, AWS_PROFILE=scanner)
  ├─ pass  → ccc-project-clean / <LAB>/<test_id>.json
  ├─ fail  → ccc-project-quarantine / <LAB>/<file>  (+ tag reason=…)
  └─ log   → ccc-project-log / scanner/<date>/…
                 + S3 server access logs under access-logs/
```

Region: `il-central-1`. All buckets: Block Public Access, SSE-S3, versioning, HTTPS only.

Diagram: `diagrams/protectingbloodtest.drawio.png`.

## Critical: course vs corporate AWS isolation

Khairy has AdministratorAccess on a **separate corporate AWS account (Xtram)**.  
That account must **never** be used for this academic project.

- Do not run project scripts against the default AWS profile.
- Do not use corporate SSO / corporate keys for demos.
- Live demo / integration runs **only** on the Ubuntu course VM (`ccc-server`) after verifying the lecturer’s course account id.
- Default for developers: **mocked** tests and `scripts/demo.sh` (no real AWS).

```bash
# Refuse live demo unless the course account is explicit and matches STS:
COURSE_AWS_ACCOUNT_ID=xxxxxxxxxxxx bash scripts/demo.sh --live
```

## AWS profiles (course account)

| Profile | IAM user | Role |
| --- | --- | --- |
| `lab-07` / `lab-12` | lab IAM users | Upload `*.json` to own `incoming/<LAB>/` only |
| `scanner` | `ccc-scanner` | List/get/delete landing; put clean/quarantine/log |
| `processing` | `ccc-processing` | Read clean |
| `security` | `ccc-security` | Read quarantine + logs |

`scan.sh` always uses `AWS_PROFILE=scanner` (never admin, never default).

### Permissions the scanner expects

Already granted by Yossi’s `06-scanner-user.sh`: Get/Delete on landing `incoming/*`, Put/Get on clean, Put/Tag on quarantine, Put on `log/scanner/*`.

Landing cleanup uses **conditional delete** only: `delete-object --if-match <ETag>` (no `VersionId`).  
That creates a delete marker so older versions stay noncurrent and are not re-listed by `list-objects-v2`.  
There is **no** unconditional delete and **no** VersionId-based delete (which would resurface an older version).

## Scanner (`scripts/scan.sh`)

```bash
# On ccc-server (course account profiles already configured):
export AWS_PROFILE=scanner
export COURSE_AWS_ACCOUNT_ID=xxxxxxxxxxxx   # lecturer course account only
./scripts/scan.sh
```

`copy-object --if-none-match "*"` (quarantine oversized path) is supported by the course VM’s **AWS CLI v2.43.7** ([CLI reference](https://docs.aws.amazon.com/cli/latest/reference/s3api/copy-object.html)).

Checks (design §3.2): size (remote then local), file type, ClamAV, formula injection, JSON schema/values, SHA-256 vs metadata, `lab_id` vs prefix, upload hours from **S3 LastModified**, duplicate `test_id`.

Configurable demonstration thresholds: `scripts/scan-policy.sh` (`SCAN_MAX_BYTES`, `SCAN_HOURS_*`, analyte ranges).

### Cron (internal lock only)

`scan.sh` already locks with `flock` / mkdir. **Do not** wrap cron in another `flock`:

```cron
* * * * * COURSE_AWS_ACCOUNT_ID=xxxxxxxxxxxx \
    /home/ubuntu/Cloud-Computing-Project/scripts/scan.sh >>/home/ubuntu/scan.log 2>&1
```

`scan.sh` refuses to run against real AWS unless `COURSE_AWS_ACCOUNT_ID` matches `sts` for `AWS_PROFILE=scanner`.

### E-mail alerts

Once on `ccc-server` (secrets stay **outside** Git):

```bash
./scripts/10-setup-alerts.sh
# writes ~/.config/ccc/alert.conf and ~/.msmtprc (chmod 600)
```

`send-alert.sh` requires those files. Quarantine still succeeds if mail fails.

## Local verification (no AWS)

```bash
bash scripts/tests/run-tests.sh   # scanner unit/regression tests (mocked)
bash scripts/demo.sh              # end-to-end demo (mocked, default)
bash scripts/demo.sh --mock       # same
```

These **do not** prove course-account integration.

## Demonstration fixtures (`demo/`)

See `demo/README.md`. Static synthetic JSON under `demo/fixtures/`.  
EICAR and oversized files are **generated** into `demo/generated/` (gitignored).

| # | Scenario | Expected |
| --- | --- | --- |
| 1 | Valid JSON | Clean |
| 2 | EICAR (generated) | Quarantine `clamav` |
| 3 | Exe disguised as `.json` | Quarantine `bad-filetype` |
| 4 | Formula injection | Quarantine `formula-injection` |
| 5 | Wrong `lab_id` | Quarantine `lab-id-mismatch` |
| 6 | Duplicate `test_id` | First Clean, second Quarantine `duplicate-test-id` |
| 7 | Impossible value | Quarantine `impossible-value` |
| 8 | Broken JSON | Quarantine `bad-json` |
| 9 | SHA-256 mismatch | Quarantine `sha256-mismatch` (wrong metadata at upload) |
| 10 | Outside hours | Unit-tested via mocked `LastModified`; live needs real off-hours upload |
| 11 | Bad schema | Quarantine `bad-schema` |
| 12 | Oversized | Quarantine `file-too-large` |
| — | Cross-lab / HTTP | AccessDenied — Yossi `05-test-lab-users.sh` (run on course VM only) |

## Repository layout (selected)

| Path | Purpose |
| --- | --- |
| `scripts/policy.sh` | Yossi — builds each bucket's full policy: HTTPS only + the rules in `scripts/policies/<role>.json` |
| `scripts/policies/landing.json` | Yossi — landing refuses any upload outside `incoming/<lab>/*.json` |
| `scripts/policies/clean.json`, `quarantine.json`, `log.json` | Yossi — who may read, write and delete each bucket (admins = root + `ADMIN_USERS`); S3 may write access logs |
| `scripts/01-harden-buckets.sh` | Yossi — locks down all four buckets (public access, ACLs, versioning, encryption, HTTPS only) |
| `scripts/02-check-buckets.sh` | Yossi — shows the hardening and access logging are in place, then tests one upload |
| `scripts/03-access-logging.sh` | Yossi — creates the log bucket if needed and sends every bucket's access log to it |
| `scripts/04-lab-users.sh` | Yossi — one IAM user per lab: may only upload `*.json` to `incoming/<its lab>/`; saves its key as a CLI profile |
| `scripts/05-test-lab-users.sh` | Yossi — plays a lab and proves what it can and cannot do (PASS / FAIL per test) |
| `scripts/06-scanner-user.sh` | Yossi — IAM user `ccc-scanner` (profile `scanner`) for `scan.sh`: takes files from landing, writes clean / quarantine / log, can never delete stored data |
| `scripts/07-test-scanner-user.sh` | Yossi — proves the scanner permissions: moves, tag, log, duplicate check, and the refused deletes |
| `scripts/08-reader-users.sh` | Yossi — users `ccc-processing` (reads clean) and `ccc-security` (reads quarantine + logs), and the bucket rules for who may read, write and delete |
| `scripts/09-test-reader-users.sh` | Yossi — proves the processing and security-admin permissions, and that the scanner still works |
| `scripts/10-setup-alerts.sh` | Yossi — sets up e-mail alerts on ccc-server (msmtp); settings saved outside the repo; sends a test alert |
| `scripts/send-alert.sh` | Yossi — `send-alert.sh <lab_id> <landing key> <reason> [test_id] [quarantine_key]`: e-mails the security admin (called by `scan.sh`) |
| `scripts/11-budget.sh` | Yossi — zero-spend budget: e-mail as soon as the account spends anything |
| `scripts/12-landing-retention.sh` | Yossi — lifecycle rule: the copy versioning keeps in landing after a file is moved is deleted after 1 day |
| `scripts/13-cleanup-test-data.sh` | Yossi — shows, then with `--yes` removes, every version of test and demo files (never the access logs) |
| `scripts/config.sh` | Shared bucket/region names |
| `scripts/scan.sh` / `scan-policy.sh` | Khairy — scanner |
| `scripts/demo.sh` | Khairy — demo runner |
| `scripts/tests/` | Mocked automated tests |
| `demo/fixtures/` | Synthetic demo JSON |
| `CC Design Document.pdf` / assignment PDFs | Submitted docs (immutable for this phase) |

## Configuration assumptions (need team agreement)

Documented in `scan-policy.sh`: max size 1 MiB; hours 06:00–22:00 `Asia/Jerusalem`; CBC value ranges for HGB/WBC/PLT/RBC/HCT.

## Deadlines

Design 13/12/2026 · Early Bird implementation 17/12/2026 · Presentation 20/12/2026.

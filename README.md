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
Lab upload (course CLI profile)
  │  HTTPS + metadata sha256=
  ▼
a2g2-ccc-project-landing / incoming/<LAB>/*.json
  │  scan.sh (cron, AWS_PROFILE=course)
  ├─ pass  → a2g2-ccc-project-clean / <LAB>/<test_id>.json
  ├─ fail  → a2g2-ccc-project-quarantine / <LAB>/<file>  (+ tag reason=…)
  └─ log   → a2g2-ccc-project-log / scanner/<date>/…
```

Region: `il-central-1`. Buckets: Block Public Access, SSE-S3 (AWS default), HTTPS only.  
Group prefix `a2g2-` is required by the lecturer (`scripts/config.sh`).

Diagram: `diagrams/protectingbloodtest.drawio.png`.

## Critical: course-account isolation

The account verification mechanism prevents accidental execution against unauthorized AWS accounts.

- Do not run project scripts against the default AWS profile.
- Use only the course IAM profile `course` from `config.sh`.
- Live demo / integration runs **only** on the Ubuntu course VM (`ccc-server`) after verifying the lecturer’s course account id.
- Default for developers: **mocked** tests and `scripts/demo.sh` (no real AWS).

```bash
# Refuse live demo unless the course account is explicit and matches STS:
COURSE_AWS_ACCOUNT_ID=xxxxxxxxxxxx bash scripts/demo.sh --live
```

## AWS profile (course account)

| Profile | Role |
| --- | --- |
| `course` | Single course CLI identity used for uploads, scanning, quarantine review, and logs |

`scan.sh` loads `AWS_PROFILE` from `config.sh` (default `course`; never admin, never default).  
Runtime scripts **do not** create IAM users, roles, or policies; they use the lecturer’s existing course identity and the buckets from `config.sh`.

Landing cleanup uses **conditional delete** only: `delete-object --if-match <ETag>` (never `--version-id`, never unconditional delete).  
Landing is removed **only after** the destination object is stored (and quarantine tagging succeeds when quarantining).

- **Versioning enabled:** If-Match delete places a delete marker; prior versions stay noncurrent and are not listed by `list-objects-v2`.
- **Versioning disabled:** If-Match deletes the current object permanently when the ETag still matches; there are no hidden prior versions to resurface.

## Scanner (`scripts/scan.sh`)

```bash
# On ccc-server (course profile already configured via: aws configure --profile course):
export AWS_PROFILE=course
export COURSE_AWS_ACCOUNT_ID=xxxxxxxxxxxx   # lecturer course account only
./scripts/scan.sh
```

`copy-object --if-none-match "*"` (quarantine oversized path) is supported by the course VM’s **AWS CLI v2.43.7** ([CLI reference](https://docs.aws.amazon.com/cli/latest/reference/s3api/copy-object.html)).

Checks (design §3.2): size (remote then local), file type, ClamAV, formula injection, JSON schema/values, SHA-256 vs metadata, `lab_id` vs prefix, upload hours from **S3 LastModified**, duplicate `test_id`.

Configurable demonstration thresholds: `scripts/scan-policy.sh` (`SCAN_MAX_BYTES`, `SCAN_HOURS_*`, analyte ranges).

### Cron (internal lock only)

`scan.sh` already locks with `flock` / mkdir. **Do not** wrap cron in another `flock`.

On the shared deployment VM the project is installed under **`/home/yousef`** (Linux username `yousef`). Adjust only if the clone path differs on that host — do not hardcode the path into runtime scripts:

```cron
* * * * * COURSE_AWS_ACCOUNT_ID=xxxxxxxxxxxx \
    /home/yousef/Cloud-Computing-Project/scripts/scan.sh >>/home/yousef/scan.log 2>&1
```

`scan.sh` refuses to run against real AWS unless `COURSE_AWS_ACCOUNT_ID` matches `sts get-caller-identity` for `AWS_PROFILE=course` (fail-closed).  
**Note:** this requires the course identity to be allowed `sts:GetCallerIdentity`. If the lecturer denies STS, the scanner will refuse to run rather than proceed unsafely — confirm on the Ubuntu VM before relying on cron.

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

### Permission / policy scenarios (legacy demo numbers from lab-permission tests)

| # | Scenario | Status under current infrastructure |
| --- | --- | --- |
| 1 | Own-folder HTTPS upload | Covered by scanner scenarios (course profile) |
| 2 | Cross-lab folder upload | **Unsupported** — single course IAM user; not faked as AccessDenied |
| 3 | Plain HTTP upload | **Validated** — signed upload over `http://` (SigV4 sends no secret key); expect AccessDenied from `DenyNonHTTPS`. Signed on purpose: an unsigned upload is refused anyway and would prove nothing |

## Repository layout (selected)

| Path | Purpose |
| --- | --- |
| `scripts/01-harden-buckets.sh` | Yossi — creates the four `a2g2-ccc-project-*` buckets: block public access, HTTPS-only bucket policy; landing accepts uploads only to `incoming/<lab>/*.json`; clean, quarantine and log refuse every delete |
| `scripts/02-check-buckets.sh` | Yossi — shows the lock-down of each bucket, uploads one test file and shows it is stored encrypted (AES256) |
| `scripts/10-setup-alerts.sh` | Yossi — sets up e-mail alerts on ccc-server (msmtp); settings saved outside the repo; sends a test alert |
| `scripts/send-alert.sh` | Yossi — `send-alert.sh <lab_id> <landing key> <reason> [test_id] [quarantine_key]`: e-mails the security admin (called by `scan.sh`) |
| `scripts/config.sh` | Yossi — region, course profile `course`, bucket names (`a2g2-` prefix required by the lecturer), labs |
| `scripts/scan.sh` / `scan-policy.sh` | Khairy — scanner |
| `scripts/demo.sh` | Khairy — demo runner |
| `scripts/tests/` | Mocked automated tests |
| `demo/fixtures/` | Synthetic demo JSON |
| `CC Design Document.pdf` / assignment PDFs | Submitted docs (immutable for this phase) |

## Configuration assumptions (need team agreement)

Documented in `scan-policy.sh`: max size 1 MiB; hours 06:00–22:00 `Asia/Jerusalem`; CBC value ranges for HGB/WBC/PLT/RBC/HCT.

## Deadlines

Design 13/12/2026 · Early Bird implementation 17/12/2026 · Presentation 20/12/2026.

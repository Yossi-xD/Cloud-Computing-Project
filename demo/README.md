# Demonstration fixtures

Synthetic blood-test fixtures for Assignment 3. **No real medical data. No real malware.**

## Committed static fixtures (`demo/fixtures/`)

| File | Scenario | Expected (after scan) |
| --- | --- | --- |
| `01-valid.json` | Valid CBC result | Clean |
| `03-exe-disguised.json` | Harmless MZ-like bytes named `.json` | Quarantine `bad-filetype` |
| `04-formula.json` | `=HYPERLINK(...)` in a string | Quarantine `formula-injection` |
| `05-wrong-lab.json` | `lab_id` = LAB-12 uploaded as LAB-07 | Quarantine `lab-id-mismatch` |
| `06-duplicate.json` | Same `test_id` as a prior clean object | Quarantine `duplicate-test-id` |
| `07-impossible-value.json` | HGB=999 | Quarantine `impossible-value` |
| `08-broken.json` | Invalid JSON syntax | Quarantine `bad-json` |
| `09-sha-mismatch.json` | Valid JSON; demo uploads with wrong metadata SHA | Quarantine `sha256-mismatch` |
| `11-bad-schema.json` | Missing/empty `results` | Quarantine `bad-schema` |

## Generated at runtime (not committed)

| Generator | Scenario | Why not committed |
| --- | --- | --- |
| `demo/generate-eicar.sh` | ClamAV / EICAR | Public repo must not store the EICAR signature string |
| `demo/generate-oversized.sh` | Over `SCAN_MAX_BYTES` | Avoid large blobs in Git |

## Runtime / metadata / policy scenarios

| Scenario | How it is demonstrated |
| --- | --- |
| SHA-256 mismatch | `demo.sh` uploads `09-sha-mismatch.json` with intentional wrong `--metadata sha256=` |
| Outside hours | **Mocked** in `scripts/tests` via `LastModified`. Live demo needs an upload whose S3 `LastModified` falls outside `SCAN_HOURS_*` (do not fake by editing local clocks in demo.sh) |
| Cross-lab upload (legacy #2) | **Unsupported** under single-user course infrastructure — reported as SKIP, not faked as AccessDenied |
| Non-HTTPS upload (legacy #3) | Validated by `demo.sh` with `--endpoint-url http://… --no-sign-request` (no credentials sent over HTTP); expect AccessDenied (`DenyNonHTTPS`) |
Decision logs use the prefix `scanner/<YYYY-MM-DD>/…` under `a2g2-ccc-project-log`.  
Demo test IDs are unique per run (`T-<run_id>-…`) so leftover objects from prior demos do not collide.

Run locally (mocked, default):

```bash
bash scripts/demo.sh
```

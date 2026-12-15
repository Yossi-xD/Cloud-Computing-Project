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

## Runtime / metadata scenarios (not a static file alone)

| Scenario | How it is demonstrated |
| --- | --- |
| SHA-256 mismatch | `demo.sh` uploads `09-sha-mismatch.json` with intentional wrong `--metadata sha256=` |
| Outside hours | **Mocked** in `scripts/tests` via `LastModified`. Live demo needs an upload whose S3 `LastModified` falls outside `SCAN_HOURS_*` (do not fake by editing local clocks in demo.sh) |
| Cross-lab upload | Permission test (Yossi `05-test-lab-users.sh`) — AccessDenied; not a scanner quarantine |
| Non-HTTPS upload | Same — AccessDenied at S3 policy; documented in demo plan; live checks only on the course account |

Run locally (mocked, default):

```bash
bash scripts/demo.sh
```

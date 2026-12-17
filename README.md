# Protecting blood test results in Amazon S3

Assignment 3, Cloud Computing, Shenkar 2026/27. Group a2g2: Yousef Yousef and Khairy Krayyem.

Outside labs upload blood test results to Amazon S3. No file goes straight to the repository:
it waits in a separate bucket, a script checks it, and only then it moves on.

```
lab --HTTPS + SHA-256--> landing --> scan.sh on ccc-server (cron, every minute)
                                        |-- good --> clean
                                        |-- bad  --> quarantine + reason tag + e-mail
                                        `-- every decision --> log
```

We use only S3, and the access rules are **bucket policies**, as the lecturer asked.
Everything is in the region `il-central-1` (Tel Aviv). There are two pictures:

- `diagrams/what-we-built.png`: the system that we built, with bucket policies and without IAM users.
- `diagrams/protectingbloodtest.drawio.png`: the approved design, with IAM users. The table near the end explains
  the differences.

The column "Attack" in the tables is the number of the attack in our design document:
1 stolen lab key, 2 a lab that pretends to be another lab, 3 somebody in the middle of the connection,
4 malware, 5 hidden dangerous content, 6 a fake or repeated result, 7 an open bucket, 8 somebody from inside.

## The bucket policies (`scripts/policies/`)

| Bucket | Rule | What it stops | Attack |
| --- | --- | --- | --- |
| all four | `DenyNonHTTPS` | requests without HTTPS | 3 |
| landing | `DenyUploadOutsideIncomingJson` | uploads that are not `incoming/LAB-07/*.json` or `incoming/LAB-12/*.json` | 2, 5 |
| clean, quarantine, log | `DenyDelete` | deleting a file, or setting a lifecycle rule that deletes files later | 8 |
| clean, log | `DenyOverwrite` | saving on top of a file that is already there | 6, 8 |
| quarantine | `DenyUploadNotFromLanding` | uploading straight into it: only a copy of a file from landing gets in | 8 |

All four buckets also have Block Public Access (attack 7). S3 encrypts every object on its disks by default (AES-256).

## The files (`scripts/`)

| File | What it does |
| --- | --- |
| `config.sh` | settings: AWS profile, region, bucket names, labs, limits |
| `01-harden-buckets.sh` | creates the four buckets and locks them |
| `02-check-buckets.sh` | asks AWS if they are really locked |
| `03-setup-alerts.sh` | once: prepares the e-mail alerts |
| `scan.sh` | the scanner: ten checks on every file, then clean or quarantine |
| `send-alert.sh` | sends one e-mail; `scan.sh` calls it |
| `demo.sh` | the live demo: 16 scenarios, each with its expected result |
| `sample-result.json` | an example of a good result file |

## Run it (on ccc-server)

Needed: Ubuntu 24.04 with about 3 GB of memory (for ClamAV), AWS CLI version 2, and a Gmail address
with an App password for the alerts.

```bash
sudo apt install -y jq clamav file      # ClamAV then downloads its virus signatures by itself
aws configure --profile course          # the course key stays in ~/.aws, never in git

cd scripts
./01-harden-buckets.sh                  # then wait about a minute, until the rules work everywhere in S3
./02-check-buckets.sh
./03-setup-alerts.sh
./demo.sh                               # between 06:00 and 22:00
```

Then `crontab -e`, with one line:

```
* * * * * /home/yousef/Cloud-Computing-Project/scripts/scan.sh >>/home/yousef/scan.log 2>&1
```

Upload one file by hand, like a lab:

```bash
aws s3 cp sample-result.json s3://a2g2-ccc-project-landing/incoming/LAB-07/T-0001.json \
  --profile course --region il-central-1 \
  --metadata sha256=$(sha256sum sample-result.json | cut -d' ' -f1)
```

Every `test_id` is accepted only once, so the second time this file goes to quarantine.

## The ten checks of `scan.sh`

| # | Check | Reason tag | Attack |
| --- | --- | --- | --- |
| 1 | at most 1 MB | `file-too-large` | 5 |
| 2 | the real type is text or JSON | `bad-filetype` | 5 |
| 3 | ClamAV finds no malware | `clamav` | 4 |
| 4 | valid JSON | `bad-json` | 5 |
| 5 | no spreadsheet formula and no script | `formula-injection` | 5 |
| 6 | exactly the agreed fields, test codes and units | `bad-schema` | 5 |
| 7 | every value is between the limits in `config.sh` | `impossible-value` | 6 |
| 8 | SHA-256 is the one that the lab sent | `sha256-mismatch` | 3 |
| 9 | a known lab, and `lab_id` is the folder of the file | `lab-id-mismatch` | 2 |
| 10 | uploaded 06:00-22:00, with a new `test_id` | `outside-hours`, `duplicate-test-id` | 1, 6 |

## What is different from our design document, and why

| In the design | What we built | Why |
| --- | --- | --- |
| an IAM user for every lab, for the scanner and for the security admin | one course user, and a bucket policy on every bucket | the course account has no IAM users for us, and the lecturer asked for bucket policies |
| a lab can write only to its own folder | only the folders of known labs, and `scan.sh` compares `lab_id` with the folder | all the labs are the same course user here, so S3 cannot tell them apart |
| Versioning | `DenyDelete` and `DenyOverwrite` | Versioning is not allowed in the course account |
| S3 Server Access Logging | `scan.sh` writes every decision to the log bucket | Access Logging is not allowed in the course account |
| `aws s3 mv` | first save the file in its new bucket, and only then delete it from landing | if a step fails, the file is still in landing |

## Known limits

- Whoever holds the course key can also upload straight to clean. `scan.sh` writes a `CLEAN` line in the log
  for every file that it saves there, so a file without such a line did not come from the scanner. But with the
  same key somebody can also add a false line to the log.
- We record the decisions of the scanner, but not who read a file.
- If the server stops after a good file was saved in clean and before it was deleted from landing, the next run
  reports it as `duplicate-test-id`. This is a false alarm: the result is already safe in clean.
- The lab must give every file its own name, for example the `test_id`. A second upload with the same name in the
  same minute replaces the first one.

# it-fundamentals-project

Eyal Rabby, Lia Golding

https://github.com/EyalRabby/it-fundamentals-project

## 1. What we collect and why

Open AI models are sold by many providers at once, through marketplaces such as OpenRouter and Hugging Face. We record, every hour, the price and the quality of service of each provider for 10 open models on both marketplaces, plus each provider's own list price (models.dev) and the GPU rental price (InferCPI) once a day. The marketplaces show only the current state: availability over the last 30 minutes is overwritten constantly and prices have no public history, so this record exists only if we keep it. Details: `SOURCE.md`.

## 2. Schema

One row per sample time, source, model and provider offer. Column names, content and units: `SOURCE.md`, section 3.

## 3. How to run

From the project root:

```
bin/collect.sh      # one round -> raw/YYYY-mm-dd/HHMM.json.gz (UTC)
```

Each round downloads the OpenRouter providers of each of the 10 tracked models and the Hugging Face router list, and saves them as one compressed file. Once a day it also saves `modelsdev.json.gz` and `infercpi.json.gz` in the same day folder. Every `curl` call uses `--retry`, `--retry-delay`, `--max-time` and a `--user-agent` that names the project. A download is kept only if it returns HTTP 200 and valid, non-empty JSON. Files are built and checked (`gzip -t`) in a temporary folder outside `raw/` and only then moved into `raw/` with `mv`. A source that fails is saved as `null` and listed in the file's `errors` field; if every hourly source fails, no file is written and the script exits with 1.

Hourly cron entry on the course server (`194.153.101.137`):

```
0 * * * * cd $HOME/it-fundamentals-project && ./bin/collect.sh >> $HOME/it-fundamentals-project/cron.log 2>&1
```

Requires `curl`, `jq` and `gzip`.

## 4. Findings

To be written from `data/findings.json` once `analyse.sh` exists.

## 5. What broke and how we handled it

**Manual samples named in local time (15-19 November 2026).** The four manual samples in `raw/2026-11-15` ... `raw/2026-11-19` are named by Israel time (UTC+2) instead of UTC, and each sample is split into four files (`HHMM_or.json`, `HHMM_hf.json`, `HHMM_modelsdev.json`, `HHMM_gpu.json`) instead of one file per collection. *How we saw it:* the day-4 file is named `1137` but its commit time is 11:40 +02:00. *Cause:* the files were saved by hand with the local clock. *Fix:* `raw/` is append-only, so we did not rename them; `bin/collect.sh` writes one file per round named in UTC, and `normalise.sh` will read only those files. *Why this fix:* renaming files in `raw/` is not allowed, and the manual samples were exploratory.

**Target directory and `rsync` transfer to the remote server (`194.153.101.137`).** Transferring the project with `rsync` from the local VM (`lia@lia-virtualbox`) to the remote server (`194.153.101.137`) hit missing target-directory errors when writing directly to the remote path. *How we saw it:* `rsync` reported a missing directory on the target side. *Cause:* the target directory on the server had not been created yet prior to transfer, alongside confusion between paths on the local VM (`/home/liag/it-fundamentals-project`) and the remote server. *Fix:* connected over `ssh` to create `~/it-fundamentals-project` (`mkdir -p ~/it-fundamentals-project`), ran `rsync` with explicit source/destination paths, and ensured `bin/collect.sh` has execute permissions (`chmod +x`). *Why this fix:* preparing the directory and verifying paths keeps local VM work separate from the always-on server copy.

**`crontab` syntax and path mismatch.** Editing `crontab` with `EDITOR=nano crontab -e` initially failed to install due to errors in the crontab file, and a later entry pointed to a nested user path (`$HOME/lia.golding/it-fundamentals-project`) instead of `$HOME/it-fundamentals-project`, preventing `cd` and `collect.sh` from running and leaving `cron.log` absent until fixed. *How we saw it:* `crontab` rejected installation during editing, and `cron.log` / new samples were missing until `crontab -l` and paths were checked. *Cause:* malformed/extra lines or formatting issues during `crontab` editing and a mismatched project path in the command. *Fix:* corrected the entry to `0 * * * * cd $HOME/it-fundamentals-project && ./bin/collect.sh >> $HOME/it-fundamentals-project/cron.log 2>&1`, verified it with `crontab -l`, and checked `cron.log` and collected samples after scheduled runs. *Why this fix:* a clean `crontab` line with `cd` into the project root and explicit log redirection makes automated runs reliable and observable.

**Manual samples used different addresses.** The manual samples saved the OpenRouter model catalog and the Hugging Face trending list, not the per-provider addresses approved in our proposal, so they contain no availability data. `bin/collect.sh` collects the approved addresses.

**The hourly cron jobs failed to collect data, and we deleted the empty files (5 December 2026).** The hourly cron runs produced empty 34-byte files (`raw/2026-12-05/0000.json.gz` to `1200.json.gz`, and test runs `1216` to `1227`). *Cause:* an incorrect working directory path in crontab. *Fix:* we updated the cron entry to point to the project root and added logging. *What we did wrong:* in commit `031e441` we deleted these 22 empty files from `raw/`. The contract does not allow deleting files from `raw/`, even empty ones: a gap should stay visible as a gap. We did not restore them, because that would be another manual change to `raw/`. From now on, `collect.sh` never writes an empty or invalid file into `raw/`, so this cannot happen again.

**`collect.sh` rewrite changed what we collect (10 December 2026).** While adding the Homework 6 hardening (retries, time limit, user agent, HTTP 200 check, temp file then `mv`), the script was also rewritten to download the general model catalogs (`openrouter.ai/api/v1/models`, `huggingface.co/api/models`) instead of the per-model `/endpoints` addresses and `router.huggingface.co`, so it lost the providers' availability (`uptime_last_30m`, `status`). It also stopped collecting models.dev and InferCPI, used local time instead of UTC, saved two uncompressed files per round instead of one `HHMM.json.gz`, and had a hard-coded `/home/liag` path. *How we saw it:* reviewing the change against `SOURCE.md` and the contract. *Fix:* we restored the approved sources, UTC, one compressed file per round and relative paths, and kept all the hardening. *Why this fix:* `SOURCE.md` defines what each file must contain, and our research question needs the availability fields. Rounds collected with the rewritten script (if any) stay in `raw/` as they are.


- **Divergent branches and existing `raw/` files during `git pull --rebase`:** The local server `main` branch and `origin/main` had diverged, and existing files in `raw/2026-12-04` and `raw/2026-12-05` blocked checkout. We stashed local changes, temporarily moved conflicting `raw/` directories to a backup folder, completed `git pull --rebase`, and restored the sample files into `raw/`.
- **Hardcoded `PROJECT_DIR` (`/home/liag/...`):** Running on the remote server (`lia.golding@194.153.101.137`) failed with a permission error when attempting to create directories under `/home/liag`. We updated `PROJECT_DIR` in `bin/collect.sh` to resolve dynamically relative to the script location.
- **Network resilience and file validation:** Added `curl` retry, retry-delay, max-time, and `User-Agent` flags, wrote responses outside `raw/` first, and validated HTTP status and content integrity before moving files into `raw/YYYY-mm-dd/`.
- **Pending checks:** Verify that scheduled hourly `cron` runs (`0 * * * *`) populate `cron.log` cleanly with no missing intervals or unexpected file sizes.


## 6. What we would do differently

To be completed at the end of the semester.

## AI Usage & Workflow
- **AI prompt & workflow used:** Used an AI assistant to send commands one by one with a clear explanation of what each command does, and waited for the actual terminal output before moving to the next step so errors and edge cases were caught immediately rather than overlooked.
- **`collect.sh` fix (11 December 2026):** Eyal used Claude (Anthropic) to compare the rewritten `collect.sh` with `SOURCE.md`, the contract and Homework 6, and to draft the merged script and the README entries above. Eyal reviewed and approved the changes before they were pushed. The script was tested with simulated responses (success, HTTP 500, empty body, no network).

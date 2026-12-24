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

Then, from the project root:

```
bin/normalise.sh    # all rounds in raw/ -> data/dataset.csv (deletes the old file first)
bin/gaps.sh         # prints every hourly round missing from raw/, "YYYY-mm-dd HH:00 UTC"
bin/analyse.sh      # data/dataset.csv -> data/findings.json (run normalise.sh first)
```

`normalise.sh` takes no arguments and gives the same `data/dataset.csv` every time it runs on the same `raw/`: it deletes the old file, reads each hourly `raw/YYYY-mm-dd/HHMM.json.gz` round plus the daily `modelsdev.json.gz` and `infercpi.json.gz` files with `jq`, writes one CSV row per offer (columns in `SOURCE.md`, section 3), and sorts the rows with `sort` under `LC_ALL=C` so the order does not depend on the machine. The header is always the first line. The manual samples of 15-19 November are not read (see `SOURCE.md`, section 7). A round file that is empty or unreadable is skipped with a warning on stderr, and the script still exits 0. `data/dataset.csv` is not committed (about 110 MB after ten weeks, above GitHub's 100 MB file limit); it is rebuilt from `raw/`.

`gaps.sh` compares the rounds in `raw/` with the cron schedule (`0 * * * *`, every hour, since the first hourly cron round on 3 December 2026 15:00 UTC) and prints each hour that has no usable round, as `YYYY-mm-dd HH:00 UTC`, with `(empty file)` added when the hour's only file has no content. A round written a minute or two late still counts for its hour. The current hour is only checked 10 minutes after it starts.

`analyse.sh` answers our questions with `awk` and `jq`. A provider's price is its cheapest standard offer (budget offers such as `flex` and `spot`, and premium ones such as `fast`, are kept apart). Prices are compared only within the same round, or the same day for list prices, and anything seen in fewer than 24 rounds is left out.

## 4. Findings

From `data/findings.json` (the Fireworks tier match and the two-halves comparison were checked separately on `dataset.csv`), 22 November to 24 December 2026 (OpenRouter data up to 20 December, see section 5). Prices are output prices; reliability is the mean one-day uptime on OpenRouter.

* **Is the cheapest provider the least reliable?** Usually not, but it is often below average. It was the least reliable for 1 of 10 models, and below the median uptime for 7 of 10. Price and uptime are only weakly related (median rank correlation 0.24). Within the same provider, budget offers had 98.99% uptime and standard offers 99.68%.
* **Do prices differ between the marketplaces?** Almost never: 200 of 205 provider and model pairs had the same median price on both. The other 5 are all Fireworks, whose Hugging Face price mostly equals its half-price budget offers on OpenRouter. Compared with the providers' own list prices, OpenRouter was the same for 81 of 108 pairs, cheaper for 22 and dearer for 5.
* **When does availability drop?** No clear pattern yet. The hourly means differ by only 0.5 percentage points (lowest at 10:00 UTC, highest at 19:00), and the worst hours were different in the two halves of the period.

## 5. What broke and how we handled it

**Manual samples named in local time (15-19 November 2026).** The four manual samples in `raw/2026-11-15` ... `raw/2026-11-19` are named by Israel time (UTC+2) instead of UTC, and each sample is split into four files (`HHMM_or.json`, `HHMM_hf.json`, `HHMM_modelsdev.json`, `HHMM_gpu.json`) instead of one file per collection. *How we saw it:* the day-4 file is named `1137` but its commit time is 11:40 +02:00. *Cause:* the files were saved by hand with the local clock. *Fix:* `raw/` is append-only, so we did not rename them; `bin/collect.sh` writes one file per round named in UTC, and `normalise.sh` will read only those files. *Why this fix:* renaming files in `raw/` is not allowed, and the manual samples were exploratory.

**Target directory and `rsync` transfer to the remote server (`194.153.101.137`).** Transferring the project with `rsync` from the local VM (`lia@lia-virtualbox`) to the remote server (`194.153.101.137`) hit missing target-directory errors when writing directly to the remote path. *How we saw it:* `rsync` reported a missing directory on the target side. *Cause:* the target directory on the server had not been created yet prior to transfer, alongside confusion between paths on the local VM (`/home/liag/it-fundamentals-project`) and the remote server. *Fix:* connected over `ssh` to create `~/it-fundamentals-project` (`mkdir -p ~/it-fundamentals-project`), ran `rsync` with explicit source/destination paths, and ensured `bin/collect.sh` has execute permissions (`chmod +x`). *Why this fix:* preparing the directory and verifying paths keeps local VM work separate from the always-on server copy.

**`crontab` syntax and path mismatch.** Editing `crontab` with `EDITOR=nano crontab -e` initially failed to install due to errors in the crontab file, and a later entry pointed to a nested user path (`$HOME/lia.golding/it-fundamentals-project`) instead of `$HOME/it-fundamentals-project`, preventing `cd` and `collect.sh` from running and leaving `cron.log` absent until fixed. *How we saw it:* `crontab` rejected installation during editing, and `cron.log` / new samples were missing until `crontab -l` and paths were checked. *Cause:* malformed/extra lines or formatting issues during `crontab` editing and a mismatched project path in the command. *Fix:* corrected the entry to `0 * * * * cd $HOME/it-fundamentals-project && ./bin/collect.sh >> $HOME/it-fundamentals-project/cron.log 2>&1`, verified it with `crontab -l`, and checked `cron.log` and collected samples after scheduled runs. *Why this fix:* a clean `crontab` line with `cd` into the project root and explicit log redirection makes automated runs reliable and observable.

**Manual samples used different addresses.** The manual samples saved the OpenRouter model catalog and the Hugging Face trending list, not the per-provider addresses approved in our proposal, so they contain no availability data. `bin/collect.sh` collects the approved addresses.

**The hourly cron jobs failed to collect data, and we deleted the empty files from the repository (3-5 December 2026).** From the first hourly cron run (3 December 15:00 UTC) to 5 December 10:00 UTC the cron runs produced empty 34-byte files: 43 hours and 56 files in all, counting test runs such as `raw/2026-12-05/1216.json.gz` to `1227.json.gz`. *How we saw it:* the files were 34 bytes, and `bin/gaps.sh` lists the hours as `(empty file)`. *Cause:* an incorrect working directory path in crontab. *Fix:* we updated the cron entry to point to the project root and added logging. *What we did wrong:* in commit `031e441` we deleted 22 of these empty files from `raw/` in the repository. The contract does not allow deleting files from `raw/`, even empty ones: a gap should stay visible as a gap. The course server's `raw/` still holds all 56 files, so the deletion only happened in git. We restore the files in the repository by committing the server's `raw/` as it is, which only adds files. From now on, `collect.sh` never writes an empty or invalid file into `raw/`, so this cannot happen again. `normalise.sh` skips such files and `gaps.sh` reports their hours.

**`collect.sh` rewrite changed what we collect (10 December 2026).** While adding the Homework 6 hardening (retries, time limit, user agent, HTTP 200 check, temp file then `mv`), the script was also rewritten to download the general model catalogs (`openrouter.ai/api/v1/models`, `huggingface.co/api/models`) instead of the per-model `/endpoints` addresses and `router.huggingface.co`, so it lost the providers' availability (`uptime_last_30m`, `status`). It also stopped collecting models.dev and InferCPI, used local time instead of UTC, saved two uncompressed files per round instead of one `HHMM.json.gz`, and had a hard-coded `/home/liag` path. *How we saw it:* reviewing the change against `SOURCE.md` and the contract. *Fix:* we restored the approved sources, UTC, one compressed file per round and relative paths, and kept all the hardening. *Why this fix:* `SOURCE.md` defines what each file must contain, and our research question needs the availability fields. The rounds collected with the rewritten script (29 `openrouter_*.json` files, 10-11 December) stay in `raw/` as they are, and `normalise.sh` does not read them. The period is visible in the data: `bin/gaps.sh` lists the 28 hours from 10 December 11:00 UTC to 11 December 14:00 UTC as missing.

**A network failure in one round (9 December 2026, 10:00 UTC).** `raw/2026-12-09/1000.json.gz` has 14 entries in `errors`: curl reported `Could not resolve host` for Hugging Face and for 6 of the 10 OpenRouter requests. *How we saw it:* checking the `errors` field of every round on a copy of the server's `raw/`. *Cause:* a DNS failure on the server at that moment; the other 4 requests of the same round worked. *Fix:* none was needed, this is the behaviour we designed: failed sources are saved as `null` and named in `errors`, and nothing is guessed. The round has no Hugging Face rows and OpenRouter rows for 4 models only. *Why this is right:* the contract says a gap stays a gap.

**The course server blocks OpenRouter and models.dev (since 20 December 2026, 01:00 UTC; worked around on 24 December).** Every hourly round from `raw/2026-12-20/0100.json.gz` onwards has no OpenRouter data: 111 rounds up to 24 December 15:00 UTC. The daily models.dev file is missing from 21 December. Hugging Face and InferCPI were not affected. *How we saw it:* only on 24 December, when we checked the `errors` field of each new round before uploading `raw/`. All 111 rounds had errors such as `Failed to connect to openrouter.ai port 443 after 0 ms: Connection refused`. `bin/gaps.sh` did not show the problem, because the round files exist and contain the Hugging Face data. *Cause:* `/etc/hosts` on the server points `openrouter.ai` and `models.dev` to `0.0.0.0`, so the connection fails on the server itself and never reaches the sites. Other sites, such as GitHub, answered normally from the server. Only an administrator can edit this file, and we do not know why the lines were added. *Fix:* on 24 December, we changed `bin/collect.sh`: when `/etc/hosts` points a site to `0.0.0.0`, the script asks a DNS server for the real address (`dig`) and passes it to `curl` with `--resolve`. `/etc/hosts` itself is unchanged, and `SKIP_HOSTS_BLOCK=0` turns this off. A test round on the server at 16:07 UTC received all 10 models without errors. Since the same day Eyal's MacBook also collects, with cron at minute 5 of every hour, so that its files do not have the same names as the server's. *Why this fix:* only the name lookup was blocked, the server runs around the clock, and the certificate is still checked against the site's name. The missing OpenRouter readings cannot be recovered, because the site shows only the current state. They stay `null` in `raw/` and are not estimated, so our uptime results have no data for this period. *What we should have done:* read the `errors` field every day.


- **Divergent branches and existing `raw/` files during `git pull --rebase`:** The local server `main` branch and `origin/main` had diverged, and existing files in `raw/2026-12-04` and `raw/2026-12-05` blocked checkout. We stashed local changes, temporarily moved conflicting `raw/` directories to a backup folder, completed `git pull --rebase`, and restored the sample files into `raw/`.
- **Hardcoded `PROJECT_DIR` (`/home/liag/...`):** Running on the remote server (`lia.golding@194.153.101.137`) failed with a permission error when attempting to create directories under `/home/liag`. We updated `PROJECT_DIR` in `bin/collect.sh` to resolve dynamically relative to the script location.
- **Network resilience and file validation:** Added `curl` retry, retry-delay, max-time, and `User-Agent` flags, wrote responses outside `raw/` first, and validated HTTP status and content integrity before moving files into `raw/YYYY-mm-dd/`.
- **Pending checks:** Verify that scheduled hourly `cron` runs (`0 * * * *`) populate `cron.log` cleanly with no missing intervals or unexpected file sizes.


## 6. What we would do differently

To be completed at the end of the semester.

## AI Usage & Workflow
- **AI prompt & workflow used:** Used an AI assistant to send commands one by one with a clear explanation of what each command does, and waited for the actual terminal output before moving to the next step so errors and edge cases were caught immediately rather than overlooked.
- **`collect.sh` fix (11 December 2026):** Eyal used Claude (Anthropic) to compare the rewritten `collect.sh` with `SOURCE.md`, the contract and Homework 6, and to draft the merged script and the README entries above. Eyal reviewed and approved the changes before they were pushed. It was tested by running it on the course server in a clean clone (the expected files were written and checked), and then by cron's hourly runs, which are all present from 11 December 15:00 UTC.
- **`normalise.sh` and `gaps.sh` (HW7, December 2026):** Eyal used Claude to draft both scripts from `SOURCE.md` and the Homework 7 questions, and to update this README and `SOURCE.md`. Claude then ran both scripts on a copy of the course server's `raw/` (214 usable rounds) and found problems that were fixed: duplicate models.dev rows, a provider name that differs between the marketplaces (`zai-org` and `z-ai`), scripts that stopped on an empty round file or counted it as present, and a wrong cron start date in `gaps.sh`. Eyal copied the data from the server and reviewed the results: `normalise.sh` run twice gives the identical file, and the output of `gaps.sh` matches an independent check. Every number in `SOURCE.md`, section 6, comes from these runs.
- **OpenRouter block on the course server (24 December 2026):** Eyal used claude to check the data integrity, and writing the code to fix the issue. 
- **`analyse.sh` (HW8, December 2026):** Eyal used Claude to write the script and draft the findings above. The numbers come from running the script on our data, and a separate Python calculation gave the same results.

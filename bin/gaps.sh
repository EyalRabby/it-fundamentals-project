#!/usr/bin/env bash
# bin/gaps.sh - list the hourly rounds that should be in raw/ but are not.
# Run from the project root, no arguments.
#
# The schedule comes from SOURCE.md and our crontab: collect.sh runs at minute 0 of
# every hour (`0 * * * *`) and writes raw/YYYY-mm-dd/HHMM.json.gz, named in UTC.
# Cron has run it since CRON_START. A round counts as present if some HHMM.json.gz for
# that date and hour has content (a slow round can be written a minute or two late).
# A file with no content (the 34-byte empty gzips of 3-5 December) is a failed round,
# not a present one. The current hour is checked only once GRACE_MIN minutes have passed.
#
# Output: one line per missing round, "YYYY-mm-dd HH:00 UTC", oldest first, with
# " (empty file)" added when the hour has only empty files; then a count on stderr.
# Exit status 0 either way.
set -euo pipefail
export LC_ALL=C

RAW_DIR="raw"
CRON_START="2026-12-03T15:00:00Z"   # first hourly cron round on the course server (raw/2026-12-03/1500.json.gz)
STEP_SEC=3600                        # every hour, as in the crontab
GRACE_MIN=10

if [ ! -d "$RAW_DIR" ]; then
  echo "ERROR: no ${RAW_DIR}/ folder; run from the project root" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Rounds that exist, as "YYYY-mm-dd HH". A file with no content (an empty gzip, such as the
# 34-byte files written while cron ran from the wrong folder) is a failed round, not a present one.
: > "${TMP_DIR}/present.txt"; : > "${TMP_DIR}/empty.txt"
for f in $(find "$RAW_DIR" -mindepth 2 -maxdepth 2 -name '[0-9][0-9][0-9][0-9].json.gz' | sort); do
  hour=$(echo "$f" | sed -E 's#^.*/([0-9]{4}-[0-9]{2}-[0-9]{2})/([0-9]{2})[0-9]{2}\.json\.gz$#\1 \2#')
  if [ -n "$(gzip -dc "$f" 2>/dev/null | head -c 1)" ]; then
    echo "$hour" >> "${TMP_DIR}/present.txt"
  else
    echo "$hour" >> "${TMP_DIR}/empty.txt"
  fi
done
sort -u -o "${TMP_DIR}/present.txt" "${TMP_DIR}/present.txt"
sort -u -o "${TMP_DIR}/empty.txt" "${TMP_DIR}/empty.txt"

# Rounds that should exist: every hour from CRON_START up to now (UTC).
now=$(date -u +%s)
jq -n -r --arg start "$CRON_START" --argjson now "$now" \
  --argjson step "$STEP_SEC" --argjson grace "$((GRACE_MIN * 60))" '
  ($start | fromdateiso8601) as $s
  | range($s; $now - $grace + 1; $step)
  | strftime("%Y-%m-%d %H")' \
  | sort -u > "${TMP_DIR}/expected.txt"

# Expected but not present.
comm -23 "${TMP_DIR}/expected.txt" "${TMP_DIR}/present.txt" > "${TMP_DIR}/missing.txt"
# "(empty file)" marks an hour whose only file has no content.
n_empty=0
while read -r day hour; do
  if grep -qxF "${day} ${hour}" "${TMP_DIR}/empty.txt"; then
    echo "${day} ${hour}:00 UTC (empty file)"; n_empty=$((n_empty + 1))
  else
    echo "${day} ${hour}:00 UTC"
  fi
done < "${TMP_DIR}/missing.txt"

missing=$(wc -l < "${TMP_DIR}/missing.txt")
expected=$(wc -l < "${TMP_DIR}/expected.txt")
echo "${missing} of ${expected} hourly rounds since ${CRON_START} are missing (${n_empty} of them have an empty file)" >&2

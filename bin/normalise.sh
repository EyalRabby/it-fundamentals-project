#!/usr/bin/env bash
# bin/normalise.sh - merge every collected round in raw/ into one table, data/dataset.csv.
# Run from the project root, no arguments. Running it twice on the same raw/ gives the
# same file: the old file is deleted first, and the rows are sorted with a fixed locale.
#
# Reads only the files collect.sh writes:
#   raw/YYYY-mm-dd/HHMM.json.gz       one hourly round (OpenRouter + Hugging Face)
#   raw/YYYY-mm-dd/modelsdev.json.gz  once a day, each provider's own list price
#   raw/YYYY-mm-dd/infercpi.json.gz   once a day, GPU rental prices
# The manual samples of 15-19 November (HHMM_or.json etc.) and the other files of the
# rewritten collector are skipped, see SOURCE.md, section 7. A round file that is empty or
# unreadable is skipped with a warning on stderr; the script still exits 0.
#
# Columns, units and the field-by-field translation: SOURCE.md, sections 3 and 5.
# A missing value is left empty; it is never estimated.
set -euo pipefail

RAW_DIR="raw"
OUT_DIR="data"
OUT_FILE="${OUT_DIR}/dataset.csv"
export LC_ALL=C   # the same sort order on every machine

HEADER='sample_utc,source,model,provider,variant,quantization,input_usd_per_m,output_usd_per_m,cache_read_usd_per_m,context_length,status,uptime_30m_pct,uptime_1d_pct,latency_ms,throughput_tps,gpu_h100_spot_usd_hr'

# (a) start from nothing
rm -f "$OUT_FILE"
mkdir -p "$OUT_DIR"

if [ ! -d "$RAW_DIR" ]; then
  echo "ERROR: no ${RAW_DIR}/ folder; run from the project root" >&2
  exit 1
fi

# Shared jq definitions: name mappings (SOURCE.md, "Spelling differences").
JQ_DEFS='
  # Provider: lower case, letters and digits only, then a short alias list.
  def provider_key:
    ascii_downcase | gsub("[^a-z0-9]"; "")
    | {"fireworksai": "fireworks", "featherlessai": "featherless",
       "googlevertex": "google", "togetherai": "together", "zaiorg": "zai",
       "novitaai": "novita", "mancer": "mancer2"}[.] // .;
  # Model: lower case, then map other sources'"'"' family names to OpenRouter'"'"'s.
  def model_key:
    ascii_downcase
    | sub("^deepseek-ai/"; "deepseek/")
    | sub("^(zai-org|zhipuai)/"; "z-ai/")
    | sub("^alibaba/"; "qwen/")
    | sub("^meta/"; "meta-llama/");
  # Price per single token (OpenRouter, a string) -> USD per million tokens, 6 decimals.
  def per_m: if . == null or . == "" then null
             else (tonumber * 1000000 * 1000000 | round) / 1000000 end;
  def num: if . == null or . == "" then null else tonumber end;
'

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
ROWS="${TMP_DIR}/rows.csv"
: > "$ROWS"

# The tracked models are the ones collect.sh asked OpenRouter about; we read them from
# the rounds themselves, so the list lives in one place (bin/collect.sh).
ROUNDS=$(find "$RAW_DIR" -path "${RAW_DIR}/*/*" -name '[0-9][0-9][0-9][0-9].json.gz' | sort)
if [ -z "$ROUNDS" ]; then
  echo "ERROR: no hourly rounds (raw/YYYY-mm-dd/HHMM.json.gz) found" >&2
  exit 1
fi
# A round is usable if it decompresses to a JSON object with collected_utc. Empty rounds
# (valid gzip, no content) and unreadable ones are skipped with a warning, never guessed at.
VALID="${TMP_DIR}/valid_rounds.txt"; : > "$VALID"
n_empty=0; n_bad=0
for f in $ROUNDS; do
  if gzip -dc "$f" 2>/dev/null | jq -e -s 'length == 1 and (.[0] | type == "object" and has("collected_utc"))' >/dev/null 2>&1; then
    echo "$f" >> "$VALID"
  elif gzip -t "$f" 2>/dev/null && [ -z "$(gzip -dc "$f" | head -c 1)" ]; then
    n_empty=$((n_empty + 1))
  else
    echo "WARNING: skipping unreadable round $f" >&2
    n_bad=$((n_bad + 1))
  fi
done
echo "rounds: $(wc -l < "$VALID") used, ${n_empty} empty and ${n_bad} unreadable skipped" >&2
ROUNDS=$(cat "$VALID")
if [ -z "$ROUNDS" ]; then
  echo "ERROR: no usable hourly rounds" >&2
  exit 1
fi
TRACKED="${TMP_DIR}/tracked.json"
for f in $ROUNDS; do
  gzip -dc "$f" | jq -c '[.openrouter[]?.model]'
done | jq -s 'add | unique' > "$TRACKED"

# (b) walk the day folders in date order. The GPU price is "the latest at sample time":
# the newest infercpi.json.gz from this day or an earlier one.
gpu=""
for day_dir in $(find "$RAW_DIR" -mindepth 1 -maxdepth 1 -type d -name '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]' | sort); do
  day="$(basename "$day_dir")"

  if [ -f "${day_dir}/infercpi.json.gz" ]; then
    new_gpu=$(gzip -dc "${day_dir}/infercpi.json.gz" \
      | jq -r '.latest["gpu_spot/h100_sxm_median_usd_hr"].value // empty')
    if [ -n "$new_gpu" ]; then gpu="$new_gpu"; fi
  fi

  first_round_utc=""
  for round in $(find "$day_dir" -maxdepth 1 -name '[0-9][0-9][0-9][0-9].json.gz' | sort); do
    grep -qxF "$round" "$VALID" || continue
    gzip -dc "$round" | jq -r --arg gpu "$gpu" --slurpfile tracked "$TRACKED" "$JQ_DEFS"'
      (if $gpu == "" then null else ($gpu | tonumber) end) as $gpu
      | .collected_utc as $t
      | (
          # OpenRouter: one row per provider offer (endpoint) of each tracked model
          (.openrouter[]? | .model as $m | (.endpoints.data.endpoints // [])[]
           | [$t, "openrouter", $m, (.tag | split("/")[0] | provider_key), .tag,
              (.quantization // "unknown"),
              (.pricing.prompt | per_m), (.pricing.completion | per_m),
              (.pricing.input_cache_read | per_m), .context_length, .status,
              .uptime_last_30m, .uptime_last_1d, null, null, $gpu]),
          # Hugging Face lists every model it sells; keep the tracked ones.
          # One row per provider, prices already per million tokens.
          ((.huggingface.data // [])[] | (.id | model_key) as $m
           | select(any($tracked[0][]; . == $m)) | .providers[]?
           | [$t, "huggingface", $m, (.provider | provider_key), null,
              .quantization, (.pricing.input | num), (.pricing.output | num),
              (.pricing.input_cache_read | num), .context_length, .status,
              null, null, .first_token_latency_ms, .throughput, $gpu])
        )
      | @csv' >> "$ROWS"
    if [ -z "$first_round_utc" ]; then
      first_round_utc=$(gzip -dc "$round" | jq -r '.collected_utc')
    fi
  done

  # models.dev: once a day. It has no time of its own, so it gets the time of the day's
  # first round (the round that saved it), or midnight UTC if that day has no round.
  if [ -f "${day_dir}/modelsdev.json.gz" ]; then
    t="${first_round_utc:-${day}T00:00:00Z}"
    gzip -dc "${day_dir}/modelsdev.json.gz" | jq -r --arg t "$t" --arg gpu "$gpu" \
      --slurpfile tracked "$TRACKED" "$JQ_DEFS"'
      (if $gpu == "" then null else ($gpu | tonumber) end) as $gpu
      | to_entries[] | .key as $p | (.value.models // {}) | to_entries[] | .key as $entry | .value
      | select(.canonical_model_id != null)
      | (.canonical_model_id | model_key) as $m
      | select(any($tracked[0][]; . == $m))
      | [$t, "modelsdev", $m, ($p | provider_key), (.id // $entry), null,
         .cost.input, .cost.output, .cost.cache_read, .limit.context,
         null, null, null, null, null, $gpu]
      | @csv' >> "$ROWS"
  fi
done

# Header first, then every row sorted (time, source, model, provider, ...).
{ echo "$HEADER"; sort "$ROWS"; } > "${TMP_DIR}/dataset.csv"
mv "${TMP_DIR}/dataset.csv" "$OUT_FILE"

echo "wrote ${OUT_FILE}: $(($(wc -l < "$OUT_FILE") - 1)) rows" >&2

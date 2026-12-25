#!/usr/bin/env bash
# bin/collect.sh - one collection round. Run from the project root, no arguments.
#
# Every hour: OpenRouter providers for each tracked model + the Hugging Face router list,
# combined into one file raw/YYYY-mm-dd/HHMM.json.gz (UTC).
# Once a day: models.dev and InferCPI, as raw/YYYY-mm-dd/modelsdev.json.gz and infercpi.json.gz.
#
# Every download must return HTTP 200 and a non-empty, valid JSON body. Files are built
# in a temporary folder outside raw/, checked, and only then moved into raw/ with mv,
# so raw/ never holds a half-written file. A source that fails is saved as null and
# named in the round's "errors" list; we never fill a gap with guessed values.
set -u

DATE_UTC="$(date -u +%Y-%m-%d)"
TIME_UTC="$(date -u +%H%M)"
COLLECTED_UTC="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
DAY_DIR="raw/${DATE_UTC}"
OUT_FILE="${DAY_DIR}/${TIME_UTC}.json.gz"

USER_AGENT="ModelPricingTracker/1.0 (Lia Golding; lia.golding@post.runi.ac.il; +https://github.com/liagolding/it-fundamentals-project) curl"

MODELS=(
  "deepseek/deepseek-v4.1-flash-1017"
  "z-ai/glm-5.3"
  "z-ai/glm-5.3-flash"
  "openai/gpt-oss-120b"
  "qwen/qwen3.8-27b"
  "moonshotai/kimi-k3.1-pro"
  "moonshotai/kimi-k3"
  "google/gemma-4-26b-a4b-it"
  "openai/gpt-oss-20b"
  "meta-llama/llama-3.3-70b-instruct"
)

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
ERR_LOG="${TMP_DIR}/errors.log"
: > "$ERR_LOG"

# With SKIP_HOSTS_BLOCK=1 (the default), a site that /etc/hosts points to 0.0.0.0 is looked up
# in DNS instead, and curl gets the real address through --resolve. The certificate is still
# checked against the site's name. Set it to 0 to turn this off. See README.md, section 5.
SKIP_HOSTS_BLOCK="${SKIP_HOSTS_BLOCK:-1}"
DNS_SERVER="1.1.1.1"

# real_address HOST: prints HOST's IPv4 address from DNS if /etc/hosts blocks it, else nothing.
real_address() {
  [ "$SKIP_HOSTS_BLOCK" = "1" ] || return 0
  awk -v h="$1" '$1 == "0.0.0.0" { for (i = 2; i <= NF; i++) if ($i == h) found = 1 }
                 END { exit !found }' /etc/hosts || return 0
  dig +short +time=5 +tries=2 A "$1" "@${DNS_SERVER}" 2>/dev/null \
    | grep -E '^[0-9]+(\.[0-9]+){3}$' | head -1
}

# fetch URL LABEL OUT_FILE
# Downloads URL into OUT_FILE. Returns 0 only for HTTP 200 with a non-empty, valid JSON body.
fetch() {
  local url="$1" label="$2" out="$3" http_code host ip
  host="${url#https://}"; host="${host%%/*}"
  ip="$(real_address "$host")"
  http_code=$(curl -sS \
    --retry 3 \
    --retry-delay 2 \
    --max-time 60 \
    --user-agent "$USER_AGENT" \
    ${ip:+--resolve "${host}:443:${ip}"} \
    -o "$out" \
    -w "%{http_code}" \
    "$url" 2>>"$ERR_LOG") || true

  if [ "$http_code" != "200" ]; then
    printf '%s: HTTP status %s\n' "$label" "${http_code:-none}" >> "$ERR_LOG"
    return 1
  fi
  if [ ! -s "$out" ] || ! jq empty "$out" >/dev/null 2>&1; then
    printf '%s: empty or invalid JSON\n' "$label" >> "$ERR_LOG"
    return 1
  fi
}

# fetch_or_null URL LABEL OUT_FILE: like fetch, but a failed source becomes null.
fetch_or_null() {
  if fetch "$1" "$2" "$3"; then
    return 0
  fi
  printf 'null\n' > "$3"
  return 1
}

# publish SRC_JSON DEST_GZ: gzip into the temp folder, test the archive, then mv into raw/.
publish() {
  local src="$1" dest="$2" tmp_gz="${TMP_DIR}/publish.json.gz"
  gzip -c "$src" > "$tmp_gz" && gzip -t "$tmp_gz" || return 1
  mkdir -p "$(dirname "$dest")" && mv "$tmp_gz" "$dest"
}

ok_sources=0

# Hugging Face router: all models and their providers.
HF_FILE="${TMP_DIR}/hf.json"
fetch_or_null "https://router.huggingface.co/v1/models" "huggingface" "$HF_FILE" && ok_sources=$((ok_sources + 1))

# OpenRouter: the providers (endpoints) of each tracked model.
OR_ITEMS="${TMP_DIR}/or_items.jsonl"
: > "$OR_ITEMS"
for model in "${MODELS[@]}"; do
  ep_file="${TMP_DIR}/endpoints.json"
  fetch_or_null "https://openrouter.ai/api/v1/models/${model}/endpoints" "openrouter:${model}" "$ep_file" && ok_sources=$((ok_sources + 1))
  jq -c -n --arg model "$model" --slurpfile payload "$ep_file" '{model: $model, endpoints: $payload[0]}' >> "$OR_ITEMS"
done
OR_FILE="${TMP_DIR}/or.json"
jq -s '.' "$OR_ITEMS" > "$OR_FILE"

# Once a day: models.dev and InferCPI (only if today's file does not exist yet).
if [ ! -f "${DAY_DIR}/modelsdev.json.gz" ]; then
  fetch "https://models.dev/api.json" "modelsdev" "${TMP_DIR}/modelsdev.json" \
    && publish "${TMP_DIR}/modelsdev.json" "${DAY_DIR}/modelsdev.json.gz"
fi
if [ ! -f "${DAY_DIR}/infercpi.json.gz" ]; then
  fetch "https://infercpi.com/v1/latest.json" "infercpi" "${TMP_DIR}/infercpi.json" \
    && publish "${TMP_DIR}/infercpi.json" "${DAY_DIR}/infercpi.json.gz"
fi

# Errors are printed for cron.log as well as stored in the round file.
if [ -s "$ERR_LOG" ]; then
  cat "$ERR_LOG" >&2
fi

# If every hourly source failed, write nothing: a gap is a gap.
if [ "$ok_sources" -eq 0 ]; then
  echo "ERROR: every hourly source failed; no file written for ${DATE_UTC} ${TIME_UTC}" >&2
  exit 1
fi

ERRORS_FILE="${TMP_DIR}/errors.json"
jq -R -s 'split("\n") | map(select(length > 0))' < "$ERR_LOG" > "$ERRORS_FILE"

COMBINED_FILE="${TMP_DIR}/combined.json"
jq -n \
  --arg collected_utc "$COLLECTED_UTC" \
  --slurpfile hf "$HF_FILE" \
  --slurpfile openrouter "$OR_FILE" \
  --slurpfile errors "$ERRORS_FILE" \
  '{collected_utc: $collected_utc, huggingface: $hf[0], openrouter: $openrouter[0], errors: $errors[0]}' \
  > "$COMBINED_FILE" || { echo "ERROR: could not build the round file" >&2; exit 1; }

publish "$COMBINED_FILE" "$OUT_FILE" || { echo "ERROR: could not write $OUT_FILE" >&2; exit 1; }

#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$PROJECT_DIR/tmp"
RAW_DIR="$PROJECT_DIR/raw"
DATE_DIR="$(date +%Y-%m-%d)"
TS="$(date +%H%M)"
DEST_DIR="$RAW_DIR/$DATE_DIR"

mkdir -p "$TMP_DIR" "$DEST_DIR"

USER_AGENT="ModelPricingTracker/1.0 (Lia Golding; lia.golding@post.runi.ac.il; +https://github.com/liagolding/it-fundamentals-project) curl"

fetch_and_store() {
  local name="$1"
  local url="$2"
  local tmp_file="$TMP_DIR/${name}_${TS}.json"
  local final_file="$DEST_DIR/${name}_${TS}.json"
  local http_code

  http_code=$(curl -sS \
    --retry 3 \
    --retry-delay 2 \
    --max-time 60 \
    --user-agent "$USER_AGENT" \
    -o "$tmp_file" \
    -w "%{http_code}" \
    "$url")

  if [[ "$http_code" -ne 200 ]]; then
    echo "ERROR: $name returned HTTP status $http_code" >&2
    rm -f "$tmp_file"
    return 1
  fi

  if [[ ! -s "$tmp_file" ]] || ! jq empty "$tmp_file" >/dev/null 2>&1; then
    echo "ERROR: $name failed content/JSON validation" >&2
    rm -f "$tmp_file"
    return 1
  fi

  mv "$tmp_file" "$final_file"
}

fetch_and_store "openrouter" "https://openrouter.ai/api/v1/models"
fetch_and_store "huggingface" "https://huggingface.co/api/models"
